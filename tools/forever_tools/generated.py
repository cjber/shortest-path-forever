"""The generated-data gate: regenerate in a disposable tree, require fresh and byte-stable output, report what moved.

Each addon supplies which files its generators own and how to run them; this runs them twice (the second pass
offline from the first pass's inputs, never from its outputs), so a pass proves freshness and the next proves
the bytes do not depend on the run. The two passes run at the same time in separate scratch trees; when the first
pass changes its inputs, the second is run again afterwards from those inputs. A stale file comes with a semantic
report of what the new data adds, removes and changes, not only its name.
"""

import argparse
import fcntl
import filecmp
import os
import shutil
import stat
import subprocess
import sys
import tempfile
from collections.abc import Callable, Generator, Iterable, Mapping
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack, contextmanager
from pathlib import Path

from .lua import decode_source, read_source
from .report import Hint, Subset, build_report

Outputs = Mapping[str, bytes]


def input_cache(root: Path, cache: str = "tools/.cache") -> tuple[Path, Path]:
    """Return the shared and worktree input caches, in ascending order of precedence."""
    common = subprocess.check_output(
        ["git", "rev-parse", "--path-format=absolute", "--git-common-dir"], cwd=root, text=True
    ).strip()
    return Path(common).parent / cache, root.resolve() / cache


def copy_tracked(root: Path, scratch: Path) -> None:
    tracked = subprocess.check_output(["git", "ls-files", "-z"], cwd=root).decode().split("\0")
    for name in filter(None, tracked):
        source = root / name
        if source.is_file():
            target = scratch / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, target)


def copy_back(source: Path, target: Path) -> None:
    """Copy into `target` each file under `source` that is new or changed, leaving unchanged ones alone.

    A changed file is replaced through a temporary sibling, never written in place, so a read-only file (a git pack,
    0444) is replaced rather than refused. A top-level `.scratch` folder is never copied.
    """
    for folder, directories, files in os.walk(source):
        here = Path(folder)
        if here == source:
            directories[:] = [name for name in directories if name != ".scratch"]
        destination = target / here.relative_to(source)
        destination.mkdir(parents=True, exist_ok=True)
        for name in files:
            new, old = here / name, destination / name
            if old.is_file() and filecmp.cmp(new, old, shallow=False):
                continue
            partial = destination / f".{name}.partial"
            shutil.copy2(new, partial)
            os.replace(partial, old)


def lua_texts(expected: Outputs, actual: Outputs) -> dict[str, tuple[str | None, str | None]]:
    """Each generated Lua file as (old text, new text); None marks a file absent on that side."""

    def text(data: bytes | None) -> str | None:
        return None if data is None else decode_source(data)

    return {
        name: (text(expected.get(name)), text(actual.get(name)))
        for name in sorted(expected.keys() | actual.keys())
        if name.endswith(".lua")
    }


def semantic_report(
    expected: Outputs, actual: Outputs, hints: Mapping[str, Hint] | None = None, subsets: Iterable[Subset] = ()
) -> str:
    return build_report(lua_texts(expected, actual), hints, subsets)


def compare(
    expected: Outputs,
    actual: Outputs,
    label: str,
    hints: Mapping[str, Hint] | None = None,
    subsets: Iterable[Subset] = (),
) -> None:
    changed = sorted(name for name in expected.keys() | actual.keys() if expected.get(name) != actual.get(name))
    if changed:
        raise SystemExit(
            f"{label}:\n" + "\n".join(changed) + "\n\n" + semantic_report(expected, actual, hints, subsets)
        )


def same_tree(left: Path, right: Path) -> bool:
    """Whether two directories hold the same files with the same bytes; two missing directories are the same."""
    if not left.is_dir() or not right.is_dir():
        return left.is_dir() == right.is_dir()

    def files(top: Path) -> set[Path]:
        return {Path(folder, name).relative_to(top) for folder, _, names in os.walk(top) for name in names}

    names = files(left)
    return names == files(right) and all(filecmp.cmp(left / name, right / name, shallow=True) for name in names)


SWEEP_LOCK = ".sweep.lock"


def make_writable(function: Callable[[str], object], path: str, error: BaseException) -> None:
    """Let `rmtree` remove what a read-only folder holds: make it writable and retry; a vanished path is done."""
    if isinstance(error, FileNotFoundError):
        return
    os.chmod(os.path.dirname(path), stat.S_IRWXU)
    function(path)


def remove_tree(folder: Path) -> None:
    """`shutil.rmtree` that makes a read-only folder writable; Python 3.12 renamed the error callback's hook."""
    if sys.version_info >= (3, 12):
        shutil.rmtree(folder, onexc=lambda function, path, error: make_writable(function, path, error))
    else:
        shutil.rmtree(folder, onerror=lambda function, path, info: make_writable(function, path, info[1]))


def sweep_scratch(temporary_root: Path, prefix: str) -> None:
    """Remove the `prefix` scratch folders under `temporary_root` that no running process owns.

    A killed run skips its temporary folder's cleanup. Each live scratch tree holds a lock on its own folder for its
    whole life, which the kernel drops when the process dies, so a folder whose lock can be taken is abandoned. The
    sweep holds the root's lock exclusively so it never meets a folder that a run has created but not yet locked.
    """
    with open(temporary_root / SWEEP_LOCK, "a") as guard:
        fcntl.flock(guard, fcntl.LOCK_EX)
        for folder in temporary_root.glob(f"{prefix}*"):
            if not folder.is_dir():
                continue
            try:
                descriptor = os.open(folder, os.O_RDONLY)
            except OSError:
                continue  # a finishing run removed it, or it is not a folder we can open
            try:
                fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                continue
            else:
                remove_tree(folder)
            finally:
                os.close(descriptor)


@contextmanager
def scratch_tree(
    root: Path, shared: Path, local: Path, cache: str, prefix: str, temporary_root: Path | None
) -> Generator[Path, None, None]:
    """A disposable copy of the tracked tree, seeded with shared inputs and any worktree overrides.

    Under the shared scratch root the folder stays locked while the run lives, so `sweep_scratch` can tell it from a
    folder a killed run left behind.
    """
    with ExitStack() as stack:
        if temporary_root is None:
            holder = tempfile.TemporaryDirectory(prefix=prefix)
        else:
            guard = stack.enter_context(open(temporary_root / SWEEP_LOCK, "a"))
            fcntl.flock(guard, fcntl.LOCK_SH)
            holder = tempfile.TemporaryDirectory(prefix=prefix, dir=temporary_root)
            owner = os.open(holder.name, os.O_RDONLY)
            stack.callback(os.close, owner)
            fcntl.flock(owner, fcntl.LOCK_EX)
            fcntl.flock(guard, fcntl.LOCK_UN)
        scratch = Path(stack.enter_context(holder))
        try:
            copy_tracked(root, scratch)
            if shared.is_dir():
                shutil.copytree(shared, scratch / cache, dirs_exist_ok=True, ignore=shutil.ignore_patterns(".scratch"))
            if local != shared and local.is_dir():
                copy_back(local, scratch / cache)
        except OSError as error:
            reason = error.args[0][0][2] if isinstance(error, shutil.Error) and error.args[0] else str(error)
            raise SystemExit(
                f"Cannot prepare generated-data scratch at {scratch}: {reason}\n"
                f"Input cache: {shared}\nSet TMPDIR to a writable filesystem with room for an independent cache copy."
            ) from error
        yield scratch


def check_generated(
    root: Path,
    *,
    outputs: Callable[[Path], Outputs],
    regenerate: Callable[[Path, bool], None],
    offline: bool,
    success: str,
    hints: Mapping[str, Hint] | None = None,
    subsets: Iterable[Subset] = (),
    cache: str = "tools/.cache",
    prefix: str = "regenerate-",
) -> None:
    """Regenerate twice in scratch copies of the tracked tree, with worktree inputs overriding shared inputs.

    `regenerate(scratch, offline)` removes the generated files and runs every generator; it must touch nothing outside
    `scratch`, because the two passes run at the same time. The first pass (online unless `offline`) proves the
    committed files are fresh. The second, offline, runs in its own tree from the same cache. It counts only when the
    first pass left the inputs byte-identical, so both read the same inputs; otherwise, or when it fails, it runs again
    after the first pass, from that pass's inputs, as a serial gate would. An online first pass copies the inputs it
    downloaded or changed back into the worktree cache if it exists, or the shared cache otherwise, so later runs
    work offline. Scratch lives in the ignored shared cache, avoiding limited system tmpfs; each run first removes the
    folders a killed run left there. An explicit TMPDIR, TEMP or TMP keeps the platform's temporary-directory
    selection.
    """
    shared, local = input_cache(root, cache)
    write_cache = local if local.is_dir() else shared
    temporary_root = None
    if not any(os.environ.get(name) for name in ("TMPDIR", "TEMP", "TMP")):
        temporary_root = shared / ".scratch"
        temporary_root.mkdir(parents=True, exist_ok=True)
        sweep_scratch(temporary_root, prefix)

    def replay(scratch: Path) -> bool:
        try:
            regenerate(scratch, True)
        except (subprocess.CalledProcessError, OSError, SystemExit):
            return False
        return True

    with (
        scratch_tree(root, shared, local, cache, prefix, temporary_root) as fresh,
        scratch_tree(root, shared, local, cache, prefix, temporary_root) as second,
    ):
        expected = outputs(fresh)
        with ThreadPoolExecutor(max_workers=1) as pool:
            replayed = pool.submit(replay, second)
            regenerate(fresh, offline)
            replayed_ok = replayed.result()
        if not offline and (fresh / cache).is_dir():
            copy_back(fresh / cache, write_cache)
        generated = outputs(fresh)
        compare(expected, generated, "Stale generated files; run the canonical generators", hints, subsets)
        if replayed_ok and same_tree(fresh / cache, second / cache):
            again = outputs(second)
        else:
            regenerate(fresh, True)
            again = outputs(fresh)
        compare(generated, again, "Regeneration is not byte-for-byte reproducible", hints, subsets)
    print(success)


def data_report(
    root: Path,
    files: Iterable[str],
    *,
    hints: Mapping[str, Hint] | None = None,
    subsets: Iterable[Subset] = (),
    argv: list[str] | None = None,
) -> None:
    """Print the semantic report between a git revision's generated files and the working tree's."""
    parser = argparse.ArgumentParser(description=data_report.__doc__)
    parser.add_argument("--base", default="HEAD", help="the revision the working tree is compared with")
    args = parser.parse_args(argv)
    pairs: dict[str, tuple[str | None, str | None]] = {}
    for name in files:
        shown = subprocess.run(["git", "show", f"{args.base}:{name}"], cwd=root, capture_output=True, check=False)
        before = decode_source(shown.stdout) if shown.returncode == 0 else None
        path = root / name
        pairs[name] = (before, read_source(path) if path.exists() else None)
    print(build_report(pairs, hints, subsets))
