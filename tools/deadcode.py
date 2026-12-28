"""Find unreferenced addon Lua, media and Python tooling without third-party dependencies."""

import argparse
import ast
import re
import sys
import xml.etree.ElementTree as ET
from collections import Counter
from pathlib import Path

# forever_tools is tools/forever_tools in a consumer and the skill pack's tooling in forever-core.
TOOLS = Path(__file__).resolve().parent
for _base in (TOOLS, TOOLS.parent / ".agents/skills/wow-forever-addon/tooling"):
    if (_base / "forever_tools" / "toc.py").is_file():
        if str(_base) not in sys.path:
            sys.path.insert(0, str(_base))
        break

from forever_tools.toc import file_lines as toc_file_lines  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
IGNORED = ("types/", "tests/", "tools/", "docs/", ".agents/", "Nav/", ".types/", "reference/")
# forever-core/ is the ForeverCore checkout a consumer's specs and CI load (FOREVER_CORE), not the consumer's source.
SCRATCH_ROOTS = {".git", ".venv", "scratch", ".release", "forever-core"}
SCRATCH_RUNS = {".bugpatrol", ".sloppatrol", ".speedpatrol"}
# A patrol tool's own fixtures and checkouts are scratch, not the addon's source: `runs/` holds working copies and
# `script-tests/` holds deliberately broken Lua a script-test asserts on.
SCRATCH_SUBTREES = {"runs", "script-tests"}


def rel(path):
    return path.relative_to(ROOT).as_posix()


def is_scratch(path):
    parts = path.relative_to(ROOT).parts
    if parts and parts[0] in SCRATCH_ROOTS:
        return True
    return len(parts) >= 2 and parts[0] in SCRATCH_RUNS and parts[1] in SCRATCH_SUBTREES


def source_files(pattern):
    return sorted(
        p for p in ROOT.rglob(pattern) if not is_scratch(p) and p.relative_to(ROOT).parts[:2] != ("tools", ".cache")
    )


def ignored(path):
    name = rel(path)
    return any(name.startswith(prefix) for prefix in IGNORED) or name.startswith("tools/.cache/")


def scan():
    errors = []
    lua = [p for p in source_files("*.lua") if not ignored(p)]
    texts = {p: p.read_text(encoding="utf-8", errors="replace") for p in lua}

    allow = {}
    allow_path = ROOT / "tools/deadcode-allow.txt"
    if allow_path.exists():
        for number, raw in enumerate(allow_path.read_text(encoding="utf-8").splitlines(), 1):
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            entry, sep, reason = line.partition(" # ")
            if not sep or not reason.strip():
                errors.append(("tools/deadcode-allow.txt", number, "allowlist entry needs path:symbol # reason"))
            else:
                allow[entry] = reason.strip()

    definitions = []
    for path, content in texts.items():
        for match in re.finditer(
            r"\bfunction\s+ns\.([A-Za-z_]\w*)\s*\(|\bns\.([A-Za-z_]\w*)\s*=\s*function\b", content
        ):
            symbol = match.group(1) or match.group(2)
            definitions.append((path, content, match.start(), symbol))
    members = re.compile(r"""\bns\s*(?:\.\s*([A-Za-z_]\w*)\b|\[\s*['"]([A-Za-z_]\w*)['"]\s*\])""")
    refs = Counter(a or b for source in texts.values() for a, b in members.findall(source))
    for path, content, offset, symbol in definitions:
        key = f"{rel(path)}:{symbol}"
        if refs[symbol] <= 1 and key not in allow:
            errors.append((rel(path), content.count("\n", 0, offset) + 1, f"unreferenced namespace member ns.{symbol}"))

    toc_entries = set()
    xml_files = {p.resolve() for p in source_files("*.xml")}
    manifests = []
    for toc in source_files("*.toc"):
        text = toc.read_text(encoding="utf-8-sig", errors="replace")
        for item in toc_file_lines(text):
            entry = item.path.removeprefix("./")
            if entry.lower().endswith(".lua"):
                toc_entries.add(entry)
            elif entry.lower().endswith(".xml"):
                manifests.append((toc.parent / entry).resolve())
    xml_scripts = set()
    while manifests:
        manifest = manifests.pop()
        if manifest not in xml_files:
            continue
        xml_files.remove(manifest)
        try:
            tree = ET.parse(manifest)
        except ET.ParseError as error:
            errors.append((rel(manifest), error.position[0], f"invalid addon XML: {error}"))
            continue
        for element in tree.iter():
            tag = element.tag.removeprefix("{http://www.blizzard.com/wow/ui/}")
            if tag not in {"Script", "Include"}:
                continue
            for attribute in ("file", "virtualFile"):
                filename = element.get(attribute)
                if filename:
                    path = (manifest.parent / filename.replace("\\", "/")).resolve()
                    if path.suffix.lower() == ".xml":
                        manifests.append(path)
                    elif path.suffix.lower() == ".lua":
                        xml_scripts.add(path)
    for path in source_files("*.lua"):
        name = rel(path)
        if ignored(path):
            continue
        if path.resolve() not in xml_scripts and not any(
            name == entry or name.endswith("/" + entry) for entry in toc_entries
        ):
            errors.append((name, 1, "Lua file is not named by any TOC"))

    reference_sources = []
    for pattern in ("*.lua", "*.xml", "*.toc"):
        reference_sources.extend(source_files(pattern))
    media_dir = ROOT / "media"
    media_files = (
        {p.relative_to(media_dir).as_posix().casefold(): p for p in media_dir.rglob("*") if p.is_file()}
        if media_dir.is_dir()
        else {}
    )
    referenced_media = {}
    resolved_media = set()
    media_pattern = re.compile(r"\bmedia/+([A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*)", re.IGNORECASE)
    for source in reference_sources:
        if ignored(source):
            continue
        content = source.read_text(encoding="utf-8", errors="replace")
        # Lua escaping can leave repeated separators in generated texture paths.
        # Normalize them before matching, otherwise a nested asset is truncated at
        # the first separator and reported as dead.
        content = re.sub(r"/+", "/", content.replace("\\", "/"))
        if source.suffix == ".lua":
            content = re.sub(r"--[^\n]*", "", content)
        elif source.suffix == ".xml":
            content = re.sub(r"<!--.*?-->", "", content, flags=re.DOTALL)
        for match in media_pattern.finditer(content):
            context = content[max(0, match.start() - 100) : match.start()]
            dynamic_folder = re.search(r"\.\.\s*([A-Za-z_]\w*)\s*\.\.\s*['\"]/+$", context)
            if dynamic_folder and dynamic_folder.group(1) != "addonName":
                # The directory is supplied dynamically (for example, the installed addon's icon).
                continue
            reference = match.group(1)
            # A folder followed by a format spec (media/Numbers/%d.tga) means any texture directly inside it.
            if re.match(r"/+%[-+ #0]*\d*(?:\.\d+)?[A-Za-z]", content[match.end() :]):
                prefix = reference.casefold() + "/"
                pattern_media = {
                    key
                    for key in media_files
                    if key.startswith(prefix) and "/" not in key[len(prefix) :] and Path(key).suffix in {".tga", ".blp"}
                }
                if pattern_media:
                    resolved_media.update(pattern_media)
                    continue
            # WoW texture paths commonly omit the .tga/.blp extension.
            candidates = [reference.casefold()]
            if Path(reference).suffix == "":
                candidates.append((reference + ".tga").casefold())
                candidates.append((reference + ".blp").casefold())
            if any(candidate in media_files for candidate in candidates):
                resolved_media.update(candidates)
            else:
                line = content.count("\n", 0, match.start()) + 1
                referenced_media.setdefault(reference.casefold(), (rel(source), line, reference))

    for source, line, reference in referenced_media.values():
        errors.append((source, line, f"media reference does not exist: media/{reference}"))

    for media in media_files.values():
        if media.suffix.lower() not in {".tga", ".blp"}:
            continue
        key = media.relative_to(media_dir).as_posix().casefold()
        stem = media.with_suffix("").relative_to(media_dir).as_posix().casefold()
        if key not in resolved_media and stem not in resolved_media:
            errors.append((rel(media), 1, "media file has no Lua, XML or TOC reference"))

    py = {p.stem: p for p in source_files("*.py") if p.parent == ROOT / "tools" and not p.stem.endswith("_test")}
    graph = {name: set() for name in py}
    entries = set()
    for name, path in py.items():
        content = path.read_text(encoding="utf-8", errors="replace")
        try:
            tree = ast.parse(content)
        except SyntaxError:
            continue
        if re.search(r"if\s+__name__\s*==\s*['\"]__main__['\"]", content) or path.name.endswith("_test.py"):
            entries.add(name)
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                graph[name].update(alias.name.split(".")[0] for alias in node.names)
            elif isinstance(node, ast.ImportFrom) and node.module:
                graph[name].add(node.module.split(".")[0])
    workflow_dir = ROOT / ".github/workflows"
    if workflow_dir.exists():
        for workflow in workflow_dir.glob("*.yml"):
            content = workflow.read_text(encoding="utf-8", errors="replace")
            entries.update(
                name for name in py if re.search(rf"python3?\s+(?:-m\s+)?tools/{re.escape(name)}(?:\.py)?\b", content)
            )
    for documentation in source_files("*.md"):
        if ignored(documentation):
            continue
        content = documentation.read_text(encoding="utf-8", errors="replace")
        entries.update(
            name for name in py if re.search(rf"python3?\s+(?:-m\s+)?tools/{re.escape(name)}(?:\.py)?\b", content)
        )
    for name, path in py.items():
        token = f"tools/{path.name}"
        if any(token in other.read_text(encoding="utf-8", errors="replace") for other in py.values() if other != path):
            entries.add(name)
    reachable = set(entries)
    while True:
        newer = (
            reachable | set().union(*(graph.get(name, set()) & py.keys() for name in reachable))
            if reachable
            else reachable
        )
        if newer == reachable:
            break
        reachable = newer
    for name, path in py.items():
        if name not in reachable:
            errors.append((rel(path), 1, "Python module is unreachable from an entrypoint"))
    return sorted(errors)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="exit 1 if findings remain")
    args = parser.parse_args()
    errors = scan()
    for path, line, message in errors:
        print(f"{path}:{line}: {message}")
    print(f"Dead-code scan: {len(errors)} finding(s).")
    return 1 if args.check and errors else 0


if __name__ == "__main__":
    sys.exit(main())
