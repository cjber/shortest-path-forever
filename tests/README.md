# Tests

Every spec is a plain LuaJIT script run from the repository root (`luajit tests/<name>_spec.lua`). CI runs them all
with a glob, so a new `*_spec.lua` is picked up without being listed anywhere. None of them needs the game: the
client is stubbed. Checks that need the real client are done in game and listed in the PR.

## Layers

| Layer | How it loads the addon | Use it for | Examples |
|---|---|---|---|
| Planner | `Transport/Model.lua` and `Routing/Planner.lua` on hand-made docks, routes and flight paths | which way a plan goes, waits, teleports and hearth rules, with no frames | `planner_spec`, `teleports_spec`, `planner_pruning_spec` |
| Walking mesh | `mesh_env.lua` loads `Routing/Mesh*.lua`; `mesh_build.lua` builds tiles by hand, or `MESH_CROP` names a baked crop | walking search, costs, floors, falls, sight and loading | `mesh_path_spec`, `mesh_floor_spec`, `mesh_queue_spec` |
| Journey | `journey_driver.lua`: the journey, search, guide and steps over a stubbed client, with `path_fake.lua` answering walks, plus whatever files the spec loads on top | journeys, arrivals, replans, the public API, TomTom and anything hooked on them | `journey_spec`, `api_spec`, `tomtom_spec`, `journey_optimal_spec` |
| Single module | the module's own file, with only the client calls it makes stubbed in the spec | settings rows, the compass, the timetable, flight times | `settings_spec`, `compass_spec`, `timetable_spec`, `taxitimes_spec` |
| Whole client | `ui_client.lua`, `ui_client_apis.lua`, then `ui_map.lua`: the addon in TOC order against Blizzard's own map, tracker and menu code, which `tools/fetch_blizzard_ui.sh` fetches pinned into `tools/.cache/blizzard-ui` | pins, route strokes, the tracker host, menus and waypoints | `smoke_spec` and `waypoint_label_spec` (fetch it themselves), and the `*_ui.lua` checks `tests/ui.sh` runs: `api_ui`, `route_ui`, `tracker_ui`, `waypoint_ui` |

## The journey driver

`journey_driver.lua` returns `driver`, with the addon's namespace as `driver.ns` and its globals as `driver.env`:

- `driver.load(file)` runs one more addon file in the same namespace and globals, as the TOC would.
- `driver.begin(from, to)` stands you at `from` and Shift-clicks the world map at `to` (world points), then settles
  the walking search. `driver.click(to)` clicks without settling, and `driver.minimap()` Shift-clicks the minimap.
- `driver.move(point)` moves you. `driver.update(seconds)` is one frame of that length: the clock moves on, the
  deferred events fire once, each shown frame's `OnUpdate` runs once, and the walking search settles.
- `driver.fire(event)` sends a client event to every frame; `driver.shown()` is the route drawn on the map and
  `driver.waypoint()` the user waypoint and whether it is tracked.
- `driver.path` is the fake walking search. While `auto` is on (the default), settling answers every search with the
  straight line. Set `auto = false` and nothing is answered, `begin` included, until the spec calls `finish` or
  `costs`.
- `driver.secret` stands in for a value the client keeps secret; using it as a number errors.

`tomtom_fake.lua` stands in for TomTom 4.3.12 for `tomtom_follow_spec` and `polestar_compat_spec`, which also has a
small Polestar of its own, written from Polestar's documented behaviour. `api_contract_spec` pins the API meanings
other addons build on.

## Benches

Not specs: run them with `luajit -joff`.

- `journey_bench.lua` prints every search and the worst frame of a journey. AGENTS.md keeps
  that frame under 3 ms; `journey_performance.md` has the search's own 2 ms budget and how it is shared.
- `hearth_savings_bench.lua` checks the Hearthstone comparison's plan; `SPF_BENCH_STRICT=1` adds its 3 ms budget.
- `planner_speed_bench.lua` checks that a run-speed change reuses the planner's graph.
- `runtime_bench.lua` and `activity_bench.lua` drive the whole client, so they need `tools/fetch_blizzard_ui.sh` run
  first (`tests/ui.sh` or `smoke_spec` does it). `journey_performance.md` records the runtime figures.
- `mesh_cold_route_bench.lua` and `mesh_login_bench.lua` time the walking mesh's first route and its login cost,
  on built tiles or the real mesh.

## Tools that live here

- `test_typecheck.py` is the Python regression test for the multi-value lint behind `tools/typecheck.sh`.
