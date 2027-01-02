# Changelog

What changed in each release, in the terms someone finding their way would notice. Dates are UTC.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the versions follow
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). The entries are prose rather than bare
Added/Fixed lists.

Each version's entry is also its release notes on GitHub, CurseForge and Wago. Older entries are kept
verbatim rather than rewritten as the addon moves. API changes other addons' authors need go under an
optional `### For addon authors` subsection after a version's player bullets.

## [1.62.9] - 2027-01-02

### Changed

- Ships with the same shared code as your other Forever addons, so they keep working together.

### Fixed

- **Journeys planned on foot now count the speed of your mount.** Even after learning to ride, a journey planned before mounting timed every walk at running speed, and the route could change once you mounted. It now goes by the fastest mount you own, and riders' walks go round water more often than walks on foot. Thanks to jakobdylanc. (#1198)
- **The arrow catches up with you after a shortcut.** Jumping off a ramp early, as in Stormwind's mage tower, or cutting across several turns could leave the arrow pointing back at a turn you skipped for the rest of the walk. It now picks the route up where you are. Thanks to jakobdylanc.
- **Cooking fires in Stormwind, Mulgore, Redridge Mountains and the Eastern Plaguelands are back where they stand.** Nearby services and the map placed them away from the fire itself. Thanks to jakobdylanc.

## [1.62.8] - 2027-01-01

### Changed

- **The arrow and the compass remember their place in each Edit Mode layout.** Switch layouts, or specialization, and each goes back to its own spot. A layout you have not placed them in yet keeps the place you had before, and a right-click resets only the layout you are in. Thanks to diegodiaz1256 (#1810).
- Ships with the same shared code as your other Forever addons, so they keep working together.

### Fixed

- **Journeys name the Deeprun Tram, lifts, city passages and portals in your language.** A boat pier goes by its town as your flight master names it. Thanks to wonderer80 (#1774).
- **Following a party member works again after you stop once.** A second follow now keeps up with them instead of staying at the place they first stood. Thanks to Ironship (#1823).
- **Less work in the background in groups and while the world map is closed.** Other players' quest updates no longer wake the arrow, and clicks are only watched when they can matter. Thanks to Ironship (#1823).
- **Route dots and jump marks stay round and sharp when you zoom the map.** They no longer stretch or skew on zoomed-in maps. Thanks to Ironship (#1829).
- **The route line stays on its stops in OpenMap's controller view.** It could be drawn at the wrong size, or not at all, when that view and the game's own map showed different places. Thanks to Ironship (#1830).
- **Less work in the background while the world map is closed.** Quest changes no longer make the addon check the map's quest pins until you open it. Thanks to Ironship (#1831).
- **The arrow no longer covers the distance under it when the way is behind you.** The distance now sits lower, clear of the pointer (#1850).
- **"Mark only where steps end" works again on the compass.** The compass marked every turn of a walk even with the setting on. It marks only where the step ends again, and the arrow still leads you round each turn. Thanks to rakmarok for the report (#1872) and babyhuey for the fix (#1877).

## [1.62.7] - 2027-01-01

### Fixed

- **Flight times now include ones recorded on Forever.** Arrival estimates and flight choices are closer, such as on the flights around Mount Hyjal.

## [1.62.6] - 2027-01-01

### Changed

- Ships with the same shared code as your other Forever addons, so they keep working together.

### Fixed

- **/way and map pins no longer refuse some spots inside a zone.** Near the edges of a zone, such as 42.1, 28.9 in the Badlands, the game names only the continent, so Shortest Path Forever said no journey could be planned there. It now uses the zone map you picked the spot on. Thanks to monbyte for the report.
- **The world map no longer keeps a lone Quests tab when the Nearby services tab is off.** The Quests tab now hides when no addon tab is left beside it. Thanks to TT_El_Barto for the report (#1875).

## [1.62.5] - 2026-12-31

### Fixed

- **Walking beside a sloped path no longer leaves the direction arrow pointing back at a bend you already passed.** Thanks to user_w5bo7tszfxt86tzt91556 for the report (#1873).
- **Town service pins on the minimap no longer cause an error when your professions change.** Learning or forgetting a profession with Only my professions on now updates the town service pins on both the world map and the minimap. Thanks to rakmarok for the report.

## [1.62.4] - 2026-12-31

### Fixed

- **General goods vendors no longer show up as reagent vendors.** Reagents now lists only vendors selling what class spells use up, such as Runes of Teleportation and Flash Powder. Poison ingredients stay under Trade supplies, and vendors of Simple Wood are listed there too. Thanks to girad0r for the report (#1869).

## [1.62.3] - 2026-12-31

### Fixed

- **Journeys now pause inside dungeons and raids, even when your destination is in there.** Battlegrounds, arenas and scenarios pause them too. The tracker, arrow and map route come back when you leave, and corpse guidance still works. Thanks to user_qzo3ysqfahi3ky3a for the report (#1866).
- This also brings the walking route fixes from the 1.62.2 beta: city ramps are measured in full, walks no longer jump gaps or run under Stormwind, and TomTom's distance line counts down steadily.

## [1.62.2] - 2026-12-30

### Fixed

- City walking routes count the full length of winding ramps, so they no longer send you round a long ramp as if it were a single step.
- City walking routes keep separate entrances for ramps and the streets below them.
- Walking directions no longer start or end with a jump across a gap in the walking map.
- Walks in Stormwind no longer run through closed-off ground under the city.
- While using TomTom's arrow, its distance line counts down the remaining walk across turns instead of jumping back up at each bend.

## [1.62.1] - 2026-12-30

### Changed

- In Nearby services, you can choose your faction's auction house or the neutral auction house.
- Ships with the same shared code as your other Forever addons, so they keep working together.

### Fixed

- Routes avoid the guarded levels of hostile towns without sending you on a detour or warning you when you walk far above or below them.
- The arrow no longer points back at a bend you have already passed on the way to a guide's step.
- Long trips on a slower computer settle on their route with much less background work.

## [1.62.0] - 2026-12-29

<!-- discord-image: docs/screenshots/darkshore.png -->

### Added

- **You can keep the arrow at full brightness when you face away from the next turn.** Turn **Dim the arrow when facing away** off in Settings > Interface. It is on by default (#1841).

## [1.61.3] - 2026-12-28

### Fixed

- **A journey to a place outside now waits while you are in a dungeon, raid or battleground.** Guidance to your corpse stays. Clearing a journey inside keeps quests and guides from starting another until you leave, even after a reload. A place you pick yourself is still followed once you are outside (#1832).

## [1.61.2] - 2026-12-28

### Fixed

- **Working out a route uses less memory.** From Elwynn Forest to Darkshire it held about 8 MB less, and routes are the same as before.

## [1.61.1] - 2026-12-28

### Fixed

- **Journeys to dungeons under hills now lead to the door, not the ground above it.** Uldaman, the Deadmines and Wailing Caverns were among them. Nearby services times that same walk. Thanks to nikileg for the report (#1827).
- **Long journeys to a goal near a flight master, dock or portal can be followed sooner.** The first walk is ready while the long walk at the far end is still being worked out. Until then, times that depend on it say "about".
- **Walk planning keeps its speed at any Follow roads detour.** Settings other than 50% no longer make long routes take much longer to work out.

## [1.61.0] - 2026-12-24

<!-- discord-image: docs/screenshots/darkshore.png -->

### Added

- Nearby services and `/spfnear` also offer a service's provider on another continent when none is on yours. Thanks to JCMarques15 (#1653).
- If no provider can be reached, `/spfnear` says so on screen.
- Click the cross beside the minus button on the journey tracker to clear your journey.
- Use `/path resume <guide>` in chat or a macro to resume a guide. Choose `restedxp`, `guidelime`, `openxp`, `dugi` or `mountbound`.
- With Addon Gazette installed, Shortest Path Forever's release notes show in game after each update. Without it nothing changes.

### Changed

- Bundled walking maps take up less space in the addon.
- City walking routes keep distinct street and ramp elevations when one height cannot represent both.
- Walking routes skip ledge drops that pass through a ceiling above the landing.
- Walking routes lead to the boarding lip of lifts with a mapped platform.
- The route planner recognizes more spells when checking which floor you are on near a stationary NPC.
- Travel data is updated for client build 1.60.1.71619, including range checks for the new spells that target another unit.

### Fixed

- Clicking a lower quarter on the Undercity map routes to the floor you clicked instead of the ring above it. Thanks to tianrenli92 (#1660).
- Journeys that change boats at Menethil Harbor use the walking time between piers without adding a high-level zone penalty.
- Your journey keeps its waypoint when you pass over the destination on a flight or in a vehicle.
- With the controller interface and OpenMap, the route line and map pins show on the full map again.
- Travel alerts now use their own banner so they can appear without interfering with boss warnings.
- Zooming the world map with OpenMap stays smooth: map pins redraw once the zoom settles rather than on every frame of it.
- OpenXP 2.1.1, which publishes no guide API, is left alone instead of keeping a follower running; OpenXP 2.0's API is still followed.
- The Dalaran portal to Stormwind is planned only for High Order Skyborne, the one race that can use it, and shown on the map only to them.
- The map and the compass draw a flight master you have not discovered as its side's icon in grey, and a known one in colour, so the bright green icon no longer reads as discovered.
- Working out a route, such as the first one after logging in, stutters less.
- Waiting for a new route no longer cuts a fast computer's frame rate by more than half. For its first few seconds the search takes a share of each frame that follows your own frame rate, so a route can take one to three seconds longer to appear. Thanks to says_, glorifik and Dentrium for the reports. (#1805)
- Tracking an unknown flight point no longer causes a Lua error or prevents a quest route from clearing.
- Swims are timed by how fast you travel on land, so a swim on foot no longer shows twice its real time.
- On foot, walks cross a lake or river when that is quicker than going round it.
- With roads preferred or dangerous ground avoided, a quicker route is no longer passed over while its walks are still being measured.
- **Walking lines run straight across open ground.** They no longer zigzag, so there are fewer turns to follow.
- The compass marks only real turns, not each change of height on a straight stretch.
- **Clicking Ironforge's map routes to the city floor you clicked instead of the mountain above it.** Thanks to Ambushfall for the report (#1793).
- **Routes that reach another addon's portal after a teleport or flight are timed correctly.** The walk to that portal was counted as the walk to your destination, so a slower route could win. Thanks to westor3 for finding the cause and suggesting the fix. (#1804)
- With FarmHud, the minimap route line and goal follow its centered map and scale, then return to the normal minimap when FarmHud closes.
- A fight in a cave or tunnel, such as the Felwood entrance of Timbermaw Hold, no longer sends your route over the mountain above it. Thanks to user_bn55z02pxfp9jguy for the report. (#1814)
- Opening the world map, or turning it to another zone, no longer causes a stutter.
- The Nearby services list no longer causes a long stutter while it loads.
- Party mage portals, following a party member and height detection can no longer stop with a Lua error in dungeons and raids, where the game can hide who a unit is.
- The offer of better ammunition farther away also works when the game's deprecated functions are switched off.

## [1.60.1] - 2026-12-16

<!-- discord-image: docs/screenshots/arrival.png -->

### Fixed

- **Uphill routes keep the turn around a ridge.** When a shortcut would cross the hillside or leave too little room to steer, walking directions now keep the turn around the ridge instead. Thanks to VolomonBeddarm and ubrider for the reports.
- Walking directions stop at the reachable approach when the last stretch to a map pin crosses blocked ground. Thanks to adamjford for the Riverglades route.

## [1.60.0] - 2026-12-16

<!-- discord-image: docs/evidence/ground-trail.png -->

### Added

- **Follow the current walk with a trail of lights on the ground ahead.** The trail starts off. Use `/path trail` to switch it on or off (#1734). Thanks to kolick123 for the idea (#1578).

## [1.59.5] - 2026-12-15

<!-- forever-core-sync -->

- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.59.4] - 2026-12-14

### Fixed

- **The flight detour allowance no longer walks you further to catch a flight.** A flight is preferred only when the journey walks less than the direct walk, so a short journey beside a flight master stays a walk instead of flying out and back (#1698).

## [1.59.3] - 2026-12-13

<!-- forever-core-sync -->

- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.59.2] - 2026-12-12

### Fixed

- The world map opens and zooms faster with town services on. Shortest Path checked every trainer, vendor and
  banker in the world again each time the map opened, changed or zoomed. It now keeps the places it has already worked
  out until a filter or your professions change.
- Transport icon size applies to town services at once. Their pins kept the old size until the map was zoomed.
- Class trainer pins follow your level. A trainer you had outgrown stayed on the world map after a level-up.

## [1.59.1] - 2026-12-12

### Fixed

- Walks after a flight, boat or lift are drawn as walked paths again shortly after the route appears, instead of straight lines until you reach them. Each is worked out in turn after the walk you are on, so the first route comes just as fast.

## [1.59.0] - 2026-12-11

<!-- discord-image: docs/screenshots/docks.png -->

### Changed

- Routes show up sooner while the first one is being searched.
- A walk later in the journey is drawn as a straight hint until you reach it, then measured.

### Fixed

- Thunder Bluff's lifts: each car now walks you to its own landing, so a journey boarding either car ends at that car's stop.
- Walks inside a district are priced at their true shortest cost: the local search no longer steers by a straight-line guess that stairs and ladders beat, so some town walks that came out too long, or differed between the first plan and the proof, now match.
- Addons that hook TomTom's `SetWaypoint` no longer error while TomTom is absent: the stand-in answers it.

## [1.58.1] - 2026-12-11

### Fixed

- With FojjiCore installed, plain /way and /way clear now reach FojjiCore, and Settings > Guidance shows the "Follow FojjiCore's /way" toggle. Thanks to stormyeyes (#1610).

## [1.58.0] - 2026-12-11

<!-- forever-core-sync -->

- Ships with the same shared code as your other Forever addons, so they keep working together.

<!-- discord-image: docs/screenshots/tracker.png -->

### Added

- With FojjiCore installed, each /way point FojjiCore sets also starts a journey, and Settings > Guidance has a toggle for it. Thanks to stormyeyes (#1606).

### Fixed

- Following a RestedXP guide with RestedXP's "Hide waypoint arrow" option on keeps one destination on looping steps instead of flipping between waypoints. Thanks to reallysketch and pala1 (#1520).

## [1.57.1] - 2026-12-10

### Fixed

- Follow Zygor follows a guide only while its window is open, so a closed Zygor guide no longer takes over and then cancels another addon's journey, or starts one at login. Thanks to icouldonlygetthisname (#1598).
- Follow Zygor plans to the step's goal when Zygor's travel system is on, instead of each hop of Zygor's own route. Thanks to icouldonlygetthisname (#1599).

## [1.57.0] - 2026-12-10

### Added

- An opt-in setting, "Take the flight automatically" (Guidance, under Map), picks the flight master's "Show me where I can fly" and takes your journey's next flight. Hold Shift to choose yourself. It is off by default. Thanks to babyhuey (#1559).

## [1.56.3] - 2026-12-10

### Changed

- Travel, service and spell-range data follow game build 1.60.1.71346: four spells changed which units they can target, so range checks use the current lists (#1582).
- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.56.2] - 2026-12-09

<!-- forever-core-sync -->

- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.56.1] - 2026-12-09

<!-- forever-core-sync -->

- Ships with the same shared code as your other Forever addons, so they keep working together.
- Cooking fires are hidden on the map again, including for anyone who updated to 1.56.0. Tick Cooking fire under Town services in the map filter to show them.

## [1.56.0] - 2026-12-09

<!-- forever-core-sync -->

- Ships with the same shared code as your other Forever addons, so they keep working together.

<!-- discord-image: docs/screenshots/services_cooking.png -->

### Added

- **Permanent cooking fires in Nearby services.** The list and the map now find the nearest permanent cooking fire, so a cooking recipe that needs a fire can be made there. Thanks to kabushiki for the idea.

### Changed

- **Nearby services ask QuestieDB for its current interface by name.** Nothing changes in the list; an installed QuestieDB that does not support it shows the usual "could not read" line, and an older QuestieDB keeps working.

## [1.55.0] - 2026-12-09

<!-- discord-image: docs/screenshots/docks.png -->

### Added

- **Boat and zeppelin countdowns can start before your first ride.** When Voyager Forever or NauticusClassicResurrected has a recent sighting, Shortest Path can use it to time departures and plan journeys.

### Changed

- **Routes prefer the paths players have walked in and around capitals and their buildings.** Polestar's recorded trails now include building floors outside the capitals, so a route through a town or a building follows the way people actually walk. Data used with permission; see `THIRD_PARTY.md`.

### Fixed

- The chat line that says what changed now appears after a beta update when you have it enabled.
- **The walks after a flight, boat or lift are drawn as walked as soon as the journey is planned.** They used to stay a straight dotted line across the terrain until the player arrived, which read as the pathing breaking. Reported on Discord by kirbs.xyz.

### For addon authors

- `RegisterPortalProvider(id, callback)` lets a companion addon offer its own one-way travel routes, such as a quest teleport or a reusable shortcut. The callback is asked on every new plan for the routes available to the current character, and each route is considered beside the shipped portals. Requested by rml9ty.
- WalkPath, EstimateWalks and PlanRoute accept an optional world height on each place so you can route to the correct level at lifts and other stacked floors.

## [1.54.2] - 2026-12-07

### Fixed

- **A TomTom waypoint you stopped following no longer starts a journey again at the next login.** Cancelling or skipping the route leaves that waypoint out of the login restore, without removing TomTom's own waypoint. Thanks to irspeshal for the report.

## [1.54.1] - 2026-12-06

### Fixed

- **A RestedXP route no longer drops while the guide moves to its next waypoint.** When a step reached a waypoint, Shortest Path briefly lost the route before the guide chose the next one. Thanks to reallysketch for the report.

## [1.54.0] - 2026-12-06

<!-- discord-image: docs/screenshots/launcher.png -->

### Added

- **A launcher for your display bar.** Click it to open Shortest Path's settings, or Shift-click it to resume the RestedXP guide. Its tooltip names your journey's destination. It appears when a display bar addon such as Titan Panel or ChocolateBar is installed. Thanks to n0kz for the suggestion on CurseForge.

## [1.53.2] - 2026-12-05

### Fixed

- Journeys plan again in places where Shortest Path cannot tell which floor you are on, such as Stormwind's Trade District. They were waiting for a floor that often never settled, so no route appeared. The route is now planned at once and planned again when your floor becomes clear. Thanks to B3rti for reporting it on CurseForge.
- Road and wall marks can be removed one at a time again: hold the journey key (Shift by default), right-click a mark and choose **Remove this mark**. **Clear marks** still removes them all. Thanks to user_g6ekag6wehbsf49n for reporting it on CurseForge.

## [1.53.0] - 2026-12-05

<!-- discord-image: docs/screenshots/floors.png -->

### Added

- `/path clear` ends the current journey. It, the Clear journey key and the tracker's Clear journey also end a `/path follow`, which used to start the journey again when the party member moved. Thanks to KonungrJoe for asking on CurseForge.

### Fixed

- **Faster routes with Follow roads on.** Walks no longer take a minute or more to calculate: a short walk inside one zone is planned in a fraction of the time, along the same path. A journey whose position was briefly unreadable while planning no longer stops with a Lua error. Thanks to Gieryic for the timings on GitHub and to 97Buckeye, user_ly2uawd9cubkvyzq and Enel3008 for reporting this on CurseForge.
- Journeys started at a lift landing use the walking map to find your floor when the client supplies no height. The tracker names the floor to ride to.
- With a RestedXP guide running, the journey holds one destination while its step stays the same. RestedXP selects the quests of its own step as the guide advances; that focus is the guide moving, not the player choosing a destination, so it no longer replaces the journey. Thanks to pala1 and the other players who reported it on Discord.
- The road and wall report menu opens with the journey key's right-click on map pins, not only on blank map, so "Clear marks" works there too: a flight point's own right-click menu and the destination pin no longer swallow the gesture. A plain right-click is unchanged. Thanks to user_g6ekag6wehbsf49n for asking on CurseForge.

## [1.52.3] - 2026-12-04

### Fixed

- A walk from where you stand in Stormwind's Trade District remembers your floor across a reload, so it follows the streets instead of starting under the city. A journey from a spot whose floor is not known yet or is ambiguous waits with a tracker message and plans by itself once you move or point at a nearby NPC. `WalkPath` and `EstimateWalks` from `"player"` refuse with `"floor"` instead. (#1518)

## [1.52.2] - 2026-12-04

### Fixed

- **Faster login.** Shortest Path no longer looks through every global variable at login to decide whether to take /way, which could stall the first seconds in game with many addons. (#1514)

### Changed

- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.52.1] - 2026-12-04

<!-- forever-core-sync -->

- Ships with the same shared code as your other Forever addons, so they keep working together.

### Fixed

- **Walks from Stormwind's streets stay on the street.** After a login or a reload in the Trade District, a walk could start on the ground under the city and run straight through the buildings. Once a vendor or guard nearby is your target, under your mouse or showing a nameplate, Shortest Path knows you are on the street and keeps that as you walk on. (#1511)

## [1.52.0] - 2026-12-04

<!-- discord-image: docs/screenshots/services.png -->

### Added

- **A bearing when no route is found.** The direction arrow can point toward a destination on your map while Shortest Path retries the search. (#1473)
- **Engineering teleporters:** journeys can start with a Gadgetzan or Everlook transporter you can use, cooldown counted. When the device has to be equipped first, the step says so and counts the wait. Turn it off with Use engineering teleports in Settings. Thanks to brentpaterson for the request. (#1484)
- **Follow OpenXP guides.** With OpenXP installed, journeys follow its current step by default, its own arrow steps aside while
  Shortest Path draws one, and **Resume guide** in Guidance or the Journey menu hands the step back after another journey. Thanks to acoreyj for the contribution. (#1465)

### Changed

- **Ships with the same shared code as your other Forever addons,** so they keep working together.
- **The whole trail on ForeverMinimap's far zoom.** With ForeverMinimap zoomed out past the game's own zoom, or dragged away from the player, the minimap route line now reaches the edges of the map it shows instead of stopping at the game's view radius. Thanks to TomasBouda for the contribution. (#1476)

### Fixed

- **Routes from a lift's landing start on your floor:** when your floor was followed as you walked up to a lift, a journey planned there to another floor tells you to take the lift and names the floor to go to. (#1472)
- **Steadier routes while walking.** Small moves along your path keep the current segment anchored, and crossing a zone boundary keeps your route when travel costs stay the same. Thanks to wfournier, deathmvp1 and TheoTheFox for the reports. (#1483)
- **Questie minimap icons plan journeys.** Click a Questie icon on the minimap with your journey key held to travel to it, as on the world map; with Shift as the journey key, use Alt-click so Questie keeps its own Shift-click. Thanks to colsephiroth for the report. (#1496)
- **Nearby services stay on your side's towns.** Asking for a service now picks the nearest provider in a town your faction can use, instead of sending you to a neutral vendor or mailbox in the other faction's town. A service with no provider in a friendly town is still listed. Thanks to Winkles494 for the report. (#1499)
- **Planning routes uses far less memory over a long session:** with Follow roads on, the road preferences read for each new destination are now released with the walking map they belong to, instead of building up until you reload. Thanks to ale1max for the report. (#1500)
- **Mage teleports with reagent economy:** journeys offer your mage teleports whenever the game lets you cast them, even with no Rune of Teleportation in your bags. Thanks to aedionek for the report. (#1501)
- **Plan journey from replacement quest trackers.** Right-clicking a quest in an objective tracker addon that hands the menu its quest row now offers Plan journey. Thanks to jonasherfort for the contribution. (#1507)
- **Journey stops says why Start is unavailable.** While another journey, combat or death stops a draft from starting, the window shows the reason and goes back to its normal status when it clears. (#1495)

## [1.51.7] - 2026-12-04

### Fixed

- **No Lua error hovering Questie's minimap icons.** Hovering a Questie icon on the minimap no longer repeats a Lua error from Shortest Path's waypoint tooltip. Thanks to xalic for the report. (#1498)

## [1.51.6] - 2026-12-03

<!-- forever-core-sync -->

- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.51.5] - 2026-12-02

### Fixed

- **Controller players can open the map button menu and Nearby services again.** With the gamepad interface on, the map button's right-click menu and the Nearby services panel opened nothing and said they needed mouse and keyboard. Both now open (the panel on a map you already have open), drawn in the addon's own frames so the controller's focus is left alone.

## [1.51.4] - 2026-11-30

### Added

- **The Shaper's Terrace.** The planner can route to this dungeon door. (#1456)

### Changed

- **Walks match the speed you can reach.** Standing in a city or just off a flight, a character with a usable mount, Ghost Wolf or Aspect of the Cheetah plans the same route as when already riding. (#1198)
- **Cave directions name the cave.** The tracker and arrow say which cave to descend into when the client provides a local map name. (#1263)

### Fixed

- **No hitch when a saved multi-stop route resumes.** After login its stops are checked a few at a time, within the frame budget, instead of all at once. (#1431)
- **Far-above-level zones no longer pick a pointless ride.** A journey into such a zone no longer takes a hearthstone and a flight back to where you started: every walk into that zone is weighed the same. (#1300, #1432, #1414, #1229)

## [1.51.3] - 2026-11-30

### Changed

- **A looping tour is one even line.** It runs all the way round on the world map, without arrows or dimmed stretches, unbroken through each stop.

### Removed

- **Travel milestones.** The on-screen messages for distance walked and journeys, rides, flights and portals counted are gone. `/path stats` and the travel records other addons read keep the same totals. (#1260)

## [1.51.2] - 2026-11-30

### Fixed

- **Quest focus updates the arrow.** Selecting a different quest redirects the arrow when routing to the focused quest is enabled, even after a journey placed its own waypoint. Thanks to Rhyaz for the report. (#1461)
- **Picking a Nearby service restores directions.** Selecting the same service after stopping guidance brings its arrow back. (#1461)
- **English zone names in /way.** Waypoints from ItemTree and other addons using English zone names now work on localized clients. English names also work with `/way reset <zone>`. Thanks to Kleator1 for the report. (#1462)

## [1.51.1] - 2026-11-29

### Added

- Follow Mountbound guides and resume its current step from Guidance settings when the compatible Mountbound bridge is installed.

## [1.51.0] - 2026-11-29

<!-- discord-image: docs/screenshots/darkshore.png -->

### Added

- **Keep original map icons when routing.** Turn this on under Map marks to draw journey pins behind existing icons. This also works with dungeon and quest markers on OpenMap's stitched map. Thanks to DEVLlN for the contribution. (#1438)

### Fixed

- **Shift-left-click routes to dungeon entrances, NeedRoll markers and OpenMap quest icons.** Shortest Path uses the destination marked by the icon. Ordinary clicks still open the original map or quest view. Thanks to DEVLlN for the contribution. (#1437)
- **Routing to a focused quest keeps it selected.** Shortest Path uses its own directions for a journey started by quest focus, so the quest stays selected in the tracker. Thanks to DEVLlN for the contribution. (#1436)

## [1.50.4] - 2026-11-29

### Fixed

- **The tracker's text keeps the game's font.** The Journey section's headers and lines follow ForeverCore 1.17.8, which no longer treats a stock 14 pt header as too small. (#1178)

## [1.50.3] - 2026-11-29

### Added

- **Other addons can now plan a route and read its stops and walks.** Nothing changes in your own routes.

### For addon authors

* API minor 15: `PlanRoute(owner, from, to, callback)` plans the route a journey would take, with every leg's places and each walk's bends, without starting a journey. (#1445)

## [1.50.2] - 2026-11-29

### Added

- Set how many extra minutes a route can take to fly instead of walking, thanks to Maxfresh for the idea. (#1354)
- A tour that loops, such as a gathering round, is drawn whole on the world map: a smooth line through every stop, the next ten legs bright, arrows showing the way round and the part already walked dimmed.

### Changed

- A tour's route on the world map flows in one smooth curve instead of a line of straight steps; the minimap keeps the exact path.
- The route is shaded where it runs under cover, with a small mark where it goes in and where it comes out, on the world map and the minimap, in tours and in your own line style (#1263).

### Fixed

- **Walking routes through cities and caves are more accurate.** Stormwind's street shortcuts the terrain did not allow are gone, so routes no longer run under the city, cut off the keep from its entrance, cross impassable ground to the gryphon master or go through a walled-off portal. Orgrimmar has far fewer, and routes no longer climb cliffs or cut between stacked floors, such as the Teldrassil climb and the walks to the Orgrimmar wind rider master. (#1108, #1015, #890, #1210, #1361)
- Cave exits are found: a route can walk out of Lord Melenas's den as well as in. (#1237)
- Docks and diagonal links are priced at their true walking distance, and a walk takes the shortest chain of surfaces, so routes through a dock or around a corner pick the quicker way. (#1444, #1446)
- Lift stops are found when the nearby ground is a little higher than the stop, not only when it is level with it. (#1442)

### For addon authors

- API minor 14: `NavigateRoute` accepts a `loop` option that draws the tour as one closed loop.

## [1.50.1] - 2026-11-28

### Fixed

- Starting a journey inside a guide stop's area now shows the arrival pin and its objectives immediately. Reported by [bhuddleston42](https://github.com/bhuddleston42).
- **Routes use walking surfaces that were cut off from the map.** Walking surfaces that were wrongly cut off from the rest of the map are connected again, so paths no longer detour or fail around those areas. (#1320)

## [1.50.0] - 2026-11-28

<!-- discord-image: docs/screenshots/compass.png -->

### Added

- **The compass can stay on screen without a journey.** A new setting shows which way you are facing when there are no directions to follow. It needs Show the compass. (#1430)

### Fixed

- Removing a waypoint from TomTom's arrow keeps it removed while Shortest Path guides you to the same target. (#1433)

## [1.49.4] - 2026-11-27

### Fixed

- **Turning off Show direction arrow leaves TomTom's arrow alone.** It hides Shortest Path's arrow and the game's marker only. *Follow TomTom's arrow* keeps TomTom's arrow on screen, and *Use TomTom's arrow* keeps pointing it at each step. Thanks to forleong for the report. (#1390)

## [1.49.3] - 2026-11-27

### Fixed

- **Follow TomTom's arrow picks your waypoint back up.** Turning it on follows the arrow's waypoint when no other journey is under way, including a RestedXP step. A step that arrives in combat keeps its route, name and quests, and a destination you pick in combat is kept. Thanks to forleong for the report. (#1390)

## [1.49.2] - 2026-11-27

### Fixed

- A short dotted walk between two close stops on the world map can now show a dot midway between their markers. (#1418)

## [1.49.1] - 2026-11-27

### Fixed

- Destinations picked in combat are no longer lost or silent. A message says yours is queued, including picks from Nearby services, and the journey plots when the fight ends. A route already plotted also shows its line when you open the map or change maps mid-fight. Thanks to GamingExports for the report. (#1413)
- **Flight times no longer shrink after some rides.** A ride that left the path it was matched to could save a time of a few seconds for a long flight, so journeys using it looked far shorter than they are. A flight is now timed only when flown from end to end, and earlier timings are measured afresh. Thanks to fredranger for the report. (#1421)

## [1.49.0] - 2026-11-27

<!-- discord-image: docs/screenshots/stops.png -->

### Added

- **Journey stops remembers your list.** Your list and chosen order survive a reload or relog, and a journey in progress picks up at the first unfinished stop. Thanks to static2290 for the idea. (#1412)
- **A calmer route for tours of many close stops.** Addons that tour dozens of places can ask for a solid line with
  softly rounded corners that shows the leg you are on and the next four.
- **Add stops directly from the map.** Place pins while editing your Journey stops list to add them. Thanks to static2290 for the idea. (#1411)
- **Move the Journey stops window.** Drag it off the part of the map you want to pin. (#1411)

### Fixed

- **The minimap no longer covers the next stop of a tour.** On a tour of many close stops the next one is circled, so the
  herb, vein or other icon there shows through.
- Other addons can draw walks from your current floor. In places like Ironforge, their paths can now lead you out through the gates. Thanks to hailtohell for the report. (#1409)
- **Start Journey stops while following a map pin.** Pressing Start replaces the journey to your pin. Thanks to static2290 for the report. (#1410)
- **The arrival sound follows a journey that changes hands.** When another addon takes over a journey at the same destination its arrival is quiet, and one you take over plays your sound.

### For addon authors

- API minor 13 accepts `"player"` as the origin for `WalkPath`, `EstimateWalks`, `Estimate` and `EstimateDetail`.

## [1.48.2] - 2026-11-27

### Fixed

- The RestedXP arrow stays in TomTom while following it. With the RestedXP TomTom bridge, Use TomTom's arrow and Follow TomTom's arrow all on, TomTom's arrow keeps pointing at the RestedXP step after you log in and after a waypoint you set in TomTom. Thanks to forleong for the report. (#1390)
- RestedXP's step pins keep your guidance running. A map pin that a RestedXP step places or clears leaves your current journey alone. Map pins you place still take over as usual. (#1402)
- The game's marker keeps up with bends when another arrow leads. With Shortest Path's own arrow hidden, a guide addon restating the quests of its current step no longer stops the marker moving on to the next bend of the route. (#1404)

## [1.48.1] - 2026-11-27

<!-- forever-core-sync -->

- Ships with the same shared code as your other Forever addons, so they keep working together.

### Changed

- The Thanks page lists more players. More of the people whose reports and ideas shipped are now thanked by name in game.

## [1.48.0] - 2026-11-26

<!-- discord-image: docs/screenshots/tracker.png -->

### Added

- On a farming tour, right-click the current journey step and choose **Skip this stop** to pass a node and continue. Thanks to user_a6yc8131n90u9fms for the idea (#1394).

### Fixed

- Completing the last step of a farming stop by hand no longer ends the farming tour.

## [1.47.0] - 2026-11-26

<!-- discord-image: docs/screenshots/darkshore.png -->

### Added

- Addons with their own arrow can hide Shortest Path's while the game's waypoint marker keeps following your route.
- Route to your map pin in Guidance, on by default: turn it off to keep the game's map pin without starting a journey. Shift- and Alt-click still plan journeys. Thanks to xh43k for the report. (#1391)

### Fixed

- With the RestedXP TomTom bridge, TomTom's arrow stays through RestedXP guide steps and waypoints you set in TomTom: during those guides the bridge keeps TomTom's arrow and Shortest Path's own arrow shows the route. Thanks to forleong for the report. (#1390)

### For addon authors

- `SetArrowShown(owner, shown)` (API minor 10) hides or returns the arrow's frame; the waypoint stays Shortest Path's. (#1308)
- `NavigateRoute` takes `fadeLaterLegs = false` to draw a loop's later legs at full strength on the world map. (#1388)

## [1.46.0] - 2026-11-26

<!-- discord-image: docs/screenshots/darkshore.png -->

### Added

- **Walking routes can now be dotted or solid.** In Settings > Map marks > Walking route, choose Line style. Dotted remains the default.
- **Mailboxes are now a Nearby service.** Find the nearest mailbox and show mailbox icons on the world map. (#1368, #1373)
- Other addons can hide Shortest Path's world map pins while they show their own, keeping the route line, and bring them back afterwards. Gathering Guide Forever uses this for its calm map.

### Changed

- Ships with the same shared code as your other Forever addons, so they keep working together.

### Fixed

- **Clearing an OpenMap quest marker now clears the journey.** OpenMap and Shortest Path Forever now treat the guide marker as one destination, so clearing it does not leave the quest route running behind it.
- **Road and wall report marks show over explored ground.** On the world map they were drawn under the explored-area art. (#1383)

## [1.45.13] - 2026-11-26

### Changed

- Ships with the same shared code as your other Forever addons, so they keep working together.

### Fixed

- **A guide step on another continent keeps the old route on screen while the new one plans.** The arrow and the route stay until the replacement is ready, so there is no gap. (#1321)
- **A guide can change its objective without skipping the rest of the itinerary.** Objectives that share a dungeon entrance still advance to the next stop when you enter. If you die while a new route is being planned, the old route cannot complete the new objective. Boarding a flight keeps the current route until you land. (#1321)
- **Asking for the destination you already have no longer restarts the route search.** The search in progress finishes instead of beginning again. (#1330)
- **The tracker says it is still searching while it waits for your position.** Nearby destinations no longer look like there is no route. (#1358)
- **TomTom's arrow follows the route through RestedXP steps.** It now comes back at login, on each RestedXP step change and after you set a TomTom waypoint of your own, which stays available without interrupting the route's arrow. (#1360)

## [1.45.12] - 2026-11-26

### Fixed

- A save from before the RestedXP arrow setting gets its old arrow behaviour back for standalone RestedXP guides: ours leads and RestedXP's hides, or both stay when you had kept RestedXP's arrow. The new default had overwritten it for every existing player. If you had deliberately picked "RestedXP's arrow" under 1.45.x, it is reset once by this and you can choose it again in the settings (#1349).
- Changing the road detour allowance away from 50% no longer re-searches every cluster for every expanded entrance: the custom interior walk is only priced when the popped entrance can actually leave its cluster, so routes keep the same detour choices at a fraction of the planning time (#1355).
- The tracker text keeps its shadow beside a quest tracker that shrinks the game's objective fonts (EllesmereUI's), so it stays readable on any background (#1357).

### For addon authors

- `NavigateRoute` takes `{ stopMarkers = false }` to draw a journey's route line on the world map without a pin at each stop, for addons that mark their own places; the stop text in the tracker stays (#1362).

## [1.45.11] - 2026-11-25

### Added

- Quick Nearby services button on the world map: Left-click the button in the map's top-right corner to open the Nearby services panel, or right-click it for a menu with a checkbox per service to toggle map pins straight from the map. You can hide the button or the quest log tab separately under **Settings -> Map marks**; thanks to xh43k for the idea.
- Use TomTom's arrow in Guidance points TomTom's arrow at each journey step and hides Shortest Path's arrow and the game's navigation marker while it leads. Off by default. Thanks, forleong.

### Changed

- Updated the shared ForeverCore code to 1.17.3.

### Fixed

- Deleting a map pin ends the journey it planned.
- RestedXP guidance now recovers its route and direction arrow after a target bounces during combat, after handing ownership away from RestedXP, and when switching to Shortest Path's arrow while already standing in a held step's area.

## [1.45.10] - 2026-11-25

### Fixed

- The tracker shows both departures when the same transport leaves a dock for different destinations.
- Clearing focus on a quest ends the journey started by Route to the focused quest.
- Journey and departure tracker text stays readable when EllesmereUI shrinks the default tracker fonts.

## [1.45.9] - 2026-11-25

### Fixed

- The Shortest Path tracker section stays readable beside a tracker addon that shrinks Blizzard's objective tracker fonts, such as EllesmereUI's Quest Tracker, which had set its text to 1 px.
- A map pin placed with Ctrl-click, the map's pin button or a chat link now plans a journey without turning on "Route to the focused quest", also with OpenMap's "Ctrl-click drops a pin" off.

## [1.45.8] - 2026-11-25

### Fixed

- Flight master pins now appear across OpenMap's stitched view even when "Load the zone in view" is off.

## [1.45.7] - 2026-11-24

<!-- forever-core-sync -->

- Ships with the same shared code as your other Forever addons, so they keep working together.

### Changed

- Find the minimap trail toggle under Show minimap trail in Map Marks. Turn it off to uncover minimap icons while keeping the arrow and world-map route.

### Fixed

- The journey key setting explains how to route to a Questie quest giver with Alt-click. On zone maps, Shortest Path's flight master tooltips show how to make that flight master your destination. Thanks, Zhiroc.
- Right-click the journey waypoint on the world map to clear the journey in one click.

## [1.45.6] - 2026-11-24

### Changed

- The route and pins on the world map stay as last drawn through combat instead of hiding, and update once combat ends. In combat they take no clicks and show only on the map they were drawn for. Nearby-service pins on the minimap still hide in combat, as they would sit where you were.
- Ships with the same shared code as your other Forever addons, so they keep working together.

### Fixed

- With Shortest Path's arrow chosen for RestedXP, the routed arrow keeps leading after a quest turn-in. RestedXP marking its next step on the map no longer counts as you placing your own pin, which had stopped the guide and brought RestedXP's arrow back.

## [1.45.5] - 2026-11-23

### Fixed

- With "Show direction arrow" off, TomTom's arrow no longer appears in its place while a journey follows its waypoint, so a route can show on the map and minimap with no arrow on screen. The setting's tooltip now says the route stays on the map and minimap when it is off.
- Shift-clicking the world map past the edge of the zone it shows, where another map addon draws the land beyond, no longer plans a journey to that zone's edge. Shortest Path leaves that click to the map addon.

## [1.45.4] - 2026-11-23

### Added

- Choose the routed Shortest Path arrow, the RestedXP arrow, or both for standalone RestedXP guides in Guidance. Thanks to icouldonlygetthisname for the idea.
- Walking routes turn blue underneath terrain, with deeper stretches shown in a stronger blue. A slightly larger breadcrumb marks the entrance, and the arrow and tracker show when to descend.
- Change the size of the walking dots on the minimap under Map marks. Thanks to Nedula for the idea.

### Changed

- Walking routes respect the direction of one-way paths. (#1264)
- A route to a known floor ends on the reachable approach if the final step is blocked. (#1264)

### Fixed

- **Walks reach Undercity's Royal Quarter, War Quarter and Apothecarium.** Their floors were taken for the bed of the water above the city, so walks to the people there stopped short or led the wrong way. (#1015)
- **Walks use the Gnomeregan lift and the Searing Gorge scaffold lifts.** Walks to the ground below them, such as Gnomeregan's entrance and the Cauldron's lower levels, now ride the lift. (#1015)
- **Walking lines skip drops and teleports.** The line stops at the ledge or portal and resumes at the landing. (#1015)
- **Walks reach ground you can only drop down to.** The Caverns of Time floor and other ground reached only by dropping off a ledge was missing from the walking maps, so the player was placed on the ground far above it. (#1211)

## [1.45.3] - 2026-11-22

### Fixed

- Travel milestones now show readable on-screen messages. Ride sync, catch-up, and other addon notices also appear on screen.
- With RestedXP guiding, the game's navigation marker now follows every bend instead of stopping at the first one.
- OpenMap shows one destination pin when its waypoint marks the current stop, thanks to alexaroth for the report.
- Routes started on OpenMap go to the spot you clicked even with Load the zone in view off, thanks to alexaroth for the report.
- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.45.2] - 2026-11-22

### Fixed

- Flight estimates account for Frequent Flier when your character knows the perk.

## [1.45.1] - 2026-11-22

### Fixed

- A corpse run while following a RestedXP guide shows one arrow, RestedXP's own, which also keeps its Spirit Healer choice. (#1251)
- RestedXP journeys place the native waypoint on the next bend again, while RestedXP keeps its own arrow. (#1254)

## [1.45.0] - 2026-11-22

<!-- discord-image: docs/screenshots/kalimdor.png -->

- **The map sketches your walk while the journey plans.** The first walk appears on the world map within a few frames, and walks you can see are refined before background searches (#1196).

### Added

- Turn off Shortest Path's world map pins and route lines from the map filter or Map marks settings. (#1153)

### Changed

- Ships with the same shared code as your other Forever addons, so they keep working together.

### Fixed

- Walking estimates include the short distances from your position and destination to the walking grid, including time spent swimming at either end (#1243).
- RestedXP keeps its own direction arrow while Shortest Path plans the journey to each guide step. (#1246)

## [1.44.0] - 2026-11-22

<!-- discord-image: docs/screenshots/stops.png -->

- **Journey stops are ordered for the whole trip.** Starting a list of up to eight stops picks the order with the shortest estimated travel time, and longer lists improve on nearest-first by untangling crossed legs (#1197).

### Added

- Right-click a transport step to avoid that connection. Undo the choice if no route remains, or clear avoided transport in Settings. (#1005)
- Hold your journey key and right-click the world map to mark missing roads or walls and copy their coordinates into a bug report (#1006).
- **Adjust how far you can stray from a walking path before it recalculates.** Find Off-path tolerance next to Arrival distance in Guidance (#1033).
- **Click the cast prompt's icon to travel.** When a journey step says to use the Hearthstone, a teleport item or a teleport spell, clicking its icon uses it, and the tooltip says what a click does. In combat the icon keeps its last action until combat ends (#1035).
- Town services ticked in the world map filter also show on the minimap, with the same icons and tooltips, following the minimap marks switch and icon size. (#1220)
- **Show the journey key hint on the minimap**, its own switch under Guidance > Journey. The minimap's tooltip is the one over every node, herb and NPC, so the line can now be turned off there while the world map and flight point hints stay on. (#1241)
- **Follow Zygor guides** (in Guides settings, off by default) plans journeys to Zygor's current guide step on its own, with no TomTom or bridge addon. Zygor keeps its own arrow. Thanks to lumpi_lumpi on Discord for the idea (#1247).

### Changed

- **High-level zones cost more the higher they are.** With *Avoid zones far above my level* on, a zone five levels above you is only lightly avoided and one ten or more above you strongly, so a journey that must cross one picks the mildest (#1201).
- **The arrow looks farther ahead on open ground.** It points towards a bend you can walk straight to, so it turns less often on clear stretches.
- Ships with the same shared code as your other Forever addons, so they keep working together.

### Fixed

- If a journey search hits a Lua error, the tracker shows a failure message so you can try another destination (#1141).
- Walking searches use less CPU, so journeys such as Stormwind's Canals to the Dwarven District finish planning sooner (#1154).
- Nearby services show travel times sooner after a reload and update them as you move, and a row whose ride is slower than walking shows the walking time the journey takes. Thanks to PrinceOfPromise on CurseForge for the report (#1159).
- The Nearby services panel spends fewer frames comparing walking routes to choose the nearest NPC (#1164).
- Journeys from Orgrimmar to isolated terrain in Azshara find the closest reachable ground sooner.
- With OpenMap's stitched map, a followed OpenMap pin is no longer covered by Shortest Path's goal pin, so Alt-click deletes it and clears the journey as it does for any other OpenMap pin, and the pin no longer shows twice (#1239, #1153).
- The journey line over OpenMap's stitched map is placed at the right spot again.
- **The journey menu only offers RestedXP when RestedXP is installed.** "Resume RestedXP guide" was listed even with RXPGuides disabled, where it could do nothing; it now appears only while RestedXP is loaded, the same way the Guidelime and Dugi entries already wait for their addons.
- The class trainer journey and the Nearby class trainer list skip trainers who have nothing left to teach you, such as a starting-area trainer once you have passed their last spell, and pick the next nearest one who can. A trainer you open also teaches Shortest Path where their spells stop, and the list updates when you level up or open a trainer. Thanks to antarek on CurseForge for the report (#1245).

## [1.43.14] - 2026-11-21

### Changed

- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.43.13] - 2026-11-21

<!-- forever-core-sync -->

- Ships with the same shared code as your other Forever addons, so they keep working together.

### Fixed

- Opening the game's settings no longer shows a blocked action error naming Shortest Path Forever. Browsing or searching the settings could leave the Social page's Discord button blocked and blamed on this addon. Its tracker, arrow and compass options now run apart from the rest of the panel (#1219).

## [1.43.12] - 2026-11-21

### Changed

- A journey you planned yourself now always comes back after a /reload or a relog, until it ends or you clear it. The *Keep journeys after a reload* setting and its 30-minute limit are gone (#1216)
- Ships ForeverCore 1.16.2, the same shared code as your other Forever addons, so they keep working together.

### Fixed

- Follow roads now follows Dun Morogh's snowy dirt roads, such as the one from Coldridge Pass to The Grizzled Den, instead of cutting across the snow (#1218).
- Follow roads now knows the dirt and cobbled roads of Desolace, Winterspring, Alterac, Swamp of Sorrows, Elwynn's docks, Gilneas and Orgrimmar, so routes there stay on the road. Road textures come from Polestar's reviewed list, thanks to Fitz (#1224).

## [1.43.11] - 2026-11-21

### Changed

- Journeys can choose a ride to shorten the walk through a high-level zone, even when your destination is there. The tracker tells you why it chose the ride. Thanks to Travelcraft on CurseForge for the idea (#1007).
- Travel, service and spell-range data follow game build 1.60.1.70959: five spells changed which units they can target, so range checks use the current lists (#1038).
- The setting that turns journeys on and off is now called "Enable journeys", and its tooltip says that off clears your journey and stops map clicks, quests, guides and waypoints from starting one. It was labelled "Click the map to plan journeys", which read as if it only stopped map clicks (#1150).
- Follow roads also prefers paths recorded by players in the six capitals, thanks to Fitz and Polestar (#1178).
- Ships ForeverCore 1.16.0, the same shared code as your other Forever addons, so they keep working together.

### Fixed

- Walks between Wetlands and Loch Modan take the Dun Algaz tunnel instead of climbing over the Grim Batol mountains (#1011).
- Walks in the Trade District start on the street rather than underneath it (#1046).
- Walks from the Hinterlands to Western Plaguelands take the direct path between the zones (#1063).
- Walking up a ramp in the Undercity, the route follows the floor you are on (#1099).
- A small rise in the Searing Gorge cave no longer blocks the walk through it (#1101).
- Routes follow roads more closely, through bends and gaps and where a road is only partly painted on the map (#891, #972).
- **Short journeys no longer wait on your Hearthstone.** A short journey with your Hearthstone ready, such as across Stormwind, no longer sits on "Finding the fastest way..." while the planner measures the walks on from your bind point to every flight point on the continent. It now waits only until those walks are long enough that the Hearthstone cannot win (#1154).
- Opening a flight master no longer forgets flight points on a network it does not link to. As Horde, Booty Bay's flight master forgot every Undercity point you had learned (#1165).
- Nearby service times include the terrain detours to and from flights and boats, so they agree with the journey from where you stand (#1036).
- A long walk now gives way only to a route that mostly rides. Before, a short flight away from your goal followed by a long walk back could replace a direct walk and arrive later, as on foot from Orgrimmar to central Azshara (#1102).
- When the quickest ride still leaves most of the way on foot, a slightly later ride that carries you most of the way is now offered in its place (#1104).
- Destination tooltips now point to Clear journey in the journey tracker menu when another map pin covers the destination (#1105).
- With "Mark only where steps end" enabled, your waypoint stays at the current step's destination, including with Waypoint UI. Shortest Path's arrow still guides you around each turn (#1138).
- A destination no one can walk to, such as a plateau ringed by cliffs, now moves to the nearest ground you can reach without first searching every walk from where you stand (#1149).
- Shortest Path's world map icons now hide when combat starts and come back when it ends, as the minimap's already did (#1151).
- You can now start a journey by clicking in the corners of a square minimap, thanks to lukehmu (#1152).
- When Adventure Guide focuses a quest at the next turn, the game's marker guides you without a second arrow beside your character (#1161).
- Show on map in the tracker tells you when combat prevents it from opening the map (#965).
- Long journeys can now give walking directions while the addon is still checking for a faster route (#997).

### For addon authors

- Walking routes, stop observers and journey state in API 2.6: `NavigateRoute(owner, stops, options)` takes `options.policy`, `"normal"` (the default) or `"walking"`, which keeps every leg a walk along the walking map; bad options answer `nil, "invalid"`. `ObserveStops(owner, callback)` calls `callback(phase, index, stop, state)` for that owner's running route, inside the planner's own step, with phase `"arrived"` or `"settled"`. `JourneyState()` reads whether the journey is busy, pending, settling, failed or blocked by combat or a corpse run, and every leg's mode, measured walk and walk error. The farming tour now drives Shortest Path only through this API, so a gathering addon can do the same.
- `ResumeRestedXP()` returns `nil, "none"` when there is no guide to resume and `nil, "combat"` when combat blocks guidance (#1148).
- `WalkPath`, in API 2.7, finds a walking path and passes its waypoints and distance to your callback, for an addon's own guidance, thanks to Chulf58 for the idea (#1026).

## [1.43.10] - 2026-11-20

### Added

- **Hide the journey key hint in tooltips.** Turn off *Show the journey key hint in tooltips* in Guidance, Planning to hide the "Shift-click to plan a journey here" line on map, flight point and minimap tooltips; your journey key still plans journeys.

### Fixed

- A destination on ground the route search cannot reach no longer leaves the map line straight and the Journey bar on loading forever. Since 1.43.6 such a goal could keep being moved onto itself and the search started again without end; it now says there is no way there (#1141).

## [1.43.9] - 2026-11-20

### Fixed

- With Waypoint UI installed and "Mark only where steps end" on, the arrow shows again beside Waypoint UI's marker. It had been hidden since 1.43.3, which with a guide addon's arrow hidden too left no arrow at all (#1124).
- A guide addon's arrow (RestedXP, Guidelime) comes back whenever Shortest Path's arrow has nothing to draw, such as where the game gives no facing (#1124).

## [1.43.8] - 2026-11-20

### Fixed

- Hovering the minimap no longer raises a "click to plan a journey here" tooltip over it. The hint now only joins the tooltip the game already shows over something the minimap tracks.

## [1.43.7] - 2026-11-20

### Fixed

- Nearby times a trainer or vendor by the walk the journey takes from where you stand, so a shop's walls no longer make a far NPC look closer than it is.
- Following a RestedXP or Guidelime step, the guide's own arrow now stays up until Shortest Path's arrow has a route to point along, so you are never left with no arrow while a route is still being worked out.
- Following a journey on foot uses far less processor time. As you move, the route is checked again every few seconds, and each check used to rebuild the walking map around you from scratch; it now reuses the map it already has.

## [1.43.6] - 2026-11-20

### Added

- **Hide the journey tracker from its own menu.** Right-click the journey in the objective tracker and choose "Hide the journey tracker". The arrow, pins and map line keep guiding, and the setting under Guidance > Tracker turns it back on (#991).

### Changed

- **Attach to quest tracker sits with the tracker scale and lock.** The row moves to the Tracker heading beside the other rows that place the Forever tracker, and reads the same in every Forever addon (cjber/forever-core#910).
- **Shortest Path Forever carries ForeverCore inside itself.** It now works with ForeverCore turned off or uninstalled, and your ForeverCore settings carry over. You no longer need to install ForeverCore separately. If you have it installed, you can keep it or remove it. (cjber/forever-core#801)
- **Settings have five pages instead of eight.** Boat and zeppelin routes now sit with the other map icons on *Map marks*, the departures switch and the tracker size sliders sit with the other tracker options on *Guidance*, and *Record travel stats* moved to the end of *Interface*. Guidance opens first.
- **The things you may want off each have one plain row.** *Town service icons* (set it to Off), *Show the Nearby services tab*, *Show the compass* and *Show the journey tracker*, which replaces the old "journey steps in the objective tracker" wording.

### Fixed

- **No empty Boats header near another faction's dock.** Standing by a dock whose only boats or zeppelins belong to the other faction, with their routes hidden, no longer leaves a Boats header with nothing under it in the tracker (#1017).
- **The waypoint arrow and compass stay clear of the tracker.** At their usual place under the top of the screen they now stand beside the Forever tracker column and the quest tracker whenever those would cover them, wherever the column sits. An arrow or compass you dragged keeps its place (#1018).
- Tracker: a right click on any journey line opens the journey menu (Lock the tracker, Clear journey), as the journey title does.
- A destination on ground nobody can walk onto, such as a Feralas plateau ringed by cliffs, now gets a route to the nearest spot you can reach instead of no route.
- **No error with an older ForeverCore installed.** With a separate ForeverCore 1.15.3 installed, the settings page still loads in full; the Attach to quest tracker row appears once ForeverCore is updated or removed.

## [1.43.5] - 2026-11-20

### Changed

- **Routes show on the map straight away.** A rough line appears as soon as you click, and the exact route replaces it moments later. The arrow and waypoints wait for the exact route, and short routes settle sooner (#1080).
- **A lighter guide arrow on long walks.** While you walk, the arrow reuses the distance of the bends still ahead instead of measuring each one again every frame, and journey progress reuses each segment's length instead of measuring the whole walk on every update.

### Added

- **Hide the cast prompt.** A new "Show cast prompt" switch under Settings > Interface hides the Hearthstone or teleport prompt in the middle of the screen. Journeys still use your Hearthstone and the tracker step still names it (#1086).

### Fixed

- **Walks in cities and caves are drawn shorter and straighter.** Where one step can lead onto two surfaces, such as a stair beside the drop off its side, the line now follows the one the walk takes, and takes the shortest line through the walk's turns. Some walks through Ironforge, Thunder Bluff and five caves that were drawn through a floor or off the ground now draw correctly. (#1015)
- Standing at a lift in Thunder Bluff, the Undercity, the Great Lift or Freewind Post, the tracker shows the departures from the landing you are on, not always the top one.
- A new journey's tracker and destination tooltip no longer list the steps of the journey it replaced while its route is found (#1107).
- With "Click the map to plan journeys" off, a journey click on the map, a map icon, the minimap or a quest now says so on screen, naming the setting, instead of doing nothing. The click still goes to the map as before (#1076).
- Druids now get routes that use their own class flight paths, Moonglade from Rut'theran Village or Thunder Bluff, wherever that is quicker.
- On the world map, only the waypoint modifier picked in the settings creates a waypoint, so Alt-clicking another addon's map icon no longer plans a journey as well.
- A dock's departure lines in the tracker name every call the boat makes, as the map does: the Southshore boat reads "Darkshore, then Wetlands" instead of only Darkshore, and Auberdine's two Menethil boats are told apart.
- With an outdated ForeverCore (1.11), the addon shows its on-screen line saying how to fix it, instead of stopping with a Lua error.
- **Walks in Stormwind start from the street you are on.** The addon now follows which floor you stand on outdoors as well as indoors, and keeps it through spots at a building's edge the walking map has no street for. A walk from the city's streets no longer starts on the open ground under the city (#737).
- **Journeys from Stormwind's Trade District settle on the first plan.** The route no longer replans over and over as you walk the Trade District, and no longer sends you through the Mage Quarter on a loop before you cross the canal (#1071).
- **No more "PathGrid.lua:1360" error while a route is planned.** A search paused while you move between areas resumes correctly (#1071).
- Nearby services: a row's map checkbox is ticked only when that service's pins are on the map. With the town services layer off, ticking a row turns it on and shows that service in every town.
- Nearby services: the Flight master row has a map checkbox again. It shows or hides the flight master pins, like the map menu's Flight Masters choice.
- **Alt-click plans with OpenMap.** With Alt as your journey key and OpenMap's seamless map on, an Alt-click on the map zoomed in and planned nothing. Shortest Path now takes its own key's click first.
- **Clicked destinations are easy to see.** Shift-clicking a flight point or another map icon marks it with the full destination pin instead of a speck at its corner, and the quest marks beside it stay on top. A flight point you click to track starts the journey there too when Route to the focused quest is on.
- **Map tooltips say how to travel.** Flight points, docks, portals, the game's quest and area icons, and the minimap end their tooltip with Shift-click to plan a journey here, or Alt-click if that is your key.
- The minimap's tooltip now ends with the Shift-click (or Alt-click) hint too: it was missing on every minimap blip.
- Nearby services lists Forever's own class and profession trainers, such as the Zephras Isle trainers, under Trainers (#1082).
- Journey: a route that has to search most of a continent on foot, such as Stormwind to central Feralas, settles about a quarter faster.
- Journey: short routes settle on their final plan sooner (#1080).
- **Shift-click shows a Waypoint UI marker again.** With Waypoint UI loaded, a journey hands it each turn from the start, even with no pin placed and with *Mark only where steps end* on. Clearing the journey clears the marker. Turn off Waypoint UI's own pathfinding to follow the journey's directions.
- Ships with ForeverCore 1.15.4, the same shared code as your other Forever addons, so they keep working together.

## [1.43.2] - 2026-11-18

### Changed

- Ships with the same shared code as your other Forever addons, so they keep working together.

### Fixed

- **No more stutters from route planning.** Working out a journey, its later stops, the Hearthstone and other-faction comparisons you see on hover, and the travel times under Nearby and Services no longer freeze the game for a moment. A journey you are following no longer hitches every few seconds either (#1023).
- **Smoother play while the teleport prompt is up.** The prompt that names a teleport item now updates only when that item's details arrive, not every time any addon looks up an item (#1029).

## [1.43.1] - 2026-11-18

<!-- forever-core-sync -->

- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.43.0] - 2026-11-18

<!-- discord-image: docs/screenshots/town_services.png -->

This release also carries every change from 1.42.0, which was not published on its own: profession trainer and weapon master icons, roads that stay connected, walks that stay off steep faces, and more. See the [full changelog](https://github.com/cjber/shortest-path-forever/blob/main/CHANGELOG.md#1420---2026-11-17).

### Changed

- **Faster routes from busy cities.** Long walking routes out of cities such as Stormwind appear sooner (#979).
- **Town service pins start off.** The map stays clear until you pick a level under *Town services* in the map's filter menu or in Settings > Map marks, and the pins then show only on zone and city maps, never on a continent or the world map. A level you had changed from capitals only is kept (#985).
- **Vendor pins start hidden, like repairs.** With town services on, the map shows trainers and services first; turn on food, ammunition, bags, reagents, books or weapons and armour under *Town services* in the map's filter menu, and a kind you turned on there stays on (#978).
- **The compass starts off.** Turn it on with *Show the compass* in Settings > Interface; a compass you had turned off stays off (#985).
- **Each kind of service has its own map icon.** Every town service pin wears the game's own map art, so profession trainers show their profession's mark (a hide for skinning, a spool for tailoring), and bags, books and weapon masters each have an icon of their own instead of a square item icon (#985).
- Ships with the same shared code as your other Forever addons, so they keep working together.
- **Updates are published on CurseForge and GitHub.** Wago publishing has ended, so install and update from CurseForge. (cjber/forever-core#649)

### Fixed

- **A journey to the Ruins of Lordaeron leaves the Undercity.** A spot picked on the map above the city now ends on that surface, so the route takes a lift and walks across the ruins instead of wandering the city's corridors to the floor underneath it. Thanks to treadpool for the report (#923).
- **Weapons and armour vendors no longer wear the transmogrifier's purple banner.** They now show the minimap's armoury shield, so the two are easy to tell apart (#978).
- **The journey list holds still while you travel.** Finishing a step no longer lays the list out a second time a few seconds later, and choosing a new destination keeps the route you were on in grey, under the spinner, until the new one is found, so the list no longer shrinks to one line and grows back and the sections below it stay where they are (cjber/forever-core#795).
- **With ForeverCore turned off, Shortest Path says so when you try it.** `/path` and its entry in the addon compartment now repeat the line asking you to turn ForeverCore back on in the AddOns list, instead of doing nothing or raising a Lua error. Thanks to Hex_512 and klessky92_ for the reports. (#996)
- **A TomTom turned off for this character alone counts as off.** Shortest Path now answers waypoints in its place, as it does when TomTom is off for every character. (#996)

## [1.42.0] - 2026-11-17

<!-- discord-image: docs/screenshots/services_roles.png -->

- **Recognise profession trainers and find weapon masters.** Each profession uses its own icon in Nearby services and on the map. Weapon masters have their own service filter. Thanks to user_u3k9hweaatfhnjs0 for the ideas (#952).
- **Follow roads keeps its route across tile borders.** Road connections remain available where a shorter off-road connection would otherwise pull the route away from the road (#892).
- **Settings are easier to scan.** Section headings group related controls on the Guidance, Interface and Map marks pages.
- **Tracker menus** put journey actions before the shared Tracker controls, keep Clear journey last, and offer Show on map on departure titles.
- **Point straight to the destination** turns the game's own navigation marker towards the destination again, as before 1.36.0, instead of adding a second arrow on screen. Thanks to Drusangus on CurseForge.
- **Guidance settings keep gamepad navigation working.** Walking the settings list no longer taints the shared controller bindings (#943).
- **The Hearthstone tooltip only says a journey uses it when that journey includes a bind teleport.** Its time saving no longer appears on journeys that leave it unused (#960).
- **Standing still with a journey drawn does less work.** Unchanged directions and map views no longer rebuild each poll, and following a stationary party member keeps its position checks spaced apart (#784).
- **The Hearthstone button stays off the world map while Use Hearthstone is off.** Thanks to user_g496wu46adiwjuc5 for the report (#951).
- **Faint and narrow roads stay connected.** Follow roads now weighs each cell by its painted road coverage, keeping partial-alpha roads in the route and drawn line (refs #893).
- **Walks stay off steep faces they cannot climb.** Walking routes in Westfall and the Barrens no longer climb a ridge whose only way up lies outside the next few yards (#950; refs #897), thanks to emmiehbun and VolomonBeddarm for the reports.
- **The minimap button is gone.** Open Shortest Path Forever with /path, from the game's settings or from the AddOn compartment.
- Ships with the same shared code as your other Forever addons, so they keep working together.

### For addon authors

- **Journey and guidance places carry height in API 2.4.** `Journey().goal`, each leg's `from` and `to`, `Guidance().point` and each guidance waypoint include optional `z`, world height in yards, when the planner holds it. Companion addons can follow the same floor where surfaces stack. Thanks to catubba for the request (#959).

## [1.41.0] - 2026-11-16

<!-- discord-image: docs/screenshots/services_filters.png -->

- **Nearby services can show only your professions.** *Only my professions* hides profession trainers and the vendor rows whose goods supply a profession your character has not learned, on the world map and in the Nearby services tab. A vendor is judged row by row by what it sells there, so a food seller that also stocks a cooking reagent keeps its Food row, and a general vendor with nothing for a profession stays. Thanks to zhega for the idea (#914).
- **Dugi Guides can finish loading.** The Dugi follower no longer interrupts Dugi's module-loading coroutine, and installs no Dugi hooks while *Follow Dugi guides* is off (#689).
- **Town services appear soon after you log in.** The Nearby services list and the service pins on the world map no longer wait for a journey to finish planning after a login or reload, which could keep them empty for about a minute (#925).
- **Nearby services load sooner after an update.** Reading town services from QuestieDB now continues while your journey is being planned, so the first read no longer waits for the planner to finish (#929).
- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.40.0] - 2026-11-16

<!-- forever-core-sync -->

<!-- discord-image: docs/screenshots/cast_prompt.png -->

- This is the last update published on Wago. Future updates come from CurseForge only. If you installed this addon through Wago or the WowUp Wago source, install it from CurseForge to keep getting updates; your settings stay.

- **The Hearthstone and class teleports have their own switches.** *Use hearth and teleports* in Guidance is now *Use class teleports*, for a mage's city teleports and Teleport: Moonglade, beside *Use Hearthstone*, which also covers a shaman's Astral Recall. A new *Minimum teleport saving* keeps class teleports, and their Runes of Teleportation, for trips where they save at least that long, as *Minimum Hearthstone saving* already does for the Hearthstone. If you had turned the old switch off, both stay off, and turning either switch plans the journey you are on again. Thanks to embiem for the change (PR #775) and to InfamousMunky for the Hearthstone switch it sits beside (cjber/adventure-guide-forever#707).

### For addon authors

- **Walk costs and the walking data are public in API 2.3.** `EstimateWalks()` searches the walking maps for another addon's own route under the addon's frame budget, pausing in combat and stopping when cancelled; each cost is walking yards, or `false` when there is no way there with what this character knows. `NavVersion()` names the data those costs were measured against, so a caller can drop cached costs when it changes. Thanks to Chulf58 for the request (#913).
- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.39.0] - 2026-11-16

<!-- discord-image: docs/screenshots/stops.png -->

- **Plan a journey with several stops.** Open *Journey stops* from the map tracking menu or `/path stops`, add map waypoints, then let the addon choose each next stop by estimated travel time or arrange your own order. Pause, resume or stop the journey while keeping your list. Thanks to user_lsqt69ps7bgb5p7e for the request (#846).

- **Choose how strongly journeys prefer roads.** The road detour slider sets the extra cost of walking off-road. Its default keeps the usual preference, and 0% removes it. Thanks to Enel3008 for the idea (#848).

- **Walk a farming tour through GatherMate2's recorded locations.** Open *Farming tour* from the map tracking menu or `/path farm`, choose herb or ore types in your current zone, then start, pause or stop the circuit. These are recorded locations, so a node may be absent or unreachable. Thanks to user_lsqt69ps7bgb5p7e for the request (#847).

- **Choose each service pin from Nearby services.** Every service row has its own map checkbox, so hiding one profession leaves the others visible. The world map filter uses the same choices. Thanks to cotijelucie for the request (#866).

- **Choose whether journeys use water walking.** Turn off *Use Water Walking and Levitate* in Guidance to plan with ordinary swimming costs, even when you know a water-walking spell. Routes can still cross water. Thanks to azure463 for the request (#878).

- **Walking away from a boat dock keeps the journey recoverable.** Until you board, guidance stays on the departure dock and recalculates the walk back when you move away. Thanks to AsimRamay for the report (#764).

- **Routes no longer use the removed Stormwind to Dalaran portal.** The Dalaran to Stormwind portal remains available to Alliance characters. Thanks to nookie909 for the report (#684).

- **Turning off the direction arrow also stops its navigation marker.** A queued update can no longer put the game's waypoint back after guidance clears it. Thanks to Zerhathos for the report (#881).

- **A journey can walk to a new flight master when flying from there is quicker.** When the nearest flight master on the way is one the character has not discovered, and flying from that point would arrive sooner than walking the whole way, the route now walks there first, learns the flight point, and then flies from it. Every landing and connecting flight still uses only flight points already known. Thanks to Crypa7 for the idea (#868).

- **The destination pin's step line follows the journey.** Under the pin's distance, the line now names the step you are on for the whole journey to one place, instead of keeping the first leg's wording until you arrive. Thanks to jakerist (#875).

- **The Nearby services tab can be hidden.** *Show the Nearby services tab* under Map marks takes the tab out of the world map's quest log when another addon needs that space. It is on by default, and `/spfnear` and the tracking menu still open the services with the tab off. Asked on CurseForge by cobalt_44, Xeteskian and DaFrozenMage (#767).

- **Choose the key that plans a journey from a map click.** *Key to plan a journey* in Guidance offers Shift or Alt, with Shift by default. Choose Alt and that one key plans a journey everywhere, Questie icons included, so Shift-click stays free for Questie's untrack. Asked on CurseForge by Zhiroc (#882).

- **Journeys avoid lifts with opposing-faction landing guards.** Horde-guarded approaches are left out of Alliance journeys by default. A lift already being ridden can still reach its next stop. Thanks to a player for the report (#911).

- **Nearby transport pins avoid work between samples.** Minimap boats and portals keep following movement without a callback on every frame. Polling stops while the minimap is hidden or combat is active (#784).

- **Follow roads keeps the road at either end of a walk.** Shortcuts from your position or into your destination now respect the road route and the surface you stand on (#891).

- **Turning off the direction arrow hides its cast prompt too.** Turning it back on restores the current item or spell without interrupting cast guidance. Thanks to Zerhathos for the report (#881).

- **Short walks through Ironforge keep nearby doorways.** Walking from the Hall of Explorers to Tinker Town uses the connecting corridor instead of looping through the Military Ward. Thanks to cmartin303 for the report (#910).

- **Find transmogrifiers in Nearby services.** Search for transmog to plan a journey to a transmogrifier, and show or hide their world map pins with their own checkbox. Thanks to kaelr1 for the idea (#909).

- **The arrow can point straight to your destination.** Turn on *Point straight to the destination* to use a direct bearing and straight-line distance, independently of map marks. Destinations on another map lead to the current travel step. Journey time still follows the route. Thanks to Drusangus for the idea (#904).

- **Manual destinations stay selected when RestedXP advances.** A guide update during a flight or after landing keeps your active manual destination. *Resume guide* hands control back. Thanks to ubrider for the report (#905).

- **Later stops keep their corrected floor.** When a guide updates a stop's height without moving its map marker, the journeys into and out of that stop are planned again for the new floor (#903).

- **Companion addons can read guidance.** API version 2, minor 1 adds copied next points, active-leg waypoints and guidance subscription notices. Thanks to nimri82 of RestedXP-Navigator for the request (#777).

- **Dugi Guides can lead the journey.** Turn on *Follow Dugi guides* in Guidance to travel to the guide's current step without TomTom or a bridge addon. Dugi's own arrow stays visible. Thanks to ghuff07 for the request (#689).

- **NPC arrows keep following the right creature.** A live creature GUID can include an instance field that the old parser discarded, so an arrow could follow a different NPC with the same entry number. The arrow now matches the complete live identity and drops the arrow when that identity no longer matches (#771).

- **Long journeys can stay inside a fixed tracker height.** Set *Journey tracker height* under Interface to keep the Journey section compact; longer journeys scroll inside it while the shared tracker column keeps its width and placement (#887).

- **Walks start on the floor you are standing on.** Where floors stack, such as the ground under Stormwind or the hall above the Undercity's city, a journey started from whichever surface at your spot walked cheapest, so it could set off on a floor you were not on and run beneath the city. It now reads how far you are from the NPCs standing around you with the game's own range checks, and starts only on the surfaces within that height. Where nothing around you can be measured it starts exactly as it did before. The idea comes from BV Addon Suite - Routing, which works out the player's height the same way. Thanks to jixxor for the Stormwind report (#737, #602).

- **The destination pin can be made smaller.** *Destination pin size* in Guidance, directly under *Show a pin over the destination*, scales the world map's journey goal pin from 50% to 100%. The pin keeps its shape and its point stays on the destination at every size, and 100% is how it always drew (#778).

- **The Hearthstone can be kept out of a journey without opening settings.** Right-click the Journey header in the tracker and untick *Use Hearthstone*, or click the innkeeper button at your bind point on the world map. Both flip the same saved switch, replan the journey, and leave your class teleports on offer. The button greys out while the Hearthstone is saved and its tooltip says how much time the Hearthstone saves (cjber/adventure-guide-forever#707).

- Ships with the same shared code as your other Forever addons, so they keep working together.

### For addon authors

- **Journey API 2.2 includes leg endpoints.** `Journey()` returns copied `from` and `to` map points when the client can place them. `Subscribe` reports replans, and `ResumeRestedXP()` resumes a paused guide outside combat (#782, #786).

## [1.38.0] - 2026-11-15

<!-- discord-image: docs/screenshots/stops.png -->

- **Plan a journey with several stops.** Open *Journey stops* from the map tracking menu or `/path stops`, add map waypoints, then let the addon choose each next stop by estimated travel time or arrange your own order. Pause, resume or stop the journey while keeping your list. Thanks to user_lsqt69ps7bgb5p7e for the request (#846).

- **Choose how strongly journeys prefer roads.** The road detour slider sets the extra cost of walking off-road. Its default keeps the usual preference, and 0% removes it. Thanks to Enel3008 for the idea (#848).

- **Walk a farming tour through GatherMate2's recorded locations.** Open *Farming tour* from the map tracking menu or `/path farm`, choose herb or ore types in your current zone, then start, pause or stop the circuit. These are recorded locations, so a node may be absent or unreachable. Thanks to user_lsqt69ps7bgb5p7e for the request (#847).

- **Choose each service pin from Nearby services.** Every service row has its own map checkbox, so hiding one profession leaves the others visible. The world map filter uses the same choices. Thanks to cotijelucie for the request (#866).

- **Choose whether journeys use water walking.** Turn off *Use Water Walking and Levitate* in Guidance to plan with ordinary swimming costs, even when you know a water-walking spell. Routes can still cross water. Thanks to azure463 for the request (#878).

- **Walking away from a boat dock keeps the journey recoverable.** Until you board, guidance stays on the departure dock and recalculates the walk back when you move away. Thanks to AsimRamay for the report (#764).
- **Routes no longer use the removed Stormwind to Dalaran portal.** The Dalaran to Stormwind portal remains available to Alliance characters. Thanks to nookie909 for the report (#684).
- **Turning off the direction arrow also stops its navigation marker.** A queued update can no longer put the game's waypoint back after guidance clears it. Thanks to Zerhathos for the report (#881).
- **A journey can walk to a new flight master when flying from there is quicker.** When the nearest flight master on the way is one the character has not discovered, and flying from that point would arrive sooner than walking the whole way, the route now walks there first, learns the flight point, and then flies from it. Every landing and connecting flight still uses only flight points already known. Thanks to Crypa7 for the idea (#868).
- **The destination pin's step line follows the journey.** Under the pin's distance, the line now names the step you are on for the whole journey to one place, instead of keeping the first leg's wording until you arrive. Thanks to jakerist (#875).
- **The Nearby services tab can be hidden.** *Show the Nearby services tab* under Map marks takes the tab out of the world map's quest log when another addon needs that space. It is on by default, and `/spfnear` and the tracking menu still open the services with the tab off. Asked on CurseForge by cobalt_44, Xeteskian and DaFrozenMage (#767).
- **Choose the key that plans a journey from a map click.** *Key to plan a journey* in Guidance offers Shift or Alt, with Shift by default. Choose Alt and that one key plans a journey everywhere, Questie icons included, so Shift-click stays free for Questie's untrack. Asked on CurseForge by Zhiroc (#882).
- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.37.1] - 2026-11-14

<!-- discord-image: docs/screenshots/stops.png -->

- **Hovering a quest stop shows the quest's area.** The game's "..." pin showed a quest's blue area when you hovered it, and a journey stop that marks the same quest replaced that pin with nothing to hover. Hovering the stop now shows the area of the quest it marks, hand-in stops included, and the area goes again when the pointer leaves or the journey ends (#859).
- **A Horde zeppelin's timetable follows the latest game build.** One zeppelin now waits a full minute at its dock instead of half a minute, and the boarding countdown on its journey step counts to the new departure.

## [1.37.0] - 2026-11-14

<!-- discord-image: docs/screenshots/stops.png -->

- **Routes no longer climb hills the game will not let you climb.** The walking maps now use your own movement limits: a slope is walkable up to 50 degrees, a step reaches 2 yards, and ground from 50 to just over 61 degrees can be walked down but never up. A route over a face that would slide you back down now goes around it, and a walk still drops off a ledge where the game lets you. Walking speed is the same uphill, downhill and on the flat, so no route is charged extra for a slope (#639).
- **One pointer leads, round every bend, with only step ends marked.** With *Mark only where steps end* on, the game's own on-screen marker no longer appears, so Shortest Path's arrow alone leads you round each bend while the map marks where each step ends. The centre of the arrow now shows the next step's number in the same gold marker the compass uses, or, when the step has no number, a gold ring with a diamond inside, instead of a pin whose point looked like a second arrow. Thanks to esc_return on Discord (#817).
- **The game's own quest markers can stay on the map.** A journey hides the game's markers for the quests its stops cover, so each stop shows once, but a quest can often be finished in another place too. Turn *Hide game quest markers* off under Map marks, or in the world map's filter menu, and every one of the game's markers and quest areas stays beside your journey's pins. It is on by default, so nothing changes unless you turn it off. Thanks to MrOxiMoron for the request (#871).
- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.36.0] - 2026-11-13

<!-- discord-image: docs/screenshots/town_services_zoom.png -->

- **Fewer market stalls on the map, and every NPC apart at full zoom.** Nearby services of the same kind now share that service's icon, so three leatherworking trainers become one leatherworking pin with all three in its tooltip. A market stall appears only where different kinds of service share a spot, and only when their pins truly overlap, so there are fewer of them. Zooming right in splits every NPC into its own icon, spreading those standing in the same doorway so each can be hovered and clicked, and a pin follows each zoom step back onto its own NPC. A wandering NPC shows one pin per map rather than one at every spawn along its route. A flight master no longer gets a second pin beside its flight point, since the flight point's own pin already stands for that NPC, so the Town services filter no longer offers a Flight master switch. Weapons and armour vendors wear the game's tunic mark instead of the plain gold coin that read as a bare dot. Thanks to Lůca [Luutsa] on Discord for the idea (#812, #816).
- **The arrow follows the walk even when only step ends are marked.** With *Mark only where steps end* on, the screen arrow now points at each bend of the walk while the map still marks only where each step ends, and the distance under it counts the whole walk rather than a straight line. Thanks to esc_return on Discord (#817).
- **Kaliel's Tracker players find the journey entry in its quest menu.** Shortest Path Forever now loads after Kaliel's Tracker when it is installed, so its quest menu entry is added to that tracker's menus.
- **Russian players no longer see an empty box between parts of a tracker line.** The Russian client's font has no middle dot, so the tracker now separates those parts with a bullet, spaced as before. Reported by XaksFlaX on GitHub (#838).

## [1.35.2] - 2026-11-13

- **Guidance no longer blinks off and on when another addon points at the destination your journey already has.** When TomTom's arrow, or a guide, took the objective the journey was already going to under its own name, Shortest Path started the journey over: the arrow, the tracker and the game's own map pin dropped away and came back while the same way was searched again. The journey now stays exactly as it is and only changes hands. The game's map pin also stays put for a moment when the game cannot say which map you are on, instead of vanishing and coming back. Thanks to kindguydev on Discord and user_sggieekz05hc7uxt on CurseForge for the reports (#693, #826).

### For addon authors

- `NavigateRoute` and `Navigate` hand a journey over when the only stop they send is the place the journey already goes to: the new owner's `CurrentStop` answers and the previous owner's `Ended` reads `"replaced"`, while the stop, progress, arrow and drawn route stay exactly as they are. A route with several stops still replaces the journey.

## [1.35.1] - 2026-11-13

- **Battlemaster pins can be hidden.** *Town services* in the world map's filter menu now has a *Battlemaster* checkbox, beside the switches for the other services, so you can keep battlemasters off the map and leave the rest (#833).
- **Horde walks stay out of Southshore.** A journey from Dun Garok to a quest west of Southshore was routed through the town, past its guards, because a hostile town counted only the ground within 150 yards of its flight master, and Southshore's town hall and most of its guards stand further west than that. A town's ground is now the ground the game itself names the town, so the walk goes round all of it. Thanks to Nivlemoth_Nathrezim on CurseForge for the report (#719).

## [1.35.0] - 2026-11-13

<!-- discord-image: docs/screenshots/compass.png -->

- **The compass is easier to see.** Its ticks are thicker and longer, the direction letters are larger and sit further below their ticks, and the straight-ahead mark is a solid gold bar. Thanks to user_rnkfwc696ynt7c0k on CurseForge (#807).
- **Controller players can route to a focused quest or map pin.** *Route to the focused quest* in Guidance starts a journey when you super-track a quest or place the game's own map pin, so a controller needs no Shift-click. Quests a guide addon focuses are left alone while that guide's journey is leading. The three journey bindings under Key Bindings > AddOns, Travel to my map pin, Travel to my tracked quest and Clear journey, also take a gamepad button. Asked on CurseForge by cwebbx and lone_viking1921 (#687).
- **Hovering a map pin on the minimap no longer gives a Lua error.** Where the game keeps the pin's name from addons, the pin shows the game's own tooltip. Thanks to user_10oietw0rdrgk4le and ubrider on CurseForge for the report (#824).
- **Battlemasters and portal trainers join Nearby services.** The list now finds the closest battlemaster on your side, and mages also get a portal trainer row beside their class trainer. Each row plans the journey and shows the time, as the other services do. The class trainer row stays your own class, so a mage sees the mage trainer and a warrior the warrior trainer. Asked on CurseForge by Wraith12 (#688).

## [1.34.3] - 2026-11-12

<!-- forever-core-sync -->

- Two more players are on the Thanks page: hervad and caghanpekin-prog reported the short hitches during play, which stopped when travel stats stopped being shared with your guild and group. Thanks to hervad and caghanpekin-prog on GitHub for the reports (#759, #772).
- A journey left running no longer re-plans itself every five seconds. The boats and zeppelins a journey waits for were worked out again every five seconds even when nothing about them had changed. Now a journey works out its waits once and plans again only when a departure it counts on leaves without you, so a journey left running in the background costs next to nothing.
- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.34.2] - 2026-11-12

- **The arrow and the tracker no longer flash while a guide moves between objectives.** The route line, arrow and tracker stay put while the next objective's route is found, and selecting a quest in another addon no longer takes the arrow away. Thanks to Blast22 and user_sggieekz05hc7uxt on CurseForge and kindguydev on Discord (#693).
- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.34.1] - 2026-11-12

- **Journeys no longer stop without a route.** Now and then planning a journey stopped with "attempt to yield across metamethod/C-call boundary" and left you with no route, usually with the world map open. It now finishes and the journey gets its route. Thanks to user_efwsfml273dlvfm5 on CurseForge for the report. (#803)

## [1.34.0] - 2026-11-12

<!-- discord-image: docs/screenshots/town_services.png -->

- **Town services wear their own icons.** The pins no longer use a town or city mark: each one shows the same icon the game's minimap tracking menu gives that service, such as the repairer's anvil, the banker's money bags or the baker's bread and milk. A group of nearby services wears a market stall rather than any one service's icon, and its tooltip lists the group's services; zooming in splits the group into one pin per NPC. Click a pin to plan a journey to that NPC, and its tooltip says so. The pins now show only on zone and city maps, never on a continent or the world map. Under *Town services* in the map's filter menu you can now hide any kind of service you never use; repairers start hidden. Thanks to sdtom and Bervath for the reports (#794).
- **Your travel stats stay on your computer.** Shortest Path no longer shares journey and travel stats with your guild or group, and the leaderboard tab is gone with the rest of Forever Leaderboards. This also stops the short hitch every 10 seconds some players saw with sharing on. Departure times are no longer swapped with other players either, and timetables come from your own sightings, kept across sessions and characters on your account. Your own journey, distance and transport totals stay as they were.
- **The quest list's More options works with a controller.** On the gamepad interface, pressing Y on a quest in the quest log's list opened nothing, because the *Plan journey* entry this addon adds to that menu had tainted it and the game's gamepad focus then refused to run. The game's quest menus are now left to the game while the gamepad interface is on, as the map and minimap menus already were, and our entries return with mouse and keyboard. Reported on CurseForge by vladsnz (#788).
- **Quest pins stop blinking at journey stops.** The game's quest pin at a stop the route already marks no longer shows for a frame every time your quest log changes, so the world map stays steady while a journey is drawn.
- **Standing still costs less.** The destination pin, the Guidelime step and the map's own checks now skip their work when nothing has changed, and following a party member reads their position once a second instead of every frame, so ordinary play leaves more time for the game.
- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.33.1] - 2026-11-12

<!-- forever-core-sync -->

- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.33.0] - 2026-11-11

<!-- discord-image: docs/screenshots/darkshore.png -->

- **Town services show on the world map.** The trainers, vendors, bankers, flight masters and innkeepers the Nearby services list knows now stand where they do on the map. Zoomed out their pins share one town icon whose tooltip lists the town's services, and zooming in splits them into a pin each with the client's own icon. *Town services on the world map* in Map marks shows only the capitals (the default), the capitals and the services worth a detour, every town, or none. Thanks to cotijelucie for the idea (#739).
- **The route line can stop at the leg you are walking.** A new switch beside the world map line, "Line to later stops", leaves out the faded legs after the current stop, so a guide with many flight paths no longer covers the map in green lines. Your stop pins, the current leg and the guidance stay, and the switch is on by default. Asked on CurseForge by user_s0vubavdmaczleed46125 (#741).
- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.32.0] - 2026-11-11

<!-- discord-image: docs/screenshots/services.png -->

- **Dungeons and raids join Nearby services.** The Nearby services list has a section for every dungeon and raid door on your continent, ordered by travel time, with the instance's name over its zone. A row plans a journey to that door, which ends when you go in, the same journey a quest inside the dungeon gets. A door on the other continent is left out. Asked on CurseForge by Wraith12 (#688).
- **The objective lines under the arrow can be turned off.** The arrow has listed the stop's live objectives under its label since 1.27.0, and there was no way to hide them. *Objectives under the arrow* in Interface now clears them while leaving the distance or time label in place, and the pin shown when you reach a stop keeps its own lines. Asked on CurseForge by CptShooter (#691).
- **Journeys can count as arrived from further away, and clear the pin they were set from.** *Arrival distance* in Guidance (15 yards by default) sets how close you must get to a journey's final destination. On a multi-stop route, the stops before the last keep 15 yards. When the map pin you started from was that destination, it is cleared on arrival instead of left behind. Asked on CurseForge by Zwaffelmagic (#733).
- **The players who helped are on the Thanks page.** Settings, Forever addons, Thanks lists everyone whose report or idea shipped in Shortest Path Forever, ranked by how much they gave. (#722)
- **The map line no longer draws a swim across water the route walks around.** A walk planned along a beach or round a lake was sometimes drawn as one straight line across the water, even though the route and its time went the long way. The drawn line now only crosses water where the walk itself swam, so it costs no more time than the route it shows (#742).

## [1.31.1] - 2026-11-11

<!-- forever-core-sync -->

- Ships with the same shared code as your other Forever addons, so they keep working together.

## [1.31.0] - 2026-11-11

<!-- discord-image: docs/screenshots/stops.png -->

- **Walks follow what your character can actually climb and drop.** The walking maps are rebuilt from the game's own terrain with your character's limits: a step up of 2 yards, and ledges of up to 14.57 yards, the height where a fall starts to hurt, jumped down but never climbed. A walk now takes the short way down a ledge instead of going round to a ramp (#638).
- **Walks stay out of lake and sea beds.** Ground under deep water no longer counts as a path, so a walk swims across or goes round instead of running along the bottom.
- **Walks start and end where you stand.** Standing somewhere the walking map has no ground, such as a lift shaft or mid-jump, the walk now starts from the nearest ground rather than a floor far above or below you.
- **The gold quest area is gone, and quest areas stay the game's own blue.** Standing in a held stop's quest area used to recolour part of the minimap and draw a second, larger gold area over the game's blue one on the world map. A partial gold area read as a bug, so the addon now leaves quest areas exactly as the client draws them. The stop keeps its ring and line on the minimap, and the arrival pin and its objectives still appear while you are in the area (#735).

## [1.30.4] - 2026-11-11

- **Tells you which addon to update.** If another Forever addon you have installed is older than this one and stops it starting, the message now names that addon, so you know exactly what to update.

## [1.30.3] - 2026-11-11

- **Works again after updating.** Updating to the last version could leave the addon switched off in the game's AddOns list with "ForeverCore: missing", because the update did not bring Forever Core with it. Forever Core now comes inside this addon's download again, from CurseForge, Wago or GitHub alike, so updating is all it takes (cjber/shortest-path-forever#731).

### For addon authors

- **The tracker section is now built with ForeverCore's `TrackerSection`, `TrackerLine` and `UpdateText`, so the addon needs ForeverCore v1.3.2.** Its own line template stays because its leg marks need a private line pool. Nothing changes for players.

## [1.30.2] - 2026-11-11

- **A journey no longer stops with an "attempt to yield" error.** Now and then, planning a journey failed with "attempt to yield across metamethod/C-call boundary" and left you with no route. Every journey now plans to the end. Reported on CurseForge by tgkGate (#717).
- **Kaliel's Tracker's quest menu offers Plan journey.** With Kaliel's Tracker installed, right-clicking a quest in its tracker showed only its own menu, so *Plan journey* was missing. The entry now sits in that menu too, for tracked quests and the quest log alike, and plans the same journey as the game's own menu. Reported on CurseForge by IronmanBG (#718).

### For addon authors

- **`ForeverCore.APIKit.Addons()` now lists `ShortestPathForever`.** The API table is handed to Forever Core as it loads, on Forever Core 1.3.2 or later, so another addon can find this one's API, its `version` and its `minor` in the suite's own list instead of looking for the global. On an older Forever Core nothing is published and nothing changes. Nothing changes for players.

## [1.30.1] - 2026-11-11

- **Forever Core now installs alongside it.** Forever Core is on CurseForge, so the CurseForge app installs and updates it with this addon instead of the addon carrying its own copy. On Wago, install Forever Core from its own page.

## [1.30.0] - 2026-11-11

<!-- discord-image: docs/screenshots/services.png -->

- **Your own professions' trainers come first.** In Nearby services, the trainers for the professions you have now sit right under your class trainer, your primary professions before First Aid, Fishing and Cooking. A line separates them from the other professions, which are now listed by name.
- **Journeys to mobs and NPCs in caves and mines end inside.** Questie knows only where a mob is on the map, not how high, so a journey to the miners of Azurelode Mine ended on the hill above them. Alt-clicking a Questie icon or choosing a Nearby services row now goes to the floor that NPC or quest object stands on, for the original world's spawns.

## [1.29.0] - 2026-11-10

<!-- discord-image: docs/screenshots/minimap.png -->

- **Only your current quest's area on the minimap changes colour.** Standing in a stop's quest area used to turn every tracked quest's area on the minimap gold. The other areas now stay blue, and the stop keeps its ring and route line on the minimap so you can still see where you're going (#680).
- **Less work at login after an update.** Nearby services now looks up map locations only for the vendors, trainers and services it lists, not for every creature in the game, which halves the time that first read takes (#582).

### For addon authors

- **`ShortestPathForever.API` now has `minor = 3` and can read any journey, pause and resume it, skip a leg, and read the travel statistics.** `Journey()` returns the owner, goal, remaining legs and time left of whoever's journey guides; `Pause(owner)`, `Resume(owner)` and `SkipLeg(owner, index?)` act only for the journey's owner; and `Stats()` and `Leaderboard(limit)` publish the travel records in the shared statistics shape. `Subscribe` gains the `leg` change for a leg that moved on without the goal changing. Nothing changes for players.

## [1.28.0] - 2026-11-10

- **Needs Forever Core.** The shared tracker column, bug report and leaderboards now come from one Forever Core addon, which comes in the same download, so every Forever addon's tracker scale, lock and position stay in step. Your tracker settings carry over.

### For addon authors

- **`ShortestPathForever.API` now has `minor = 2` and follows the shared ForeverCore API shape.** `Subscribe` comes from `ForeverCore.APIKit`, so its callbacks keep the five change names and still arrive once on the next frame; `CurrentStop` and `Ended` return `nil, reason` (`"loading"` or `"none"`) instead of plain `nil`; `Estimate` and `EstimateDetail` also return `"loading"` while the addon builds its data; and `RenameStop`, the stop fields `npc` and `handins`, and the `"vendor"` stop kind are now documented in `docs/api.md`. Nothing changes for players.

<!-- discord-image: docs/screenshots/tracker.png -->

## [1.27.0] - 2026-11-10

<!-- discord-image: docs/screenshots/arrival.png -->

- **The arrow and the arrival pin show what a stop's quests ask of you.** Only Adventure Guide's stops had objective lines, and only once you stood in their area; every other guide showed a title alone, so a Zygor pin could say "Turn in 'The Escape'" with nothing under it. The arrow now lists the stop's live objectives under its label while you travel and the pin lists them on arrival, a finished objective is marked the way the game marks it, and a quest with nothing left to do reads as ready to turn in. Guidelime, RestedXP and Zygor now name the quests their steps stand for, Questie and every other TomTom caller name the quest they pass, and a turn-in or pick-up step says so. Reported on Discord by Kragmars (#660).
- **Nearby services read QuestieDB once Questie is ready, and keep the result.** The list was built the moment the addon loaded, before Questie had applied its corrections, so a vendor could be in the wrong place or missing from its group until the next login. It is now read once Questie reports ready, and what was read is kept under the version of QuestieDB it came from, so a later login fills the list without reading every item and every NPC again.
- **A QuestieDB that cannot be read says so in the list.** A database missing a table Nearby needs threw an error at login, and again from the world map's or the minimap's tracking menu each time it opened. The list now says it could not read QuestieDB, with the one line it already had for that, and opening the menu again neither throws nor reads the database again.
- **Distances in metres match the game's own numbers.** The *Distances in metres* setting used to convert the game's yards to real metres, so its numbers were about 9% shorter than a spell's range or the distance the game's German, French and other metric-language clients show. It now only changes the unit word: the numbers stay the game's own yards, and the tracker, arrow, compass and pin agree with everything else the game puts on screen. Reported on Discord (#668).

## [1.26.1] - 2026-11-10

- **The direction arrow can show the journey's time left, or the time and the distance together.** Its label follows a new *Arrow label* choice in Interface: *Distance* as before, *Time left*, or *Both*. Both reads like the tracker's Journey header ("2:32 · 450 yd") from the same countdown, so the two never disagree, and while a journey is still being planned the distance stands alone. Asked on the Guidelime Discord, where Guidelime's own arrow offers the same choices (#651).

## [1.26.0] - 2026-11-10

<!-- discord-image: docs/screenshots/floors.png -->

- **A stop above or below the ground shows which.** A guide's stop at the top of a tower used to look just like one on the ground, so the pin said "34 yd" while you stood underneath with no hint to climb. Where floors stack, such as the Sentinel Hill tower or the Undercity under the ruins, a stop now wears the map's own up or down arrow at the pin's upper right, and its tooltip adds "Above ground level" or "Below ground level" under the place. A spot with one floor never wears an arrow, and a pin marking several stops shows one only when they agree (#648, #649).

## [1.25.2] - 2026-11-10

- **With the map filter menu, Shortest Path no longer causes a blocked-action error.** Opening the world map's filter menu, or picking a service from it, could make the game refuse one of its own actions and blame Shortest Path Forever. The menu now behaves as the game's own does, and on the gamepad interface Shortest Path leaves that menu to the game (#645).
- **Guidelime steps in the tracker read as words, not guide codes.** A step such as "Journey to [A Forever] Outside Hall Of Thanes at [TAR264943] [QA96394]" showed the raw line Guidelime parses for itself. The tracker now names a step from its parsed parts, the same words Guidelime prints: the guide's own text, and the quest, item or target names it gives, falling back to the game's quest title where the guide leaves the name out (#650).

## [1.25.1] - 2026-11-10

- **A quest whose only map pin is its start still gets a journey.** Some quests start and end with one NPC and have no objective area, such as Dragonmaw Shinbones (1846), so the client reports only that start pin. Planning a journey from the quest log did nothing; it now goes to the pin the client names, and a quest with no pin or waypoint at all still says it has no location. Reported on GitHub by Aldericdevir (#629).
- **Walks keep out of a hostile town where the walk begins or ends.** The cost of a hostile town or a zone far above your level was weighed only between map tiles, so a walk that started or ended within the same tile could still cut straight through one. The tile's own search now charges the same cost, so the walk goes round the town, and the time shown is still the walk's real length (#637).

## [1.25.0] - 2026-11-10

<!-- discord-image: docs/screenshots/arrival.png -->

- **The arrow becomes a pin when you reach a stop's area.** Adventure Guide's area stops used to hide the direction arrow and compass on arrival. The arrow now turns into Shortest Path's gold pin, the same one on your destination, with the stop's title and objective lines beneath it, while the compass tints quietly instead of glowing. It goes back to the arrow when you leave the area or the stop changes. The pin is on by default; turn *Show a pin when you reach a stop* off under Guidance to hide guidance on arrival as before. Reported on CurseForge by sampconrad (#627).
- **The walking line can be turned off on the world map or the minimap.** Two switches beside *Walking route colour* in Settings > Map marks let you hide the route line on either surface while the arrow, destination pin and tracker still guide you, and the other surface keeps its line. Reported on CurseForge by Gaafah (#576).

## [1.24.10] - 2026-11-10

- **The destination pin points the way you are going.** The pin over your goal was drawn on the wrong side: facing a destination put it below the middle of the screen and a destination behind you put it above, and a goal to your left showed on your right. It was rotated a full half turn against the arrow, which had it right. The pin now rises over the goal as you face it, slides to the side it is on and drops below and fades as you turn your back on it. Reported by Grayburn (#624).

## [1.24.9] - 2026-11-10

- **Nearby services find the arrows, shot, food and drink for your level.** A row went to the nearest NPC selling anything of the kind, so a level 25 hunter in Orgrimmar was sent to the weapon vendor, who sells only Rough and Sharp Arrows, past the bow merchant with Razor Arrows. Arrows, shot, food and drink now go to the nearest vendor with the best goods you can use, from among those up to about a minute's run farther than the nearest seller, so a rare top-tier vendor across the continent is never chosen for the row. The row names what you will buy and shows it as its icon: hover the icon for the item's own tooltip, or Shift-click it to link the item. While you search, the icon is the first item that matched. A search for an item or an NPC still finds exactly that.
- **Better goods farther away.** When a better arrow, shot, food or drink for your level is sold elsewhere on your continent, a one-line row under the group names it and its zone, with the client's green upgrade arrow on its icon and its own travel time, so you can weigh the trip against the vendor nearby. Click it to go there; hover it for who sells it, or hover its icon for the item's tooltip. The world map's and the minimap's tracking menus offer the same trip under the group. Arrows show only with a bow or crossbow equipped, shot only with a gun, and drink only for a character with mana.
- **Trinkets no longer count as drink.** Worn items that restore mana every 5 seconds, such as the Darkspear Voodoo Seal, Enriched Seal and Atiesh, were in the Drink group, so a Drink row could send you to a reputation quartermaster. Only goods you eat or drink count now.
- **Journeys start on the floor you are on.** The game does not say how high you stand, so a walk from where you were started on the cheapest surface around you: in the Undercity that was often the Ruins of Lordaeron overhead, or a walkway above the canal, and the route led you as if you were up there. Shortest Path now follows your floor as you move, keeping only the surfaces the walking map can reach from where you were, and starts the walk on it once one floor is left, usually within a few dozen yards of walking. Until then, standing still where floors overlap or just after a hearth or a lift, it walks from the cheapest surface as before. The floor is followed during a journey, and indoors whenever you move, so a journey planned in the Undercity after a short walk there starts in the city.
- **A spot picked on the Undercity's map is in the city.** The map gives no height, so a journey there ended on the cheapest surface at that spot: under the throne hall that was the Ruins of Lordaeron overhead, and the route led you across the ruins instead of down into the city. A spot picked on the Undercity's map, by Shift-click, `/way` or a quest, now ends on the city's floor, and crossing the hall above it no longer counts as arriving. The Tirisfal Glades map still names the surface.

## [1.24.8] - 2026-11-09

- **Routing from the world map works with a controller.** Shift-clicking the world map to start a route and then closing the map with the controller could get a controller action blocked by the game. The route now waits until the map has closed before it sets your waypoint. Reported by joaocjesus (#581).

- **Walks inside Stormwind follow its streets.** Routes could still cut under the city across ground about 35 yards below the streets that no one can reach. The walking map now keeps only ground connected to a flight master, dock, lift, portal or teleport, so that hidden ground is gone, along with other unreachable ground such as sealed mountain tops. Reported on Discord by jixxor. (#602)

## [1.24.7] - 2026-11-09

- **Flight points you have not discovered are no longer marked as known.** Opening a flight master stored every point on its map, including ones your character has never visited, so routes could fly through them. Only the flight points you can actually use are kept now, and the next flight master you open clears the ones added before. Reported on CurseForge by user_ey1r2bwls2pf3sht32372 and on Discord by pachonaso (#593).

## [1.24.6] - 2026-11-09

- **Opening a flight master's map takes unknown flights off your journey at once.** The map already dropped flight points it did not list, but the journey kept its planned flight to one of them, so a route could still say "Fly to Booty Bay" with the flight map open and no Booty Bay on it. The journey now plans again the moment the list changes, without that flight. Reported on Discord by pachonaso (#588).

## [1.24.5] - 2026-11-09

- **The minimap route no longer covers your character arrow.** Its breadcrumbs now begin outside the arrow at the middle of the minimap, so the arrow still shows which way you face while the route leads on ahead. Reported on CurseForge by user_afgy8z90v9fxemb0 (#583).

## [1.24.4] - 2026-11-09

- **The switch that keeps a journey out of the objective tracker is easier to find.** It moved from Interface to Guidance and is now called *Show journey steps in the objective tracker*. Off, the journey still guides with its arrow, destination pin, map line and minimap route, and the tracker shows only the departures their own switch allows. Your choice carries over. Thanks to _spada on Discord for the question (#563).

- **Known flight points are never wiped.** Updating Shortest Path no longer clears the flight points a character has learned, and opening a flight master corrects the list for that continent: points the map leaves out there are dropped while points on other continents stay (#570).

## [1.24.3] - 2026-11-09

- **A journey starts even when the client withholds the player's position.** Journey, the world map line, the minimap route and the arrow read the player's place from the client's own map position when `UnitPosition` hands addons secret values instead. A journey from Stormwind to Ironforge now plans and draws the walk from the Deeprun Tram to the quest givers, and the tracker lists its steps, instead of leaving no route and only Adventure Guide's own estimate line (#553).
- **Only flight points the character really has are learned.** Opening a flight master still stored every node the map's new query returned, and this client reports undiscovered nodes as reachable, so a level 16 character could be routed through Light's Hope or Booty Bay. Learning now walks the flight master's own list (`NumTaxiNodes`, `TaxiNodeGetType` and `TaxiNodeName`), which the stock frame draws and only the character's points fill; an empty list learns nothing. The known list starts again from empty so wrongly learned points are dropped, and `/path debug` records the list and each node's type and name to confirm it (#555).
- **Zone changes and reloads no longer teach flight points.** A flight point's status can change with no flight master open, and Shortest Path read the flight list then too; it now learns only while a flight master's map is open. Thanks to Exo_NA, user_ey1r2bwls2pf3sht32372 and legortiz on CurseForge for the reports (#555).

## [1.24.2] - 2026-11-09

- **The journey says when it knows none of your flight points.** Since 1.23.1 the known list starts empty and fills only when you open a flight master, so until then every journey walks, even when a flight would be far quicker. When a flight would make the journey quicker on Eastern Kingdoms or Kalimdor and Shortest Path knows none of your flight points there, the journey now shows a slowly pulsing red line asking you to open a flight master's map once to sync them. It goes as soon as one is known. When the journey is set, chat says the same once in red, unless *Remind me about new flight masters* is off, and `/path report` lists how many it knows on each. Thanks to aryaxo for the request (#539).
- **The note that an undiscovered flight point would shorten a walk shows every time.** When a journey proved the walk it was already showing, it kept the walk without the finding that a flight would be quicker, so the grey note under the journey appeared on only some walks. It now shows on every walk it applies to (#539).
- **Zooming the map with a journey on it is lighter.** The route redraws ten times a second while the map zooms and lays out only the dots near the view, so a long walk over OpenMap's stitched map no longer works through thousands of off-screen breadcrumbs (#529).
- **Right-clicking a stop on the world map clears the journey on the first try.** While you moved with the map open, the route redrew every half second and every replan, and each redraw rebuilt the stops' buttons, so the one under the pointer lost its hover and a right-click landing then went unheard. The top half of the goal pin also never took a click. The buttons now stay put unless what they show changes, and a click counts anywhere the pin lights up. Fixed by MacieGx (#542).
- **A journey only flies between flight points you know.** The planner checked that you knew the flight point you left from but not the one you landed at, so a journey could fly you to a flight master you had never spoken to. Both ends must now be known; a flight point you have not learned is walked to instead. Reported by chris-chrysos (#537).

## [1.24.1] - 2026-11-09

- **Zooming the map with a journey on it is lighter.** The route redraws ten times a second while the map zooms and lays out only the dots near the view, so a long walk over OpenMap's stitched map no longer works through thousands of off-screen breadcrumbs (#529).
- **Right-clicking a stop on the world map clears the journey on the first try.** While you moved with the map open, the route redrew every half second and every replan, and each redraw rebuilt the stops' buttons, so the one under the pointer lost its hover and a right-click landing then went unheard. The top half of the goal pin also never took a click. The buttons now stay put unless what they show changes, and a click counts anywhere the pin lights up. Fixed by MacieGx (#542).
- **A journey only flies between flight points you know.** The planner checked that you knew the flight point you left from but not the one you landed at, so a journey could fly you to a flight master you had never spoken to. Both ends must now be known; a flight point you have not learned is walked to instead. Reported by chris-chrysos (#537).

## [1.24.0] - 2026-11-09

- **Walks can follow the roads.** Turn on *Follow roads* in the settings and walked legs keep to roads and paved streets wherever that adds less than half again to the walk, read from the roads painted on the game's own terrain. The time shown is the real time of the road walk. Roads painted with a zone's plain dirt, such as Westfall's, are not known yet (#498).
- **The Journey tracker reads like the rest of the column.** Each step now leads with the game's own mark for how you get there, by foot, flight, boat, zeppelin, lift, tram or portal, the place name in the tracker's gold and the time in its grey. The goal's pin heads the section and the step numbers and dashes are gone, so the way ahead reads at a glance instead of counting steps (#514).
- **Nearby services has its own tab in the world map's quest log.** Open the map and pick the bags tab beside Quests to see vendors grouped by what they sell (arrows, bullets, food, drink, bags, trade supplies, reagents, weapons and armour), trainers by profession, and the inn, bank, auction house, flight master, stable and repairs. Each row names the nearest NPC and the travel time, and clicking it starts the journey. The search box finds a group, an NPC, or an item by name, so typing Simple Wood shows who sells it. Food and drink come from what each item restores, and profession trainers from the spells they teach, so a vendor is never filed by its title. `/spfnear` and the tracking menu's Open Nearby services entry open the tab, and the menu still lists every group. With Adventure Guide installed, both tabs sit under one Quests tab and one panel shows at a time (#430).
- **The NPC you are walking to is marked on screen.** On a journey from Nearby services, bouncing arrows sit either side of that NPC's nameplate, and stay after you arrive until you walk away. Friendly nameplates must be on; Settings > Guidance > Arrows on the NPC's nameplate turns them off (#487).

## [1.23.4] - 2026-11-09

- **Adventure Guide's quest focus no longer leaves two markers.** Walking into the area of the step you are on makes Adventure Guide select that quest, which used to take the game's navigation marker away from Shortest Path: the quest's marker and the guide's arrow then led at once. The waypoint Shortest Path tracks now stays the marker, and only your own quest click takes navigation back. (#531)
- **The Forever Leaderboards period menu works with a gamepad.** With the gamepad interface on, a press on it steps through this week or all time, for your guild and group or for players you've met, instead of opening a game menu that later had the client block `SetPreferredGamepadInteractTarget()` (cjber/forever-core#267).

## [1.23.3] - 2026-11-08

- **Long journeys to another continent appear again.** When a bind point's walks finished being searched after the route was already chosen, that late answer hit an error and the journey was never shown. A search that has finished now ignores answers that arrive after it (#516).
- **The Forever addons page opens with a gamepad.** With the gamepad interface on, the Forever addons settings page can be entered from the Options list (cjber/tweaks-forever#382).

## [1.23.2] - 2026-11-08

- **`/way reset all` ends the journey without TomTom.** Shortest Path's own `/way` now reads TomTom's reset forms. `all` ends the journey, `away`, `<zone>` and `not <zone>` end the one the last `/way` line started, and a bare `reset` shows how to use it. Before, every reset printed the coordinate usage line and left the journey running (#159).

## [1.23.1] - 2026-11-08

- **Journeys no longer fly to flight points the character has not discovered.** The flight master's map only drew the points this character can actually see, but Shortest Path learned every node the map's query returned, so a level 16 character could be routed through flights it had never unlocked. It now learns a point only when the map draws it, and the known list starts again from empty, relearning at the next flight master (#512).

## [1.23.0] - 2026-11-08

- **The tracker can have a background.** Right-click any section's title in the Forever tracker and pick *Tracker background*: Off, or the game's tooltip fill at 25, 50, 75 or 100%, so quest text stays readable over bright ground. The choice is shared by every Forever addon in the column (cjber/forever-core#246).
- **Guidelime guides can lead the journey too.** With *Follow Guidelime guides* on, the guide's current step plans the journey and moves it on as the guide advances; Guidelime's own arrow steps aside while Shortest Path draws one, and returns when ours is off. *Resume guide* takes the current step back after another journey. Thanks to deathmvp1 on CurseForge for the request (#506).
- **The guide arrow and the compass let clicks through again.** Both took the mouse even with "Move the arrow" and "Move the compass" off, so a click near them could drag them away. They now take it only while being moved. (#509)

- **The gold quest area on the minimap replaces the game's blue one instead of circling it.** Standing in a held stop's quest area recoloured the minimap's edge ring, which draws around the whole map, so a larger gold outline appeared around the client's blue area. The area itself now wears the gold, and the edge ring is left alone, so the gold area sits at the client's own shape and scale instead of becoming a second, larger outline (#504).
- **Shortest Path's goal pin is its own everywhere, gold and bronze.** A journey's goal now wears a teardrop pin of Shortest Path's own on the world map, the minimap, the compass, the arrow, the on-screen destination pin and the super-track marker on its flight points, so it no longer looks like the waypoint you dropped yourself. While Guide is off the same pin turns bronze, as the game's untracked waypoint does, and a waypoint you place by hand keeps the game's diamond. The pin and its bronze twin are original art, generated from `tools/pin_source` (#432).

## [1.22.55] - 2026-11-08

- **The report keeps errors from earlier sessions.** An error Shortest Path caught before the last `/reload`, a blocked action or a Lua warning was forgotten when the client reloaded, so it could not be copied into a report once it was gone. The report now lists them under their own heading, with when each was first and last seen and the version, build and locale it happened on, and keeps the 50 most recent. It also carries Shortest Path's recent log lines, the steps that led up to a bug, and `/forever debug` turns on detailed lines for the session (cjber/forever-core#204, cjber/forever-core#206).
- **The controller keeps working after the world map and its filter menu.** Opening either could leave the game's interact action blocked, and the client could freeze. Shortest Path now lets the game finish closing the map before it takes its own hover and tooltip down, so the controller's actions stay the game's (#158).
- **A stop tooltip keeps each stop's details with it.** When one pin marks two stops of the same quest, each stop now shows its own count and action with its own quest and chapter lines directly under it, shared lines appear once, the time and distance sit on the title line, and a single-leg trip no longer repeats the step it walks to (#492).

## [1.22.54] - 2026-11-08

- **A route says when an unknown flight point would shorten it.** The planner only knows the flight points your client has reported, so a fresh install can walk a leg it would otherwise fly. When a flight from an undiscovered point would arrive sooner, the tracker now says so and asks you to visit a flight master instead of silently choosing the run. A known flight point still wins: from Stormwind with Booty Bay known, the journey flies to Booty Bay and takes the boat rather than running the whole way. Thanks to user_io8a88ev0j1zfewx on CurseForge for the report (#465).
- **Shortest Path keeps a journey's stops clear of the game's quest pins without hooking the map's code.** It no longer hooks the world map's quest data provider: it walks the map's own quest pins, refreshed from the events the quest provider uses and when the map opens or changes (#486).
- **A journey stop where you hand a quest in keeps the game's quest icon off it.** The game's own pin for a quest handed in at a stop now steps aside like the pins for a stop's objective areas, and every hidden pin stays hidden after the map refreshes its quest pins (#483, #484).
- **Later stops fade as far as their lines.** With several stops, every stop past the one being guided to now dims to the same 40 percent as the line that leads to it, so the way ahead recedes as one. Hovering a later stop brings its icon and its own leg back to full strength, and they fade again when the pointer leaves (#475).
- **The stop tooltip reads at a glance.** A stop's count now sits on a short title line of its own, what to do there is the first line under it in white, and the quest, chapter and next lines stay in the normal colour above a blank line and the right-click hint. A long Adventure Guide stop no longer wraps its title over three lines (#476).
- **The in-world navigation marker wears Shortest Path's gold pin.** While a journey is guided, the game's floating marker over the destination now shows the addon's own pin at the arrow's size instead of the client's waypoint icon, so the marker reads as part of the journey. A quest, a corpse or your own waypoint keeps the client's icon, and clearing the journey restores it (#474).

## [1.22.53] - 2026-11-08

- **Shortest Path's settings no longer write the client's bare `Text` name.** The shared Forever addons page and the minimap Journey button were built from Blizzard templates under unnamed frames, so their labels landed on bare globals such as `Text`, written on the way to every settings page, Combat Text included. Both are named now, so every name they write is this addon's. This removes one way Shortest Path could carry taint into the Combat Text compare error. Thanks to Speaker1264 for the report (cjber/shortest-path-forever#457).

- **A tracked quest now gets its route from the journey key binding.** A quest shown in the objective tracker is watched, not necessarily super-tracked, so Travel to my tracked quest could answer "no quest is tracked" and the minimap stayed empty. The binding now falls back to the tracker's quest list, the right-click Plan journey entry also recognises a replacement tracker's block by its own menu owner, and a journey that cannot be planned says why. Thanks to TeeRKee for the report (cjber/shortest-path-forever#466).

- **Every clickable icon answers the pointer.** The world map's docks, portals, flight points and journey stops and the minimap's transport pins now wear the stock highlight under the cursor and the stock pushed look while the mouse button is held, so it is clear what can be clicked and that the click landed. Only the art moves: each pin keeps its size, anchor and hit area. (#469).

- **A journey's quest stops no longer appear twice on the world map.** While a journey draws a numbered stop for a quest, the game's own quest pin for that quest now steps aside, so each stop reads once instead of showing our number beside the game's dark circle or question mark. Quests no stop marks keep their pins, and every pin comes back when its stop is passed, the journey ends, or journey drawing is turned off. Pins are hidden one by one, leaving the questPOI setting and the quest data provider untouched (#472).

## [1.22.52] - 2026-11-08

- **RestedXP's arrow can stay while Shortest Path still follows the guide.** One checkbox used to do everything: plan journeys to RestedXP guide targets, follow them, and hide the guide's own arrow so ours was the only one. A new **Hide RestedXP's arrow** setting in Settings > Guidance owns the takeover alone. Turn it off and the guide's arrow, text and clicks stay as RestedXP drew them while journeys and routing are unchanged; it defaults to on, so existing profiles behave exactly as before (#464).

## [1.22.51] - 2026-11-08

- **The quest log keeps Plan journey when another tracker replaces the game's.** The right-click entry was resolved through the game's own tracker chain, so with a tracker replacement that wraps the quest header the entry silently vanished and there was no way to start a journey from a tracked quest. The block is now recognised wherever it sits under the objective tracker, the quest id is read from the header or the block, and the map's quest log title accepts both spellings the client uses. A quest with no located objective still adds nothing (#459).

## [1.22.50] - 2026-11-08

- **A RestedXP guide keeps its arrow when Shortest Path's arrow is switched off.** While a RestedXP step drove a journey, the addon hid the guide's own arrow so the two would not stack, but Shortest Path only draws its arrow while the arrow setting is on. With that setting off both arrows were hidden and the screen carried no arrow at all. The guide's arrow now stays whenever Shortest Path is not drawing one (#458).

## [1.22.49] - 2026-11-07

- **Bends handed to Waypoint UI land on the route again.** While Waypoint UI is tracking a navigation of its own, Shortest Path hands each bend over to it, but it passed map fractions (0.42) where Waypoint UI expects percent (42). Every handed-over bend therefore sat in the zone map's top-left corner and the journey drew no bends on the map. The handover now sends percent, so the bend shows where it belongs (#454).

## [1.22.48] - 2026-11-07

- **Gold numbered markers for stops and turns.** The world map's stops wear the addon's own gold numbered markers up to 25, with later stops on the font, and the compass shows the next turn as 1 and the one after as 2 instead of the game's tracking diamond. The goal pin leaves the compass while a turn stands between you and it, so 1 is always the thing to aim for. The stop you are travelling to stays brightest while later stops dim.
- **The compass and arrow dim when the next turn is behind you.** When the bend you are heading for is more than 120 degrees off your facing, every compass marker and the distance under it, and the arrow window, fade to about 40 percent until you turn back. The marker for the turn after hides while you are facing away, so the two never stack at the edge.

## [1.22.47] - 2026-11-07

- **No blocked-action error from the tracker in combat.** Clicking the Shortest Path header, or *Show on map* in its menu, during a fight no longer raises an `ADDON_ACTION_BLOCKED` error for `OpenWorldMap()`: the game only lets you open the world map yourself in combat, so the addon says to open it, as it already does with a gamepad (#444).

## [1.22.46] - 2026-11-07

- **Shortest Path's own gold pin marks the goal.** The world map, the minimap, the compass, the arrow and the on-screen destination pin show the addon's own gold pin instead of the game's waypoint pin, so the goal no longer looks like a waypoint you placed yourself.
- **The Forever Leaderboards tab wears a game icon.** The Shortest Path tab now uses the game's own spyglass instead of the addon's logo, so it sits beside the other tabs as if it came with the window (cjber/forever-core#180).
- **A locked tracker stays quiet until you hover it.** With *Lock the tracker* on, the Forever column's grip no longer shows the long "tracker is locked" sentence all the time, where it overlapped whatever sat below and ran off screen at an edge. The grip stays blank until the pointer is over it, and the sentence is in its tooltip. Thanks to MrFIXlT for the request (cjber/forever-core#193).

## [1.22.45] - 2026-11-07
- **A locked tracker stays quiet until you hover it.** With *Lock the tracker* on, the Forever column's grip no longer shows the long "tracker is locked" sentence all the time, where it overlapped whatever sat below and ran off screen at an edge. The grip stays blank until the pointer is over it, and the sentence is in its tooltip. Thanks to MrFIXlT for the request (cjber/forever-core#193).

## [1.22.44] - 2026-11-07
- **Leaderboards show full names.** The Forever Leaderboards rows and tooltips show a player's first name and surname, such as "Dirtyjoke Lovetties", instead of one run-together word or the first name alone. (cjber/forever-core#179)

## [1.22.43] - 2026-11-07
- **The Forever Leaderboards window opens.** `/flb` and `/forever` no longer raise a Lua error on first open: the list's rows now have a fixed height (cjber/forever-core#174).

## [1.22.42] - 2026-11-07
- **The completed-journeys leaderboard is part of the shared Forever Leaderboards window.** `/path leaderboard` opens that window on the Shortest Path tab, with this week's progress and all-time totals from guild and group members who report theirs. The window also shows your overall place across every installed Forever addon, and the unit tooltip shows a player's place. Sharing is on unless you turn it off with the window's Share my progress box or the checkbox in **Travel journal**. Reported totals are player-reported and not verified.

## [1.22.41] - 2026-11-06
- **You appear once on leaderboards with a two-part name.** A Forever name like Hel Io no longer shows twice, once as you and once as a reported player with the same value.

## [1.22.40] - 2026-11-06
- **A dungeon name in `/way` goes to its entrance's zone.** `/way wail 50 50` answered "no zone called wail" because only zone names were searched. A name that matches only a dungeon or raid, such as Wailing Caverns, now plans the journey to the outdoor zone its entrance sits in, The Barrens, and a name that could be two dungeons names both instead of guessing.

## [1.22.39] - 2026-11-06

- **The walking route line can be another colour.** The line on the minimap and the world map has a colour choice in `/path` settings, with gold, white, cyan, green and magenta presets. Gold stays the default, so nothing changes unless you pick one. Thanks to Oxds on CurseForge for the idea.
- **Controller and keyboard players can bind the journey actions.** Key Bindings > AddOns now has Travel to my map pin, Travel to my tracked quest and Clear journey, so a controller button or a key reaches what used to need a Shift-click, through the same planning the map uses. Thanks to sean16981 for the idea.
- **The departures switch says what it hides.** The tracker option is now named Show boat, lift and tram departures in the tracker, and right-clicking the section header while departures show has a Hide departures entry that turns the same option off. Thanks to a player on CurseForge for the report.
- **A dock at a capital's gate pins to the zone it stands in.** The zeppelin to Stranglethorn Vale drew at the bottom of the Orgrimmar city map instead of the tower outside the gate, and the Stormwind boat dock had the same fault, because the client's capital maps sit beside their zones rather than inside them. A boat or zeppelin pin, and the map it opens from the tracker or its tooltip, now uses the zone the dock stands in, and appears on the capital map only where the point falls inside it, while the stop still reads as Orgrimmar or Stormwind City. Thanks to Stiandresius for the report.

## [1.22.38] - 2026-11-06

- **The world map's pins look like the client's own.** Portals wear the game's teleport marker instead of a Legion-era door, and the extra glow rings around hovered route ends, journey stops and super-tracked flight points are gone, leaving each pin with only the art the game gives it.

## [1.22.37] - 2026-11-06
- **The Hearthstone no longer wins a short walk.** Standing beside the inn you are bound to, a journey could still start with "Use Hearthstone" for a goal a few steps past it, because the hearth's cost counted only its cast. A teleport now also pays its loading screen, and a Hearthstone must save at least 20 seconds over walking before the journey suggests it, so short walks stay on foot and long trips still take the hearth.

## [1.22.36] - 2026-11-06
- **A cleaner zeppelin icon.** Zeppelin docks, route steps, the compass and the minimap now draw a bolder zeppelin with thick lines and a black outline, matching the boat icon beside it, so it stays readable at minimap size.

## [1.22.35] - 2026-11-06
- **The journey column steps aside for EQ Objective Tracker.** EQ Objective Tracker hides the game's quest tracker and draws its own list in that same slot, so its quests and the Forever sections drew over each other and neither could be read. The column now asks EQOT where its list is through EQOT's public API and re-places itself below, above or beside it after every redraw, and reads EQOT's own frame the same way when that API is not there. Turn EQOT off and the column goes back where it was.

## [1.22.34] - 2026-11-06
- **A zeppelin is drawn as a zeppelin, not a boat.** Zeppelin docks borrowed the game's boat icon on the world map, the compass and the minimap, so a tower sending you to Stranglethorn looked like a ferry. Zeppelins now have their own airship icon; boats keep the ferry one.
- **Every zeppelin tower stays hoverable as you zoom the map.** Zooming into Durotar and hovering the towers outside Orgrimmar could make one of their pins vanish, losing its tooltip and route highlight until the map was reopened. Re-clustering on a zoom now keeps every tower in that town addressable at every zoom level.

## [1.22.33] - 2026-11-05
- **A mage in your group can shorten a journey.** An opt-in Party mage portals setting adds "ask <mage> for a portal" to a capital city when that beats walking there, using the capital portals in the shipped mage teleport data. It only appears while another mage is in your party or raid, only for the capitals you tick, and only for your faction. It is off by default, and the hop disappears on the next plan when the mage leaves or you turn the setting off.

## [1.22.32] - 2026-11-05

- **The guided waypoint says where it leads.** Hovering the pin the game places at the end of the current step, on the minimap or the world map, now names the flight master, boat, portal or place the step reaches instead of the client's generic "Map Pin". When the step is only a hop, the journey's own destination sits under it. A pin you place yourself keeps the game's own tooltip.

- **A short trip can now change to a quicker way as you walk.** A followed route only gave way to one saving at least 30 seconds and a tenth of the time left, and nothing can save 30 seconds on a trip under half a minute, so a clearly better way found as you moved never took over. It now gives way for a saving of a tenth of the trip left or 30 seconds, whichever is the smaller, so short trips follow their best route without flip-flopping.

## [1.22.31] - 2026-11-05
- **Right-click the tracker header to attach, detach or lock it.** The section header in the quest tracker now opens a small menu with Attach to quest tracker and Lock the tracker, the same switches as in the settings, so moving the section no longer needs a trip to the options.
- **The gold step area shows even with the game's quest areas off.** Questie's Questie and pfQuest objective types hide the game's blue quest areas, and with them Shortest Path's gold area for the step you stand in. The world map now draws that gold area either way, and the minimap keeps the step's ring while the game's areas are hidden.

## [1.22.30] - 2026-11-05

- **One arrow on an Adventure Guide RestedXP guide.** While Adventure Guide Forever steers a RestedXP guide, RestedXP's own arrow stays hidden again and our compass and arrow point at the step Adventure Guide hands us, so you no longer see two arrows. Choosing RestedXP's own window in Adventure Guide leaves its arrow to RestedXP, and without Adventure Guide, turning off Follow RestedXP guides keeps its arrow.
- **A journey drops the Hearthstone once walking is quicker.** If you walked on instead of casting it, the journey kept "Use Hearthstone" as its first step, even a short walk from the goal in the town you are bound to. It now searches the walks again from where you are and switches to the walk as soon as it is faster, so the hearth and its cooldown stay unspent.
- **The Forever addons settings page ends with a Ko-fi link.** If the addons help you, its Copy link button shows the address, ready to paste into your browser. Nothing is locked behind it, and it shows nowhere else.

### For addon authors

- **Legacy TomTom floor waypoints reject invalid options safely.** `AddMFWaypoint` uses the same option check as `AddWaypoint`, so a non-table options value returns nil and keeps the current waypoint and journey instead of raising a Lua error.

## [1.22.29] - 2026-11-05

- **RestedXP's arrow shows again while Adventure Guide steers its guide.** With Adventure Guide Forever running a RestedXP guide, Shortest Path hid RestedXP's direction arrow and left only the game's small waypoint marker, so there was no arrow to follow. RestedXP's arrow now stays and points at the guide's current step, and our own screen arrow steps aside while it shows, so you see one arrow rather than two. With TomTom installed, its arrow still shows only for waypoints you or another addon set in it.
- **A dock or portal with many destinations scrolls its menu.** Clicking a hub on the world map lists 20 destinations at a time and scrolls the rest, so a long list stays on the screen.
- **Long specialty lists in Nearby services scroll.** Trainers and vendors by specialty show 20 rows at a time and scroll like the game's own long menus, instead of running off the bottom of the screen.
- **The settings page opens without an error.** Its title asked the game for a font Forever does not have, which logged a Lua error each time the page was built; it now uses the font the game's own settings pages title with.
- **A lift step lasts until you have ridden it.** A lift's top and bottom are the same spot on the map and the game does not say which floor you are on, so reaching the bottom of the Undercity, Thunder Bluff, Great Lift or Freewind Post lifts used to skip straight to the walk from the top. The lift step now stays, with its wait, until you step off after the ride.

## [1.22.28] - 2026-11-05

- **The objective tracker column stays still as you enter and leave combat.** All Objectives and your quests keep their place at the top, and the Forever sections always follow below them, so nothing swaps order, jumps or loses a line when a fight starts or ends.

## [1.22.27] - 2026-11-04

- **Transit and route data now name the 1.60.1.70790 build.** Routes, transports, taxi paths, portals, teleports and zone boxes are regenerated from the new Forever client build, and the InFlight stand-in follows its head. The regenerated data matches the previous build, so no journey changes.

## [1.22.26] - 2026-11-04

- **Picking a Nearby service no longer raises an error.** Choosing a service from the world map's filter menu, the minimap's tracking menu or `/spfnear` started the journey and then called a menu function the game does not have, so a Lua error followed every pick. The button now closes the menu the way the game's own buttons do. Our entries in those menus are also checked before they are added and report any error of their own instead of passing it into the game's menu code. If the world map filter menu still crashes the game when it opens, `/path menutest map`, `/path menutest nearby` or `/path menutest both` leaves our entries out after a `/reload`, and `/path menutest off` puts them back, so you can tell us which one it is (#161).

## [1.22.25] - 2026-11-04

- **Controller players no longer trip the client's gamepad block.** Under the gamepad interface, a context menu opened from the tracker header, a step line, a dock pin or a flight pin now says "This menu needs mouse and keyboard." instead of opening inside our own click handler, and the world map is no longer turned when it is already open. Both changes remove the synchronous path from this addon into the protected interact-target call that the client blocked, which also explains why other addons were being named alongside it.

- **Controller play no longer blocks the game's interact target.** With the gamepad interface on, the game takes every menu and window that opens into its controller focus straight away, and when Shortest Path opened one (a tracker or map pin menu, Nearby services, or turning an open map to a place) the game blocked `SetPreferredGamepadInteractTarget()` and blamed whichever addon touched it last. Under the gamepad interface those menus now say they need mouse and keyboard, and Show on map asks you to turn the map yourself. Nothing changes with mouse and keyboard. Thanks to TRDeadbeat, tallsmartman and the other CurseForge players for the reports.

## [1.22.24] - 2026-11-04

- **Water walking checks work reliably.** The check for a known water-walking spell used a compatibility function that only exists while the game's deprecation fallbacks are enabled. Without them, a journey raised a Lua error and never finished planning. It now asks the spellbook directly.

## [1.22.23] - 2026-11-04

- **Companion map layers avoid duplicate pins.** Visible OpenMap and Leatrix Maps pins replace matching background flight and transport pins. Active journey guidance stays visible, and layers without a companion equivalent remain available.

- **Travel data regenerated against the 1.60.1.70755 build.** The travel data set (taxi network, teleports, transports and zone adjacency) is rebuilt from the new Forever client build. The regenerated values match the previous build, so the routes and boat times you see do not move.

## [1.22.22] - 2026-11-04

- **Travel leaderboards keep your own row visible.** Guild and group totals are labelled player-reported, and approximate distance stays marked. New participation starts on, while saved recording and sharing opt-outs remain off. Disabling either cancels queued sends and hides cached peers while preserving personal history. Shared reports use the suite's bounded transport. Only travel records are cached.

- **Following TomTom shows one direction arrow.** While Shortest Path supplies directions, TomTom's arrow steps aside without stopping its waypoint queue. Its own settings take effect again when guidance pauses or ends.

### For addon authors

- `TravelStats().peers` retains its addon, player, metric and subject layout, but now contains only `spf` travel reports. Unused foreign-addon caches are removed.

## [1.22.21] - 2026-11-04

- **Screenshot art pins are recorded separately from map content.** The renderer keeps its UI art build independent of the generated map data build, and THIRD_PARTY.md names both pins.

## [1.22.20] - 2026-11-03

- **Alt-left-click plans journeys with TomTom installed.** TomTom keeps its right-click waypoint gesture, while Alt-left-click plans a journey over map icons. Saved TomTom settings no longer disable that gesture.

## [1.22.19] - 2026-11-03

- **The destination pin says what the step is, not only how far.** The in-world pin now carries one short line of the current step's wording under the distance, taken from the journey's current row and falling back to the journey title when no row is current, cut at a word so it fits the pin. It is reread only when the goal or the stop index changes, so the per-poll cost is unchanged, and the map pin's tooltip still carries the full text of every step. Asked for on the pin that shipped in 1.22.18.

- **Alt-clicking the world map no longer plans a journey and drops a TomTom waypoint at once.** TomTom's click-to-
  waypoint is on by default and reads the same press. While that option is on the click is left to TomTom, and a
  journey is planned from the quest menu, a pin or Shift-click as before.

## [1.22.18] - 2026-11-03

- **Follow a party member and the route keeps up with them.** `/path follow` (or `/path follow party2`) plans a journey to where that player is and replans it as they move, so the arrow, compass, tracker and map stay on them instead of on where they stood when you set off. The client only reports another player's position as a fraction of a zone map, so a refresh is due once a second and only after a visible move; the replan is handed to the next frame no walking search is using, which a bench over real Ashenvale and Darkshore data shows keeps it out of the frame the search was already spending. It ends when you are within 40 yards of them or they leave the group. Asked for by a player whose wife could use the direction, in the CurseForge comments.
- **A pin on screen over the journey's destination.** Settings > Guidance gains `Show a pin over the destination`: the game's own waypoint pin, held over where the journey ends, turning with you as you face it and fading when it is behind you, with the distance under it. It is off until you ask for it, only draws in the zone you are in, and stands down while Waypoint UI is navigating so the two never draw a pin over each other. That was the other half of the CurseForge request that shipped its Waypoint UI half in 1.22.5.

## [1.22.17] - 2026-11-03

- **The first journey after a login or `/reload` no longer stalls.** The planner threw away its transport topology on every reset, so each journey's first plan rebuilt it inside the click: 476 ms on the first journey after a reload against 5 ms on the second. The topology now survives a reset and is rebuilt only when one of its inputs changes, so the cold build is paid once a session rather than once a journey. Reported by JohnChrin, who measured it around `API.NavigateRoute` on v1.22.16.

## [1.22.16] - 2026-11-02

- **Every line now reads in all nine shipped languages.** The locale check found lines still shown in English: the flight-master and transport strings, and the phrases the report and shopping-list work added. All nine locale files cover `Locales/phrases.txt`, so no window falls back to English. `tools/typecheck.sh` runs the locale check with `--release` from now on, so an English line added without its translations fails the change that adds it.
- **Riding the Great Lift names it once.** The chat line after a ride read "synced the The Great Lift schedule from your ride."; the lift is now called the Great Lift everywhere the addon names it, its map labels included.

## [1.22.15] - 2026-10-30

- **THIRD_PARTY.md credits more of the players behind the addon.** Its Ideas and contributors table gains rows for players whose reports, ideas or fixes shipped but were not yet credited there. Thanks to Mouchoir and z1ck for what they reported, asked for and fixed.

## [1.22.14] - 2026-10-30

- **Taxi, portal, teleport, transport and zone data re-pinned to client build 1.60.1.70707.** Regenerating against this build produces no change to the bundled routes, so nothing a player sees changes.

## [1.22.13] - 2026-10-28

- **Taxi, portal, teleport, transport and zone data re-pinned to client build 1.60.1.70685.** Regenerating against this build produces no change to the bundled routes, so nothing a player sees changes.

## [1.22.12] - 2026-10-28

- **Taxi, portal, teleport, transport and zone data re-pinned to client build 1.60.1.70658.** The generators now read and record the newer Forever build from wago.tools, so flight paths, boat and zeppelin timings and portal discovery stay keyed to the build the client ships. Regenerating against this build produces no change to the bundled routes, so nothing a player sees changes.

## [1.22.11] - 2026-10-27

- **Taxi, portal, teleport and zone data regenerated for client build 1.60.1.70630.** The generators now read the newest Forever build from wago.tools' `wowf` product as well as `wow_classic_beta`, because wago lists newer builds under `wowf` and the pin check had been reading only the older product, so the daily refresh reported itself already current and skipped regeneration. Flight paths change with this build; walking costs and nav data are unchanged.

## [1.22.10] - 2026-10-26

- **The note after updating now names the ferry marker art.** 1.22.9 shipped with the previous release's note, so the one line printed after an update did not match what that version changed. This release corrects the sentence. No gameplay change.

## [1.22.9] - 2026-10-26

- **Airship and boat route markers now use the client's native ferry atlas art.** Their map appearance matches the game markers and removes the custom bundled airship image.

## [1.22.8] - 2026-10-26

- **A zone name in `/way` no longer has to be typed with its accent.** `/way` folds the name with Forever Core's one shared fold (`Core/Text.lua`, `ns.Text.Fold`) before it drops the spaces and punctuation, so "dun garok" reads as "Dûn Garok" and "dunmorogh" still reads as "Dun Morogh". Forever Core's settings-page chrome (`UI/SettingsPage.lua`) is vendored byte for byte for the shared-code drift gate; the addon keeps its own settings page.

## [1.22.7] - 2026-10-24

- The report keeps the same error details, now captured by Forever Core alongside the other shared report code.

## [1.22.6] - 2026-10-24

- **Report and issue text selects when focused.** Ctrl+C now copies the full report or issue link from either text box.

## [1.22.5] - 2026-10-23

- **With Waypoint UI installed, the two addons stop clearing each other's pin.** Waypoint UI drives the same native user waypoint Shortest Path borrows to steer, so whichever addon refreshed second erased the other's marker. When Waypoint UI is tracking a navigation, Shortest Path now leaves that marker to it and hands its destination over through Waypoint UI's own API, while the arrow, compass, tracker and map drawing keep guiding as before (#271).

## [1.22.4] - 2026-10-23

- **The travel journal is off until you ask for it.** *Record travel stats* and *Share travel stats with guild and groups* now both start off, so a fresh install records no distance, counts no journeys and sends nothing over the addon channels. Tick either box under *Settings*, *Travel journal* to start, and nothing you already recorded is lost (#269).

- **Focusing the read-only report or issue box selects its text without a Lua error.** Opening the copy box put the client's own `isUserInput` flag into `HighlightText`'s start argument, so it raised *bad argument #2 to '?' (outside of expected range -2147483648 to 2147483647)* and left the text unselected. The report window, the issue composer and the Forever addons link box now select the whole text the way the game asks (#269).

## [1.22.3] - 2026-10-23

- **Report a bug or request a feature from the game.** `/path issue` (also `/path bug` and `/path feature`) opens a composer: write what went wrong, pick Bug or Feature request, and the window hands you a ready-made GitHub issue link, selected so Ctrl+C and a paste opens the new issue with your words and the addon's system report already filled in. Copy report still puts the same text in your hands for Discord.

## [1.22.2] - 2026-10-23

- **The tracker hands Blizzard's objective frame back cleanly when you enter Edit Mode.** The route column now detaches instead of holding the native anchor, so dragging the objective tracker in Edit Mode no longer fights the addon, and leaving Edit Mode puts everything back where it was.

## [1.22.1] - 2026-10-23

- **Data checked against Forever 1.60.1.70532.** Routes, transports, flight points, portals, teleports and zones are unchanged apart from the bundled data's build pin.

## [1.22.0] - 2026-10-22

- **Every character keeps a travel journal.** While you walk, the addon samples your position on the same map and adds the distance to a running total for the character you are on, next to the journeys it completed and the transports, flights and portals it used. When you pass a milestone a line in chat says so. Recording is on by default: *Settings*, *Travel journal*, *Record travel stats* turns it off, and `/path stats` prints the totals for this character at any time.

- **Travel stats can be shared with your guild and groups, and the journal stays local when they are not.** *Share travel stats with guild and groups* is on by default: the addon sends and receives travel snapshots over the guild, party, raid and instance addon channels, and `/path leaderboard routes`, `distance`, `transports`, `flights` or `portals` lists your own record beside the figures other players report. Shared records are player-reported and not verified. Turn the option off to keep every record on this character only; nothing you already recorded is lost.

## [1.21.10] - 2026-10-22

- **A quest item in your bags clicks normally while the tracker is loaded.** Our tracker sections used to be handed to the game's own tracker manager when they were registered, which marked the bag item click path insecure, so a click on an item in your bags could be turned into a blocked action while the Forever column was up. Each addon now parents its own sections and never calls the native manager, so the click path stays secure. This is the same fix SkillUp Forever shipped in 0.18.12, now in the shared tracker host.

## [1.21.9] - 2026-10-21

- **A new flight master is hard to miss.** When a journey needs you to discover one, the tracker names it and the step, a raid warning and taskbar flash announce the plan, and the warning repeats as you approach. Turn off *Remind me about new flight masters* to keep the tracker note without the banners.

## [1.21.8] - 2026-10-21

- **The game's own All Objectives header stays where the game puts it.** The tracker column had been lifting that header out of the quest tracker and pinning it above the Forever rows, and the client re-anchors it on every tracker update, so the two fought: the header could stay on screen with nothing under it and leave a blank band above the first Forever row. Nothing of ours moves or shows that header any more: it keeps its own place inside the game's tracker, the column starts at the top of the slot with no reserved gap, and an empty column still hides itself. Thanks to team_Brigade on CurseForge.

## [1.21.7] - 2026-10-21

- **The tracker no longer errors out when another Forever addon adds its own section.** With SkillUp Forever loaded, the two addons' tracker sections are sorted together, and a section that carries no ordering of its own was compared against ones that do, so the layout pass died with `attempt to compare nil with number` on every refresh (297 times on the report). Sections that carry an order keep it, sections without one follow them in the order they were added, and the column draws every time. Thanks to Torpdotorgx and dryzee on CurseForge.

## [1.21.6] - 2026-10-21

- **The in-combat tracker keeps up with new objectives.** In combat the game's own tracker cannot be moved, so the Forever column fits itself into the height it was given when the fight began. A quest accepted or an objective completed mid-fight could then be cut off until combat ended, and a collapsed native header left an empty gap at the top of the column. The column now reserves header room only while the header is shown, grows to fit a section that gained lines, and keeps that taller height for the rest of the fight. Found in the suite's own review of the shared tracker host.

## [1.21.5] - 2026-10-20

- **Lock the tracker where you put it.** Detach the Forever column, drag it where you want it, then tick *Settings*, *Tracker*, *Lock the tracker*: the grip stops moving the column and hovering it says the tracker is locked instead of offering to move it. It is off by default, it only ever suppresses our own drag handler, so turning it on or off in combat cannot taint or move anything, and an existing character's settings gain the switch without losing their place. The grip and its lock also moved into their own file, which keeps the shared tracker host inside the project's file-size rule. Thanks to Alex21xx for the request.

## [1.21.4] - 2026-10-20

- **The guide's waypoint is set once.** While a RestedXP guide is followed, a rested-XP level-up could restart the journey on every guide update, re-setting the same waypoint and stuttering the game. The guide's target is now compared by map and position only, so jitter in its coordinates and a step renamed at the same spot no longer replan the journey: a renamed step updates its label in place. Thanks to Joster91 on CurseForge.

## [1.21.3] - 2026-10-20

- **Questie's quest tracker can be moved again.** With a Forever section in the tracker, Questie's quest list and the game's own quest tracker could no longer be dragged, and could vanish. A frame of ours sat between UIParent and Questie's list, and Questie's own drag code reads the list's corners and then clears its points mid-gesture, so a layout pass of ours landing in that window left it nothing to read. Nothing of ours is anchored to the list any more: it is watched through its own show, hide, drag-stop and size calls, the column holds its place while you drag or resize it, and it reflows once when you let go. Thanks to procque and Fareed on CurseForge, and to the Questie team for the report that named the cause in Questie/Questie#8076.

## [1.21.2] - 2026-10-19

- **The quest tracker is free to move when the journey section is hidden.** With Questie or Blizzard's tracker, an empty companion column releases its saved anchor and clears its old height. Thanks to Ragnarok11B for reporting the issue.

## [1.21.1] - 2026-10-19

- **Credit where it is due.** The OpenMap support in 1.21.0 came from a suggestion by user_uf9axk2x4gqtmfch on CurseForge, who also pointed at OpenMap's own API. Their name now carries the 1.21.0 note and the credits file.

## [1.21.0] - 2026-10-19

- **Works alongside OpenMap.** With OpenMap installed and its seamless world map on, Shortest Path's route now draws across the stitched world instead of stopping at the zone the map is on: the line and the stops carry on into the neighbouring zones as you pan and zoom, and the addon's pins are lifted above OpenMap's map art so they stay visible. Nothing changes without OpenMap, or on its dungeon and battleground maps. Thanks to user_uf9axk2x4gqtmfch on CurseForge for the idea, and for pointing at OpenMap's API.
## [1.20.1] - 2026-10-19

- **Alliance Skyborne can route through the Dalaran portal to Stormwind and back.** Horde Skyborne have no equivalent Dalaran portal. Thanks to saikoso for reporting the missing route.

## [1.20.0] - 2026-10-18

- **Hazards change the path, not the time.** Walks still go round places you'd rather avoid, but their times now show the travel time along that route. Short walks of 200 yards or less beside a dock or flight master stay direct.
- **Walks stay out of trouble.** A walk goes round zones whose lowest level is 4 or more above yours, and plans again when you level up (Ding! by Yendi gave me the idea). It also goes round the other faction's towns and capitals. The zones and towns you start and end in are never avoided. The tracker says when a walk goes round a zone, has to cross one, or passes a hostile town: *Hostile town: Crossroads*. *Avoid zones far above my level* in Guidance turns off the zone part. The towns idea came from Polestar.
- **Gamepad interface: the world map is only read.** Shortest Path's docks, portals, flight points, route and stops are now drawn on frames of its own over the map, so the game's map no longer holds any of the addon's pins or data. With the gamepad interface on, the map walks its own pins from secure code every frame, and an addon's pins in that walk are the likeliest cause of the blocked `SetPreferredGamepadInteractTarget()` error some controller players reported. Every pin works as before: tooltips, clicks, Shift-click to plan a journey, right-click to zoom out, the size settings, and a flight point you click on a zone map becomes the one you track. Under the gamepad interface, a pin under the map cursor shows its tooltip. Thanks to TRDeadbeat, tallsmartman and the CurseForge players who reported it, and to Polestar for the idea.
- **Works alongside Polestar.** With Polestar installed, Shortest Path's TomTom stand-in, `/way` and *Follow TomTom's arrow* always work, whichever addon loads first, and a waypoint is never planned by both. Polestar's own stand-in no longer counts as TomTom, so *Let guides set TomTom waypoints* can be turned on at any time, and turned off again gives Polestar's back if Polestar had it. When Polestar follows TomTom's arrow and hands its target to Shortest Path, that waypoint isn't followed a second time, and the copy of Polestar's own target it puts in TomTom (or in the stand-in) is left to Polestar.
- **More players credited.** THIRD_PARTY.md now thanks GenericP for asking to plan to a spot under a Questie icon (Alt-click, 1.14.0) and for TomTom waypoints to start journeys, and Sol_Deus for reporting the controller error with TomTom and Scrap. CurseForge players are now listed by the name CurseForge shows, such as team_Brigade and Testvonfarkle.

### For addon authors

- **`ForeverMapMarkers`.** The pins aren't the map's own any more, so `WorldMapFrame:EnumeratePinsByTemplate` no longer finds them. `ForeverMapMarkers.ShortestPathForever(WorldMapFrame)` returns the shown docks, portals, flight points and stops as `{x, y, kind}` map fractions on the map being viewed (docs/api.md).
- **`/way` is claimed as Shortest Path loads**, while TomTom isn't installed and no addon has it, rather than at login. An addon that claims `/way` at login while it's free finds it taken; TomTom, or an addon that takes `/way` without looking, still keeps it. The API meanings other addons rely on (`NavigateRoute` stops, `CurrentStop`, `Active`, `Ended`, `Cancel` and `Subscribe`) are now pinned by `tests/api_contract_spec.lua`.

## [1.19.2] - 2026-10-17

- **The tracker sections now move clear of Questie's quest list.** With Questie's tracker on, its list was drawn over the Journey and the other Forever sections. The shared column now sits below Questie's list, or above or beside it when there isn't room, and follows it when it moves, grows or hides; your quest tracker keeps its own place. A detached column you haven't moved yet starts beside Questie's list. Thanks to deathmvp1 for the report and berserkerlxl for finding the cause.

## [1.19.1] - 2026-10-17

- **Data checked against Forever 1.60.1.70450.** The travel data is unchanged apart from its build pin.

## [1.19.0] - 2026-10-16

- **In your language.** Shortest Path Forever is now in German, French, Spanish (Spain and Latin America), Brazilian Portuguese, Russian, Korean and Chinese (simplified and traditional): every language the WoW: Forever client offers besides English. It's machine translated, using the game's own words for flight masters, Hearthstones, the tracker and the rest, so corrections are welcome through the [translation issue form](https://github.com/cjber/shortest-path-forever/issues/new?template=translation.yml). Eight French lines are Brainc3ll's, from his Legacy Forever translation. Outside the Chinese clients, distances follow the game, which shows yards as metres; *Distances in metres* switches to real metres.
- **Reagent vendors in your language.** Nearby services finds reagent vendors whether QuestieDB names them in English or in your language.

## [1.18.0] - 2026-10-16

- **Adventure Guide's suggestions in the quest menus.** With Adventure Guide Forever on (its next release, which adds the suggestions to its API) and *Shift-click to plan journeys* on, right-click a quest in the tracker or the quest log: under *Plan journey*, *Adventure Guide suggests* lists up to three of its suggestions as `[level] title`. Choosing one starts it as Adventure Guide's own Start does. Nothing shows while it has none.
- **A Forever addons page in the settings.** *Forever addons*, under Shortest Path Forever in the AddOns settings, lists my five WoW: Forever addons with what each does and whether you have it: on, installed but turned off, or not installed. *Copy link* shows the addon's CurseForge address to copy into your browser.
- **A quiet word about my other addons, only where it helps.** With Adventure Guide Forever not installed, the quest menus show a grey *Suggest quests for my level: Adventure Guide Forever* under *Plan journey*, and once a session a journey you planned yourself that arrives with nothing more planned leaves a grey "What next?" line in the tracker for two minutes. With Legacy Forever not installed, hovering the pin of a journey that ends at a dungeon or raid door says in grey that Legacy Forever shows the challenges it counts toward. Clicking the menu entry or the tracker line shows the address to copy, with *Don't suggest this again*. Nothing shows for an addon you have, even switched off. Untick *Suggest my other Forever addons* on the Forever addons page (it's on by default) and none show.
- **Credits.** The README names the players who reported bugs or asked for features, and Polestar, which inspired some features; THIRD_PARTY.md has the full list.

### For addon authors

- **The shared `UI/ForeverFamily.lua` (VERSION 3)** is the same file in all five Forever addons. Each copy sets `ns.Family` to `ForeverFamily.For(ns.L)` (or `ns.FamilyL`, for an addon whose L isn't keyed by English phrases), a view whose `ShowLink` and `CreatePanel` read in that addon's own L, and in English where it has no entry. The link window has one global name, `ForeverFamilyLink`, kept on the module as `ForeverFamily.window`. A call that names no L reads in the L of the copy in use, and `ADDONS[i].line` is the English line and its key in each addon's L. From VERSION 3 on, a newer copy takes over the global, puts the older copy's window away, and serves `ShowLink` and `Once` for addons still holding the older copy's view.

## [1.17.0] - 2026-10-16

- **Data checked against Forever 1.60.1.70425.** Two Skyborne air routes changed course in this build. The Alliance skyship between Dalaran and Valanaar now takes about 5 seconds longer per round trip, and the Horde zeppelin between Thunder Bluff and Zephras Isle a fraction of a second less, so their departure times follow the new paths. Flight points, flight times, lifts, portals and teleports are unchanged.
- **Journeys to a dungeon go to its door.** A quest objective, a map click or a guide's stop inside a dungeon or raid used to have no way there, because there's no walking map inside. From outside, the journey now goes to the instance's entrance, called "Enter Deadmines" unless the stop has its own name. The stop counts as reached when you go in, and a guide's next stop inside starts from there. Inside the dungeon nothing changes.
- **Move the tracker from its own menu.** Right-click the tracker's "Journey to …" line and untick *Attach to quest tracker* to drag the shared Forever column anywhere, as the setting in Guidance does. Tick it again to put it back above your quests. The detached column and its "Forever tracker" heading still hide while nothing is tracked; the setting in Guidance brings it back then. The menu leaves the choice out in combat, when the column can't move.
- **Nudge the compass and arrow with the arrow keys.** While *Move the compass* or *Move the arrow* is on, rest the pointer on it and each arrow key moves it a little, or ten times as far with Shift. The arrow keys keep walking as normal when the pointer is anywhere else, and in combat.
- **Gamepad interface: the world map is left to the game.** Some controller players hit a blocked `SetPreferredGamepadInteractTarget()` error, or a freeze, with this addon, TomTom or Scrap loaded. The game's gamepad layer can blame whichever addon last opened a window, so with the gamepad interface on, Shortest Path no longer opens the world map itself. *Show on map*, a dock line in the tracker and a route end turn the map to the place if it's open, and otherwise ask you to open it. Nearby services points you to the map's own tracking menu. Moving the compass or arrow doesn't take the keyboard either. Nothing changes with mouse and keyboard. If you play with a controller and still see the error, please send `/path report`.
- **Walking lines no longer clip rock or buildings at their ends.** The line on the map and minimap is drawn from exactly where you stand and to exactly where you're going, but only the part between those ends was checked against the walking map. The first and last stretch could cut through a wall or a hillside for a few yards. Each end is now checked too. One that would cross bare ground bends through the nearest walkable spot instead. The time and the route are unchanged. Thanks to fitzforge for the report.
- **The quest tracker is let go when the Journey has nothing to show.** To fit the Forever sections above your quests, the shared column moves the game's quest tracker. It kept holding it there with no journey, no boat times and nothing from the other Forever addons, or with All Objectives collapsed. That fought EllesmereUI and other UI addons that place the tracker themselves. Now the tracker goes straight back to where the game, Edit Mode or your UI addon put it, and is moved again only once a section has something to show.
- **Collapsing All Objectives in combat hides the Forever sections at once.** During a fight they stayed on screen until combat ended. A Forever section from another addon that changes in combat now redraws in the space it already has, instead of keeping its old text. The game's quest tracker still isn't moved until combat ends.

## [1.16.0] - 2026-10-16

- **Keep journeys after a reload.** Turn on *Keep journeys after a reload* in Guidance and a journey you planned yourself (a map click, `/way`, a quest or Nearby services) starts again after a `/reload`, or when you log back in within 30 minutes. Guides and other addons start their own again, and one that does so first wins. It is off by default.
- **`/path report` gives you something to paste into a bug report.** It opens a small window with the text already selected: your addon and game versions, your character and where you are, your journey with each of its steps, your ride, the ride trace when `/path debug` is on, any errors caught this session, and your other addons. Press Ctrl+C and paste it. It fits in one message, and you don't need a /reload or a saved-variables file.
- **The arrow eases round and moves.** The direction arrow swings smoothly to each new bearing, as the compass does, instead of stepping, and rests when you stand still. *Move the arrow* and *Arrow scale* in Interface place and size it, and the cast prompt that stands in its place. Shift-drag the arrow or the compass while moving it to move it a quarter as far as the mouse, for placing it to the pixel.
- **The time left under the compass.** Turn on *Show the time left under the compass* in Interface and the journey's time left sits beside the distance to your next turn, as the tracker's header gives it. It is off by default.
- **A sound when you arrive.** Turn on *Play a sound when you reach the goal* in Alerts and the map's ping plays when a journey you planned yourself gets there, even with the game in the background. Clearing a journey stays quiet, and guides keep their own cues. It is off by default.
- **Flight point tooltips list their flights.** Hovering a flight master on the world map lists where you can fly from there and how long each flight takes. Your own timed flights come first, and flight points you haven't found yet are grey, as is every flight from one you haven't found.
- **The goal stays on the minimap's edge.** When the place you're heading for is off the minimap, its mark now waits on the rim in its direction, a little faded, instead of disappearing. Boat, zeppelin and flight marks are unchanged.
- **See what the other faction's boats would save.** With *Other Faction's Routes* off, hovering the pin you're heading for adds one line when the other faction's boats or zeppelins would get you there at least two minutes sooner, such as "Through Horde transport: about 4 min faster". It says nothing about how safe that is: turn the routes on if you want to take them.
- **More guides' waypoints work without TomTom.** The TomTom stand-in now answers the rest of the waypoint calls guides make: checking or clearing a waypoint, clearing them all, asking for the closest one and its distance, pointing the arrow at one, and adding one on the map you are on.
- **The Hearthstone works on a new install.** The bind point used to be learned only when you bound at an inn with the addon running. Casting Hearthstone or Astral Recall now records where it sets you down, so the next journey can use it without a rebind.
- **A journey started again to the same place no longer stalls.** If a guide such as Adventure Guide resent its route, or you clicked the same spot again, while the first walking search was still running, that search stayed paused or lost its answer. The journey stuck on "Finding the fastest way" and never reached its stop. The search now carries on, or uses the answer it already found.
- **Less work while you stand still.** The journey's line on the minimap stops redrawing every frame once nothing has changed for a second, and picks up again as you move, turn, zoom or ride. The direction arrow already rests the same way.

### For addon authors

- **`Subscribe` to journey changes.** `ShortestPathForever.API.Subscribe(callback)` calls `callback(changes)` once per burst of changes, on the next frame, with any of `started`, `changed`, `ended`, `stop` (what `CurrentStop` answers changed) and `active` (what `Active` answers changed) set, so callers no longer poll `Ended`. A failing callback cannot stop the others. The API stays version 1 and gains `minor = 1`; see `docs/api.md`.
- **The TomTom stand-in answers more calls.** While TomTom is absent, `IsValidWaypoint`, `WaypointExists`, `ClearWaypoint`, `ClearAllWaypoints`, `GetClosestWaypoint`, `SetClosestWaypoint`, `SetCrazyArrow`, `GetDistanceToWaypoint` and `AddWaypointToCurrentZone` work on its waypoint; see `docs/api.md`.

## [1.15.0] - 2026-10-15

- **Data checked against Forever 1.60.1.70374.** The travel data and flight times are unchanged apart from their source pins.

- **The quests stay below the Journey with EllesmereUI and other UI suites.** When the game, Edit Mode or a UI addon put the quest tracker back in its saved spot, the Forever sections waited for the next quest event to restack, so your quests sat over the Journey until then. The column now follows the quest tracker as soon as it moves, as 1.13 did, still without touching the game's own tracker code.
- **A background for the compass.** *Compass background* in Interface darkens the ground behind the compass, from 0% (none, the default) to 80%, so its marks stay readable over snow, sand or a bright zone.
- **Type `/way` to plan a journey.** `/way [zone] x y [title]` takes TomTom's line, map IDs, part of a zone's name and decimal commas included, and plans a journey to that spot, as a Shift-click on the map does. It is only taken while TomTom and other addons leave `/way` free; `/path way` always works.
- **Follow TomTom's arrow.** With TomTom installed, turn on *Follow TomTom's arrow* in Guidance and each waypoint its arrow takes, from its `/way`, a guide or your own choice, becomes a journey here, including the waypoint it points to after a `/reload`. Removing the waypoint in TomTom, or all of them at once, ends it. TomTom's corpse arrow is left to the corpse run, so dying keeps the journey you were on. It is off by default.
- **Guides' waypoints work with TomTom switched off.** A TomTom that is installed but turned off in the AddOns list no longer stops guides that set TomTom waypoints from planning journeys here.
- **The destination pin lists the steps.** Hovering the pin you are heading for on the world map shows the time and distance left and every step there, worded as in the tracker, including on a guide's numbered stop.
- **No "Division by zero" error on a walk measured at no cost.** Retiming the route you are following uses the share of the walk still ahead, so a walk the search measured as free no longer breaks the timed replan.
- **Position reads wait for a readable position everywhere.** The nearest dock, ride detection, compass, tracker distances and flight timing skip a frame whose position the client withholds, as the journey already did, instead of erroring.
- **Connecting flights only through flight points you know.** A route no longer offers a flight that passes through an undiscovered flight point, which the flight master would not let you take, such as a Horde flight out of Moonglade through an unvisited Everlook or Bloodvenom Post.
- **A detached tracker with nothing to show leaves the screen.** Its "Forever tracker" title hides with the empty column and comes back, where you left it, as soon as a section has something to show.

## [1.14.1] - 2026-10-13

- **Data checked against Forever 1.60.1.70338.** The travel data is unchanged apart from its build pin.

- **Tracker stays put when Edit Mode places it by its centre or bottom.** Attaching to the quest tracker no longer pushes it down the screen when it has been moved away from the default top-anchored spot.
- **Shift+click shares to chat again.** With a chat box open, Shift+clicking a map pin or the map itself now inserts the link as Blizzard intends instead of starting a journey. With no chat box open it still plans a journey.
- **How the Forever addons work together.** The README and store page list each of the other Forever addons and what it adds when installed alongside this one.

## [1.14.0] - 2026-10-09

- **Choose the guidance you see.** Hide the Journey steps or direction arrow independently while retaining the map route, display distances in metres, and optionally open settings from a button below the minimap.

- **Resize map icons separately.** Transport, flight master and minimap icons have sliders from 25% to 200%. Right-click a flight master to correct whether its flight path is known.

- **Plan directly over Questie icons.** Alt-click the world map to use the exact cursor position without replacing Questie's click actions. Guidance settings and the tracker menu can resume RestedXP after choosing another journey.

- **Complete journey steps manually.** Click the current step and choose *Complete this step*. Skipping a Hearthstone keeps it out of later plans for that journey; other plans continue from your actual position.

- **Refresh the tracker without changing Blizzard's layout methods.** Journey sections update from quest and player events and wait until combat ends to move.

- **Data checked against Forever 1.60.1.70291.** Transport, flight, portal and teleport data are unchanged.

## [1.13.0] - 2026-10-08

- **Shorter addon descriptions.** The README and store pages explain the features directly and keep the author and licence credits.

- **Quest text stays on screen when the Forever tracker is smaller.** The native quest column and its header keep their full width at the edge of the screen.

- **Resize the tracker and compass separately.** The Interface settings have scale sliders from 50% to 200%. Tracker scale applies to the shared Forever sections and waits until combat ends when attached to the quest tracker.

## [1.12.1] - 2026-10-07

- **Guide navigation no longer fails when a route ends during planning.** A cancelled search stops its callback before touching cleared walking batches.

- **Quest objectives stay below the Forever tracker after reload.** The shared tracker no longer resizes Blizzard's quest container, which could move it over the addon sections.

- **RestedXP journeys start automatically.** Follow the guide's current target when RestedXP is installed, with no setup needed. A saved choice to disable *Follow RestedXP guides* remains unchanged.

- **Keep RestedXP navigation when you choose its display.** Adventure Guide's display choice also controls whether Shortest Path replaces the RestedXP arrow. Your standalone navigation preference is preserved.

- **Shared Adventure Guide navigation.** When Adventure Guide displays RestedXP instructions, its existing journey handles travel and Stop. The direct RestedXP adapter defers to it instead of starting a competing route.

## [1.12.0] - 2026-10-07

- **Follow RestedXP guides with planned journeys.** Turn on *Follow RestedXP guides* in `/path` to use the guide's current target for walking, flights and transport. RestedXP's arrow hides while the journey is active and returns when you stop. No TomTom or RestedXP TomTom addon is needed.

## [1.11.2] - 2026-10-07

- **Data checked against Forever 1.60.1.70245.** The bundled game data is unchanged.

## [1.11.1] - 2026-10-06

- **Walk along the pier to your boat.** Boat journeys use a dry boarding point for the walking route instead of the boat's position at water level, fixing paths that cut across the water at Auberdine and other docks. The compass and dock pins use the same boarding point. Boat schedules keep their original positions.

## [1.11.0] - 2026-10-06

- **Continuous flight routes.** Flight lines retain connected segments at default world-map zoom, with finer detail when you zoom in.

- **Clear travel actions.** When your current step needs a Hearthstone or teleport, its icon and item or spell name appear on screen. The prompt clears when you continue walking or stop guidance.

- **Readable map badges.** Numbered route actions keep their original size and lower-right position. Shift-click destination tags remain tucked beside the original map icon.

## [1.10.0] - 2026-10-05

- **Quest progress stays current in the Journey tracker.** Updating a stop refreshes its walking-step text while keeping the measured route.

- **Shift-click a flight master to plan a journey there.** Map icons keep their own art, with the destination tag at the lower right.

- **Walking maps stay inside one addon.** Terrain is compressed and decoded only where a journey needs it, keeping the addon list clear of walking-map parts.
- **Journeys prepare the walk you need first.** Later walking legs wait until they are next, and the search can offer a measured route while checking for a faster one.
- **The minimap route button is gone, and what it did lives in the game's own menus.** Nearby services is in the minimap's tracking menu as well as the world map's, and a click on the tracker's Journey header starts and stops the route, so the addon adds no button of its own to the minimap.
- **A zeppelin's icon is always drawn whole.** A map pin, minimap pin, compass marker or stop badge that had last shown a boat, lift, portal or quest mark could show only a corner of the zeppelin icon.
- **The world map shows the game's own quest area.** While you stand in the area of a quest a guide's stop names, the world map draws that quest's real area in gold, as the minimap does, in place of a circle of ours. A stop can stand for several quests at once, and one that names no quest keeps its pin and line.

## [1.9.0] - 2026-10-05

- **Flight times come from your own rides.** A flight you take is timed from take-off to landing, and that time is used the next time a journey plans the same route. While you are in the air the tracker counts the leg down from how far along the drawn route you are, so a slow or fast ride no longer makes its arrival time drift.
- **A guide that sets a TomTom waypoint can plan the journey here.** With TomTom not installed, Questie and other guides that set a waypoint through it now start a Shortest Path journey instead, carrying the guide's title; *Let guides set TomTom waypoints* in `/path` turns it off.
- **A quest area you are standing in is drawn by the game itself.** A held objective stop can name the areas it stands for; while you are inside one, the minimap recolours the game's own quest area to gold instead of drawing a circle of ours, the world map keeps the route's yellow outline, and the stop's pin and line step aside. The client's own inside-area state decides inside where the area names one quest.
- **The tracker returns after Edit Mode is locked.** Hiding and locking Edit Mode without leaving it no longer keeps the Forever sections hidden.
- **The stop you are travelling to stands out on the map.** Its numbered button is lit the way the game lights the quest it tracks, and the later stops keep the plain button.
- **The journey list holds still.** A step whose countdown sat right at the edge of the tracker gained and lost a second line as the time ticked, which shook the whole column up and down each second. A step that has taken a second line now keeps it until the steps themselves change.
- **Stormwind's flight point matches the current game build.** The game moved Stormwind's flight point about fourteen yards, so journeys through Stormwind now lead to the new spot and flights out of Stormwind are drawn from it.
- **The tracker reads in game order.** The game's All Objectives header leads the shared column, the Forever sections follow it, and your quests stay below them. In combat the game keeps its quest list in its own slot, so the header and quests stay together and the Forever sections sit directly below them, keeping the tracker to one column.
- **The performance report includes every loaded walking-map part.** `/path perf` counts the small terrain addons as well as their base maps, so its memory total covers the data used by a journey.

- **Starting a journey loads only the ground it needs.** Walking maps load in small parts as the search reaches them. A fixed walk on another continent keeps its measured cost and waits to draw its detailed line until you arrive there.

## [1.8.2] - 2026-10-03

- **A detached tracker keeps clear of your quests.** With Attach to quest tracker off, the Forever column could open on top of the quest list. Until you drag it, it now sits beside the quest tracker, level with its top; once dragged, it stays where you put it.
- **The way to your corpse starts on every death.** Releasing your spirit sometimes left your journey on screen instead of the red path back to your body, until the setting was switched off and on. The path now appears as soon as the game knows where your corpse lies.
- **A map click on open sea tells you.** Shift-clicking the world map where no zone lies, such as the sea on a continent map or the gap between continents, now prints that no journey can be planned to that spot instead of starting a journey to nowhere.
- **Nearby services says what is wrong.** Without QuestieDB installed the menu now reads Nearby services need the QuestieDB addon, and when QuestieDB is installed but cannot be read it says so, instead of listing every service as unavailable here.
- **No empty trainer and vendor menus.** Where a zone has no trainers or vendors, Trainers by specialty and Vendors by specialty now read as unavailable here like the other services, instead of opening an empty list.
- **Flight points in your game's language.** Once you have opened a flight map, journey steps and map pins name its flight points as the game does, rather than always in English.

## [1.8.1] - 2026-10-03

- **A journey you cannot walk to says why.** When you stand somewhere the walking map cannot place, and no flight, boat or spell gets you there either, the tracker now reads no walking path instead of No way there from here.
- **A minimap click that goes nowhere tells you.** Shift-clicking a spot on the minimap that cannot be turned into a place, such as the corner of a square minimap, now prints that no journey can be planned to that spot, as the same click on the world map does.

## [1.8.0] - 2026-10-02

- **Long walks take the boat.** A journey that would be one walk of ten minutes or more now takes boats, trams or flights when they arrive nearly as soon, such as the Stormwind and Menethil boats from Ironforge to Tirisfal Glades.
- **Opening the map no longer breaks it in a fight.** After Show on map, a dock or portal pin, or the nearby services menu had opened the world map, every later look at the map in combat raised a blocked-action warning and lost its quest markers until a reload. The map now opens cleanly and keeps its markers in combat.
- **The Hearthstone slider shows its value.** Minimum Hearthstone saving now reads out the time it is set to, and its name is no longer cut short.
- **The guides stay put in a fight.** In combat the game stretches its quest tracker and nudges it back on screen, which shoved the Forever sections sideways across the screen until the fight ended. They now stay stacked above the quest list.
- **Move the compass.** Settings → Interface → Move the compass lets you drag it anywhere on screen; right-click it to put it back. The journey tracker already moves: turn off Attach to quest tracker and drag it.
- **Setting names fit the panel.** The settings are renamed with shorter names, so none is cut off in the settings panel. Each tooltip carries the detail the name leaves out.

## [1.7.0] - 2026-10-01

- **Follow your movement speed.** Mounted speeds, boosts and slows affect route choices and arrival times, including while standing still. A speed change updates the active journey promptly.

- **Keep guides clear of quests in combat.** Companion sections stay clear when the quest list grows during a fight. Detaching restores the quest tracker’s original Edit Mode position.

- **Remove the Powderfuse Port flight path.** It no longer appears as a flight master or a route stop; its client data lacks the ordinary flight-map flags.

- **Set a minimum Hearthstone saving.** Journeys still consider the Hearthstone by default, or you can require a chosen number of seconds saved over the fastest route without it; class teleports remain eligible.

## [1.6.1] - 2026-09-30

- **Move the shared tracker.** Turn off Attach to quest tracker in Settings to drag all Forever sections together. The position survives `/reload`.

- **Organise the source.** Group runtime modules into Core, Routing, Journey, Transport and UI folders. Update the manifest, developer tools and tests while preserving client load order and runtime behaviour.

## [1.6.0] - 2026-09-30

- **Avoid hostile transport landings by default.** New installs leave opposing-faction boat and zeppelin routes off. Journey planning and travel estimates respect that choice; players who opted in keep their setting.

- **Development disclosure.** This release was developed with AI assistance. Changes were reviewed and checked with automated tests, linting and type checks; live verification remains ongoing.

- **Find nearby services.** Middle-click the route button or use `/spfnear` to open the nearby-services submenu in the world-map tracking dropdown. Route to a friendly class trainer, profession trainer, repairer, reagent vendor, innkeeper, bank, auctioneer, flight master or stable master. Trainers and vendors can be selected by specialty. Locations come from installed QuestieDB; class trainers use Tweaks Forever’s current-class list.
- **Hide walking directions inside quest areas.** Adventure Guide can hold an objective stop while its arrow and Journey lines step aside. Directions return if you leave the area.
- **Keep the tracker legible in combat.** Companion sections stay in one column without moving protected quest-tracker frames.

## [1.5.0] - 2026-09-30

- **A route button on the minimap.** A round button in the game's own minimap button art starts and stops the
  route in one click, and turns gold while a route is on. Right-click opens `/path`; *Show a route button on the
  minimap* turns it off.
- **The compass looks like the game and starts on for new installs.** The dark box and its border are gone: the ribbon is
  the game's own parchment ticks and gold letters, fading out at each end, with the destination drawn as the
  game's own waypoint pin. Existing compass preferences are kept. *Show a compass while Guide is on* in `/path` still turns it off.
- **Settings, grouped.** `/path` opens a short index of Map marks, Transport, Guidance, Alerts and Interface
  instead of one long list, with each group on its own page. Every option is where it was.
- **A dock pin's tooltip survives a filter change.** A pin whose cluster still held a pier the filter had just
  hidden no longer reads an empty departure list and raises a Lua error.

## [1.4.7] - 2026-09-29

- **Keep quest destinations visible.** Adventure Guide can hold a stop until the quest interaction changes, without the normal arrival radius clearing its guidance.
- **Keep one tracker column.** Addon sections stack above the quest tracker regardless of which companion addon loads first.
- **Stop the arrow cleanly.** Cancelling or replacing guidance no longer lets a queued arrow update read a cleared path or revive the previous destination.

## [1.4.6] - 2026-09-28

- **Keep map pins safe and responsive in combat.** World-map and minimap pin refreshes now wait until combat ends,
  while static portal, flight and transport layers reuse unchanged results and recover cleanly if the map releases
  their pooled pins.

## [1.4.5] - 2026-09-28

- **Keep route stops legible.** Numbered stops use warm gold rings instead of dim blue, and later stops retain stronger contrast. Pickup and turn-in badges remain visible on shared stops.

## [1.4.4] - 2026-09-28

- **Separate addon tracking from Blizzard’s layout.** Addon sections now use their own frame pools and sit beside the quest tracker, avoiding the shared tracker registration implicated in Edit Mode aura errors.
- **Check the client integration in CI.** Regression checks run against pinned Forever tracker source and reject native tracker registration.

## [1.4.3] - 2026-09-27

- **Native UI methods stay untouched.** Tracker registration waits for the game to finish loading, and route waypoint pins refresh through map and tracking events.

- **Clearer route pins.** Route circles have a muted blue tint. Grouped stops keep their action icon instead of a `+N` count; the tooltip lists every stop.

- **Smoother flight lines.** Flight routes curve gently on the world map and minimap, retaining their endpoints and loading boundaries.

## [1.4.2] - 2026-09-27

- **The compass draws transport icons as the map does.** Lift and tram arrows sit smaller beside the ferry, as they
  do on the world map and minimap, and the boat icon in the minimap's tracking menu keeps its own shape.
- **The departure dot can be translated.** The "·" between a dock's status and its departure time is now part of a
  phrase a translation can change.

## [1.4.1] - 2026-09-27

- **The corpse run says why it has no path.** When the walk back to your body can't be found, the tracker now gives
  the same reason a journey would: no walking map for the zone, the search failing, or no walking path at all.
  Before, it always said there was no walking path.

## [1.4.0] - 2026-09-25

- **Ready for translation.** Every line the addon writes, from the settings to the tracker and the map's tooltips,
  now comes from one list of phrases, so the addon can be translated. Translations are welcome on GitHub; anything
  not yet translated stays in English, as before.
- **A line on what changed after an update.** The first time you log in on a new version, one line in chat says
  which version you are on and the main thing it changed. It stays quiet on a fresh install, and *Tell me what's new
  after an update* in `/path` turns it off.

## [1.3.0] - 2026-09-25

- **The flight map shows which flight to take.** At the flight master, your journey's route uses the game's own
  lines and lights up the final destination, including flights through several stops. Hover other flight points
  as usual; your route comes back when you move away. *Show the flight to take on the flight map* in `/path` turns it off.
- **Route stops look like the map's own quest buttons.** Each numbered stop on the world map is now the brown disc
  with the gold ring the game uses for quests, with the game's own yellow number in it and the same glow on hover,
  rather than a thinner ring of its own.
- **A route stop that says what stands there keeps its number.** When another addon marks a stop as a flight master,
  a quest giver, a boat and so on, the map shows the numbered step circle with that icon as a small badge on its
  lower right, rather than the icon with a loose number beside it. A single destination still shows the icon alone.
- **The dotted path stops short of each stop.** The dots end a little before every numbered circle, on the map at any
  zoom and on the minimap, instead of running under it.
- **A place you go back to shows one circle.** Stops at the same place, or close enough to overlap on the map, share
  one circle with the first stop's number and a small *+1*, *+2* on its lower right. Hovering it names each stop.
- **Portal and flight point tooltips close with the map.** Closing the world map while hovering one used to leave
  its tooltip on screen; the dock and stop pins already cleared theirs.
- **A route sent while you are a ghost no longer errors.** Another addon's route queued behind the way back to your
  corpse, before any journey that session (after a `/reload` while dead, say), raised a Lua error in the tracker.
  It now waits quietly until you are alive again.

## [1.2.0] - 2026-09-25

- **The way back to your corpse.** Release your spirit and a dotted path leads from the graveyard back to your body,
  in the red-orange of the corpse's own tombstone, on the world map and the minimap. It follows the walking paths
  round walls and hills, Guide steers along it, and the tracker reads *Return to your corpse* with the time and
  distance left. The journey you were on steps aside and comes back when you are alive again, whether at your
  corpse, at the spirit healer or raised by another player; a route another addon asks for while you are a ghost
  waits the same way. *Show the way back to your corpse* in `/path` turns it off.
- **A stop shows what is there.** When another addon says what stands at a stop, such as a quest to hand in, a
  quest giver, a trainer or a flight master, its map pin shows the game's own mark for it, the “?” or “!”, inside
  the stop's gold ring, rather than a pin that hides it. On the minimap the stop is circled, so the game's own icon
  there stays in sight.
- **Guide marks only where each step ends, from the start.** The game's waypoint marker now goes straight to the
  next boat, lift, flight master or your destination rather than to each turn of the walk. Turn off *Guide marks
  only where each step ends* in `/path` to have it lead you round every turn again.
- **Journeys can start with your hearthstone.** The Hearthstone, a mage's city teleports (with a Rune of
  Teleportation in your bags), a shaman's Astral Recall and a druid's Teleport: Moonglade are the first step when
  they save time: *1. Use Hearthstone*, after its own icon and named in your game's language. A cooldown counts as
  waiting time, so a hearth due in two minutes can still win. Your bind point is learned when you next set it at
  an innkeeper, and forgotten if you bind somewhere else without the addon, or on a `/reload` or relog while the
  client does not load addons' saved settings. Other addons' estimates from where you stand count them too.
  *Use your hearthstone and teleports* in `/path` turns this off.
- **Walking legs are round breadcrumb dots.** They are evenly spaced around every bend, instead of dashes, on the
  map and the minimap alike, and a little smaller on continent and world maps. Boats, zeppelins and flights keep
  their solid coloured lines.
- **Arrival alerts sound like the transport.** A boat rings the ship's bell it rings at the dock, a zeppelin
  sounds its horn and the tram plays its own arrival, instead of the raid-warning sound, which reads as a boss
  mechanic rather than your boat.
- **Other addons can offer Shortest Path guidance.** The version 1 public API estimates travel time and starts
  journeys through one or several stops in order. Numbered map pins, drawn as the Adventure Guide's gold-numbered
  rings that glow when you hover them, mark the remaining stops, and the way on to each is drawn as you will
  travel it: walks follow the paths round hills like the current leg, and boats, zeppelins and flights show in
  their colours, never a line across the sea. A dotted straight line stands in only until that stretch is worked
  out, a moment after the current leg's. Stops whose pins would overlap at the map's zoom share one, numbered like
  *4-7* or *2, 5*, and hovering it names each stop in order. The stop you are heading for keeps its pin at full
  strength, and later stops overlapping it join that pin rather than stack on it. Guidance advances on arrival
  and shows your progress. An addon can check the current stop and cancel only its own whole route, preserving a
  journey you start yourself. It can also show how a trip goes, such as the boat, the flight and a new flight
  path to pick up on the way, say why no time is shown (in combat, or no way there yet), and warn you before
  replacing a journey you are already on.
- **Transport shows on the minimap.** Docks, lifts, tram stations and portals appear there with the world map's
  icons, and hovering one gives the same departures tooltip. They vanish at the minimap's rim like the game's own
  tracking icons, and cost nothing away from them. *Transport* in the minimap's tracking menu, or the new setting
  in `/path`, turns them off.
- **An untimed crossing gives the average wait.** A journey step on a boat, lift or tram that nobody has timed yet
  no longer says “no sighting yet” beside a wait it cannot know. It reads *leaves in about 2:45* instead: half the
  loop. Timed crossings read *leaves in 2:28*, a teleport on cooldown *ready in 4:12*, and a flight step no longer
  shows a wait, since taxis leave the moment you pick where to go.
- **Tram journeys name where you are walking.** Journeys through the Deeprun Tram no longer tell you to walk to
  “Unknown”. A step towards a passage or portal names it, such as *Walk to Passage to Stormwind*, and a tram
  passage's map pin says where it leads.
- **Guide tidies up its map pin.** It keeps the pin hidden and removes it when a journey ends, tracking changes or
  you reload, while preserving your own pins and tracking choices.
- **Clicking a dock, station or portal opens the other end.** The world map moves to the far side of the crossing
  and pings where it comes in. A dock with boats or zeppelins to several places asks which one with a small menu.
  The tooltip says when a click will take you somewhere.
- **A search shows the Group Finder spinner.** New journeys show a destination pin and the familiar spinner while
  finding the fastest way, then reveal the route and steps together. Longer searches show their best route after
  three seconds and keep it unless another is at least 30 seconds and 10% faster, or the route no longer works.
  While the spinner turns, the route pulses gently on the world map and minimap, becoming steady when the search
  finishes. Later checks happen quietly without pulsing routes or changing “finding” messages. Journey searches
  retain less memory, clearing a journey frees its caches, and `/path perf` now collects unused memory before
  reporting what remains.
- **The Journey header's time is the sum of the steps below it.** It used to count down to the planned arrival, so
  standing still it slipped a few seconds below the steps and jumped back every five seconds.
- **Walks in Stormwind no longer loop round the city through the canals.** The game never reports your height,
  and the walk started from the lowest floor under you, often the canal bed below a street. A walk from somewhere
  with several levels, or to a map click or stop there, now starts from whichever one is quickest. Zeppelin walks
  end on the tower's platform, not the ground below it, at Grom'gol, Tirisfal and the tower to Zephras. A walk no
  longer runs out and back along the same street, as one from Stormwind's flight master to the Mage Quarter did
  past the Trade District.
- **The rotating minimap and the compass no longer raise Lua errors** when the game briefly hides your facing.

## [1.1.0] - 2026-09-23

- **Open the settings from the addon compartment** on the minimap, as with `/path`.
- **The Journey and Boats section keeps its place in the objective tracker** beside SkillUp Forever's shopping list: the two shared one slot, so their order could change; each now has its own, above your quests.
- **A new icon**, drawn to match the other WoW: Forever addons, now also on the three walking maps in the addon list.

## [1.0.0] - 2026-09-23

- **A route finder for WoW: Forever.** Pick a spot on the map or a quest and it plans the fastest way there and
  walks you to it.
- **Every boat and zeppelin has its dock marked on the world map**, including the new Forever crossings to
  Southshore, Riverglades and Zephras Isle: a ferry for boats and a zeppelin drawn to match it for zeppelins.
  Hovering a dock lists where each boat goes next, counts down to its arrival and departure, and lights up the
  docks it sails to. Docks that would overlap on a zoomed-out map share one icon, with each pier named in the
  tooltip. The map's filter menu can hide the icons, or just the other faction's routes. Near a dock, a Boats
  section above your quests shows the same countdowns.
- **One ride fixes a boat's schedule for hours.** Each route's loop time comes from the game's own path data.
  Ride once and it syncs, and the sighting is shared quietly with your guild, party and anyone at the dock, so
  other players' rides time your boats too. Sharing can be turned off in the settings (`/path`).
- **Lifts, the tram and portals are timed and marked too.** The lifts at the Great Lift, Freewind Post, Thunder
  Bluff and Undercity, and both Deeprun Tram trains, are timed the same way: countdowns on the map and in the
  tracker, synced from a ride and shared. The tram is marked at its city entrances, and portals are marked with
  where they lead.
- **Shift-click the world map or minimap to plan the fastest way to that spot.** It combines walking, the flight
  points you know, boats and zeppelins with their live waits, the lifts, the tram and portals, and a flight master
  you haven't found yet when walking to it pays off. **Plan journey** in a quest's right-click menu, or
  Shift-clicking its marker on the map, does the same for its objective, or its turn-in once it is complete.
- **The route is drawn on the world map and minimap** as a slim outlined line that reads on any map, walking legs
  dotted and the destination marked with the waypoint pin, and its steps sit in the objective tracker like a
  tracked quest. Flight masters are marked on the world map, known and undiscovered, and hovering a dock draws its
  boat and zeppelin routes. On the Azeroth map, crossings curve from dock to dock across the sea; closer maps keep
  the real sailing path to the map edge.
- **Guide moves the game's own waypoint marker along the route.** It is on from the start of every journey and
  toggled from the tracker header, goes turn by turn (or only to where each step ends, a setting), and gives your
  tracked quest back when you finish.
- **Walking legs follow the ground** round walls, cliffs and water on Eastern Kingdoms, Kalimdor and Zephras Isle,
  from walking maps that come in the same download. They take tunnels such as Dun Algaz and the Undercity's lower
  levels, ride a lift when the way round on foot is longer, and take the boat rather than a long swim. Walks keep
  out of water, unless you have Water Walking or Levitate, when the step asks you to cast it and the route
  crosses. Walks between docks, flight masters and portals are measured ahead of time and ship with the addon, so
  plans spend less time checking walks. Replanning on board keeps you on the boat.
- **Searches settle quickly and stay light.** While a journey's walks are being checked, the tracker says it is
  finding the fastest way and the route pulses softly on the map and minimap. Easy routes settle quickly, and
  longer searches stop once unchecked alternatives cannot beat the chosen route, without searching the whole
  continent. Drawn paths stay visible during refreshes. Route finding uses less memory and shares its work across
  frames to reduce hitches; the first walking-map load starts after the click. Repeated journeys to the same
  destination reuse their walking costs. Your position is checked again when you leave the path or once a minute;
  standing still or moving a few yards within the same walking-map cell reuses its costs. Once settled, the
  arrival countdown returns. Walk steps name the dock, pier, lift or flight master you are heading for.
- **An optional compass strip follows your facing.** It marks Guide's next two turns, the next stop and your
  destination, with yards to the next turn. It is off by default and can be turned on in `/path`. Its heading
  glides smoothly as you turn, with stock UI fonts, a soft frame and correctly proportioned markers. Marks for the
  same place or bearing combine into one, keeping the destination or transport icon and the distance to your next
  turn.
- **Guide and the route keep going when your coordinates drop out.** They survive temporarily unavailable player
  coordinates, and the drawn walking leg trims as you move without waiting for the next route search. On the
  minimap, the final 30 yards fade into the destination and the whole line fades as you approach within 40 yards.
  Guide's final marker uses a fading arrow nearby so its native waypoint does not cover the goal; the world-map
  route keeps its contrast.
- **On board, the tracker shows where the boat calls next** and when it gets there, once the ride has synced.
  Half a minute before a timed boat reaches the dock you are waiting at, and shortly before your own boat docks,
  a raid-warning banner, a sound and a flashing taskbar icon let you know, even with the game in the background.
  A `/reload` or logout mid-ride keeps the ride so far. Every map layer, the tracker, the alerts and their sound,
  the planner and sharing can each be switched off in the settings.
- **The Journey section in the objective tracker shows the time and yards remaining** across every leg,
  following measured walking paths and transport routes. The destination stays on its own line, and the totals
  update as you travel without rebuilding the tracker layout.
- **Background polling sleeps when you are standing still** away from travel activity. Docks and passive boat or
  lift rides still wake the countdowns and observation; unchanged tracker content is reused, and shared sightings
  don't rebuild unrelated map layers. Walking searches and tracker updates wait through combat. Less terrain
  bookkeeping is built at login, and `/path perf` shows the client's measured CPU cost and addon memory for
  checking performance in game.
