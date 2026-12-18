# Fixtures

## caves_cities.lua

Each walk's `reference` is the native shortest walk: `tools/nav_reference.py` over the raw TrinityCore navmesh tiles,
before the baker clips, layers or joins anything. `tests/caves_cities_spec.lua` holds the walking map to it:

- A walk passes when its cost lies between the reference less the slack and the reference times the octile factor
  plus the slack. The slack is the two ends' snap offsets plus the walk's `reach`.
- A walk cheaper than that floor is checked against the original collision. A gap the collision really leaves is the
  map being right where the navmesh is coarse, and the walk passes once that is shown; a walk through a wall is a baker
  defect, fixed in the baker.
- A walk dearer than the ceiling is a way the baker lost. It is fixed in the baker unless the loss is the cost of a
  fix elsewhere that players gain more from.

`caves_cities_known.lua` lists the walks that fail today. A walk enters it only with a traced cause and the issue that
records it, and leaves it as soon as it passes, so the list only shrinks. `CAVES_CITIES_RECORD=1` rewrites it from a
run; check every added line against that rule before committing.
