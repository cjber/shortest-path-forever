# Addon API

Addons can use `ShortestPathForever.API` (`version = 2`, `minor = 18`) with uiMapIDs and normalized 0-1 coordinates.
Version 2 removes peer sharing and `Leaderboard`; callers must accept versions 1 and 2 and reject future versions. Check that a function exists before calling it, because an older
addon may not have it yet. The full types are in [`types/API.lua`](../types/API.lua). On ForeverCore 1.3.2 or
later, the API is also listed by `ForeverCore.APIKit.Addons()`.

## Open the world map

`ForeverCore.Open("ShortestPathForever", where)` accepts `"journey"` for the current journey goal
or corpse point, a positive integer uiMapID for a specific map, or `nil` for the default world map.
A journey without a mapped destination also uses the default world map.

The call returns `true` when it opens the map or can use the map already on screen. On refusal it
returns `false` and, when available, a localized reason that ForeverCore displays in chat. Combat
blocks the request. With the gamepad interface active, the player opens or changes the map and
the addon can use it once it shows the requested map.

## Minor history

- Version 2, `minor = 18` adds `RegisterPortalProvider`.
- Version 2, `minor = 17` accepts optional world height in `WalkPath`, `EstimateWalks` and `PlanRoute`.
- Version 2, `minor = 16` adds `MountboundFollowing`.
- Version 2, `minor = 15` adds `PlanRoute`.
- Version 2, `minor = 14` adds `NavigateRoute`'s `loop` option.
- Version 2, `minor = 13` adds the `"player"` origin to `WalkPath`, `EstimateWalks`, `Estimate` and `EstimateDetail`.
- Version 2, `minor = 12` adds `NavigateRoute`'s `tourLine` option.
- Version 2, `minor = 11` adds the `"skipped"` result of `Ended`.
- Version 2, `minor = 10` adds `SetArrowShown` and `NavigateRoute`'s `fadeLaterLegs` option.
- Version 2, `minor = 9` adds `SuspendMapPins` and `ResumeMapPins`.
- Version 2, `minor = 8` adds `NavigateRoute`'s `stopMarkers` option.
- Version 2, `minor = 7` adds `WalkPath`.
- Version 2, `minor = 6`: adds `NavigateRoute`'s `options` (`policy`), `ObserveStops` and `JourneyState`.
- Version 2, `minor = 5`: `ResumeRestedXP` now returns the standard reasons `"none"` and `"combat"`
  (previously `"unavailable"` and `"invalid"`).
- Version 2, `minor = 4`: adds optional world height `z` to journey goals, leg ends and guidance places.
- Version 2, `minor = 3`: adds `EstimateWalks` and `NavVersion`.
- Version 2, `minor = 2`: adds each journey leg's `from` and `to`, `ResumeRestedXP` and the `replan` change in
  `Subscribe`.
- Version 2, `minor = 1`: adds `Guidance` and the `guidance` change in `Subscribe`.
- Version 1, `minor = 3`: adds `Journey`, `Pause`, `Resume`, `SkipLeg`, `Stats` and the `leg` change in
  `Subscribe`.
- `minor = 2`: adds `RenameStop`, the stop fields `npc` and `handins`, and the `"vendor"` stop kind. They shipped
  while `minor` stayed 1, so they are listed together here.
- `minor = 1`: adds `Subscribe`.
- Before `minor` existed: `version = 1` published `Estimate`, `EstimateDetail`, `NavigateRoute`, `Navigate`,
  `CurrentStop`, `Cancel`, `Ended` and `Active`.

## Published members

- `MountboundFollowing()` returns whether the player has enabled Follow Mountbound guides. Mountbound checks this before submitting a journey; older API versions default to following.

- `Estimate(fromMap, fromX, fromY, toMap, toX, toY)` returns travel seconds, or `nil` and why (`"combat"`,
  `"loading"`, `"invalid"` or `"unreachable"`), without changing guidance. It omits endpoint terrain searches and caches
  estimates for five seconds, rounding origins to 0.0001. An estimate from where the player stands counts their
  Hearthstone, Astral Recall and class teleports, with cooldowns, unless *Use Hearthstone* or *Use class teleports*
  is off. From anywhere else it leaves them out.
- `EstimateDetail(fromMap, fromX, fromY, toMap, toX, toY)` takes the same arguments and cache and returns
  `{seconds, legs}`, each leg a fresh
  `{mode, to, seconds, wait?, newFlightPath?}`. Its `to` is the leg's label, not a place.
- `EstimateWalks(owner, from, targets, callback, opts)` starts one walking search from `from` to every `{map, x, y}`
  in `targets`, which must all stand on `from`'s walking map, and returns a function that cancels it. The search runs
  under the addon's own frame budget, pauses in combat and never calls back inside the call. `callback(costs, reason)`
  runs once when every target has settled: `costs[i]` is that target's walking yards along the route the addon would
  take, or `false` when there is no way there with what this character knows, and `reason` is `nil` unless the whole
  batch could not answer. A second call from the same `owner` cancels the one still running. `opts.waterWalking` as
  `true` plans over water as if the player can walk on it and as `false` as a swim; without it the same setting and
  spell as journeys decide. A swum yard counts as more than one yard, by how much slower this character swims than it
  runs or rides. These are plain
  walking costs: unlike journeys they neither avoid hostile towns nor prefer roads.
- `WalkPath(owner, from, to, callback, opts)` finds a plain walking path between two `{map, x, y}` places on the
  same walking map, without starting a journey or drawing guidance. It returns a cancel function that is safe to
  call twice and suppresses the callback. A new path request replaces the same owner's pending path request.
  The owner's `EstimateWalks` requests run independently. As with `EstimateWalks`, the search shares the addon's frame
  budget, waits out combat and never calls back inside the call. It uses the same `opts.waterWalking` and ignores
  hostile-town avoidance and road preference. On success, `callback(path, reason)` receives a fresh
  `{waypoints, yards, navVersion}` table and a nil reason. Each waypoint is a fresh `{map, x, y}` in uiMapID and
  0-1 fractions. The list starts at `from`, includes the bends in order, and ends at the destination's snapped
  point. `yards` is the running-yard cost used by `EstimateWalks`.

  Pass `"player"` as `from` for either walking call, for example `WalkPath(owner, "player", to, callback)`.
  The search uses the player's position and followed floor at the time of the call. If the floor is unknown,
  the search uses the same height band as journeys when one can be measured. If the floor is not known yet,
  or the surfaces still can't be narrowed down and they lie on floors the walking map has no way between,
  such as Stormwind's streets over the ground beneath the city, the call refuses with `"floor"` rather than
  starting on a floor you may not be on. It resolves as you move, or when an NPC near you is in range of one
  of your spells; ask again then. Fixed `{map, x, y}` origins describe a map point even when the player
  stands there.

  Each fixed origin and target can include `z`, a finite world height in yards. Use it when floors share the
  same map coordinates, for example at a lift landing. Check `version == 2` and `minor >= 17` before relying
  on input heights. Omitting `z` keeps the default floor selection.
  An invalid height is refused with `"invalid"`. Returned walk waypoints still contain only `map`, `x` and `y`.

  Use `Estimate("player", nil, nil, toMap, toX, toY)` or the same arguments to `EstimateDetail` for a travel
  estimate from the player's current position. These estimates still omit endpoint terrain
  searches. Their cache uses the player's exact world position and known height.

- `PlanRoute(owner, from, to, callback)` plans the route a journey would take from `from` (a `{map, x, y}` place or
  `"player"`) to `to`, without starting a journey, drawing guidance or changing the one under way. It uses the
  player's route settings, runs under the addon's frame budget and never calls back inside the call. Both fixed
  places accept the optional world height `z` described above. When both omit it, the plan is the same as
  `EstimateDetail`. With an explicit height, the planner checks the walking costs at the endpoints before choosing
  the route, so a lift can beat a detour on foot. These requests bypass the estimate cache and capture a
  `"player"` origin and its floor when called. `callback(route, reason)` receives a fresh
  `{seconds, legs, navVersion}`. Each leg is `{mode, text, seconds, from?, to?, waypoints?}` as `Journey()`
  words its legs.
  A walk leg's `waypoints` are its start, bends and snapped end, as `WalkPath` gives them; a leg that is no walk, or a
  walk the walking maps cannot search, has none. As with `WalkPath`, a new call from the same `owner` replaces its
  pending one, and the returned function cancels it. On failure `route` is `nil` and `reason` is `"unreachable"` or
  `"error"`.

- `NavVersion()` returns a string naming the walking data this build ships. Drop cached walk paths and costs when
  it changes. Compare a path's `navVersion` with `NavVersion()` to check the data version. For `"player"` origins,
  request a fresh path or costs whenever you need the current position and floor, even if the version stays
  the same.
- `NavigateRoute(owner, stops, options)` guides through 1 to 64 `{map, x, y, title, tooltip, z}` stops in order, advancing on arrival
  and ending after the last. Remaining stops have numbered map pins, and the way between them is drawn as
  planned, walks along the walking map, once worked out behind the current leg; the tracker and arrow show
  “Stop 2 of 4: …”.
- `Navigate(owner, map, x, y, title, kind)` is the one-stop form.

  Both calls return `true` when accepted. A destination outside the current dungeon, raid, battleground,
  arena or scenario waits until the player leaves. A destination on the instance map works as usual.

  Invalid stops, combat or disabled Journeys make either call return `false` without replacing guidance.
  When the player clears a journey inside an instance, both calls still validate the stops and return `false`
  for automatic submissions on that visit, even after a reload. Retry after the player leaves or enters a
  different instance map. The player can still pick a destination or start a stops list.
  `options` is optional: `{ policy = "normal" }` (the default) plans by every transport, and `{ policy = "walking" }`
  keeps every leg a walk along the walking map, with no flight, boat, portal, teleport or Hearthstone, so the route
  is walking yards between the stops. A walk that cannot be measured shows in `JourneyState().failure`.
  `{ stopMarkers = false }` draws the route line on the world map without a pin at any stop, for a caller that marks its
  own places; the default is `true`, and the tracker and arrow still read "Stop 2 of 4: ...". It belongs to that
  journey and ends with it.
  `{ fadeLaterLegs = false }` draws the world map's legs past the current stop at full strength, for a loop whose
  whole shape matters; the default is `true`. Stop pins keep their own look, and it too belongs to that journey.
  `{ tourLine = true }` draws a tour of many close stops so the way ahead stays readable: walks are solid lines,
  whatever the player's line style, in their route colour, with slightly rounded corners on the world map, which
  shows the leg under way and the next four, the later ones faded less than usual (`fadeLaterLegs = false` still draws
  them at full strength). The minimap circles the next stop instead of covering it, and its line stops short of that
  circle and of your arrow, so what stands there shows. The
  default is `false`, and it too belongs to that journey.
  `{ tourLine = true, loop = true }` takes the stops as a closed loop of 2 to 2048: after the last comes the first, and
  the journey runs until it is cancelled or replaced. The world map draws the whole loop as one flowing line that
  passes through every stop: the leg under way and the next nine bright, the rest faint, the stops already walked
  dimmed, with arrows showing which way it runs. The minimap still shows the leg under way exactly. `CurrentStop`
  counts round the loop. To carry on from another stop, submit the same loop starting there. `loop` without
  `tourLine` is invalid.
  Any other options table, key, policy or non-boolean switch answers
  `nil, "invalid"` and changes nothing. A route keeps its policy until the
  same owner or another one submits again.
  A route whose only stop is the place the journey already goes to hands the journey over rather than starting it
  again: `CurrentStop` answers for the new owner, the previous owner's `Ended` reads `"replaced"`, and the stop, the
  progress, the arrow and the drawn route stay exactly as they are, except that the new `stopMarkers` value applies.
  A route with several stops is a different itinerary, and still replaces the journey.
  Titles are optional, as is `tooltip`, a destination detail shown on the stop pin's tooltip and under the arrival
  pin while the player stands in a held stop's area. It is never used as the arrow label; each newline in it starts a
  line of its own, and a line an earlier stop on the same pin already shows is not repeated. Optional `z` is the
  stop's world height in yards, any finite number: the pin snaps it to the nearest surface of its cell and compares
  that with the cell's ground layer, the floor nearest the terrain there. Above that floor it wears the map's up
  arrow and its tooltip says “Above ground level”; below it wears the down arrow and says “Below ground level”. On
  the ground, without a height, in a cell with no floors, over a cell whose ground has no terrain, or without a
  surface under it, no arrow is shown, and a pin marking several stops shows one only when all of them agree. A stop
  with `hold = true` waits for its
  owner to replace or cancel the route rather than advancing on arrival. For held objective areas,
  optional `radius` (yards, finite and non-negative) hides walking directions inside the area while preserving
  ownership and the current stop. Directions resume outside it. Optional `questID` names the quest a held area
  stands for, and optional `questIDs` every quest it stands for when there are several: an array of 1 or more quest
  IDs, given with or without `questID`.
  Optional `handins` names the quests handed in at the stop: an array of 1 or more quest IDs, copied like the rest.
  The game's own pin for each of those quests is hidden while the stop is drawn; `handins` never decides arrival or
  the stop's area, which stay with `questID`, `questIDs` and `shapes`. Optional `npc` names the service NPC the stop
  reaches: while the stop is current, Shortest Path marks that NPC's nameplate.
  While the player stands in the area of any named quest, by the client's own inside-area state, the stop counts as
  reached: walking directions step aside. Leaving the area, the stop changing and the journey ending all resume them.
  Optional `shapes` names the area as 1 or more `{map, x, y, radius}` circles, each on the map it names with its
  `radius` in yards. Circles are never drawn. They decide inside only for a stop that names no quest, or while the
  client has no answer for any quest it names.
- `CurrentStop(owner)` returns the current 1-based stop, or `nil` and a reason: `"loading"` while the addon is
  still building its data, `"none"` when that owner has no current stop.
- `Cancel(owner)` returns `true` only when it clears that owner's whole route. Cancelling your own route
  leaves the player's block on automatic submissions unchanged.
- `RenameStop(owner, index, title, renamePoints)` relabels one of a running route's stops in place, without a
  replan, and returns `true`. `index` is usually `CurrentStop(owner)`. `renamePoints(point)` may say which later
  stops are that same place, so they take the new title too. A label that is not a string, a stop the route does
  not have, or an owner that does not own the route returns `false`.
- `Active()` says whether any journey is guiding, yours or another addon's.
- `Ended(owner)` says why that owner's last journey ended: `"arrived"` after its last stop, `"cleared"` by the
  player (or by turning Journeys off), `"replaced"` by another addon's or the player's journey, `"cancelled"`
  by the owner's own `Cancel`, or `"skipped"` after skipping a farming batch's last stop. The second return is
  the `GetTime()` it ended. While the journey runs, before the
  owner's first, and after a reload it returns `nil` and a reason: `"loading"` while the addon is still building
  its data, `"none"` when there is no ended journey to report. `Subscribe` says when to read it again.
- `Subscribe(callback)` calls `callback(changes)` on the frame after guidance changes, at most once per burst of
  changes, whoever made them. `changes` is a new table each call with any of these set to `true`: `started` (a
  journey began where none was under way), `changed` (the journey under way now heads somewhere else, replaced or
  on to its next stop; sending the same destination again is no change), `ended` (it ended with nothing after it),
  `stop` (what `CurrentStop` answers changed: an addon's route started, moved on or ended), `leg` (the leg under way
  moved on without the goal changing: the player or an owner skipped it), `guidance` (the point `Guidance` answers
  changed: a bend passed within the leg, a new leg or source walk, the guide-stops switch, or guidance starting or
  ending), `replan` (the plan was worked out again: the first plan is ready, a new route replaced the followed one,
  or its walks were redrawn, so the legs `Journey` reports may differ) and `active` (what `Active` answers changed,
  including the player turning guidance off or a corpse run guiding after a journey ends). Several can be set together,
  so read `CurrentStop`, `Ended`, `Journey` and `Active` again rather than replaying them. Only the subscribers there when the
  dispatch began are called, so one added by a callback waits for the next burst. It returns a function that
  unsubscribes, safe to call twice. An error in one callback goes to the game's error handler without stopping the
  others. A non-function callback is an error.
- `Journey()` reads the journey under way, whoever owns it: its owner, goal, remaining legs and time left. It returns
  `nil, "loading"` while the saved variables are not loaded or the planner has no route yet, and `nil, "none"` with no
  journey.
- `Guidance()` reads the point the arrow is leading to, for an addon that steers with its own arrow: the owner, the
  leg under way, `point` and `waypoints` as fresh `{map, x, y, z?}` copies of the target and every bend, and the
  point's 1-based index in them.
  Their optional `z` is world height in yards, present only when the planner holds a finite height.
  It returns `nil` and a reason when there is no point: `"loading"` while the addon or its first plan is still being
  built, `"none"` with no journey, `"paused"` while guidance is off or waiting at a held stop, `"disabled"` while
  Journeys is switched off, `"cast"` on a teleport to cast where you stand, or `"unavailable"` when a point cannot be
  placed on this client. A bend inside the leg, a new leg or source walk, the guide-stops switch and guidance ending
  all arrive as the `guidance` change.
- `Pause(owner)` and `Resume(owner)` stop and restart that owner's guidance on the same goal, as the tracker's own
  guidance switch does. `SkipLeg(owner, index?)` advances that owner's current leg. Each returns `true` when it acted
  and `false` for another owner, no journey, the state already requested, combat, a corpse run or an instance pause.
- `ResumeRestedXP()` resumes the RestedXP guide the player follows, as *Resume guide* in Settings and in the tracker
  menu does, so a macro can call it: `/run ShortestPathForever.API.ResumeRestedXP()`. It returns `true` when a guide
  is now followed. It returns `nil, "none"` when there is no RestedXP guide to resume, because RestedXP is not
  running, following its guide is off, it has no current step, or the saved variables are not loaded yet, and
  `nil, "combat"` when combat blocks guidance.
- `JourneyState()` reads where the journey under way stands, for an addon driving its own route: busy, still
  working, failed or blocked, and what each leg of its plan is. It returns `nil, "loading"` until the saved variables
  are loaded, and otherwise always a table, described under [Journey state](#journey-state).
- `ObserveStops(owner, callback)` calls `callback(phase, index, stop, state)` for `owner`'s own running route, inside
  the planner's step that did it, so what a read gives there is what the phase is about. `phase` is `"arrived"` when
  the stop under way is reached, before the route moves to the next one, and `"settled"` when the planner settled a
  plan for it (the first plan, a new route, redrawn walks or a time update). `index` is the 1-based stop, `stop` a
  fresh `{map, x, y, z?, title}` copy of it, and `state` the same table `JourneyState()` answers at that moment, so
  no read is needed to see the plan that led to an arrival. Only that owner's route and only its stop under way are
  reported. Calls are synchronous. A callback may cancel or replace the route; the arrival it was called for is then
  not processed further. An error in a callback goes to the game's error handler without stopping the journey. It returns a function that unsubscribes, safe to call twice, or `nil, "invalid"` for an
  owner that is not a nonblank string or a callback that is not a function.
- `RegisterPortalProvider(id, callback)` offers your addon's one-way travel routes to every plan, such as a quest
  teleport or a reusable shortcut. Use your addon's name as `id`. `callback()` is called again on every new plan and
  returns an array of routes this character can use now, or `nil` or `{}` when none are; your addon owns the quest,
  faction and reset checks behind that answer, so removing a route from the answer stops Shortest Path using it.
  Each route is `{name, from, to, seconds?, kind?}`: `name` is a non-blank string the tracker uses for the step and
  the avoid menu, `from` and `to` are the route's start and landing, `seconds` is its travel time (optional, default
  5, also accepted as `travel` or `time`), and `kind` is `"portal"` (the default) or `"passage"`. A route is one-way:
  only `from` to `to` is planned. `from` and `to` take a uiMapID in `uiMap` or `map` with 0-1 `x` and `y`, or the
  planner's own `map` with world-yard `x` and `y`; optional `z` is a finite world height in yards. The routes are
  considered beside the shipped portals, walks, flights and boats, and are counted as portals in the travel journal.
  They are not added to the world map's portal pins and are never saved. A callback that throws is recorded in the
  error journal and treated as offering nothing, and a malformed route is skipped, so one provider cannot break
  planning or another provider. Registering the same `id` again replaces its callback. It returns a function that
  removes this registration, safe to call twice and inert once the id has been registered again, or `nil, "invalid"`
  for a blank `id` or a callback that is not a function. The same routes returned on consecutive plans reuse the same
  planner tables, so a cheap callback can be called on every plan without rebuilding the route graph.
- `Stats()` publishes this character's travel records in the suite's statistics shape.

Use your addon's name as `owner`; starting another journey replaces ownership.

- `SetArrowShown(owner, false)` hides the arrow's frame, with its arrival pin, for an addon that draws its own
  arrow. It covers every journey, the player's included. Shortest Path keeps owning the user waypoint, so the game's
  marker follows each bend, and `Guidance` answers as before. A guide addon's arrow stays hidden wherever Shortest
  Path's would have kept it hidden. `SetArrowShown(owner, true)` releases that owner's hold, and the frame returns
  once no owner holds it. A hold lasts until released or the next reload, so ask again after each login. The cast
  prompt still shows, and with the player's *Show arrow* setting off there is neither frame nor marker. It returns
  `true`, or `nil, "invalid"` for a blank owner or a non-boolean `shown`.
- `SuspendMapPins(owner)` hides the world map pins Shortest Path draws apart from the journey under way: docks,
  portals, flight points, nearby services, the hearth and the rest stay off the map while the route line and its stop
  pins stay, and `ResumeMapPins(owner)` releases that owner. Several owners may hold at once and the pins return
  when the last has resumed. The hold lasts the session and is never saved, so a reload clears it. The minimap and the
  map button are unaffected. Both return `true`, or `nil` and `"invalid"` for an owner that is not a non-blank string.

## Not ready

A read with nothing to answer returns `nil, reason`. `Estimate` and `EstimateDetail` use:

| reason | meaning |
|---|---|
| `"combat"` | the game is in combat, so ask again after it |
| `"invalid"` | a point or map cannot be placed on this client |
| `"unreachable"` | there is no way there with what this character knows |
| `"loading"` | the addon is still building its data, so ask again later |
| `"unavailable"` | a `"player"` origin is unavailable in an instance, on a taxi flight, or while the client has no player position |

`CurrentStop` and `Ended` use `"loading"` while the addon is still building its data, and `"none"` when there is
nothing to answer: no current stop, or no ended journey to report. `Journey` uses `"loading"` while the saved
variables are not loaded or the planner has no route yet, and `"none"` when there is no journey. `Guidance` adds
`"paused"`, `"disabled"`, `"cast"` and `"unavailable"` to those two, each described above. `Stats` uses
`"loading"` until the saved variables are loaded. `ResumeRestedXP` returns `nil, "none"` when there is no guide
to resume or `nil, "combat"` when combat blocks guidance. `JourneyState` uses `"loading"` alone.

`EstimateWalks` and `WalkPath` refuse to start with `nil` and one of `"invalid"` (an owner, place, callback or
option they cannot use, a target on another walking map, or more than 256 targets for `EstimateWalks`),
`"combat"`, `"loading"`, `"unavailable"` for `"player"` as above, `"floor"` for a `"player"` origin whose
floor is not known yet or lies on floors with no way between them, or `"nodata"` when this build has no
walking map for `from`'s map. Once started,
both callbacks use `"nodata"`, `"outside"`, `"offmesh"`, `"unreachable"` or `"error"` for failures.
`EstimateWalks` passes all costs as `false` on a batch failure, and `WalkPath` passes `nil` for the path.
`WalkPath` also reports `"outside"` if a waypoint cannot be projected onto a uiMap.

`PlanRoute` refuses with `"invalid"` (an owner, place or callback it cannot use), `"combat"`, `"loading"`,
`"unavailable"` or `"floor"` for `"player"` as above; it has no `"nodata"`, and its places may stand on different
maps. Once started it fails with `"unreachable"` or `"error"`.

## The journey under way

`Journey()` returns a fresh table describing the journey under way, whether the player started it or another addon
owns it. Every table and leg is new on each call, and the coordinates are the uiMapID and 0-1 fractions the rest of
this API uses.

| Field | |
|---|---|
| `owner` | the addon that owns the journey; absent for the player's own |
| `goal` | a fresh `{map, x, y, z?, title}`: where the journey ends, and the stop's own title or where it stands |
| `legs` | the planner's legs from the current one on, each a fresh `{mode, text, seconds, from?, to?}` |
| `index` | the 1-based leg under way |
| `guided` | whether guidance is on, as `Active` asks it |
| `secondsLeft` | whole seconds from the current leg to the goal, the same total as the tracker's Journey header |

A leg's `text` is the step's action words exactly as the tracker has them, without its number, mark or colours, and
its `seconds` is that leg's own whole seconds including the wait for a boat, zeppelin, lift, tram or teleport. The
legs add up to `secondsLeft`.

The goal and each leg end carry optional `z`, world height in yards, only when the planner holds a finite
height for that point. An unknown height stays absent; no floor is guessed. Where Shortest Path had to
assume a floor, `z` is absent too, and the place is on the map the spot was given on.

A leg's `from` and `to` are fresh `{map, x, y, z?}` copies of the planner's own leg points where that leg starts and ends,
in uiMapID and 0-1 fractions: the first and last point of the line it draws for the leg, which for a walk is its
planned walking line, for a flight or boat is the route it takes, and for a teleport is its two ends alone. A leg
with no line here, or an end this client
cannot place on a map, leaves that field absent. Nothing is estimated, so `from` and `to` can be missing on any leg
and callers must check each one. They describe the leg as it was planned, not wherever the player stands when they
read: the leg under way still starts at the point its plan named. A plan worked out again arrives as the `replan`
change; read `Journey()` again for the legs it now names.

While the player is a ghost the corpse run is the journey under way: `Journey` reports it as the tracker draws it,
with its goal on the corpse, one walking leg and `owner` absent. The journey waiting behind it keeps its goal and
answers again once the player is alive.

`Pause(owner)` stops guidance and keeps the goal and route, the same state as turning the tracker's guidance switch
off: the goal's pin turns bronze and the route waits. `Resume(owner)` starts guidance again on that goal.
`SkipLeg(owner, index?)` advances the leg under way through the same step the tracker's leg menu takes; `index`, when
given, must be the current leg and is usually left out. Only the addon that owns the journey may call them, and all
three return `true` when they acted. They return `false` for any other owner, no journey, the state already asked
for (guidance already off, guidance already on), combat, a corpse run or an instance pause.

```lua
local api = ShortestPathForever.API
local journey = api.Journey()
if journey then
	print(("%s: %d seconds, %d legs left"):format(journey.goal.title, journey.secondsLeft, #journey.legs))
	if not journey.guided and journey.owner == "MyAddon" then
		api.Resume("MyAddon")
	end
end
```

`Stats()` returns a fresh array of this character's travel records, one row per metric:

| Field | |
|---|---|
| `addon` | always `"ShortestPathForever"` |
| `metric` | `"distance_yards"`, `"routes_completed"`, `"transports_used"`, `"flights_taken"` or `"portals_used"` |
| `subject` | always `"all"` |
| `value` | the recorded total: estimated yards walked, journeys reached their last stop, boat, zeppelin, lift and tram rides, taxi flights, or portals and passages |
| `eventUnix` | absent: the travel journal records no event time |

## Journey state

`JourneyState()` returns a fresh table, whoever owns the journey, and `ObserveStops` hands its callback the same shape.

| Field | |
|---|---|
| `owner` | the addon whose route it is; absent for the player's own journey. Kept while a corpse run guides in its place |
| `policy` | `"normal"` or `"walking"`, the route's policy; `"normal"` with none |
| `busy` | whether any journey exists: the player's, an addon's or a corpse run |
| `pending` | whether searches or walk measurements are still running |
| `settling` | whether the first search is still running or waiting for the floor you start on, so there may be no final plan yet |
| `failure` | why the plan failed, or absent: the search's own error, else the first leg's walk error. The strings are the walk failures `"nodata"`, `"outside"`, `"offmesh"`, `"unreachable"` and `"error"` |
| `blocked` | `"combat"` or `"corpse"` while no route can be driven, else absent. A corpse run is the player's own guidance, and the route waits behind it |
| `preview` | whether the plan is a preview, not the planner's final one |
| `index` | the 1-based leg under way in `legs`; absent with no plan |
| `legs` | every leg of the plan, a fresh `{mode, measured, walkError?}` each: its mode, whether a walk is measured along the walking map rather than drawn straight, and why it could not be measured. Empty with no plan |
| `distance` | yards from the player to the stop under way, absent with no stop or when the player is on another continent |
| `reach` | the player's *Arrival distance* setting in yards, the distance within which the last stop counts as reached |

A route that has arrived is complete when its last stop's `"arrived"` call has `distance <= reach`, every walking leg you followed
measured in `legs`, and none of `pending`, `settling`, `preview` or `failure`.

## World map markers

Shortest Path draws its world map pins on frames of its own, so `WorldMapFrame:EnumeratePinsByTemplate` doesn't find
them. The Forever addons share one global table instead, `ForeverMapMarkers`, which holds one function per addon, under
its folder name. `ForeverMapMarkers.ShortestPathForever(map)` takes the map frame (`WorldMapFrame`) and returns a new
array of `{x, y, kind}`. These are the pins shown on `map:GetMapID()`, as 0–1 fractions. `kind` is `"dock"`,
`"portal"`, `"flight"` or `"stop"`. Pins held back by `SuspendMapPins` are left out. The array is empty while the map
is closed, in combat, and for a map Shortest Path doesn't draw on. To add your own, publish a copy of the table with
your function in it rather than writing into a table another addon made. Read the global each time, since a later addon
replaces it:

```lua
local markers = {}
for name, fn in pairs(ForeverMapMarkers or {}) do
	markers[name] = fn
end
markers.MyAddon = function(map) return {} end
ForeverMapMarkers = markers

for _, list in pairs(ForeverMapMarkers or {}) do
	for _, marker in ipairs(list(WorldMapFrame)) do
		-- marker.x, marker.y, marker.kind
	end
end
```

## Stop kinds

A stop's optional `kind` says what stands there: `"pickup"`, `"turnin"`, `"objective"`, `"trainer"`,
`"innkeeper"`, `"flightmaster"`, `"battlemaster"`, `"dungeon"`, `"boat"`, `"zeppelin"`, `"lift"`, `"tram"`,
`"portal"` or `"vendor"`. Its numbered map pin then wears the game's own mark for it (a quest's “!” or “?”, a flight
master, a boat) as a small badge on its lower right; a lone stop shows the mark alone. A `"vendor"` stop is accepted
for guides such as SkillUp and keeps the plain pin until the client has a vendor mark. The minimap circles the spot
rather than covering the game's icon there. Any other kind is ignored, as is a kind whose art the client lacks: the
stop keeps the plain pin.

![Three stops through Thelsamar: the flight master, a quest giver and a hand-in, each badged on its numbered quest button](screenshots/stops.png)

## TomTom waypoints

While TomTom is not installed and *Let guides set TomTom waypoints* is on, Shortest Path provides the global
`TomTom` table guides know, so Questie, Zygor and others route here instead. The global is never defined when
TomTom is enabled or loads later; a TomTom switched off in the AddOns list leaves the shim in place.

- `TomTom:AddWaypoint(map, x, y, opts)` starts a journey to that uiMapID and 0-1 point and returns the waypoint
  table: `[1]` the map, `[2]` and `[3]` the point, `title` and `from` from `opts`. The other `opts` fields
  (`persistent`, `minimap`, `world`, `silent`, `crazy`, `callbacks` and the distances) are copied onto it.
  `opts.questID` or `opts.questIDs` name the quests the waypoint stands for, and their live objectives show under
  the arrow and the arrival pin.
- `TomTom:AddMFWaypoint(map, floor, x, y, opts)` takes the same map and point; this client has no map floors, so
  `floor` is only checked.
- `TomTom:AddZWaypoint(continent, zone, x, y, desc, ...)` takes 0-100 coordinates. The old continent and zone
  indices have no client mapping on this build, so the zone is used when it names a uiMapID and the continent
  otherwise.
- `TomTom:RemoveWaypoint(waypoint)` cancels the journey only when that waypoint is the one this shim set.
  `TomTom:ClearWaypoint(waypoint)` does the same, and `TomTom:ClearAllWaypoints()` removes the shim's waypoint.
- `TomTom:AddWaypointToCurrentZone(x, y, desc)` takes 0-100 coordinates on the map you are on.
- `TomTom:IsValidWaypoint(waypoint)` and `TomTom:WaypointExists(map, x, y, desc)` say whether that waypoint is the
  one set. `TomTom:GetClosestWaypoint()` and `TomTom:SetClosestWaypoint()` return it, as the only one there is.
  `TomTom:GetDistanceToWaypoint(waypoint)` gives its yards from you, on your continent, or `nil`.
- `TomTom:SetCrazyArrow(waypoint, arrival, title)` on a waypoint table that isn't the current one starts a journey
  to it. `TomTom:SetWaypoint(waypoint)` does the same, so an addon that hooks it works.

Every waypoint belongs to one owner, so a newer one replaces the journey rather than queueing. Turning the
setting off removes the global and clears any journey it started.

With TomTom installed, *Follow TomTom's arrow* (off by default) works the other way round: Shortest Path hooks
TomTom's own `SetCrazyArrow`, `RemoveWaypoint` and `ClearWaypoint` with `hooksecurefunc` on TomTom's table and plans a
journey, owned by `"TomTom"`, to each waypoint the arrow takes. A waypoint OpenMap placed is owned by
`"OpenMap:Pin"` instead, and OpenMap's stitched map then shows OpenMap's own pin in place of Shortest Path's goal pin. At login, once the world is up, it follows the
waypoint TomTom's arrow was restored to, unless a journey is already under way. Removing that waypoint, including
through TomTom's *Remove all waypoints* or `/way reset all`, cancels the journey. TomTom's corpse arrow is not
followed: the corpse run does that job and keeps the journey you were on.

While Shortest Path's own arrow points the way to the followed waypoint, it sets `TomTomCrazyArrow` to zero alpha
and disables its mouse input. The frame stays shown so TomTom keeps processing waypoint arrivals. A hook on TomTom's
`ShowHideCrazyArrow` maintains this handoff after options change; `ClearCrazyArrowPoint` releases it when the arrow
is cleared without removing its waypoint. Hooks on `HijackCrazyArrow` and `ReleaseCrazyArrow` yield to another
addon taking over the arrow and resume the handoff when it releases ownership. Calling `ShowHideCrazyArrow` restores
TomTom's current settings when Shortest Path's arrow stops pointing, *Show direction arrow* is turned off, follow is
disabled or the player dies. No TomTom saved settings are changed.

## Alongside Polestar

Polestar has a TomTom stand-in, a `/way` and a *Follow TomTom's arrow* of its own, and can hand its target to
Shortest Path through this API (its *Hand guiding to Shortest Path Forever*). With both installed, in either load
order, neither blocks the other's and no waypoint is planned twice:

- The stand-in takes the `TomTom` global as Shortest Path loads, and Polestar takes it at login only while it's free,
  so it stays out. If *Let guides set TomTom waypoints* was off at login and Polestar's stand-in
  (`Polestar.Nav.tomtomShim`) took the global, Shortest Path doesn't count it as TomTom: turning the setting on takes
  the global over, and turning it off again gives Polestar's back while Polestar still answers waypoints
  (`Polestar.Get("nav.answerTomTom")`) and isn't handing its target here (`Polestar.Nav.HandedOff()`).
- `/way` is claimed as Shortest Path loads, while TomTom isn't installed and no addon has it, and Polestar claims it
  at login only while it's free. At login, TomTom or an addon that took `/way` without looking keeps it, and Shortest
  Path lets it go.
- *Follow TomTom's arrow* hooks only the real TomTom, never Polestar's stand-in. When Polestar follows TomTom's arrow
  too and hands its target here (`nav.followTomTom` and `nav.spfHandoff`), that target arrives as Polestar's journey,
  so Shortest Path doesn't follow the waypoint as well. With Polestar guiding by itself, Shortest Path follows, and
  Polestar steps aside while that journey runs. The copy of its own target Polestar puts in TomTom
  (`from = "Polestar"`) is never followed, and the stand-in refuses it (`AddWaypoint` returns `nil`): whether
  Polestar's target goes to Shortest Path is Polestar's hand-off setting.
- Polestar's *Follow TomTom's arrow* is meant for the real TomTom. While this stand-in answers in its place, leave it
  off: a guide's waypoint is already a journey here.

Polestar's hand-off reads the meanings above as they are written: `NavigateRoute` with one stop and its `kind`,
`hold`, `radius`, `shapes`, `questID` and `questIDs`; `CurrentStop` still naming a stop while `Active()` is false
when there is no way there; `Active()` true while anyone's journey guides; each reason `Ended` gives; `Cancel`
clearing only the owner's own journey; and `Subscribe`'s news on the next frame. `tests/api_contract_spec.lua` pins
each of them, so a change to one fails the specs and would need `version` 2.
