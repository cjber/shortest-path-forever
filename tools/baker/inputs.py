"""Verify an extractor's expected tile inventory before publishing a navigation map."""

import argparse
import ast
import hashlib
import json
import os
import re
from pathlib import Path


def complete(directory: Path, map_id: int) -> dict:
    manifest = json.loads((directory / "source.json").read_text())
    if manifest["schema"] != 1 or manifest["map"] != map_id or not manifest["build"] or not manifest["recipe"]:
        raise ValueError("Invalid extractor provenance")
    expected = set(manifest["tiles"])
    if not expected or len(expected) != len(manifest["tiles"]):
        raise ValueError("Invalid expected tile inventory")
    actual = {p.stem for p in directory.glob(f"{map_id:04d}_??_??.mmtile")}
    populated = set()
    for tile in sorted(expected):
        match = re.fullmatch(rf"{map_id:04d}_(\d{{2}})_(\d{{2}})", tile)
        if not match or max(map(int, match.groups())) > 63:
            raise ValueError(f"Invalid tile identifier: {tile}")
        path = directory / "status" / tile
        words = path.read_text().split() if path.is_file() else []
        status = words[0] if words else "missing"
        if status == "ok":
            populated.add(tile)
        elif status != "empty":
            raise ValueError(f"Unfinished extraction: {tile} is {status}")
    if actual != populated:
        raise ValueError(f"Tile files disagree with extraction statuses: {sorted(actual ^ populated)}")
    return manifest


def arguments(directory):
    parser = argparse.ArgumentParser(description="Bake a map's walking-route data as an addon Lua file.")
    parser.add_argument("out", nargs="?", help="output file (default Nav<map>.lua)")
    parser.add_argument("--map", type=int, required=True)
    parser.add_argument("--name")
    parser.add_argument("--rows", nargs=2, type=int)
    parser.add_argument("--cols", nargs=2, type=int)
    parser.add_argument("--jobs", type=int, default=int(os.environ.get("NAV_JOBS", "6")))
    parser.add_argument("--metrics", type=Path, help="write timing, hashes and resource metrics as JSON")
    parser.add_argument("--build", help="client build the input tiles were extracted from")
    parser.add_argument(
        "--require-complete", action="store_true", help="require a complete extractor manifest and tile statuses"
    )
    args = parser.parse_args()
    if args.jobs < 1:
        parser.error("--jobs must be positive")
    provenance = (
        complete(directory, args.map) if args.require_complete or (directory / "source.json").is_file() else None
    )
    if provenance and args.build and args.build != provenance["build"]:
        parser.error("--build disagrees with extractor provenance")
    if provenance:
        args.build = provenance["build"]
    return args, provenance


def source_label(provenance: dict | None) -> str:
    """Prefer an explicit label, then verified native provenance, preserving unmanifested historical output."""
    if "NAV_SOURCE" in os.environ:
        return os.environ["NAV_SOURCE"]
    if provenance:
        rev = provenance.get("provenance", {}).get("code", {}).get("trinitycore")
        if rev:
            return (
                f"local {provenance['product']} {provenance['build']}, TrinityCore {rev}, recipe {provenance['recipe']}"
            )
    return "own bake of the World of Warcraft client (wow_classic_beta), Mappster/DotRecast"


def generator_files() -> list[Path]:
    """gen_nav.py and every tools/baker module it imports, directly or through another: the code that turns an
    extract into a walking map, read from the import statements so the list cannot drift from the code."""
    baker = Path(__file__).resolve().parent
    seen, todo = set(), [baker / "gen_nav.py"]
    while todo:
        path = todo.pop()
        if path in seen:
            continue
        seen.add(path)
        for node in ast.walk(ast.parse(path.read_text())):
            if isinstance(node, ast.ImportFrom) and node.module:
                names = [node.module]
            elif isinstance(node, ast.Import):
                names = [alias.name for alias in node.names]
            else:
                continue
            for name in names:
                parts = name.split(".")
                if parts[0] == "baker" and len(parts) > 1:
                    todo.append(baker / f"{parts[1]}.py")
    return sorted(seen | {baker / "step_walks.cpp", baker.parents[1] / "Journey/Hazards.lua"})


DOCUMENTED = (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)


def code_form(node) -> str:
    """A parsed tree as text that names only what the code does: no positions, no docstrings. Written out here, since
    ast.dump's output varies between Python versions (3.13 stopped printing empty fields)."""
    if isinstance(node, ast.AST):
        fields = []
        for name in node._fields:
            value = getattr(node, name, None)
            if name == "body" and isinstance(node, DOCUMENTED) and value and is_docstring(value[0]):
                value = value[1:]
            if value is not None and value != []:
                fields.append(f"{name}={code_form(value)}")
        return f"{type(node).__name__}({','.join(fields)})"
    if isinstance(node, list):
        return f"[{','.join(map(code_form, node))}]"
    return repr(node)


def is_docstring(statement) -> bool:
    return (
        isinstance(statement, ast.Expr)
        and isinstance(statement.value, ast.Constant)
        and isinstance(statement.value.value, str)
    )


def generator_bytes(path: Path) -> bytes:
    """What a file contributes to a digest. A Python file is its code alone, so a comment or docstring edit keeps
    every walking map current. Journey/Hazards.lua contributes only the one constant gen_nav.py reads from it, so the
    runtime's other hazard edits do too."""
    if path.name == "Hazards.lua":
        return re.search(rb"^local ROAD_DETOUR_MAX = .*$", path.read_bytes(), re.M)[0]
    if path.suffix == ".py":
        return code_form(ast.parse(path.read_bytes())).encode()
    return path.read_bytes()


def generator_digest() -> str:
    """The sha256 over the generator's files, each by name and content."""
    digest = hashlib.sha256()
    for path in generator_files():
        digest.update(path.name.encode() + b"\0" + generator_bytes(path) + b"\0")
    return digest.hexdigest()
