"""Verify an extraction's expected tile inventory and statuses before its output is used."""

import json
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
