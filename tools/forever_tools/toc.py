"""The runtime Lua files an addon's TOC and XML load graph reaches, and the LuaLS coverage gate over them.

TOC file lines may carry bracket conditions (`File.lua [AllowLoadGameType camelot]`). `file_line` and `file_lines`
split the path from those conditions so every reader sees the path, and `allowed` evaluates conditions for a
client's game type tokens the way `forever_sim/loader.lua` does.
"""

import json
import re
import xml.etree.ElementTree as ET
from collections.abc import Collection
from dataclasses import dataclass
from pathlib import Path

LOAD_TAGS = {"Include", "Script"}

# The game type tokens each client matches: Forever (camelot) and Retail (standard), as forever_sim/loader.lua sets.
FOREVER_GAME_TYPES = frozenset({"camelot", "forever", "mainline"})
RETAIL_GAME_TYPES = frozenset({"standard", "mainline"})
GAME_TYPES = {
    "forever": FOREVER_GAME_TYPES,
    "camelot": FOREVER_GAME_TYPES,
    "retail": RETAIL_GAME_TYPES,
    "standard": RETAIL_GAME_TYPES,
}

CONDITION_BRACKET = re.compile(r"\[([^\[\]]*)\]")
CONDITION_INNER = re.compile(r"([A-Za-z]+)(?:\s+(.*))?", re.DOTALL)
GAME_TYPE_KINDS = ("AllowLoadGameType", "ExcludeLoadGameType")
PRELOAD_BYTES = 10 * 1024 * 1024
# forever-core is the ForeverCore checkout an addon's specs and CI load (FOREVER_CORE): its TOC is the dependency's, not
# the addon's.
NON_RUNTIME_TOC_ROOTS = {"tools", "tests", "forever-core"}


def toc_files(root: Path) -> list[Path]:
    """Every addon TOC under `root`, excluding development tooling checkouts."""
    return [
        toc
        for toc in sorted(root.rglob("*.toc"))
        if not any(part.startswith(".") or part == "node_modules" for part in toc.relative_to(root).parts)
        and toc.relative_to(root).parts[0] not in NON_RUNTIME_TOC_ROOTS
    ]


def _load(path: Path, root: Path, files: set[Path]) -> None:
    path = path.resolve()
    path.relative_to(root)
    if not path.is_file():
        raise ValueError(f"Missing runtime file: {path}")
    if path in files:
        return
    files.add(path)
    if path.suffix.lower() == ".xml":
        for element in ET.parse(path).iter():
            if element.tag.rsplit("}", 1)[-1] in LOAD_TAGS:
                for attribute in ("file", "virtualFile"):
                    if value := element.attrib.get(attribute):
                        _load(path.parent / value.replace("\\", "/"), root, files)


def xml_files(xml_path: Path, root: Path | None = None) -> list[Path]:
    """Every file one XML document loads, itself included, through nested XML; `root` bounds its paths."""
    xml_path = xml_path.resolve()
    root = (root or xml_path.parent).resolve()
    files: set[Path] = set()
    _load(xml_path, root, files)
    return sorted(files)


@dataclass(frozen=True)
class FileLine:
    """One TOC file line: `path` is forward-slash separated without conditions; `conditions` is the bracket text."""

    number: int
    path: str
    conditions: str
    suffix: str  # exact text after the path token in the stripped line (its spacing and brackets), "" when none
    raw: str  # the stripped line as written


def file_line(raw: str, number: int = 1) -> FileLine | None:
    """One line of a TOC as a `FileLine`, or None for a blank line or a `#` comment (including `##` headers)."""
    stripped = raw.strip()
    if not stripped or stripped.startswith("#"):
        return None
    # A path may hold spaces, so only a bracket after whitespace ends it.
    condition = re.search(r"\s+\[", stripped)
    token = stripped[: condition.start()] if condition else stripped
    suffix = stripped[len(token) :]
    return FileLine(number, token.replace("\\", "/"), suffix.strip(), suffix, stripped)


def file_lines(text: str) -> list[FileLine]:
    """Every file line in a TOC's text, in order, with conditions kept apart from each path."""
    lines = []
    for number, raw in enumerate(text.lstrip("\ufeff").splitlines(), 1):
        entry = file_line(raw, number)
        if entry is not None:
            lines.append(entry)
    return lines


def _tokens(value: str) -> set[str]:
    return {token.lower() for token in re.split(r"[,\s]+", value) if token}


def _condition_parts(inner: str) -> tuple[str, str] | None:
    match = CONDITION_INNER.fullmatch(inner.rstrip())
    if match is None:
        return None
    return match.group(1), (match.group(2) or "").strip()


def condition_problem(conditions: str, kinds: Collection[str] | None = None) -> str | None:
    """Why bracket `conditions` are malformed, name a kind outside `kinds` (when given), or name an empty game-type
    list; None when they are well-formed."""
    if not conditions.strip():
        return None
    if not conditions.isascii():  # the client splits only on ASCII whitespace
        return f"malformed TOC condition {conditions!r}"
    pos = 0
    for match in CONDITION_BRACKET.finditer(conditions):
        if conditions[pos : match.start()].strip():
            return f"malformed TOC condition {conditions!r}"
        parts = _condition_parts(match.group(1))
        if parts is None:
            return f"malformed TOC condition [{match.group(1)}]"
        kind, value = parts
        if kinds is not None and kind not in kinds:
            return f"unknown condition kind {kind!r}"
        if kind in GAME_TYPE_KINDS and not _tokens(value):
            return f"empty {kind} condition"
        pos = match.end()
    if conditions[pos:].strip():
        return f"malformed TOC condition {conditions!r}"
    return None


def allowed(conditions: str, game_types: str | Collection[str]) -> bool:
    """True when bracket `conditions` allow a client matching `game_types` (tokens, or a `GAME_TYPES` key).

    Mirrors forever_sim/loader.lua's `allowed` and tools/gen_font_glyphs.py: `AllowLoadGameType` needs a matching
    token, `ExcludeLoadGameType` refuses one, `AllowLoad Glue` is glue-only, and `AllowLoadEnvironment` loads in game.
    """
    if isinstance(game_types, str):
        if game_types.lower() not in GAME_TYPES:
            raise ValueError(f"unknown game type flavor {game_types!r}; use one of {', '.join(sorted(GAME_TYPES))}")
        client_tokens = GAME_TYPES[game_types.lower()]
    else:
        client_tokens = {token.lower() for token in game_types}
    for match in CONDITION_BRACKET.finditer(conditions):
        parts = _condition_parts(match.group(1))
        if parts is None:
            continue
        kind, value = parts
        listed = _tokens(value)
        if kind == "AllowLoadGameType" and not listed & client_tokens:
            return False
        if kind == "ExcludeLoadGameType" and listed & client_tokens:
            return False
        if kind == "AllowLoad" and value.lower() == "glue":
            return False
    return True


def client_problem(conditions: str) -> str | None:
    """Why an addon's file line may not carry `conditions`: only game types, and Forever or Retail must load it."""
    problem = condition_problem(conditions, GAME_TYPE_KINDS)
    if problem is None and not any(allowed(conditions, client) for client in ("forever", "retail")):
        return "neither Forever nor Retail loads it"
    return problem


def loaded_files(toc_path: Path, root: Path | None = None) -> list[Path]:
    """Every file one TOC loads on any client, through nested XML, conditions ignored; `root` bounds paths."""
    toc_path = toc_path.resolve()
    root = (root or toc_path.parent).resolve()
    files: set[Path] = set()
    for entry in file_lines(toc_path.read_text(encoding="utf-8-sig")):
        _load(toc_path.parent / entry.path, root, files)
    return sorted(files)


def runtime_files(root: Path, runtime_dirs: tuple[str, ...] = ()) -> list[Path]:
    """Every Lua file a TOC loads, through nested XML. Lua under `root` or `runtime_dirs` that none loads is an error.

    `runtime_dirs` are the addon's folders of shipped Lua, never checker fixtures; they differ per addon.
    """
    root = root.resolve()
    files: set[Path] = set()
    for toc_path in toc_files(root):
        files.update(loaded_files(toc_path, root))
    for folder in (root, *(root / name for name in runtime_dirs)):
        for path in folder.glob("*.lua") if folder == root else folder.rglob("*.lua"):
            if path.resolve() not in files:
                raise ValueError(f"Runtime Lua is not loaded by a TOC/XML: {path.relative_to(root)}")
    return sorted(path for path in files if path.suffix.lower() == ".lua")


def check_coverage(root: Path, runtime_dirs: tuple[str, ...] = ()) -> int:
    """Fail if the LuaLS configuration could silently omit a TOC-loaded Lua file."""
    root = root.resolve()
    config = json.loads((root / ".luarc.json").read_text())
    if config.get("workspace.useGitIgnore", True):
        raise ValueError("Set workspace.useGitIgnore=false so runtime coverage does not depend on local git ignores")
    files = runtime_files(root, runtime_dirs)
    if not files:
        raise ValueError("No TOC-loaded Lua files found")
    for path in files:
        relative = path.relative_to(root)
        for ignored in config.get("workspace.ignoreDir", []):
            if relative.match(ignored) or any(parent.match(ignored) for parent in relative.parents):
                raise ValueError(f"Runtime file excluded by {ignored}: {relative}")
        if path.stat().st_size > PRELOAD_BYTES:
            raise ValueError(f"Runtime file exceeds LuaLS's hard 10 MiB limit: {relative}")
        if path.stat().st_size / 1000 >= config["workspace.preloadFileSize"]:
            raise ValueError(f"Runtime file exceeds workspace.preloadFileSize: {relative}")
    if len(files) > config["workspace.maxPreload"]:
        raise ValueError("Runtime files exceed workspace.maxPreload")
    print(f"LuaLS coverage: {len(files)} TOC-loaded Lua files, including generated data and child addons")
    return 0
