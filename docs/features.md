# Features in depth

The detail behind each feature in the [README](../README.md).

## Guidance controls

Alt-click the world map to place a destination directly over a Questie icon. Shift-click remains available on the map, minimap and Shortest Path icons. **Key to plan a journey** in Guidance chooses Shift or Alt: with Alt, that one key works everywhere, Questie icons included, and Shift no longer plans a journey.

Turn off **Show Shortest Path marks** in **Map marks** or in the world map filter to hide the addon's world map pins and route lines. Journeys continue, including minimap guidance. In **Map marks**, scale transport, flight master and minimap icons separately from 25% to 200%. Turn off **Show minimap trail** to hide the walking dots, or use **Minimap walking route size** to shrink them to 25% of their usual size. Right-click a flight master icon to mark its path as known or unknown; opening a flight master's map also syncs paths reported by the client. **Show the Nearby services tab** takes the tab out of the world map's quest log when another addon needs that space, and **Show the Nearby services map button** shows or hides the quick button on the world map (left-click opens Nearby services, right-click toggles each service kind on the map); `/spfnear` and the tracking menu still open the services.

Use `/path trail` or **Interface > Show ground trail** to switch on gold lights along the next stretch of an outdoor walk. The trail starts off. On foot, you can see up to 27 yards of the route as it follows the bends ahead. When the waypoint is ahead but above the top of the screen, a shorter trail shows the next few steps.

In **Guidance**, turn **Show the journey tracker** off to leave the arrow, pin, map line and minimap route without a journey block in the tracker; **Interface**'s **Show direction arrow** turns the arrow off too. Choose yards or metres, resize the tracker and compass, and give the compass a background. Turn off **Attach to quest tracker** in Guidance, or in the right-click menu of the tracker's "Journey to …" line (out of combat), to drag the Forever column by its heading.

The direction arrow swings smoothly to each new bearing and rests while you stand still. **Move the arrow** and **Arrow scale** in Interface place and size it, together with the cast prompt that takes its place on a Hearthstone or teleport step. **Arrow label** chooses what shows under it: the distance, the journey's time left or both, and **Objectives under the arrow** shows or hides the stop's live objectives beneath that label. While moving the arrow or the compass, hold Shift as you drag to move it a quarter as far as the mouse, or rest the pointer on it and press the arrow keys to nudge it (ten times as far with Shift). The arrow keys walk as usual everywhere else and in combat. **Show the time left under the compass** (off by default) puts the journey's time left beside the distance to your next turn.

**Route to your map pin** in Guidance (on by default) starts a journey when you place the game's own map pin; off, the pin stays and the journey key still plans. While Journey stops is open and its list can be edited, a placed pin joins the list instead, and you can drag the window off the part of the map you want. The list and its order stay through a `/reload` or relog, and a journey through it in progress resumes at the first unfinished stop. **Route to the focused quest** (off by default) starts one when you super-track a quest or flight point, so a controller needs no map click. A guide addon's own journey is left alone while it leads.

A journey you planned yourself (a map click, `/way`, a quest or Nearby services) starts again after a `/reload` or when you log back in, until it ends or you clear it. Guides and other addons start their own again, and one that does so first wins.

**Arrival distance** in Guidance (15 yards by default) sets how close you must get to a journey's final destination for it to count as reached, from 5 to 50 yards. On a multi-stop route, the stops before the last keep 15 yards. On arrival a map pin you placed at that destination is cleared rather than restored, while any other pin you had before the journey comes back.

**Play a sound when you reach the goal** in Alerts (off by default) plays the map's ping when a journey you planned yourself arrives, even with the game in the background. Clearing a journey stays quiet.

`/path report` opens a window with a report already selected: addon and game versions, your character and position, the journey and its steps, your ride, the ride trace when `/path debug` is on, errors from earlier sessions and this one with when each was first and last seen, the recent log lines, and your other addons. Press Ctrl+C and paste it into a bug report. `/forever debug` turns on detailed log lines for the session, and `/forever debug show` opens the log to copy.

With the game's gamepad interface on, Shortest Path never opens or turns the world map or takes the keyboard: the game would block its controller target for the rest of that call. *Show on map*, tracker dock lines and route ends use a map you have open on the place, or ask you to open or turn it; its right-click menus and the Nearby services panel open as usual, drawn in frames of its own; and the game's own tracking menus keep their entries, without ours, so nothing of the addon's taints the controller's focus. Its map pins are frames of its own over the map, which it only reads, and a pin under the gamepad's map cursor shows its tooltip. Its three journey actions are bindings under Key Bindings > AddOns, and a gamepad button works too.

Click the current journey step and choose **Complete this step** to advance it. Skipping a Hearthstone leaves it out of plans for that journey. Other steps may return if your actual position still requires them.

On a GatherMate2 farming tour, click or right-click the current journey step and choose **Skip this stop** to pass a recorded node. Guidance starts from where you stand and the tour keeps looping.

With RestedXP, Guidelime, OpenXP or Dugi Guides installed, **Resume guide** in Guidance or the Journey header menu resumes that guide's current target after another journey. Dugi Guides is off by default: turn on *Follow Dugi guides* in Guidance to follow it, and Dugi's own arrow stays in place.

For standalone RestedXP guides, open **RestedXP arrow** in Guidance and choose **RestedXP's arrow**, **Shortest Path's arrow**, or **Both**. RestedXP keeps corpse directions in every mode. When Adventure Guide displays the RestedXP steps, **Hide RestedXP's arrow** controls whether the guide arrow hides while Shortest Path leads. Adventure Guide handles **Resume guide** for those integrated steps.

## Routes and map marks

- **Journey planner.** Click anywhere on the world map or minimap with your journey key held for the fastest way
  there from where you stand: walking, the flight points you know, boats and zeppelins with their live waits, lifts, the tram and
  portals, including a flight master you haven't found yet if walking to it pays off. Walks go through
  tunnels and between a city's levels, such as Dun Algaz and the Undercity, and walks swim only where that is quicker than going round at the speed you travel on land: more often on foot than on
  a mount. With Water Walking or Levitate they cross water freely (the step asks you to cast it). The route is drawn
  on the map and minimap, walking legs dotted, and the steps sit in the objective tracker like a tracked
  quest. It replans as you move but only switches to a clearly faster way (a tenth quicker or 30 seconds sooner,
  whichever is the smaller saving), and stays aboard if you are already riding. **Guide**, on from the start
  of every journey (click the tracker header to turn it off), marks where each step ends on the map, the next boat,
  lift or flight master, and leads you there round every bend: by the screen arrow, or with *Mark only where steps
  end* off in `/path`, by the game's own waypoint marker moving along the route turn by turn. It hands your tracked
  quest back when you finish. To head for a quest, pick **Plan journey** from its right-click menu in the objective
  tracker or quest log, or click its marker on the map with your journey key held; a finished quest routes to its turn-in.
  Walks keep away from danger. A zone whose lowest level is 5 or more above yours costs more to walk through the
  higher it is, up to six times as much at 10 levels above, and the other faction's towns and capitals six times as much, so a walk goes round them when there
  is a way, and is planned again when you level up. The zones and towns you start and end in are never avoided.
  Under the walk's step, grey lines say what it did: *Avoids Duskwood (level 18-30)*, *Crosses Wetlands (level 20-30)*
  where there is no way round, and *Hostile town: Crossroads*. Zone levels are the original game's published
  ranges; Forever's own zones use their subzones' exploration levels. A hostile town is the ground the game itself
  calls that town, around one of the other faction's flight masters with none of yours beside it, so Booty Bay and
  Gadgetzan don't count. Untick
  *Avoid zones far above my level* in Guidance to walk anywhere; the towns are always avoided. The walk's time
  counts these costs, so a walk that must cross one reads a little long.
  A goal inside a dungeon or raid, which has no walking map, is planned to the instance's entrance from outside
  (*Enter Deadmines*); going in completes it, and a guide's next stop inside starts from there.
  A journey can start with your Hearthstone, a mage's city teleport (with a Rune of Teleportation), a shaman's
  Astral Recall or a druid's Teleport: Moonglade, after its own icon and named in your game's language:
  *1. Use Hearthstone*. A cooldown counts as waiting, and a jump to another continent adds a few seconds for
  the loading screen. The client does not say where your bind point is, so it is where you stood when you last
  bound at an innkeeper with the addon on, or where your last Hearthstone or Astral Recall set you down. Until
  then, or after binding somewhere else with the addon off, the hearth is left out. The recorded bind position is saved per character and checked against
  the current bind name. Class teleports need no bind point. Turn the Hearthstone off with *Use Hearthstone* in
  `/path`, the tracker's Journey menu or the innkeeper button at your bind point on the world map, and class
  teleports with *Use class teleports*. *Minimum Hearthstone saving* and *Minimum teleport saving* keep one for
  trips where it saves at least that long.
  ![Journey steps from Auberdine to Silithus with time and distance remaining](screenshots/tracker.png)

  The tracker shows each travel step, with time and distance remaining.

  ![Auberdine’s piers on the minimap, with the dotted route and Guide’s native waypoint](screenshots/minimap.png)

- **Journeys from your guides.** While TomTom is not installed, the addon answers its waypoint calls, so Questie,
  Zygor and other guides that set a waypoint plan a journey here instead, titled with the guide's own text. Every
  waypoint belongs to one owner, so a fresh one replaces the journey rather than queueing; *Let guides set TomTom
  waypoints* off in `/path` removes the shim and clears the journey it started. A held stop can name the quests
  whose area it stands for: standing in one, the stop counts as reached until you leave, and the arrow becomes the
  arrival pin with the quest's objectives. Inside is the client's own inside-area state for the quests the stop
  names. A stop that names circles and no quest uses the circles to tell when you have arrived.

- **Typed waypoints.** `/way [zone] x y [title]` plans a journey to that spot, read as TomTom reads it: x and y are
  percentages of the map, `#1429` names a map by its ID, a zone can be shortened to any part of its name
  (`/way elwynn 42 65 Goldshire`, `/way hinterlands 14 44`), and a decimal comma works. Without a zone the spot is on the map you stand on.
  `/way reset all` ends the journey; `/way reset away`, `/way reset <zone>` and `/way reset not <zone>` end the one
  the last `/way` line started, as TomTom's own resets do.
  `/way` is registered only when TomTom isn't installed and no other addon has claimed it; Polestar's `/way` waits
  for it, as Polestar's own TomTom stand-in waits for this one ([docs/api.md](api.md#alongside-polestar)). `/path way`
  takes the same line and always works. With TomTom installed, *Follow TomTom's arrow* in Guidance (off by default) plans a journey
  to each waypoint its arrow takes, from `/way`, a guide or the waypoint you pick, including the one it points to
  after a `/reload`, and removing that waypoint in TomTom, one at a time or all at once, ends the journey. Its corpse
  arrow is left to the corpse run, so dying keeps the journey you were on.

- **The destination pin.** Hover the pin you are heading for on the world map to see the time and distance left and
  each step, worded as the tracker words them, with the current one lit. A later stop's pin names only that stop.
  With *Other Faction's Routes* off, it adds a line when the other faction's boats or zeppelins would get you there
  at least two minutes sooner, such as "Through Horde transport: about 4 min faster".

- **Finding the fastest way.** While a new journey is checked, the map shows only its destination pin and the
  tracker the Group Finder spinner; the route, steps and totals then appear together. A search that takes more than
  three seconds shows its best route so far, and changes it only for one a tenth quicker or 30 seconds sooner,
  whichever is the smaller saving, or if it stops working. The drawn route pulses gently on the world map and
  minimap while the spinner turns, then becomes steady as soon as the search finishes. Later checks run quietly
  without a spinner or pulsing.
  Nearby walks can settle immediately; longer searches stop as soon as no unchecked alternative can beat the chosen route. Only that route gets
  walking geometry, and drawn paths stay visible during refreshes, and clearing a journey releases its search caches. Walking
  maps load in small parts as the search reaches them, and a fixed walk on another continent keeps its measured cost
  and waits to draw its detailed line until you arrive there. Your position's costs refresh when you leave
  the path or once a minute. Repeating a destination reuses its costs, and standing still also reuses your
  position's costs. Walk steps name the dock, pier, lift or flight master you are heading for.
  ![A walking route following the road south from Auberdine](screenshots/darkshore.png)

  Walking legs follow the terrain and the roads instead of a straight line to the destination.

- **A compass that looks like the game.** A slim strip at the top of the screen follows your facing and marks
  Guide's next two turns, the next stop and your destination, in the map's own parchment ticks and gold letters,
  fading out at each end, with your destination drawn as the game's own waypoint pin. Off by default; *Show the
  compass* in `/path` turns it on.
  ![The compass strip with the next turns and destination](screenshots/compass.png)

- **Find nearby services.** Open the minimap's tracking menu or the world map's and pick *Nearby services*, or use
  `/spfnear`. Vendors are grouped by what they sell: arrows, bullets, food, drink, bags, trade supplies, class reagents,
  and weapons and armour. Trainers are grouped by your own class, by portal training for mages, and by profession.
  It also lists battlemasters, repairs, innkeepers, banks, auction houses, flight masters, stable masters and the
  permanent cooking fires a recipe's fire requirement needs. Pick a
  group to route to the nearest friendly location in your installed QuestieDB. Arrows, shot, food and drink go to the best goods for your level sold around you; when better
  ones are sold farther away on your continent, a row under the group offers that trip with its own travel time.
  Dungeons and raids have a section of their own: every door on your continent, nearest first by travel time, and a
  row starts a journey to that door which ends when you go in.

  ![Better arrows farther away, under the Arrows row](screenshots/services_better.png)

- **Back to your corpse.** Release as a ghost and a red-orange dotted path, the colour of your corpse's tombstone,
  walks you back to it on the world map and minimap, round walls like any walk. Guide leads the way and the tracker
  reads *Return to your corpse* with the time and distance left. Your journey, or one another addon asks for while
  you are a ghost, waits and plans again from wherever you come back to life: at your corpse, at the spirit healer
  or from another player's resurrection. A corpse in another world map, such as a dungeon, gets no path. *Show the
  way to your corpse* in `/path` turns it off.

- **Docks on the world map.** Each pier gets the stock ferry icon and each zeppelin tower a matching
  zeppelin, on its zone and continent map. Hover one to see where each boat goes next, when it arrives and
  when it leaves, with its crossings drawn on the map. Docks too close to tell apart at the current zoom share
  one icon, and its tooltip names each pier by where it lies, and draws its routes on the map.
  Crossings between continents curve from dock to dock on the Azeroth map; closer maps show the sailing path.
- **On the minimap as well.** Docks, lifts, tram stations, portals and the town services ticked in the world map's
  filter appear on the minimap with the same icons
  and tooltips, and vanish at its rim like the game's own tracking icons. The goal you are heading for is the
  exception: beyond the rim, its mark waits on the rim in its direction, a little faded. *Transport* in the minimap's tracking
  menu (or `/path`) turns them off.
  ![Hovering Auberdine’s piers shows departures and draws their crossings on the map](screenshots/docks.png)

- **Lifts, the Deeprun Tram and portals.** The Great Lift, Freewind Post, Thunder Bluff and Undercity
  lifts, and both tram trains, count down like the boats (each landing or station is its own stop). The
  tram shows at its Stormwind and Ironforge entrances. Portals are marked with where they go.
- **Flight masters on the world map**, known and undiscovered, with the game's own flight point icons. Hover one
  for the flights from it and how long each takes: your own timed flights first, then the shipped times. Flight
  points you haven't found are grey, and so is every flight from one you haven't found.
- **In the map's filter menu.** *Flight Masters*, *Boat and Zeppelin Routes*, *Boats & Zeppelins*, *Lifts &
  Tram* and *Portals* turn each layer off; *Other Faction's Routes* shows the
  boats and zeppelins run by the other faction (anyone can ride them, but they are hidden by default).
- **The game's own quest markers.** While a journey draws, *Hide game quest markers* (on by
  default) takes the game's marker off the map for each quest a stop covers, so the stop stands for it once. Turn it
  off under Map marks or in the map's filter menu and every one of the game's markers and quest areas stays visible,
  showing the other places those quests can be done.
- **The next departures in the objective tracker.** Walk up to a dock, lift or tram station and a section
  appears beside your quests, counting down to the next arrival and departure of everything that calls there.
  On board, it shows where the boat calls next and when it arrives.
- **A heads-up when your boat is due.** A raid-warning banner, a sound and a flashing taskbar icon, half a
  minute before a timed boat reaches your dock and just before your own boat docks, for anyone waiting AFK.
- **Times from real rides.** Each route's loop time comes from the game's own path data, so one ride tells
  the addon where that boat is from then on. Ride a boat, lift or tram once and its schedule is recorded. Until
  then its dock says *no sighting yet*, and a journey counts half a loop as its wait, shown as *leaves in about
  2:45*. A flight is timed from take-off to landing, and that time is preferred over the shipped estimate from
  then on. A flight's remaining time counts down from how far along the drawn route you are, so it holds steady
  on a slow or fast ride.
- **Kept on your account.** A sighting stays until a newer ride of the same route replaces it, across sessions
  and characters. Timetables come from your own sightings, and nothing is sent to other players.

## With my other Forever addons

- **Adventure Guide's suggestions.** With Adventure Guide Forever on (a version whose API offers suggestions) and
  *Enable journeys* on, right-click a quest in the tracker or the quest log: under *Plan journey*,
  *Adventure Guide suggests* lists up to three of its suggestions as `[level] title`, in its own order. Choosing one
  starts it as Adventure Guide's own Start does. If its route has moved on since the menu opened, one chat line says
  so.

## Languages

The addon follows the game's language. Which languages it ships in, how they were translated and how to correct a
line are in [Locales/README.md](../Locales/README.md).

Outside the Chinese clients the game shows yards as metres, so distances do too. *Distances in metres* in Interface
labels them in metres with the game's own numbers, as those clients do.

## Feature detail

**Nearby services.** Vendors are listed by what they sell, with your own class trainer, profession trainers, battlemasters, portal trainers for mages, inns, banks, auction houses, flight masters, stables and repairs. Dungeon and raid rows are ordered by travel time and a dungeon row ends when you go in. Arrows, shot, food and drink are the best for your level, and a row under them offers better ones farther away. Arrows mark the NPC's nameplate when you get there. Pick a level under *Town services* in the map's filter menu and zone and city maps show the same services, each kind in its own icon, with a market stall where kinds share a spot; the minimap shows ticked kinds too. Right-click the map button for a quick checkbox menu of every service kind.

**Plan a journey.** *Key to plan a journey* in Guidance chooses Shift or Alt. A spot inside a dungeon or raid leads to its entrance. Walks round zones whose lowest level is 5 or more above yours, more firmly the higher the zone, and say so in the tracker when they can't. Your own journey starts again after a `/reload` or a relog, until it ends or you clear it. Hover the destination's pin on the world map for the same steps and, with the other faction's routes hidden, whether their boats would be at least two minutes faster.

**Follow your guide.** *Resume guide* returns to a guide after another journey, unless Adventure Guide's RestedXP display leads instead. Shift-click Shortest Path's launcher on a display bar such as Titan Panel to resume a RestedXP guide. Guidelime's and OpenXP's own arrows step aside while Shortest Path draws one. With Dugi Guides installed, *Follow Dugi guides* in Guidance follows its current step. *Follow Mountbound guides* (on by default) lets a Mountbound with the companion bridge send its step. With TomTom absent, other guides' TomTom waypoints start journeys here; with TomTom installed, *Follow TomTom's arrow* follows its arrow and *Use TomTom's arrow* points it at each step. FojjiCore's `/way` points start journeys too (*Follow FojjiCore's /way*). `/way` is written as for TomTom, and `/path way` always works.

![A guide route through Thelsamar](screenshots/stops.png)

The current stop lights up like a tracked quest.

**Guidance.** The arrow eases round to each new bearing. Click the current step to complete it manually; skipping a Hearthstone leaves it out for that journey. *Arrival distance* runs from 5 to 50 yards, and a map pin you set as the destination is cleared when you get there.

**Prompts and compass.**

![The current Hearthstone action](screenshots/cast_prompt.png)

The prompt clears as the journey continues.

![The compass dimmed with the next turn behind](screenshots/compass_behind.png)

The compass and the arrow dim when the next turn is behind you. Turn **Dim the arrow when facing away** off in Interface to keep the arrow at full brightness.

![The gold goal pin with a quest's objectives, and the compass tinted green](screenshots/arrival.png)

In a quest's area the arrow becomes the gold goal pin with the quest's objectives under it, and the compass turns green. Move and resize the strip separately from the tracker; Shift-drag, or rest the pointer on it and use the arrow keys, to place it to the pixel.

## More limits

- The game gives no player height, so standing still at a lift's landing right after a ride, the tracker can name the landing you rode from until you step off it.
- The game says whether you can mount only where you stand, so a walk through a cave or other indoor stretch is timed at your mounted speed.
- `/path debug` keeps a trace of your ride matching, for a ride that was not recorded.
