---@meta

-- Public addon-to-addon interface. Coordinates are uiMapID and normalized 0-1 x/y, not world yards.
-- Version 2 removes the peer and leaderboard surface. Callers must accept versions 1 and 2, and reject future versions.

---@alias SPFAPIMode "walk"|"flight"|"boat"|"zeppelin"|"lift"|"tram"|"portal"|"passage"|"teleport"
---@alias SPFAPINoRoute "combat"|"invalid"|"unreachable"|"loading"|"unavailable" -- unavailable for a live origin in an instance, on a taxi or without a position

---@alias SPFAPIEnded "arrived"|"cleared"|"replaced"|"cancelled"|"skipped" -- reached the last stop; the player cleared it; another journey took over; the owner's own Cancel; the player skipped the last farming stop

---@alias SPFAPINotReady "loading"|"none" -- still building the data; nothing to answer

--- Why Guidance has no point to give: loading while the addon or its first plan is still being built, none with no
--- journey, paused while guidance is off or waiting at a held stop, disabled when Journeys is switched off, cast when
--- a teleport must be cast where the player stands, and unavailable when a point cannot be placed on this client.
---@alias SPFAPIGuidanceReason "loading"|"none"|"paused"|"disabled"|"cast"|"unavailable"

-- What stands at a stop. Its numbered pin on the world map wears that mark (a quest's "!" or "?", a trainer, a
-- flight master, a dock) as a small badge on its lower right, a lone stop shows the mark alone, and the minimap
-- rings the spot instead of covering the game's own icon there.
---@alias SPFAPIStopKind "pickup"|"turnin"|"objective"|"trainer"|"innkeeper"|"flightmaster"|"battlemaster"|"dungeon"|"boat"|"zeppelin"|"lift"|"tram"|"portal"|"vendor"

--- An objective area a held stop stands for: a circle on one map. Circles are never drawn: they decide whether the
-- player stands in the area when the stop names no quest, or the client has no answer for the quests it names.
---@class SPFAPIShape
---@field map integer -- uiMapID
---@field x number -- normalized 0-1
---@field y number -- normalized 0-1
---@field radius number -- yards, finite and nonnegative

---@class SPFAPIStop
---@field map integer -- uiMapID
---@field x number -- normalized 0-1
---@field y number -- normalized 0-1
---@field z? number -- world height in yards; above or below the terrain there, the stop pin wears the map's arrow
---@field title? string
---@field tooltip? string -- optional destination detail shown on the stop pin tooltip, never used as the arrow label
---@field kind? SPFAPIStopKind -- any other value is ignored and the stop keeps the plain pin
---@field hold? boolean -- keep guidance at this stop until the caller submits an updated route
---@field radius? number -- yards around a held stop where travel cues pause; finite and nonnegative
---@field questID? number -- the quest this held stop's area belongs to; the client's own "inside the area" state for it decides inside, and the client's own area for it is shown while the player is inside
---@field questIDs? number[] -- every quest the area belongs to, when it has several: 1 or more positive integers; inside any of them is inside, and each one's area is shown. May be given with or without questID
---@field handins? number[] -- the quests handed in at this stop: 1 or more positive integers; the game's own pin for each is hidden while the stop is drawn, and they never decide arrival or the stop's area
--- The NPC whose service this stop reaches. Shortest Path marks that NPC's nameplate while the stop is current.
--- Another addon's route passes no npc, so its own highlight is the only one.
---@field npc? integer
---@field shapes? SPFAPIShape[] -- objective areas a held stop stands for; they decide inside when no quest is named or the client has no answer, and are never drawn

---@class SPFAPILeg
---@field mode SPFAPIMode
---@field to string -- where the leg ends, named as SPF's tracker names it
---@field seconds number -- from the previous leg's arrival (the first from the start), waits included
---@field wait? number -- seconds waiting for a boat, zeppelin, lift or tram; present only from 60 up
---@field newFlightPath? boolean -- true on a walk to a flight master this character has not discovered

---@class SPFAPIDetail
---@field seconds number -- equal to Estimate's answer
---@field legs SPFAPILeg[] -- fresh copies on every call, never SPF's own tables

--- A place as the API names it: a uiMapID and normalized 0-1 coordinates.
---@class SPFAPIPlace
---@field map integer -- uiMapID
---@field x number -- normalized 0-1
---@field y number -- normalized 0-1
---@field z? number -- finite world height in yards, optional for walking and route inputs and returned when known

--- Where a journey ends: a place, and the goal's own title.
---@class SPFAPIJourneyGoal : SPFAPIPlace
---@field title string -- the stop's title, or where it stands when it has none

--- One leg still ahead, as the tracker words it, with the leg's own ends as the planner drew them.
---@class SPFAPIJourneyLeg
---@field mode SPFAPIMode
---@field text string -- the step's action words, plain and without the tracker's colours
---@field seconds number -- this leg's own whole seconds, its wait included
---@field from? SPFAPIPlace -- where the leg starts, as the planner's own leg points name it; absent when this client cannot place it
---@field to? SPFAPIPlace -- where the leg ends; absent when this client cannot place it

--- The journey under way, whoever owns it.
---@class SPFAPIJourney
---@field owner? string -- the addon that owns it; absent for the player's own journey
---@field goal SPFAPIJourneyGoal
---@field legs SPFAPIJourneyLeg[] -- fresh copies from the leg under way to the goal
---@field index integer -- the 1-based leg under way
---@field guided boolean -- whether guidance is on
---@field secondsLeft number -- whole seconds from the leg under way to the goal, as the tracker header shows it

--- The guidance another addon steers by: the next point the arrow leads to and the whole source walk of the leg under
--- way, as fresh copies on every call.
---@class SPFAPIGuidance
---@field owner? string -- the addon that owns the journey; absent for the player's own journey and a corpse run
---@field leg integer -- the 1-based leg under way in Journey()
---@field point SPFAPIPlace -- the next point the arrow leads to
---@field waypoints SPFAPIPlace[] -- every bend of the leg under way, from the route's original source walk
---@field index integer -- where point stands in waypoints: 1-based, so waypoints[index] is that point

--- The options NavigateRoute takes.
---@class SPFAPIRouteOptions
---@field policy? "normal"|"walking" -- "normal" (the default) plans by every transport; "walking" keeps every leg a walk along the walking map
---@field stopMarkers? boolean -- true (the default) draws each stop's pin on the world map; false draws the route line alone, for this journey only
---@field fadeLaterLegs? boolean -- true (the default) fades the world map's legs past the current stop; false draws them at full strength, for this journey only
---@field tourLine? boolean -- false (the default); true draws a tour of many close stops: solid walks, soft corners, only the next four later legs on the world map and the next stop circled on the minimap, for this journey only
---@field loop? boolean -- false (the default); true, with tourLine, makes the stops a closed loop of 2 to 2048: after the last comes the first, and the whole loop is drawn

--- NavigateRoute's options once checked, each with its value.
---@class SPFRouteSwitches
---@field policy "normal"|"walking"
---@field stopMarkers boolean
---@field fadeLaterLegs boolean
---@field tourLine boolean
---@field loop boolean

--- A stop a route observer is told about, as a fresh copy.
---@class SPFAPIObservedStop
---@field map integer -- uiMapID
---@field x number -- normalized 0-1
---@field y number -- normalized 0-1
---@field z? number -- world height in yards, present only when the planner holds a finite height
---@field title string -- the stop's own title, or where it stands when it has none

--- One leg of the plan behind a journey, whole plan rather than from the leg under way.
---@class SPFAPIStateLeg
---@field mode SPFAPIMode
---@field measured boolean -- a walk measured along the walking map, not a straight placeholder
---@field walkError? string -- why this leg's walk could not be measured

--- Why the journey cannot be driven right now.
---@alias SPFAPIBlocked "combat"|"corpse"

--- Where the journey under way stands, for a consumer driving its own route.
---@class SPFAPIJourneyState
---@field owner? string -- the addon whose route it is; kept while a corpse run guides in its place
---@field policy "normal"|"walking" -- the route's policy
---@field busy boolean -- any journey, the player's, an addon's or a corpse run
---@field pending boolean -- searches or walk measurements are still running
---@field settling boolean -- the first search is still running or waiting for the floor you start on, so there may be no final plan yet
---@field failure? string -- why the plan failed: the search's own error, else the first leg's walkError
---@field blocked? SPFAPIBlocked -- why no new route can start now
---@field preview boolean -- the plan is a preview, not the planner's final one
---@field index? integer -- the 1-based leg under way in legs; absent with no plan
---@field legs SPFAPIStateLeg[] -- every leg of the plan, empty with no plan
---@field distance? number -- yards from the player to the stop under way; absent with no stop or on another map
---@field reach number -- the player's arrival distance setting, in yards

--- A point a portal provider returns: uiMapID and 0-1 fractions (`uiMap` or `map`, optionally with a world height),
--- or the planner's own continent map and world yards (`map` with coordinates outside 0-1).
---@class SPFAPIPortalPlace
---@field map? integer -- uiMapID with 0-1 fractions, or the continent map ID with world yards
---@field uiMap? integer -- uiMapID with 0-1 fractions
---@field x number
---@field y number
---@field z? number -- world height in yards

--- One one-way route a companion addon offers to planning. `from` reaches `to` only; the companion owns the quest,
--- faction and reset checks behind whether it is returned at all.
---@class SPFAPIPortalRoute
---@field name string -- the route's name, as the tracker words its step and the avoided transport names it
---@field from SPFAPIPortalPlace -- where the route starts
---@field to SPFAPIPortalPlace -- where it lands
---@field seconds? number -- travel seconds; the shipped portal allowance (5) when omitted
---@field travel? number -- travel seconds, read when `seconds` is absent
---@field time? number -- travel seconds, read when `seconds` and `travel` are absent
---@field kind? "portal"|"passage" -- the step's mode; "portal" (the default) or "passage"

---@class SPFAPIWalkPath
---@field waypoints SPFAPIPlace[] -- the start, bends and snapped destination in uiMap fractions
---@field yards number -- the running-yard cost
---@field navVersion string -- the walking data used to find the path

--- The route a journey would take, planned without starting one.
---@class SPFAPIPlannedRoute
---@field seconds number -- equal to Estimate when both places omit z; includes measured endpoint walks otherwise
---@field legs SPFAPIRouteLeg[] -- fresh copies on every call
---@field navVersion string -- the walking data used for the waypoints

---@class SPFAPIRouteLeg : SPFAPIJourneyLeg
---@field waypoints? SPFAPIPlace[] -- a walk leg's start, bends and snapped end as WalkPath gives them; absent when the leg is no walk or could not be searched

--- The options a walking search takes.
---@class SPFAPIWalkOptions
---@field waterWalking? boolean -- true walks on water, false swims it; by default journeys' own setting and known spell decide

--- Why a walking search could not answer.
---@alias SPFAPIWalkReason "nodata"|"outside"|"offmesh"|"unreachable"|"error"

--- Why a walking search did not start.
---@alias SPFAPIWalkRefusal "invalid"|"combat"|"loading"|"nodata"|"unavailable"|"floor"

--- One travel record of this character's.
---@class SPFAPIStat
---@field addon string -- always "ShortestPathForever"
---@field metric string -- "distance_yards", "routes_completed", "transports_used", "flights_taken" or "portals_used"
---@field subject string -- always "all"
---@field value number
---@field eventUnix? number -- absent: the travel journal records no event time

--- One player's row on the all-time travel board.
--- What happened to guidance since the subscriber was last called; each field is true or absent. Several can be
--- true together, from one burst of changes.
---@class SPFAPIChanges
---@field started? boolean -- a journey began where none was under way
---@field changed? boolean -- the journey under way now heads somewhere else: replaced by a new one, or on to its next stop
---@field ended? boolean -- the journey under way ended, with nothing after it
---@field stop? boolean -- what CurrentStop answers changed: an addon's route started, moved on to another stop or ended
---@field leg? boolean -- the leg under way moved on without the goal changing: the player or an owner skipped it
---@field guidance? boolean -- the guidance point changed: a bend passed within the leg, the leg or its source walk
--- replaced, the guideStops switch changed what the arrow draws, or guidance started or ended
---@field replan? boolean -- the plan was worked out again: the first plan is ready, a new route replaced the
--- followed one, or its walks were redrawn; read Journey() again, since its legs' from and to may have changed
---@field active? boolean -- what Active answers changed

---@class SPFPublicAPI
---@field version integer -- 2 removes peer sharing and Leaderboard; callers accept 1 or 2 and reject future versions
---@field minor integer -- 18 adds RegisterPortalProvider; 17 accepts world height in WalkPath, EstimateWalks and PlanRoute; 16 adds MountboundFollowing; 15 adds PlanRoute; 14 adds NavigateRoute's loop option; 13 adds the "player" origin; 12 adds NavigateRoute's tourLine option; 11 adds the skipped result of Ended; 10 adds SetArrowShown and NavigateRoute's fadeLaterLegs option; 9 adds SuspendMapPins and ResumeMapPins; 8 adds NavigateRoute's stopMarkers option; 7 adds WalkPath; 6 adds NavigateRoute's options, ObserveStops and JourneyState; 5 standardizes ResumeRestedXP reasons; 4 adds optional z on returned places; 3 adds EstimateWalks and NavVersion; 2 adds each journey leg's from and to, ResumeRestedXP and the replan change; 1 adds Guidance and the guidance change; version 1 minor 3 added Journey, Pause, Resume, SkipLeg, Stats and the leg change
---@field Estimate fun(fromMap: integer|"player", fromX: number?, fromY: number?, toMap: integer, toX: number, toY: number): seconds: number?, reason: SPFAPINoRoute? -- travel seconds; use nil for both origin coordinates with "player"
---@field MountboundFollowing fun(): boolean -- whether the player wants Mountbound guide journeys
---@field Navigate fun(owner: string, map: integer, x: number, y: number, title?: string, kind?: SPFAPIStopKind): boolean -- as NavigateRoute for one stop, including refusal after a player clear inside an instance
---@field NavigateRoute fun(owner: string, stops: SPFAPIStop[], options?: SPFAPIRouteOptions): ok: boolean?, reason: ForeverCoreAPIInvalid? -- starts/replaces guidance through 1-64 stops in order, or a loop of 2-2048; false on invalid stops, combat, disabled journeys or a player clear on this instance map, leaving the journey intact; nil and "invalid" for bad options
---@field CurrentStop fun(owner: string): index: integer?, reason: SPFAPINotReady? -- 1-based current stop, or nil and why there is none
---@field Cancel fun(owner: string): boolean -- true only when this owner's current journey was cancelled, preserving any player clear
---@field Journey fun(): journey: SPFAPIJourney?, reason: SPFAPINotReady? -- the journey under way, whoever owns it, or nil and why there is none
---@field JourneyState fun(): state: SPFAPIJourneyState?, reason: SPFAPINotReady? -- whether the journey is busy, pending, settling, failed or blocked, or nil and why there is none to read
---@field ObserveStops fun(owner: string, callback: fun(phase: "arrived"|"settled", index: integer, stop: SPFAPIObservedStop, state: SPFAPIJourneyState)): unsubscribe: (fun())?, reason: ForeverCoreAPIInvalid? -- calls back inside the planner's own step for that owner's running route
---@field RegisterPortalProvider fun(id: string, callback: fun(): SPFAPIPortalRoute[]?): unsubscribe: (fun())?, reason: ForeverCoreAPIInvalid? -- offers one-way routes to every plan, read again on each plan; returns a removal function safe to call twice
---@field Guidance fun(): guidance: SPFAPIGuidance?, reason: SPFAPIGuidanceReason? -- the next point the arrow leads to and every bend of the leg under way, as fresh copies, or nil and why there is no point
---@field Pause fun(owner: string): boolean -- stops that owner's guidance and keeps its goal; false for another owner, no journey, an already stopped journey, combat, a corpse run or an instance pause
---@field Resume fun(owner: string): boolean -- starts that owner's guidance again on the same goal; false for another owner, no journey, an already guided journey, combat, a corpse run or an instance pause
---@field SkipLeg fun(owner: string, index?: integer): boolean -- advances that owner's current leg; false during an instance pause, for another owner or when nothing was skipped
---@field ResumeRestedXP fun(): success: true?, reason: ("none"|"combat")? -- resumes the RestedXP guide the player follows, or nil and why it could not
---@field Stats fun(): rows: SPFAPIStat[]?, reason: SPFAPINotReady? -- this character's travel records, one fresh row per metric
---@field RenameStop fun(owner: string, index: integer, title: string, renamePoints?: fun(point: SPFPoint): boolean?): boolean -- relabels a running route's stop in place; false leaves it as it was
---@field EstimateDetail fun(fromMap: integer|"player", fromX: number?, fromY: number?, toMap: integer, toX: number, toY: number): detail: SPFAPIDetail?, reason: SPFAPINoRoute? -- Estimate leg by leg, sharing its cache
---@field EstimateWalks fun(owner: string, from: SPFAPIPlace|"player", targets: SPFAPIPlace[], callback: fun(costs: (number|false)[], reason: SPFAPIWalkReason?), opts?: SPFAPIWalkOptions): cancel: fun()?, reason: SPFAPIWalkRefusal? -- one walking search to every target on the from point's walking map; costs are yards or false, and the cancel function is safe twice
---@field WalkPath fun(owner: string, from: SPFAPIPlace|"player", to: SPFAPIPlace, callback: fun(path: SPFAPIWalkPath?, reason: SPFAPIWalkReason?), opts?: SPFAPIWalkOptions): cancel: fun()?, reason: SPFAPIWalkRefusal?
---@field PlanRoute fun(owner: string, from: SPFAPIPlace|"player", to: SPFAPIPlace, callback: fun(route: SPFAPIPlannedRoute?, reason: SPFAPIWalkReason?)): cancel: fun()?, reason: SPFAPIWalkRefusal? -- the route a journey would take, leg by leg with places and walk bends, without starting one
---@field NavVersion fun(): string -- the walking data this build ships; a player origin can change without a new version
---@field Active fun(): boolean -- true while any journey is guiding, whoever started it
---@field SetArrowShown fun(owner: string, shown: boolean): ok: boolean?, reason: ForeverCoreAPIInvalid? -- false hides the arrow's frame for a companion's own arrow; the native marker keeps following the bends
---@field SuspendMapPins fun(owner: string): ok: boolean?, reason: ForeverCoreAPIInvalid? -- hides the world map's pins, the journey's line and stops apart, until that owner resumes
---@field ResumeMapPins fun(owner: string): ok: boolean?, reason: ForeverCoreAPIInvalid?
---@field Ended fun(owner: string): reason: (SPFAPIEnded|SPFAPINotReady)?, at: (number|SPFAPINotReady)? -- why owner's last journey ended and its GetTime(), or nil and why there is none
---@field Subscribe fun(callback: fun(changes: SPFAPIChanges)): unsubscribe: fun() -- calls back at most once per burst of journey changes, the next frame; errors go to the game's error handler

---@class SPFPublicAddon
---@field API SPFPublicAPI
ShortestPathForever = {}
