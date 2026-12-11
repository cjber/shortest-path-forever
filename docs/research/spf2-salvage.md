# What on the 2.0 branches is worth keeping for 1.x

Ticket #1619, map #1623. Inputs: `origin/cb/spf-mesh` (PR #1475, 441 commits ahead of main, 12 behind; 608 files, +90643 -59151 against the merge base) and `origin/cb/spf-terrain` (PR #1470, 15 commits ahead of main). Main is `38a50ac`. Checks below were run in a scratch worktree off that commit with luajit; "applies" means `git diff c^ c | git apply --check` passed on it.

## Answer

Little carries over as is, because the mesh branch replaced the grid walking map, the router and the baker, and its tests and goldens assert mesh behaviour. What is worth carrying is small:

| # | Item | Commits | Applies to main as is | Size | Worth it |
|---|---|---|---|---|---|
| 1 | Slope audit of the shipped maps, plus a gate step | `9c34303` (+ gate line from `af83a52`, test from `65edf24`) | yes | 78 + 33 + 1 lines | yes |
| 2 | Per-car lift docks (Thunder Bluff) | `04698f1` | generator and data yes, spec no | 66 + 141 lines (spec rewrite extra) | yes, a 1.x bug |
| 3 | Route truth harness | `fb7cd7e` `7c344a2` `daa34db` `a8cd079` and the WIP chain to `9c34303~`; net 6 files | code yes, fixture stale | about 1300 lines net | yes after one regeneration |
| 4 | Recorded route golden as a bench check | `9be9673` | no (mesh routes, mesh files) | method about 150 lines | method only |
| 5 | Offline inflate for blobs over 16 KB | `aa2c438` | yes | 13 lines | no 1.x need today |
| 6 | Hazards indexed by map | `8d3e040` | yes | 18 lines | no measurable gain |
| 7 | Stormwind canal regression test | `929c5a4` | no (needs the mesh pack) | 46 lines | rewrite for #1329 |
| 8 | Raw terrain and collision extractor, surface builder | `9661e9f` and the baker chain | not for 1.x | tools/baker +13513 -5401 | input to #1621 only |

### 1. Slope audit (carry)

`tools/audit_slope.lua` (terrain branch) decodes every directed base to base land step in the shipped format 4 maps and fails when a rise exceeds what the steepest walkable slope explains (`SPF_SLOPE_DEG`, default 50, line 32). It runs against main's current Nav (rebaked in `3357cc7`, #1588) in 0.8 s:

- default: map 0 has 9,396,198 steps, map 1 12,229,201, map 2991 309,723, with 0 over the limit.
- `SPF_SLOPE_DEG=20`: 24,213, 29,640 and 573 steps over, worst 48 degrees, so the check does fire.
- `tools/audit_slope_test.py` (2 tests) passes on main with the patch.

`tools/gate.py:84` on the terrain branch adds `Step("nav slopes", ("luajit", "tools/audit_slope.lua", "--check"), ("Nav/*", "Routing/PathGrid.lua"))`. It guards every future 1.x rebake, including a Polestar format 5 import (#1621), against the "walks up impassable terrain" class (#1283, #1108, #1347, #1415, #1491).

### 2. Lift cars get their own docks (carry, fixes a 1.x bug)

On main, `tools/gen_transit.py:362-366` keeps one dock pair per lift site and splits only the routes per car. `Data/Transports.lua:27` has a single "Thunder Bluff, west lift" Top dock for both cars, so a route riding the second car walks to the first car's landing. `04698f1` gives each car its own docks and route key (`key = route_id + 10 * index`). The `tools/gen_transit.py` and `Data/Transports.lua` hunks apply to main cleanly (`git apply --check` exit 0). The `tests/lift_floors_spec.lua` hunk does not; it also deletes cases for grid modules and must be redone on main's spec. Regenerating the data needs the pinned client tables, which I did not run. Dock IDs change, so run `tools/data_report.py --base origin/main`.

### 3. Route truth harness (carry, regenerate the fixture)

Terrain branch: `tools/route_truth.py` (555 lines), `tools/route_truth.lua` (183), `tests/route_truth_spec.lua` (237), `tests/fixtures/route_truth.lua` (326), a `walk_follow.lua` refactor that exports `OCTILE`, `offset` and `linkCredit` to `caves_cities_spec.lua` (+39 -1, -40), and a `nav_reference.walk(polys=...)` and drop-landing fix (+11 -7). It routes sampled and issue pairs through the real planner and judges each segment against the raw navmesh the map was baked from (false connections, long bends, missed shortcuts), plus the STV wall of #1347 and #1415.

The diff from `spf-terrain~15` applies to main cleanly and the unit tests pass, but `tests/route_truth_spec.lua:28` fails by design on main: the fixture names build 1.60.1.71139 while `Nav/Nav0.lua` now says 1.60.1.71346. Regeneration is `NAV_MM=<bake>/trinity0/mmaps python3 tools/route_truth.py` (`tools/route_truth.py:5`), which needs a local bake of the shipped build. Cost: one local bake and a regenerated fixture. It is the only tool on either branch that measures walk correctness on the 1.x grid, so it serves #1622 (numbers for done).

### 4. Recorded golden as a bench check (method only)

`9be9673` adds `SPF_BENCH_RECORD=1` (writes `tests/fixtures/route_golden.lua`, 518 lines, plain and hazard variants per bench set) and `SPF_BENCH_ROUTES=1` (checks legs and costs of the eager and lazy plans) in `tests/journey_bench.lua` (lines 4, 11 to 13, 186 to 190, 479 to 528), and `Routing/LabelHeap.lua` so equal scores order by place, mode, state and time (`Before`, line 20). The golden records mesh costs, `Routing/MeshPath.lua` and `Planner.lua` edits do not apply (`git apply --check` fails on the missing file), and `journey_bench.lua` has diverged. The idea carries: re-record on main's grid and add the check, which makes any planner change visible. Main's heap at `Routing/Planner.lua:607-633` compares only `labels.key`, so equal ties follow edge learning order; the `LabelHeap` tie break is small and independent of the mesh. No golden exists on main today.

### 5 to 7. Checked and not worth carrying as is

- `aa2c438` (`tools/nav_encoding.lua`): main's offline inflate still has the 16384 byte buffer (line 35), but main's specs pass with it, so no 1.x failure today. Harmless 13 line fix, take it only if a larger blob appears (a Polestar format 5 tile would).
- `8d3e040` (`Journey/Hazards.lua`): main loops every active town and zone for every sample (lines 606 and 610). Two runs of `tests/journey_bench.lua` each way on main: planner time 15 to 33 ms in both, run to run noise about 50 percent, no signal. Skip.
- `929c5a4`: the test uses `shipped.Path` from the mesh pack and fails on main at `Routing/PathJobs.lua:198` (no `C_Timer`). The case (#1329, Stormwind chord at map 1453 64.57, 69.42 to 65.99) is worth a main spec, written against the grid.

### Not carried, and why

- `Mesh/` (83 files, +32017), `Routing/Mesh*.lua`, `Journey/JourneyBatches.lua`, `JourneyEstimate.lua`, the 84 mesh named tests and tools, `docs/nav-format.md` (869 lines), `Data/` rebakes, and the walk, height and coarse bakers: all assume the mesh runtime and format.
- The branch deletes the grid (`Nav/`, `tools/pack_nav.py`, Recast, 60+ grid specs and fixtures). Nothing there is salvage; it is the 1.x code.
- Fixes from main merged into the branch (#1531, #1544, #1548, #1557, releases 1.51.5 to 1.55.0) are already on main.
- `4364b94`, `1c5bf46`, `9260286`, `b27526e`, `60dd6ab`, `5efacf8`, `cb02e02` (journey side fixes): they edit files that exist only on the branch (`JourneyBatches.lua`, `JourneyEstimate.lua`) or hunks of `JourneySearch.lua` that do not apply. They repair 2.0 batch and floor band state. #1618 covers planner carry over.
- `32d8099` (underground marks, `Routing/Path.lua`): a feature for #1263, built on mesh paths; does not apply.
- `ab3c5df` (speedpatrol `planner.client` against the branch's previous head): applies, but compares a branch with itself and reports without failing; low value.

## Open issues sorted

Open issues whose title or body mentions the mesh, 2.0 or the branches (text search of all 51 open issues) were read; 1.x reproduction was run on main where marked.

| Issue | Verdict | Evidence |
|---|---|---|
| #1482 surface_build_test sees no gates | 2.0 only | Tests the compiled mesh surface builder (`tools/surface_build_test.py`); no 1.x equivalent. Close when shelved. |
| #1575 steep triangle on a seam unreachable through the gate graph | 2.0 only | Gate graph and `MeshWalk`; closes with the branch. |
| #1600 three costs for one walk | 2.0 only | Compares `Mesh.FindMany` and `Mesh.Find` prices; the grid has one search. |
| #1561 destination inside a countered staff area | 2.0 only | Its own text: 1.55 returned a route by hopping the counter, which 2.0 removes. |
| #1593 baker prune drops a steep Azshara block | unclear | Measured on main: `Path.FindSync(1, Orgrimmar counter, 3900 -4200)` is "unreachable" and "offmesh" at 3950 -4180 on the 1.x grid too, while 3500 -4200 routes (256 points). Both maps agree, so it is probably real terrain (the ticket notes another router has no floor within 20 yd). Needs one in game look; not a mesh defect. |
| #1604 sealed ground under Stormwind is a floor | also a 1.x bug | The ticket reproduces on the shipped map (`Path.FindSync` from the street lands under the buildings with no start height). The ticket expects the mesh rebake to remove it; the grid still has it. |
| #1613 canal start bends up the quay wall | also a 1.x bug | Reproduced on main `38a50ac`: from 48.54, 69.42 z 88 the bends are 48.53, 69.43 z 96, 48.07, 70.12 z 100, as the ticket says. |
| #1615 start beside the Trade District auction house | also a 1.x bug | Reproduced on main: first bend 61.35, 70.80 z 97, then 61.35, 70.12. |
| #1595 Stockade route dead end at 52.49, 69.85 | also a 1.x bug | Filed on main from the live client; same Stormwind canal cluster as #1604, #1613, #1615 and #1329. |
| #1596 ground dots | neither | A feature idea; the mesh mention is incidental. Stays open as a 1.x idea. |
| #1551 route through every tracked quest | neither | Mentions the mesh in passing; 1.x enhancement. |

Not filed against the mesh but affected by the shelve: #1329 (Stormwind chord, grid only), #1015 (caves and cities, grid), #1280 and #971 (grid decode cost, grid only) all stay 1.x. #1474 (jumps and falls as edges) is unclear: the branch implemented falls (`f7c5ada` removed the damage plumbing, `01887d1` set the 14.57 yd drop), but the ticket asks for a measured fall rule first, which the branch did not supply.

## Notes

- Nothing on either branch was merged or edited. The scratch run used `~/.cache/agent-scratch/spf-wf-spf2-salvage` for repro scripts.
- The 441 commits include merges and syncs from main (for example `2602ae2`, `a53083b`, `f36fc14`), which are already on main.
