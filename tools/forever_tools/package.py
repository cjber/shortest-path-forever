"""Check the folders the BigWigs packager built before anything uploads them.

The release workflow hands the packager's output straight to GitHub and CurseForge, and `.pkgmeta`'s ignore
list is never compared with the TOC. Run the packager without uploading (`release.sh -d -z`, or the action with
`args: -d -z`), then this reads its release directory and fails on:

- an addon folder that is missing, or has no TOC of its own name;
- a TOC whose `## Version` is the tag with its `v` (`v1.2.3`) or the unfilled `@project-version@`: every addon
  compares `GetAddOnMetadata(addon, "Version")` with a bare version, and `forever_tools.toc_version` writes it;
- a file a TOC or its XML loads (`Script`, `Include`), an `Interface\\AddOns\\<packaged folder>\\...` path a TOC
  tag, XML attribute or whole Lua string names, or a `\\media\\...` tail a Lua file appends to a run-time root (an
  embedded ForeverCore's `ns.root`), that is not in the package;
- a development file or folder that shipped at an addon folder's top level (`AGENTS.md`, `CLAUDE.md`, `tests`,
  `tools`, `types`, `docs`, `ruff.toml`, `stylua.toml` and any dot file such as `.luacheckrc`), or a required file
  that did not (a licence file in every packaged folder, and `THIRD_PARTY.md` in the main addon);
- credits that do not ship with it (WFA-10, WFA-31): the main addon's `README.md` needs a `## Credits` section and
  its `THIRD_PARTY.md` a `## Players` (or the older `## Ideas and contributors`) section, each with some text under
  the heading;
- a widget's own client method that takes parameters passed straight as a `SetScript` or `HookScript` handler
  (`edit.HighlightText` instead of `function(self) self:HighlightText() end`), which the client calls with the
  handler's arguments;
- a spec that fails when run against the packaged files instead of the checkout: the package is copied to a scratch
  folder, the addon's test support (`tests/`) is laid over it, the pinned ForeverCore checkout's `tests/` (the
  inherited `FOREVER_CORE`, never a default) is copied beside the packaged ForeverCore, and each spec runs there
  under LuaJIT. Only test support comes from a checkout: every runtime file is the packaged one.

    python3 tools/check_package.py [--release-dir .release]
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from pathlib import Path, PurePosixPath

from . import core_archive, core_pin, lua51, widget_handlers
from .lua import LONG_OPEN, LuaSyntaxError, read_source, tokenize
from .toc import client_problem, file_line

__all__ = ["Policy", "check", "has_section", "licence_file", "main", "run_specs"]

# Besides these, every top-level name starting with a dot (`.agents`, `.luacheckrc`, `.luarc.json`) is development.
FORBIDDEN = ("AGENTS.md", "CLAUDE.md", "docs", "ruff.toml", "stylua.toml", "tests", "tools", "types")
# What the client accepts for a texture, font or sound path given without its extension.
EXTENSIONS = ("", ".tga", ".blp", ".png", ".jpg", ".ttf", ".otf", ".ogg", ".mp3")
# A string.format spec in a file name (media\Numbers\%d): the path names every file it can fill in.
FORMAT_SPEC = re.compile(r"%[-+ #0]*\d*(?:\.\d+)?[A-Za-z]")
LOAD_TAGS = {"Include", "Script"}
SPEC_TIMEOUT = 900


@dataclass(frozen=True)
class Policy:
    """`addons`: every folder the package holds, the main addon first (`package-as`, then each `move-folders`
    target). `forbidden`: names that must not appear at any addon folder's top level, besides any dot file. Every
    folder must ship a licence file (`licence_file`). `required`: other files the main addon folder must ship.
    `credits`: (file, heading) pairs the main addon folder must ship, each file holding that ATX heading
    (`has_section`) with text under it; a heading may instead be a tuple, any one of which satisfies the pair.
    `specs`: repository-relative specs to run on the packaged files, with
    `support` (paths in the checkout, never shipped) laid over a copy of the package first. A package that holds
    ForeverCore also gets the pinned checkout's `tests/` beside it, from the inherited `FOREVER_CORE`."""

    addons: tuple[str, ...]
    forbidden: tuple[str, ...] = FORBIDDEN
    required: tuple[str, ...] = ("THIRD_PARTY.md",)
    credits: tuple[tuple[str, str | tuple[str, ...]], ...] = (
        ("README.md", "## Credits"),
        ("THIRD_PARTY.md", ("## Ideas and contributors", "## Players")),
    )
    specs: tuple[str, ...] = ()
    support: tuple[str, ...] = ("tests",)


def addon_path(text: str, release: Path, addons: tuple[str, ...]) -> Path | None:
    """The packaged file an `Interface\\AddOns\\<folder>\\...` path names, or None when it names another addon."""
    parts = PurePosixPath(text.strip().replace("\\", "/")).parts
    if len(parts) < 4 or parts[0].lower() != "interface" or parts[1].lower() != "addons":
        return None
    folder = next((addon for addon in addons if addon.lower() == parts[2].lower()), None)
    return None if folder is None else release.joinpath(folder, *parts[3:])


def locate_folder(path: Path) -> Path | None:
    """The folder the client would read for `path`, case ignored, as on Windows."""
    absolute = path.is_absolute()
    current = Path(path.anchor) if absolute else Path(".")
    for part in path.parts[1 if absolute else 0 :]:
        step = current / part
        if not step.is_dir():
            children = current.iterdir() if current.is_dir() else ()
            step = next((child for child in children if child.is_dir() and child.name.lower() == part.lower()), None)
            if step is None:
                return None
        current = step
    return current


def locate(path: Path, extensions: tuple[str, ...] = ("",)) -> Path | None:
    """The file the client would load for `path`: case ignored, as on Windows, with any of `extensions` added.
    A name with a format spec (`%d`) finds any file that fills it in."""
    current = locate_folder(path.parent)
    if current is None:
        return None
    files = {child.name.lower(): child for child in current.iterdir() if child.is_file()}
    if FORMAT_SPEC.search(path.name):
        stem = ".+".join(re.escape(part) for part in FORMAT_SPEC.split(path.name))
        wanted = re.compile(f"{stem}(?:{'|'.join(re.escape(e) for e in extensions)})", re.IGNORECASE)
        return next((files[key] for key in sorted(files) if wanted.fullmatch(key)), None)
    return next((files[key] for key in ((path.name + e).lower() for e in extensions) if key in files), None)


def lua_strings(source: str) -> list[tuple[int, str]]:
    """Each whole string literal in a Lua file with its line, escapes for backslashes and quotes undone. A string
    joined to another value with `..` is only part of a path, so it is left out."""
    return [(line, text) for line, text, joined in _lua_literals(source) if not joined]


def lua_tails(source: str) -> list[tuple[int, str]]:
    """Each string literal a Lua file appends to another value (`root .. [[\\media\\Icon]]`) and that ends the
    expression, as (line, text): the tail of a path whose head is a root only known at run time."""
    return [(line, text) for line, text, joined in _lua_literals(source) if joined == "tail"]


def _lua_literals(source: str) -> list[tuple[int, str, str]]:
    """Every quoted or long string literal with its line, its text (quoted escapes for backslashes and quotes
    undone) and how it is joined: "" alone, "tail" after a `..` and before none, "part" otherwise."""
    tokens, _ = tokenize(source)
    found = []
    for index, token in enumerate(tokens):
        if token.kind != "string":
            continue
        if token.text[:1] in "\"'":
            body = token.text[1:-1].replace("\\\\", "\\").replace('\\"', '"').replace("\\'", "'")
        else:
            opening = LONG_OPEN.match(token.text)
            if opening is None:
                continue
            body = token.text[opening.end() : -len(opening[1]) - 2]
        before = index > 0 and tokens[index - 1].text == ".."
        after = tokens[index + 1].text == ".."
        found.append((token.line, body, "tail" if before and not after else "part" if before or after else ""))
    return found


LICENCE_NAMES = frozenset({"LICENSE", "LICENCE", "COPYING", "UNLICENSE"})
HEADING = re.compile(r"^ {0,3}(#{1,6})(?:[ \t]+(.*?))?(?:[ \t]+#+)?[ \t]*$")
FENCE = re.compile(r"^ {0,3}(`{3,}|~{3,})(.*)$")
BREAK = re.compile(r"^ {0,3}([-*_=])(?:[ \t]*\1){2,}[ \t]*$")


def licence_file(name: str) -> bool:
    """A licence file by name: LICENSE, LICENCE, COPYING or UNLICENSE in any case, with or without an extension."""
    return name.split(".", 1)[0].upper() in LICENCE_NAMES


def _prose(text: str) -> list[str]:
    """`text`'s lines with HTML comments blanked and fenced code replaced by a "```" marker line, so a heading in a
    comment or a code block never counts and a code block still counts as content."""
    text = re.sub(r"<!--.*?(?:-->|\Z)", lambda match: "\n" * match.group(0).count("\n"), text, flags=re.S)
    lines, fence = [], ""
    for line in text.splitlines():
        found = FENCE.match(line)
        if fence:
            if (
                found
                and found.group(1)[0] == fence[0]
                and len(found.group(1)) >= len(fence)
                and not found.group(2).strip()
            ):
                fence = ""
            continue
        if found and not (found.group(1)[0] == "`" and "`" in found.group(2)):
            fence = found.group(1)
            lines.append("```")
            continue
        lines.append(line)
    return lines


def has_section(text: str, heading: str) -> bool:
    """Whether Markdown `text` has the ATX `heading` (such as `## Credits`) with some content under it, before the
    next heading of the same or a higher level. Up to three leading spaces, closing hashes and any case are allowed;
    headings inside HTML comments or fenced code don't count, and neither do thematic breaks as content. A repeated
    heading is checked again when an earlier copy is empty."""
    want = HEADING.match(heading)
    if want is None:
        raise ValueError(f"not an ATX Markdown heading: {heading!r}")
    level, title = len(want.group(1)), (want.group(2) or "").casefold()
    inside = False
    for line in _prose(text):
        found = HEADING.match(line)
        if found:
            if inside and len(found.group(1)) <= level:
                inside = False
            if len(found.group(1)) == level and (found.group(2) or "").casefold() == title:
                inside = True
            continue
        if inside and line.strip() and not BREAK.match(line):
            return True
    return False


def check(release: Path, policy: Policy) -> list[str]:
    """Every problem with the packaged folders under `release`, each as one line."""
    problems: list[str] = []
    # Every top-level folder the zip installs is an addon the policy names and checks. Another one is an addon the
    # player gets without a check, such as a moved or external ForeverCore that several zips would then own.
    named = {addon.lower() for addon in policy.addons}
    if release.is_dir():
        for child in sorted(release.iterdir()):
            if child.is_dir() and not child.name.startswith(".") and child.name.lower() not in named:
                problems.append(
                    f"{child.name}: a top-level folder the package policy does not name; ship it inside the addon"
                )
    for addon in policy.addons:
        folder = release / addon
        if not folder.is_dir():
            problems.append(f"{addon}: not in {release}; check package-as and move-folders in .pkgmeta")
            continue
        forbidden = {name.lower() for name in policy.forbidden}
        for child in sorted(folder.iterdir()):
            if child.name.startswith(".") or child.name.lower() in forbidden:
                problems.append(f"{addon}/{child.name}: shipped; add it to .pkgmeta's ignore list")
        # The addon's own TOC, and any flavour TOC beside it (Addon_Vanilla.toc, Addon-Classic.toc).
        tocs = [
            toc
            for toc in sorted(folder.glob("*.toc"))
            if toc.stem.lower() == addon.lower()
            or toc.stem.lower().startswith((f"{addon}_".lower(), f"{addon}-".lower()))
        ]
        if not tocs:
            problems.append(f"{addon}/{addon}.toc: missing")
        for toc in tocs:
            problems += check_loaded(release, folder, toc, policy.addons)
            # Only the addon this repository builds: a bundled folder (ForeverCore) is an external release zip that
            # carries whatever version its own release wrote.
            if addon == policy.addons[0]:
                problems += check_version(release, toc)
        if not any(child.is_file() and licence_file(child.name) for child in folder.iterdir()):
            problems.append(f"{addon}/LICENSE: missing; every packaged folder ships its licence")
    if policy.addons and (release / policy.addons[0]).is_dir():
        main, name = release / policy.addons[0], policy.addons[0]
        # A licence named in `required` is the licence rule's to check, under any of its names.
        for file in dict.fromkeys(policy.required + tuple(file for file, _ in policy.credits)):
            if not licence_file(file) and not (main / file).exists():
                problems.append(f"{name}/{file}: missing; it must ship")
        for file, headings in policy.credits:
            if not (main / file).is_file():
                continue
            try:
                text = (main / file).read_text(encoding="utf-8-sig")
            except UnicodeDecodeError:
                problems.append(f"{name}/{file}: not UTF-8")
                continue
            wanted = (headings,) if isinstance(headings, str) else headings
            try:
                found = any(has_section(text, heading) for heading in wanted)
            except ValueError as error:
                problems.append(f"{name}/{file}: {error}; fix the policy's credits heading")
                continue
            if not found:
                shown = "` or `".join(wanted)
                problems.append(f"{name}/{file}: no `{shown}` section with text; credit what the addon uses")
    return problems


VERSION_FIELD = re.compile(r"^##\s*Version\s*:\s*(?P<value>.*?)\s*$", re.IGNORECASE)


def check_version(release: Path, toc: Path) -> list[str]:
    """A packaged `## Version` is the bare release version that `GetAddOnMetadata` hands every reader: never the
    tag's `v` the packager writes on its own, and never its unfilled keyword."""
    for line in toc.read_text(encoding="utf-8-sig").splitlines():
        found = VERSION_FIELD.match(line.strip())
        if found is None:
            continue
        value, where = found["value"], toc.relative_to(release).as_posix()
        if "@project-version@" in value:
            return [f"{where}: ## Version still holds @project-version@; the packager did not fill it in"]
        if value[:1] in ("v", "V") and value[1:2].isdigit():
            return [
                f"{where}: ## Version is {value}, the tag with its v; run python3 -m tools.forever_tools.toc_version"
                " before the packager"
            ]
        return []
    return []


def check_loaded(release: Path, folder: Path, toc: Path, addons: tuple[str, ...]) -> list[str]:
    """The TOC's files, their XML includes, and the addon paths any of them name, that are not in the package."""
    problems: list[str] = []
    seen: set[Path] = set()

    def where(path: Path) -> str:
        return path.relative_to(release).as_posix()

    def named(source: Path, line: int, text: str) -> None:
        target = addon_path(text, release, addons)
        if target is not None and locate(target, EXTENSIONS) is None:
            at = f"{where(source)}:{line}" if line else where(source)
            problems.append(f"{at}: names {text.strip()}, which is not in the package")

    def relative(source: Path, line: int, text: str) -> None:
        # A media path built on a root the code only learns at run time (ForeverCore's `ns.root .. [[\media\...]]`,
        # which is the embedding addon's Libs\ForeverCore folder or the standalone addon's own) names a file in the
        # folder that ships the code: the embedded library's folder under Libs, otherwise the addon's.
        parts = PurePosixPath(text.replace("\\", "/")).parts
        if len(parts) < 3 or parts[0] != "/" or parts[1].lower() != "media":
            return
        inside = source.relative_to(folder).parts
        base = folder / inside[0] / inside[1] if len(inside) > 2 and inside[0].lower() == "libs" else folder
        if locate(base.joinpath(*parts[1:]), EXTENSIONS) is None:
            problems.append(f"{where(source)}:{line}: names {where(base)}{text.strip()}, which is not in the package")

    def visit(wanted: Path, by: str) -> None:
        path = locate(wanted)
        if path is None:
            problems.append(f"{where(wanted)}: missing (loaded by {by}); check .pkgmeta's ignore list")
            return
        if path in seen:
            return
        seen.add(path)
        if path.suffix.lower() == ".xml":
            try:
                elements = list(ET.parse(path).iter())
            except ET.ParseError as error:
                problems.append(f"{where(path)}: {error}")
                return
            for element in elements:
                if element.tag.rsplit("}", 1)[-1] in LOAD_TAGS and "file" in element.attrib:
                    file = element.attrib["file"]
                    target = addon_path(file, release, addons) or path.parent / file.replace("\\", "/")
                    visit(target, where(path))
                for value in element.attrib.values():
                    named(path, 0, value)
        elif path.suffix.lower() == ".lua":
            try:
                source = read_source(path)
                strings, tails = lua_strings(source), lua_tails(source)
            except (LuaSyntaxError, OSError) as error:
                problems.append(f"{where(path)}: {error}")
                return
            for line, text in strings:
                named(path, line, text)
            for line, text in tails:
                relative(path, line, text)

    for number, raw in enumerate(toc.read_text(encoding="utf-8-sig").splitlines(), 1):
        entry = file_line(raw, number)
        if entry is not None:
            problem = client_problem(entry.conditions)
            if problem:
                problems.append(f"{where(toc)}:{number}: {problem} ({entry.raw})")
            visit(folder / entry.path, where(toc))
            continue
        line = raw.strip()
        if line.startswith("##") and ":" in line:
            named(toc, number, line.split(":", 1)[1])
    return problems


def add_core_support(scratch: Path, policy: Policy) -> list[str]:
    """Copy the pinned Core checkout's `tests/` beside the packaged ForeverCore; any problem as one line.

    A consumer's spec loads helpers such as `tests/strict_map.lua` through `FOREVER_CORE`, but a release must not
    ship `tests/`. The inherited `FOREVER_CORE` names the exact checkout the run pinned (the tag in
    `tools/forever-core.txt`), so it is the only source: a missing or ambiguous one is reported rather than filled
    from another checkout, which could be a different version. Only `tests/` is copied; every runtime file, and the
    release folder itself, is untouched."""
    if "ForeverCore" not in policy.addons:
        return []
    packaged = scratch / "ForeverCore"
    if (packaged / "tests").exists():
        return ["ForeverCore/tests: shipped in the package; the specs cannot tell it from the pinned checkout's"]
    pinned = os.environ.get("FOREVER_CORE", "").strip()
    if not pinned:
        return [
            "FOREVER_CORE: not set; name the pinned ForeverCore checkout whose tests/ the specs load "
            "(its version is in tools/forever-core.txt)"
        ]
    source = Path(pinned).expanduser()
    if not (source / "ForeverCore.toc").is_file():
        return [f"FOREVER_CORE: {pinned} is not a ForeverCore checkout (no ForeverCore.toc)"]
    if not (source / "tests").is_dir():
        return [f"FOREVER_CORE/tests: not in {pinned}; check out the pinned ForeverCore release there"]
    shutil.copytree(source / "tests", packaged / "tests")
    return []


def _spec_failure_output(result: subprocess.CompletedProcess[str], scenario: bool) -> str:
    stdout = result.stdout.rstrip().splitlines()
    stderr = result.stderr.strip().splitlines()
    lines = stdout + stderr
    tail_start = max(0, len(lines) - 20)

    # LuaJIT starts stderr with its error. ForeverSim prints the error after its FAIL header.
    start = len(stdout)
    if scenario:
        start = next((i for i, line in enumerate(stdout) if line.startswith("FAIL ")), start)

    head = []
    for line in lines[start : min(start + 5, tail_start)]:
        if line.strip() == "stack traceback:":
            break
        head.append(line)
    return "\n".join(head + lines[tail_start:])


def run_specs(root: Path, release: Path, policy: Policy) -> list[str]:
    """Run each spec from a scratch copy of the package with the test support laid over it, the pinned Core's
    `tests/` beside a packaged ForeverCore, and every runtime file from the package; failures as lines."""
    if not policy.specs:
        return []
    problems: list[str] = []
    with tempfile.TemporaryDirectory() as scratch:
        work = Path(scratch) / policy.addons[0]
        shutil.copytree(release / policy.addons[0], work)
        for addon in policy.addons[1:]:
            shutil.copytree(release / addon, Path(scratch) / addon)
        problems = add_core_support(Path(scratch), policy)
        if problems:
            return problems
        for name in policy.support:
            source, target = root / name, work / name
            if target.exists():
                return [f"{name}: shipped in the package, so the specs cannot tell it from the checkout's"]
            if not source.exists():
                return [f"{name}: not in the checkout; fix the package policy's support paths"]
            if source.is_dir():
                shutil.copytree(source, target)
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(source, target)
        for spec in policy.specs:
            if shutil.which("luajit") is None:
                return ["luajit: not found on PATH; install it to run the specs on the package"]
            command = ["luajit", spec]
            environment = os.environ.copy()
            if "ForeverCore" in policy.addons:
                # The package is the runtime; add_core_support put the pinned checkout's tests/ beside it.
                environment["FOREVER_CORE"] = str((Path(scratch) / "ForeverCore").resolve())
            scenario = spec.endswith("_scenario.lua")
            if scenario:
                command = ["luajit", "tools/forever_sim/run.lua", spec]
                cache = root / "tools/.cache/forever_sim"
                if not cache.is_dir():
                    problems.append(
                        f"{spec}: missing tools/.cache/forever_sim; fetch the simulator before package checks"
                    )
                    continue
                environment["FOREVER_SIM_CACHE"] = str(cache.resolve())
            try:
                result = subprocess.run(
                    command, cwd=work, capture_output=True, text=True, timeout=SPEC_TIMEOUT, env=environment
                )
            except subprocess.TimeoutExpired:
                problems.append(f"{spec}: still running on the packaged files after {SPEC_TIMEOUT} s")
                continue
            if result.returncode:
                output = _spec_failure_output(result, scenario)
                problems.append(f"{spec}: fails on the packaged files (exit {result.returncode}):\n{output}")
            else:
                print(f"{spec}: passes on the packaged files")
    return problems


def main(root: Path, policy: Policy, argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--release-dir", type=Path, default=root / ".release", help="the packager's release folder")
    args = parser.parse_args(argv)
    problems = check(args.release_dir, policy)
    # PR CI compares the three committed copies offline. The release workflow checks --latest immediately
    # before uploading, so a new core awaiting store moderation does not block an unrelated addon PR.
    problems += core_pin.check(root)
    if policy.addons != (core_pin.CORE_FOLDER,):
        problems += core_archive.check(root, args.release_dir)
    # A widget method passed straight as a script handler raises on the client's first call; lint what ships.
    problems += widget_handlers.check_root(args.release_dir, policy.addons)
    for addon in policy.addons:
        problems += [f"{addon}: {problem}" for problem in lua51.check(args.release_dir / addon)]
    if not problems:
        problems = run_specs(root, args.release_dir, policy)
    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        return 1
    print(
        f"Package: {', '.join(policy.addons)} ship every loaded file, a licence and the credits, "
        "and nothing from development"
    )
    return 0
