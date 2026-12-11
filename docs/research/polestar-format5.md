# Polestar format 5 walking maps against ours, in cities and caves

Research for #1617, part of map #1623. Measured on 2026-12-11. Inputs: Polestar_Nav 0.4.5.1 (the shipped CurseForge build, project 1744437), the Polestar source at fitzforge/polestar commit b33703d, and 1.x at origin/main 38a50ac. Leffe's private raw maps were not used.

## Answer

- Format 5 and 1.x are close relatives, not different designs. Polestar's router was ported from ours (v1.16.0, then v1.33.0, with our permission, shortest-path-forever#143; `rust/crates/forge-nav/src/pack/reach.rs:8-14`). Both store per-ADT-tile clusters of base cells plus stacked floors, a base64 or zlib byte string per field, and an entrance graph with HPA* between clusters.
- Format 5 stores no per-edge move class. Walk, steep, swim, jump, drop, indoor, climb and lift are the taxonomy of Leffe's private format-4 grid (`docs/forge/nav.md:121-131`). What ships is a ground class byte per surface, one-way `arc` records (jump, drop and climb merged, yards only), and directed entrance edges. Lifts are not in the walk graph at all.
- On the caves and cities set our router matches the raw-navmesh references more often than Polestar's (89.1 percent against 70.0 percent inside the common band below). That set is built from the navmesh our baker reads, so it favours us; it says nothing about walks no navmesh reference covers.
- Polestar's data is 2.3 times our size (70.6 MB of Lua against 30.4 MB) and 1.1 to 2.0 times larger per city tile after allowing for our base64. Cold decode is 1.1 to 4 times slower.
- Trails: both maps leave about 3 percent of the 60,226 recorded trail samples off the map (ours 3.5 percent, Polestar's 2.8 percent). Each is better in different cities.
- Converting format 5 into ours is a resampling job, not a re-encode (cells 4.17 yd to 8 yd), and brings a licence and permission chain that our own baker does not. Our baker already has the structure it would need to copy: it lacks a finer cell option, per-hub ground bits, and a lift layer in the walk graph (we keep lifts as a transport layer, as Polestar does, so that is not a gap).

## What each format stores

| | 1.x (format 3) | Polestar format 5 |
|---|---|---|
| Cell | 67 per ADT tile, about 8 yd (`tools/baker/gen_nav.py:66`) | 128 per tile, 4.17 yd (`PACK.json`, `docs/forge/nav.md` "--cells") |
| Cluster | one ADT tile | one ADT tile; clusters grouped in regional blobs unpacked on first use (`Routing/PathGrid.lua:167` in the shipped addon) |
| Fields | graph, grid, height, floor, terrain, ceiling | graph, grid, height, floor (column coded), class, arc, area, spawn, zone |
| Stacked floors | floor nodes above or below a base surface (`gen_nav.py:113-134`, `:982-990`) | floors per cell, 2,939,426 in map 0 (`PACK.json` `leffe`) |
| One-way moves | directed links and costed drops (`gen_nav.py:256`, `Routing/PathGrid.lua:16`, `:416-641`) | `arc` records, 438,794 in map 0 (jumps 761,193, drops and climbs 3,208 each, before merge); `decodeArcs` at `Routing/PathGrid.lua:853` |
| Move class per edge | none; walk, steep and swim come from the step mask and surface value | none; a ground class byte (bits 0 to 2 base class, bits 3 and 4 Alliance and Horde hub) |
| Lifts | transport layer outside the walk graph (`gen_nav.py:196`, `:331`) | transport layer: `Nav/Chokepoints.lua` entries of kind lift; Leffe's lift layer is spliced in at build time only (`rust/crates/forge-nav/src/f4/lifts.rs:1-16`, `docs/forge/nav.md:359-398`) |
| Entrance graph | HPA*, directed edges | HPA*, up to 63 edges per entrance, costs per profile (`leffe.rs:1-140`) |
| Reach rule | keep ground a fixed place reaches (`gen_nav.py:331`) | same rule ported back, followed the way the router walks (`reach.rs:1-27`, `docs/forge/nav.md:754-765`) |

## Method

Both routers were loaded offline in luajit 2.1 with their own code (ours from the worktree, Polestar's from the shipped 0.4.5.1 files) and fed the same fixture, `tests/fixtures/caves_cities.lua`: 7,383 walks (6,485 with a raw-navmesh reference) and 11,033 spawns. Zlib and base64 are native through `tools/nav_encoding.lua`, so timings measure the Lua structure decode, not zlib. Polestar ran with `style = "fastest"`.

The two routers price a walk differently, so one metric scores both from the returned polyline. A walk is in band when its horizontal length lies in [reference minus slack, reference times 1/cos(22.5 degrees) plus slack]. Slack is the fixture's `reach` plus one cell diagonal. This is the spec's cost rule (`tests/caves_cities_spec.lua:111-130`) without its link credit, so counts differ from the 1,329 known cost failures our spec lists.

## Caves and cities walk set

References exist for 6,485 of 7,383 walks. Both routers find a path for nearly all of them (ours 6,482, Polestar 6,470). In band, per place (UI map ids: 1453 Stormwind, 1454 Orgrimmar, 1455 Ironforge, 1456 Thunder Bluff, 1457 Darnassus, 1458 Undercity):

| Place | Walks with reference | Ours in band | Polestar in band | Ours short / long | Polestar short / long |
|---|---|---|---|---|---|
| Stormwind | 856 | 762 (89.0%) | 624 (72.9%) | 0 / 94 | 54 / 178 |
| Orgrimmar | 1062 | 851 (80.1%) | 721 (67.9%) | 142 / 69 | 43 / 298 |
| Ironforge | 904 | 886 (98.0%) | 735 (81.3%) | 1 / 17 | 60 / 109 |
| Thunder Bluff | 728 | 663 (91.1%) | 573 (78.7%) | 26 / 39 | 61 / 94 |
| Darnassus | 746 | 573 (76.8%) | 352 (47.2%) | 11 / 162 | 28 / 366 |
| Undercity | 1700 | 1605 (94.4%) | 1135 (66.8%) | 21 / 74 | 54 / 511 |
| Caves | 484 | 430 (88.8%) | 394 (81.4%) | 0 / 51 | 5 / 70 |
| All | 6485 | 5775 (89.1%) | 4538 (70.0%) | 201 / 506 | 305 / 1627 |

- Ours is in band and Polestar's is not for 1,515 walks; the reverse holds for 278.
- Polestar's misses are mostly long (1,627), the Undercity (511) and Darnassus (366) above all. A long walk means a detour, which is a missing connection or a lift ride priced into the route; this run did not separate the two. Fifteen cave walks found no path on Polestar's maps (ours: three, the three known no-walk rows).
- Orgrimmar is the one place where ours is short more often (142 against 43): these are walks shorter than the reference allows, and the known list already holds them as cost rows; the cause was not traced.
- Spawns: of 11,033 spawns, 56 stand off every surface on Polestar's maps and 84 on ours (`tests/fixtures/caves_cities_known.lua`).
- Caveats: the references come from the same raw navmesh our baker reads, so ours is advantaged. Polestar's maps are built from Leffe's grid, and its router prices hub, road and hazard profiles this run left at their defaults. Run time over the 7,383 walks was 166 s on Polestar against about 34 s for our whole spec; the harnesses differ, so treat it as order of magnitude only.

## Size and decode time per place

Clusters are ADT tiles in both formats, so the cluster counts match. Ours is stored base64 inside Lua; the table shows our payload (stored bytes times 3 over 4) against Polestar's raw stored bytes, in KB. Decode is a cold `Grid.grid` of every cluster of the place, in ms.

| Place | Clusters | Ours KB | Polestar KB | Ratio | Ours ms | Polestar ms | Ours ms per cluster | Polestar ms per cluster |
|---|---|---|---|---|---|---|---|---|
| Darnassus | 9 | 269 | 373 | 1.38 | 23 | 34 | 2.6 | 3.7 |
| Ironforge | 4 | 129 | 193 | 1.50 | 13 | 39 | 3.3 | 9.8 |
| Orgrimmar | 12 | 246 | 277 | 1.13 | 43 | 63 | 3.6 | 5.2 |
| Stormwind | 20 | 490 | 744 | 1.52 | 80 | 121 | 4.0 | 6.1 |
| Thunder Bluff | 4 | 49 | 84 | 1.70 | 3 | 14 | 0.8 | 3.4 |
| Undercity | 6 | 161 | 314 | 1.96 | 9 | 19 | 1.5 | 3.1 |
| caves EK | 89 | 2141 | 3522 | 1.65 | 527 | 727 | 5.9 | 8.2 |
| caves Kal | 82 | 1740 | 2752 | 1.58 | 521 | 572 | 6.3 | 7.0 |

Place bounds are the zone boxes in `Data/Zones.lua`; caves are the clusters at the ends of the 484 cave walks. Whole maps: ours `Nav/` is 64 files and 30.4 MB; Polestar ships Polestar_Nav (2.6 MB), Polestar_Nav_EK (29.3 MB) and Polestar_Nav_Kalimdor (38.7 MB), 70.6 MB, loaded on demand per map. Part of that is fields our format has no counterpart for (`nativeTerrain`, `astraSurfaces`, `obstructionBounds`, `terminalGround`, `solidColumns`, `localWalk`), so the like-for-like gap is smaller than 2.3 times. The ground class and arc fields are the new structure: 2.3 MB and 1.7 MB across the two maps, against our terrain and ceiling at 1.3 MB.

## Trails

Polestar's trail layer is the same data `tools/RoadTrails.lua` is built from (`tools/gen_roads.py`, source fitzforge/polestar `Trails/Trails.lua`, SHA-256 cd1afb1c...c6571f70). The 0.4.5.1 file was decoded into 60,226 samples (cell, quarter-yard height, weight) over 83 connected trail pieces of 20 or more samples. The check is the one #1616 asks for, in two parts.

- Sample off the map: no standing surface within 3 yd of the recorded height, in the sample's cell or the ring around it. Ours leaves 2,106 off (3.5 percent; 4,402 in the sample's own cell), Polestar's 1,702 (2.8 percent; 2,039 in its own cell).
- Floor unreachable or detour: the two ends of each piece, routed by each router, flagged when there is no route or the route runs more than 1.5 times the trail plus 20 yd. Ours flags 5 (all long), Polestar's flags 5 (2 no route, 3 long). They are different pieces, listed in the scratch output.

| Place | Samples | Ours off | Polestar off |
|---|---|---|---|
| Stormwind | 12,867 | 315 | 433 |
| Orgrimmar | 9,346 | 124 | 707 |
| Ironforge | 6,039 | 334 | 347 |
| Thunder Bluff | 6,092 | 101 | 99 |
| Darnassus | 6,597 | 46 | 64 |
| Undercity | 9,425 | 655 | 33 |
| Outside the capitals | 9,860 | 531 | 19 |

Polestar's map covers trails better in the Undercity and the outer tiles; ours covers Orgrimmar and Stormwind better. The step-blocked part of #1616 (a consecutive pair of samples a router refuses to step between) was not run per step; the route check above is the end-to-end version. Our ring is about 8 yd wide against Polestar's 4 yd, so the off counts are conservative for ours.

## Converting format 5 into 1.x's format

A converter would live in `tools/`, read the format-5 addon files as input (never pasted data, never Leffe's raw maps), and write `Nav/Nav<map>*.lua` through `tools/pack_nav.py`.

1. Decode each cluster's `packed.floor` (base-32 columns, zigzag), `height`, `class`, `arc` and `grid` in the shipped router's layout (`Routing/PathGrid.lua:498-514`).
2. Resample 128 cells per tile to 67: floors merge when two fall into one cell within CLIMB (3 yd, `gen_nav.py:85`), and a one-way arc between two merged cells becomes a directed link or a costed drop (`gen_nav.py:256`). Resampling is lossy; it throws away the resolution that is Polestar's main advantage.
3. Re-derive entrances and HPA* with our `grid_entrances` and `grid_hpa` (`gen_nav.py:1404-1566`), since Polestar's graph edges are tuned to its own cell and 63 edge cap.
4. Keep chokepoint lifts as the transport layer `Data/Transports.lua` already holds.

The alternative is to change our cell count to 128 and keep Polestar's fields as they are, which makes the Nav data about 2 times larger and needs our router's PathGrid decode to take the class and arc fields. That is a format change, not a conversion.

## What our own baker would need to produce the same structure

Already there: stacked floors (`gen_nav.py:113-134`, `:982-990`), one-way moves and drops (`:256`, `:1163-1176`, the drop records at `Routing/PathGrid.lua:622-641`), teleport hops (`:1058-1069`), the reach rule with fixed places (`:331`, `tools/baker/places.lua`), and the entrance graph (`:1404`).

Missing, in order of cost:

- A cell count of 128 (`CELLS = 67` at `gen_nav.py:66`) with the memory and file-size consequences above.
- A ground class byte per surface with hub bits. Our terrain field already carries road and hazard data separately (`tools/gen_roads.py`, `check_hazards.py`).
- Stairs, ladders and gentle climbs as arcs, which are one-way records in Polestar's format and walked-only in ours. A navmesh-driven baker finds them with the navmesh's off-mesh and ledge links (`ledge_test.cpp`, `check_drops.py`).
- Nothing for lifts: ours and Polestar's both keep them outside the walk graph.

Move classes as the ticket lists them (walk, steep, swim, jump, drop, indoor, climb, lift) are not in format 5 and so are not something to match.

## Licence and credit

- Polestar_Nav is GPL-3.0-or-later and states that Polestar's guide-pack exception does not apply to it (`addon/Polestar_Nav/CREDITS.md`, the toc). Our code is GPL-3.0-or-later, so combining is allowed by the licence.
- Format 5 data is Leffe's maps with his permission (`CREDITS.md`). Permission to Fitz is not permission to us: shipping or converting the data needs Leffe's and Fitz's written agreement that covers our redistribution, as shortest-path-forever#1178 recorded for Polestar data and city pathing.
- Credit lines, if we convert: `THIRD_PARTY.md` already credits Polestar (Fitz) for trails and ideas (lines 16 to 18, 334). Add Leffe's navigation maps, with the build date and the converter path, to `THIRD_PARTY.md`, the README credits and the store page.
- If we only adopt the structure in our own baker: no data enters the repo; the credit is for ideas (Fitz's format 5 design, Leffe's lift layer rule), and `THIRD_PARTY.md` lines 16 to 18 already carry the former.

## Reproduction

Harnesses and raw output are in scratch, not committed: `~/.cache/agent-scratch/spf-wf-polestar-format5/h/` (`ps_load.lua`, `ps_walks.lua`, `ours_load.lua`, `trails.lua`, `sizes.lua`). Ours was run with `CAVES_CITIES_DUMP` for the walks.
