# Porting the 2.0 planner changes to the 1.x planner

Ticket: https://github.com/cjber/shortest-path-forever/issues/1618 (map #1623). Base: origin/main 38a50ac. Measured with `luajit -joff tests/journey_bench.lua . ingame` (the bench commit on this branch adds the `ingame` mode: three Stormwind pairs plus a client-time model of 26 ms per game frame and a 5x slower Lua clock, the same model the 2.0 bench uses).

## Answer

Only the frame budget rule (1) carries over as a large, route-neutral win: it cuts the time to a followable route from 6 to 13 s down to 1.7 to 3.2 s on the three new pairs, with identical routes. Lazy walks (3) save up to a third of the search work on multi-leg routes and nothing on a single walk. "No draft" (2) as written would hurt: the 1.x rough preview is the only early draw. Items 4 and 5 map onto work the 1.x grid already does (clustered Dijkstra, bound-based pausing), so they need a prototype, not a port. Item 6 is already in the 1.x replan path.

## Method and baseline

Slices are driven by a wall clock, so frame counts move between runs. Medians below are of 3 runs; the machine was shared, so absolute seconds drift by about 20 percent between sessions (the same baseline read 10.4 to 13.4 s for Lakeshire).

Route check: every variant below printed the same route signature (one pure walk) for each pair, and the default cases kept their route legs under the budget change.

1.x baseline on the new pairs (client model, budget 2.5 ms):

| Pair | Frames | Search work (client ms) | First drawn | Followable and settled |
|---|---|---|---|---|
| Stormwind to Lakeshire | 360 to 460 | about 1000 to 1280 | 0.3 s | 10.4 to 13.4 s |
| Stormwind to Sentinel Hill | 220 to 270 | about 570 to 715 | 0.3 s | 6.3 to 7.8 s |
| Stormwind to Darkshire | 230 to 320 | about 560 to 830 | 0.3 s | 6.6 to 9.4 s |

Plain 60 Hz bench mode (no client model): Lakeshire 85 frames and 206 ms, Sentinel Hill 45 and 106 ms, Darkshire 57 and 135 ms.

All three routes are one walk. All the search work goes to ruling out rides and then drawing that walk. Where the time goes (Lakeshire, client ms): many (FindMany batches) about 470 to 680, probes about 150 to 195, walks about 235 to 345, coarse about 45 to 60, planner about 120 (about 10 percent). Most of the 10 to 13 s is waiting: about 26 ms per frame over about 400 frames is 10 s, against about 1 s of work.

CPU profile (count-hook sampler over the three pairs): self time is grid expansion. `link` (Routing/PathGrid.lua:437) 11.7 percent, the step iterator (Routing/Path.lua:197) 11.4, `pop` (Routing/Path.lua:62) 9.6, `directedMask` (Routing/PathGrid.lua:518) 8.9, `directedBaseSteps` (Routing/Path.lua:161) 7.5, the relax visit (Routing/Path.lua:304) 11.6, `readLanding` (Routing/PathGrid.lua:497) 3.8, `surface` 3.7. The planner (Planner Search and Solve) is about 2 percent of samples. `runMany` (Routing/Path.lua:1522) and its `search` (Routing/Path.lua:274) dominate inclusive time; cluster decode (PathGrid decodeGrid 809, grid 1028) is about 4 to 5 percent each.

Default bench cases (client model, total search work in client ms, settle in client seconds): Auberdine to Tanaris 2.4k ms and 11.8 s; Auberdine to Eastern Plaguelands 4.3k ms and 28.2 s; Crossroads to Thunder Bluff 2.2k ms and 24.3 s; Ironforge to Menethil 0.55k ms and 6.2 s.

## 1. One frame budget rule

Applies. The 1.x pump runs every job on one fixed `Path.budget = 2.5` (Routing/PathGrid.lua:32). `Pump` sets `Deadline(min(finish, t0 + budget))`, or half the budget while another job is queued behind a non-front job (Routing/PathJobs.lua:97 to 115), and pauses in combat (Routing/PathJobs.lua:86 to 96, an AGENTS.md rule that must stay). Nothing there knows whether the player already has a route.

Change: make `Path.budget` a function of `ns.JourneyPlan()` (Journey/Journey.lua:73): a larger value while it is nil, 4 ms once a route exists. Keep the 3 ms worst-frame rule (#1080) honest by choosing the no-route value from a measured worst frame, since `SPF_BENCH_STRICT=1` checks it.

Route-neutral: yes. The budget only changes where a coroutine yields. All variants returned identical routes.

Measured (client ms budget when no route, then 4 once a route exists):

| Budget with no route | Lakeshire | Sentinel Hill | Darkshire |
|---|---|---|---|
| 2.5 (main) | 13.4 s | 7.8 s | 9.4 s |
| 16 | 3.2 s, 75 frames | 2.0 s, 46 | 2.5 s, 60 |
| 30 | 2.5 s, 44 frames | 1.7 s, 30 | 1.7 s, 31 |

Default cases at 16: 3.1, 16.8, 7.5, 2.4 s (main 11.8, 28.2, 24.3, 6.2). At 30: 2.8, 17.3, 4.8, 1.3 s. The long cases stay long because their work is real (about 4k client ms of FindMany and probes), which is what items 3 to 5 target.

Worst real frame at 16 was about 3.9 ms on this machine, above the 3 ms rule, so the no-route value needs tuning against the strict bench, not a copy of the 2.0 number.

## 2. No draft route

Partly. 1.x has two draft paths:

- `offerFeasible` (Journey/JourneySearch.lua:839 to 857) offers the feasible plan only when it and the best candidate begin with the same walk. On the three pairs it is called and never offers (the feasible plan's first walk ends at a place short of the goal). Removing it saves 0 on them.
- The feasible pass itself, `Plan(true)` before the full `best()` plan (Journey/JourneySearch.lua:912 to 919), doubles planner work on each consider. Forcing it to nil changed Lakeshire by 13.4 to 12.8 s, Sentinel Hill 7.8 to 7.9 s, Darkshire 9.4 to 9.0 s, i.e. within noise, because the planner is only about 10 percent of work. Not worth porting alone.
- The rough straight-line preview plus one `FindCoarse` sketch (Journey/JourneySearch.lua:1126 to 1168, publishing at 1139) is not the same thing as the 2.0 draft. Removing it moves first drawn from 0.3 s to the followable time (21 s on Lakeshire) and does not shorten that time. Keep it.

Code change if ported: delete `offerFeasible` and its three call sites (975, 1048, 1113), and decide separately about `Plan(true)`. Route-neutral, but the saving is about 0 on this bench.

## 3. Lazy walks

Applies, with a gain only on multi-leg routes. `Walks.Prepare` (Journey/JourneyWalks.lua:186 to 236) searches every walking leg on loaded ground eagerly and defers only legs on unloaded maps (`NeedsPrepare`, 169 to 174). The three Stormwind pairs have one leg, so the saving is 0 there.

Measured on the multi-leg default cases, walk jobs are 495 of 1390 client ms (36 percent) for Auberdine to Tanaris, 1095 of 3100 (35 percent) for Auberdine to Eastern Plaguelands and 248 of about 2070 (12 percent) for Crossroads to Thunder Bluff. Deferring every leg but the active one saves up to that share, minus the first leg's share, so about 15 to 30 percent of search work on the first two.

Change: have `Prepare` take the leg the player stands on and prepare later legs when `Follow` reaches them (the `walkDeferred` path already exists for unloaded maps). Route-neutral: walk geometry is for drawing; the plan and its cost come from the planner (the baked lower bound and FindMany costs), not from `Prepare`. A later leg draws a frame or two late when reached, which the lead-in time of a walk covers.

## 4. Own-tile end spread with baked place-to-gate costs

Mostly already true on 1.x, so it is a prototype question. `FindMany` is already a clustered Dijkstra over 533 yd tile clusters with entrances (Routing/PathGrid.lua:10 to 12 and 46, Routing/Path.lua:1522 to 1848), run per batch with lazily settled targets and a radius frontier. The landmass-wide target lists come from `Search.EndpointTargets` (Journey/JourneySearch.lua:177 to 185); `active` pauses a batch once its bound beats the incumbent (801 to 807). Baked place-to-place costs exist (`bakedBound`, 756 to 773) but only as a lower bound, and endpoint connections of flight masters and docks are already kept across journeys (`keptEnds`, Routing/PathGrid.lua:134 to 136), so an end spread cache exists for fixed places but not for an arbitrary goal.

On the three pairs the `many` kind is the largest at about 45 to 60 percent of search work (470 to 680 client ms on Lakeshire), so an end spread that stopped at the end cluster's gates is bounded above by that share, and in practice by the part that runs beyond the incumbent walk's own radius. I did not prototype it. A baked place-to-gate cost table adds data (the 2.0 plan estimates about 64 KB), changes the bake tool (tools/bake_walks.lua) and Data/Walks.lua, and is route-neutral only if the baked cost equals the grid's cost for the same gate, which on the 1.x 8 yd grid needs a bake from the same grid.

## 5. Walk-first gate with zero margin

Closest to existing 1.x behaviour. The incumbent walk bounds the batches today through `active` and `bakedBound`; what is missing is a zero margin test before any ride is costed. Gain is bounded by the probe share (about 15 to 17 percent of work on Lakeshire, 2 percent on Sentinel Hill and Darkshire) plus whatever batch work a ride's bound would have kept alive. Route-neutral only if the walk lower bound never exceeds the true walk cost; zero margin makes that exact, so the gate must use a proven lower bound (`Path.LowerBound`, Routing/Path.lua:2219) and not a baked estimate. Not measured separately.

## 6. Exact-ahead follow, kept start spread, goal-spread cache

Already partly present. `Replan` (Journey/JourneySearch.lua:1461 to 1542) runs every `REPLAN_EVERY = 5` s (Journey/Journey.lua:14, due at 702) with `REFRESH_EVERY = 60` (Journey/JourneySearch.lua:15, used at 1500), reuses batches (the `reuse` branch, 685 to 729) and triggers on leaving the walk (1486). The bench settles in one round and never replans, so the bench saving is 0; the benefit is in play, not here. Gap: batches are reused across replans, and fixed-place endpoint connections already persist (`keptEnds`), but an arbitrary goal point is reconnected for each new journey, which is where a goal-spread cache would apply.

## Order of work

1. Budget rule: one function, large, route-neutral, no data.
2. Lazy walks: local to `Walks.Prepare`, 15 to 30 percent on multi-leg routes.
3. Prototype 4 and 5 together against `many` and probe shares above before any bake change.
4. Leave the rough preview; delete `offerFeasible` only as dead-code cleanup.
