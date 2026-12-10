# Journey performance

The addon loads the walking mesh index and compressed tile scripts at login. A route inflates and decodes
only the tiles it needs (`docs/nav-format.md`). Decoded tiles are cached up to `MeshTile.limit`, least
recently used first, and a running search pins the tiles it holds.

Walks and plans share one frame allowance (`Mesh.Allowance` in `Routing/MeshQueue.lua`): while a journey search is in
flight with nothing drawn to follow, it is 16 ms on the move or what a 30 fps frame leaves standing once the rest of
the game is spent, 16 to 30 ms; once a route is drawn both queues keep to 4 ms a frame between them. The allowance is
cooperative: one native call or garbage collection can exceed it. Combat pauses both queues until it ends. No event,
tooltip, click or callback plans in its own frame: it starts a job and shows the answer when it lands
(`tests/frame_budget_spec.lua`).

The journey search uses lower bounds (the distance in the plane, which no walk beats) to decide which endpoint walks
still need exact costs. A feasible plan uses a single earliest label per arrival state to find a valid incumbent
quickly. The final optimiser keeps visited-set alternatives to prove the optimum, and the incumbent arrival lets the
planner discard labels that cannot beat it. The route's current walking leg gets its geometry first, and the proof
publishes once that walk is measured. Later walking legs are drawn from what the plan already knew: the long-range
layer's line where a batch kept one, else the straight line every placeholder uses, marked as placeholders. When the
player reaches a later walking leg, by advancing onto its leg or by arriving on its map after a ride, that walk is
searched then in the same path queue. A walk measured then that costs more than the plan chose it on plans the journey
again from where the player stands. `tests/journey_bench.lua` runs every case lazily and, through `Walks.eager`, with
every walk measured before publishing, and requires the same route leg by leg. A plan given its path job pauses at the
budget. The public `Estimate` and `EstimateDetail` still plan whole in their caller's frame: another addon may ask from
inside a C call (a secure hook), where Lua 5.1 cannot yield (#717).

A first search draws only its estimate, with unmeasured walks as straight lines, and publishes the route its proof
commits: the player never follows a draft. Cancellation, destination changes and water-mode changes invalidate
outstanding work. The completed initial search must match an unrestricted exact-cost plan.

## Verification

```sh
luajit tests/mesh_queue_spec.lua
luajit tests/mesh_path_spec.lua
luajit tests/journey_progressive_spec.lua
luajit tests/journey_optimal_spec.lua
luajit tests/frame_budget_spec.lua
luajit -joff tests/mesh_cold_route_bench.lua
luajit -joff tests/mesh_login_bench.lua
luajit -joff tests/journey_bench.lua
luajit -joff tests/runtime_bench.lua cold gc
SPF_BENCH_STRICT=1 luajit -joff tests/hearth_savings_bench.lua
```

Figures are offline LuaJIT with JIT disabled, not in-game profiling; the offline zlib stands in for the client's
native `C_EncodingUtil`.

Check in game with a fresh login, a local walk, a journey with transport, and a cross-continent journey. Cancel and
change destinations while searching, and let a later walking leg become active. `/path perf` reports the main addon's
collected memory.
