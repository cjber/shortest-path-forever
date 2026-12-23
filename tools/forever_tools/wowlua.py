"""Refuse secret comparisons and wrong-flavor APIs in an addon's shipped Lua (wowlua-ls).

`wowlua_ls` (https://github.com/TradeSkillMaster/wowlua-ls) checks Lua against the WoW client. This lint keeps only
its `secret-*` findings, where addon code compares, tests, does arithmetic on, keys a table with or otherwise accesses
a value the client may return as secret, and its `wrong-flavor-api` findings, where the code calls an API the Forever
client lacks. Its general type diagnostics are dropped.

The runtime Lua files, root TOCs and the addon's own `types/` declarations are copied into a temporary directory with a
`.wowluarc.json` selecting the `forever` flavor. The declarations tell the checker that a guard such as `ns.Readable`
returns a plain value; the downloaded annotations, tests and tools stay out. A finished run prints `Checked N files`;
a run without that line, or with fewer files than were copied, is refused rather than treated as clean.

A finding is excused by `-- wowlua-ok: <reason>` on its line or the line above, in a Lua comment (a marker inside a
string is not a waiver). A waiver that names no reason or excuses nothing is itself a finding. `---@diagnostic` comments
do not excuse one, and neither does a waiver when the finding stands for several uses of the value.
"""

from __future__ import annotations

import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from . import client_calls
from .lua import LuaSyntaxError, read_source, tokenize

__all__ = ["run"]

NAME = "wowlua_ls"
RELEASE = "https://github.com/TradeSkillMaster/wowlua-ls/releases/tag/v{version}"
ASSET = "https://github.com/TradeSkillMaster/wowlua-ls/releases/download/v{version}/wowlua_ls-x86_64-unknown-linux-gnu"
SUMMARY = re.compile(r"^Checked\s+(\d+)\s+files\b")
DIAGNOSTIC = re.compile(
    r"^(?P<path>.+?):(?P<line>\d+):(?P<column>\d+):\s+[A-Za-z]+\[(?P<code>[^\]]+)\]\s*(?P<message>.*)$"
)
DIRECTIVE = re.compile(rb"(---\s*)@(?=diagnostic\b)")
# The checker reports a value's repeated uses once, at the first; the others may be lines away.
FOLDED = re.compile(r"\(and \d+ more uses? below\)$")
WAIVER = re.compile(r"wowlua-ok:\s*\S")
MARK = re.compile(r"wowlua-ok")


def _install_message(version: str, found: str) -> str:
    return (
        f"wowlua-ls: {found}; install wowlua_ls {version} from {RELEASE.format(version=version)} "
        f"({ASSET.format(version=version)}) and put it on PATH as wowlua_ls"
    )


def _version(root: Path) -> tuple[str | None, int]:
    manifest = root / "tools" / "toolchain.json"
    try:
        tools = json.loads(manifest.read_text(encoding="utf-8"))["tools"]
        return str(tools[NAME]["version"]), 0
    except (OSError, KeyError, TypeError, json.JSONDecodeError) as error:
        print(f"wowlua-ls: {manifest} has no {NAME} pin: {error}", file=sys.stderr)
        return None, 1


def _binary(root: Path) -> tuple[str | None, int]:
    version, status = _version(root)
    if version is None:
        return None, status
    path = shutil.which("wowlua_ls")
    if path is None:
        print(_install_message(version, "wowlua_ls is not on PATH"), file=sys.stderr)
        return None, 1
    try:
        result = subprocess.run([path, "--version"], capture_output=True, text=True, check=False)
    except OSError as error:
        print(_install_message(version, f"wowlua_ls could not run ({error})"), file=sys.stderr)
        return None, 1
    actual = (result.stdout + result.stderr).strip()
    if result.returncode or actual != version:
        print(_install_message(version, f"found wowlua_ls {actual or 'with no version'}"), file=sys.stderr)
        return None, 1
    return path, 0


def _comments(path: Path) -> dict[int, str]:
    if not path.is_file():
        return {}
    source = read_source(path)
    if not MARK.search(source):
        return {}
    _, comments = tokenize(source)
    return comments


def _relative(path: Path, root: Path) -> Path:
    return path.resolve().relative_to(root.resolve())


def _parse(stdout: str) -> list[tuple[str, int, str, str]]:
    found = []
    for line in stdout.splitlines():
        match = DIAGNOSTIC.match(line)
        if match is None:
            continue
        code = match.group("code")
        # A file the checker cannot parse was not checked, so a syntax error counts too.
        if not (code.startswith("secret-") or code in ("wrong-flavor-api", "syntax")):
            continue
        found.append(
            (
                match.group("path").removeprefix("./"),
                int(match.group("line")),
                code,
                match.group("message").strip(),
            )
        )
    return found


def _checked(stdout: str, stderr: str) -> int | None:
    for stream in (stdout, stderr):
        for line in stream.splitlines():
            match = SUMMARY.match(line.strip())
            if match is not None:
                return int(match.group(1))
    return None


def run(root: Path) -> int:
    """Run the pinned wowlua-ls over `root`'s runtime files and print the findings this lint keeps."""
    root = root.resolve()
    binary, status = _binary(root)
    if binary is None:
        return status
    try:
        runtime = client_calls._folder_definitions(root)[0]
    except (ValueError, OSError, LuaSyntaxError) as error:
        print(f"wowlua-ls: {root}: {error}", file=sys.stderr)
        return 1
    if not runtime:
        print(f"wowlua-ls: no runtime Lua files found under {root}", file=sys.stderr)
        return 1
    relative = [_relative(path, root) for path in runtime]
    # A set: an addon may load a file from types/ at runtime too.
    copied = sorted({*relative, *(_relative(path, root) for path in (root / "types").rglob("*.lua"))})
    with tempfile.TemporaryDirectory(prefix="wowlua-ls.") as directory:
        workspace = Path(directory)
        for rel in copied:
            target = workspace / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            # The checker honours LuaLS `---@diagnostic disable` comments, which would hide a finding with no reason.
            target.write_bytes(DIRECTIVE.sub(rb"\1", (root / rel).read_bytes()))
        for toc_path in client_calls.root_tocs(root):
            shutil.copyfile(toc_path, workspace / toc_path.name)
        (workspace / ".wowluarc.json").write_text(json.dumps({"flavors": ["forever"]}) + "\n", encoding="utf-8")
        try:
            result = subprocess.run([binary, "check", "."], cwd=workspace, capture_output=True, text=True)
        except OSError as error:
            print(f"wowlua-ls: wowlua_ls could not run: {error}", file=sys.stderr)
            return 1
        checked = _checked(result.stdout, result.stderr)
        if checked is None:
            print("wowlua-ls: wowlua_ls stopped without a `Checked N files` line", file=sys.stderr)
            if result.stderr:
                print(result.stderr.rstrip("\n"), file=sys.stderr)
            return 1
        if checked < len(copied):
            print(
                f"wowlua-ls: checked {checked} files, fewer than the {len(copied)} copied",
                file=sys.stderr,
            )
            if result.stderr:
                print(result.stderr.rstrip("\n"), file=sys.stderr)
            return 1
        raw = _parse(result.stdout)

    comments: dict[str, dict[int, str]] = {}

    def file_comments(shown: str) -> dict[int, str]:
        if shown not in comments:
            comments[shown] = _comments(root / shown)
        return comments[shown]

    kept: list[tuple[str, int, str, str]] = []
    excused: set[tuple[str, int]] = set()
    try:
        for shown, line, code, message in raw:
            notes = file_comments(shown)
            waiver = next(
                (at for at in (line, line - 1) if at >= 1 and WAIVER.search(notes.get(at, ""))),
                None,
            )
            if waiver is not None:
                excused.add((shown, waiver))
                if not FOLDED.search(message):
                    continue
                message += "; a wowlua-ok covers one use, so guard the value"
            kept.append((shown, line, code, message))
        for shown in (rel.as_posix() for rel in copied):
            for line, comment in file_comments(shown).items():
                if MARK.search(comment) and (shown, line) not in excused:
                    reason = "names no reason" if not WAIVER.search(comment) else "excuses no finding"
                    kept.append((shown, line, "wowlua-waiver-unused", f"this wowlua-ok {reason}"))
    except (LuaSyntaxError, OSError, UnicodeDecodeError) as error:
        print(f"wowlua-ls: {error}", file=sys.stderr)
        return 1

    for shown, line, code, message in sorted(set(kept)):
        print(f"{shown}:{line}: {code}: {message}")
    if kept:
        return 1
    print(f"wowlua-ls: {checked} files checked")
    return 0
