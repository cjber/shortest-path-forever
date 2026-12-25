# Journey performance

Terrain is compressed inside the main addon. The client parses the compressed strings at login and uses
`C_EncodingUtil` to decode only the fields a search needs. A compressed block expands to at most 16 KB.
No terrain helper addons or `LoadAddOn` calls are needed during a route search.

Searches and plans share a frame budget: 2.5 ms once a route is followed, with periodic checkpoints. While a
journey's first search is running the slice is 12 client ms (`Routing/PathJobs.lua`), so the first route is found in fewer frames.
On the in-game bench Stormwind to Lakeshire falls from 13.6 to 2.9 to 3.4 client seconds (a loaded, shared
machine), with worst real frames of 2.6 to 3.4 ms. Values of 13 client ms and above do not shorten it further
and cost 3.0 to 3.5 ms worst frames, and 11 and below leave Lakeshire too slow. The budget is cooperative:
one native call or garbage collection can exceed it. Combat pauses queued searches until combat ends. No event,
tooltip, click or callback plans in its own frame: it starts a path job and shows the answer when it lands
(`tests/frame_budget_spec.lua`). A cluster's graph decodes in slices of 512 nodes; a reuse asked in a frame
answers only from a decoded cluster.

Decoded grids and graph nodes have separate memory ceilings. Completed grids release their raw strings;
compressed blocks stay available for cache eviction and revisits. Cancellation stops queued work and discards
partial decoded fields. A walking job holds its endpoint and refined corridor grids through smoothing and
point construction, temporarily exceeding the grid ceiling when the corridor needs it. Each refined point keeps
its surface height so drawing does not decode terrain again. Completion, errors and cancellation release only
that job's holds; idle cleanup still preserves only Floor's pinned clusters. It runs once no search has run for
`Path.linger` (30 s) rather than whenever the queue drains: a journey searches its walks again every few seconds,
and reuses the clusters the last search decoded (`tests/linger_spec.lua`). Offline tools use system zlib to implement the client's encoding API.

The journey search uses lower bounds to decide which endpoint walks still need exact costs. A fixed place near an
endpoint is a landmark: its baked walk to a target minus the measured walk between endpoint and landmark bounds the
endpoint's own walk by the triangle inequality. The landmark walk is measured in the direction the bound uses, at the
search's water cost, and a heightless endpoint on more than one surface takes no landmark. A feasible plan
uses a single earliest label per arrival state to find a valid incumbent quickly. The final optimiser keeps
visited-set alternatives to prove the optimum. The incumbent arrival allows the planner to discard labels that
cannot beat it. The route's current walking leg gets its geometry first. A later walking leg keeps a straight hint until Follow
reaches it, then that leg is searched (`Walks.NeedsPrepare`, `Walks.PrepareActive`); a walk on a map not loaded
yet, like the far side of a boat, waits until the player arrives and it loads. On the default bench this cuts
search work by about a third: Auberdine to Tanaris 209 to 284 ms before, 114 to 161 ms after; Auberdine to
Eastern Plaguelands 560 to 594 ms before, 336 to 432 ms after.
A plan given its path job pauses at the budget. The public `Estimate` and `EstimateDetail` still plan whole in
their caller's frame: another addon may ask from inside a C call (a secure hook), where Lua 5.1 cannot yield (#717).

A feasible route can be followed while the search continues to prove the final route. The first walking leg
must be measured before that route is offered. When no feasible plan exists yet, an offer-only plan estimates
unsettled walks through the same landmarks as upper estimates and is only offered beside the bounded plan: it never
becomes the incumbent or a bound, because a hazard-chosen walk may be longer. Cancellation, destination changes and
water-mode changes invalidate outstanding work. The completed initial search must match an unrestricted exact-cost
plan.

## Verification

```sh
luajit tests/nav_loading_spec.lua
luajit tests/path_many_spec.lua
luajit tests/linger_spec.lua
luajit tests/journey_progressive_spec.lua
luajit tests/journey_optimal_spec.lua
luajit tests/frame_budget_spec.lua
luajit -joff tests/journey_bench.lua
luajit -joff tests/runtime_bench.lua cold gc
SPF_BENCH_STRICT=1 luajit -joff tests/hearth_savings_bench.lua
luajit tests/walk_sim.lua
python3 tools/check_generated.py --offline
```

The runtime benchmark reports first usable guidance separately from completed proof, and includes compressed
terrain startup and memory. Figures are offline LuaJIT with JIT disabled, not in-game profiling. The offline
base64 implementation is Lua; the client uses native encoding APIs.

Check in game with a fresh login, a local walk, a journey with transport, and a cross-continent journey. Cancel
and change destinations while searching, and let a later walking leg become active. `/path perf` reports the
main addon's collected memory, including bundled terrain.
