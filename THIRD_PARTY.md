# Third-party inputs

Everything Shortest Path Forever is built from that it did not write itself: where each comes from, where its pin
lives, its licence, and whether any of it reaches the zip players install. A pin is named by the constant that holds
it, so a data refresh that moves the pin never leaves this file behind. The addon itself is GPL-3.0-or-later
([LICENSE](LICENSE)).

## Ships in the zip

| Input | Used for | Pin | Licence |
|---|---|---|---|
| WoW: Forever client tables, via [wago.tools](https://wago.tools) | Taxi paths, transports, lifts, portals, teleports, food and drink items, profession spells, and the items those spells consume, in `Data/*.lua` | `BUILD` in `tools/gen_routes.py` (`tools/gen_transit.py` and `tools/gen_services.py` import it) | Blizzard Entertainment's game data |
| [CMaNGOS classic-db](https://github.com/cmangos/classic-db) | Portal and teleport destinations, transport spawns and periods, trainer NPCs and spells, vendor inventories, and the heights of NPC and quest object spawns in `Data/*.lua` | `DB_REV` in `tools/gen_transit.py` (`tools/gen_services.py` and `tools/gen_heights.py` import it) | GPL-3.0 |
| [CMaNGOS mangos-classic](https://github.com/cmangos/mangos-classic) | The transport timetable model and flight speed, reimplemented in `tools/gen_routes.py` and `tools/gen_transit.py` | Cited by source file in those scripts; no code copied | GPL-2.0-or-later |
| [InFlight](https://github.com/LudiusMaximus/InFlight) | Recorded flight durations in `Data/Taxi.lua` | `INFLIGHT_REV` in `tools/gen_transit.py` | MIT |
| [Polestar](https://github.com/fitzforge/polestar) by Fitz | Player-recorded capital trails and building floors in `addon/Polestar_Nav/Trails/Trails.lua`, used with permission to generate `tools/RoadTrails.lua` and bake node coverage in `Data/RoadEdges.lua` | `POLESTAR_REV` in `tools/gen_roads.py`: `efce20f7ff9ffd76a3104a28661ad0911a96c1c0` | GPL-3.0-or-later |
| [Polestar](https://github.com/fitzforge/polestar) by Fitz | Reviewed road texture list in `data/road-textures.json`, used with permission as the road textures in `tools/gen_roads.py` | `data/road-textures.json` at build 1.60.1.70425 | GPL-3.0-or-later |
| [Polestar](https://github.com/fitzforge/polestar) by Fitz | Drawn search priority and entrance-graph walking sketches adapted with permission from `Polestar_Nav/Routing/PathJobs.lua` and `Polestar_Nav/Routing/Path.lua` | Polestar_Nav 0.4.1.1 (CurseForge file 1744437) | GPL-3.0-or-later |
| Local client terrain, baked with TrinityCore's tools and the player's collision limits from benilla-re | The walkable cells, their steep down-only ground, steps and ledge drops in `Nav/*.lua` (`tools/baker/README.md`) | `TRINITY_REV` in `tools/baker/bake.sh` and the client build baked | Derived data, GPL-3.0-or-later; Blizzard's EULA applies to the client files |

No embedded libraries ship. `media/` is this addon's own: the icon is drawn in `media/icon.svg`, the feathered
`Dot.tga` is the route-stroke brush, `Zeppelin.tga` is the zeppelin map marker, `Pin.tga` is the gold goal pin and
`PinInactive.tga` its bronze untracked twin, and `TownGroup.tga` is the town services group pin: a market stall for a
pin that stands for more than one NPC, generated from `tools/pin_source/town-group.png` by `tools/export_pin.py`, as
are the pins from `tools/pin_source`. All of it is original art made for this addon with AI assistance and no
Blizzard art. The numbered step markers are ForeverCore's own (`ForeverCore.Art.Marker`, `Ring` and `Diamond`), drawn
by its `tools/export_markers.py`, so one addon's step looks like the next. Boat markers use Blizzard's
`flightmasterferry` atlas, which has no zeppelin equivalent.
`Locales/*.lua` are machine translated, using the client's own GlobalStrings for the pinned build (via wago.tools)
as the glossary for game terms; eight frFR lines are Brainc3ll's.

## Read in game, never bundled

| Input | Used for | Licence |
|---|---|---|
| QuestieDB, if installed | Quest givers and objectives as route goals | QuestieDB carries no licence; nothing is copied |
| TomTom, RestedXP Guides, Guidelime and OpenXP, if installed | Waypoints and guide steps, through their public APIs | Their own; nothing is copied |
| Dugi Guides, if installed | Its current guide step, read from the viewer's own arrow tables | All rights reserved; no code, art or guide data is copied or bundled |
| Zygor Guides, if installed | Its current waypoint, read from its pointer, and its current step's quests | All rights reserved; no code, art or guide data is copied or bundled |
| TomTom's API, while TomTom is not installed | `Core/TomTom.lua` answers guide addons' TomTom calls, and `/way` reads its arguments as TomTom does | Our own code; only TomTom's public call names and `/way` syntax are followed |
| Adventure Guide Forever and Tweaks Forever, if installed | The RestedXP hand-off, and class trainers for nearby services, through their public APIs | GPL-3.0-or-later |

## Build and test only

| Input | Used for | Pin | Licence |
|---|---|---|---|
| [TrinityCore](https://github.com/TrinityCore/TrinityCore) with its vendored CascLib (MIT) and Recast/Detour (zlib) | Terrain extraction for the navigation bake, fetched and patched in `tools/baker/`; its `Player::HandleFall` sets the 14.57 yard fall limit | `TRINITY_REV` in `tools/baker/bake.sh` | GPL-2.0-or-later |
| [benilla-re](https://github.com/samwhosung/benilla-re) | The player's collision limits in the navigation bake, from `systems/collision/walking.md`: the 50 degree walkable slope, the 2.0 yard step, and the 61.6 degree settle sweep that makes steeper ground down-only | Cited by document and address in `tools/baker/README.md`; no code copied | MIT OR Apache-2.0 |
| [WoWDBDefs](https://github.com/wowdev/WoWDBDefs) | Reference for the Forever table layouts the baker reads | The commit linked in `tools/baker/README.md` | CC BY-SA 4.0 |
| [Blizzard UI source](https://github.com/Gethe/wow-ui-source) | The map and spinner specs, fetched into `tools/.cache/` | `revision` in `tools/fetch_blizzard_ui.sh`; the simulator pin in `tools/forever_sim/fetch.py` | Blizzard Entertainment's; fetched, never committed |
| [Ketho's WoW API annotations](https://github.com/Ketho/vscode-wow-api) | lua-language-server types in `tools/typecheck.sh` | `revision` in `tools/typecheck.sh` | MIT |
| [forever_tools](https://github.com/cjber/forever-core/tree/main/.agents/skills/wow-forever-addon/tooling/forever_tools) | Shared lints, release checks and the generated-data gate, vendored in `tools/forever_tools/` | `revision` in `tools/forever_tools/MANIFEST.json` | MIT |
| [forever-core/tools/wowmock](https://github.com/cjber/forever-core/tree/main/tools/wowmock) and the client art it fetches | `tools/screenshots.py` | `FOREVER_CORE` (a local forever-core checkout); UI art at `UI_ART_BUILD` in `tools/screenshots_art.py`, map content at `BUILD` in `tools/gen_routes.py` | MIT; the art is Blizzard Entertainment's, fetched at build time and committed only as it appears in `docs/screenshots/` |
| Ko-fi's Support me on Ko-fi button | The support button in the README (`ko-fi.com/img/githubbutton_sm.svg`) and its PNG render, `docs/kofi-button.png`, in the store description | None: the README links Ko-fi's live file; the PNG is rendered from it | Ko-fi's brand asset, used as Ko-fi provides it for linking to a Ko-fi page |
| `docs/github-sponsors-button.png` | The GitHub Sponsors button in the README and store description; drawn here to match the Ko-fi button, with the heart from GitHub's [Octicons](https://github.com/primer/octicons) and the Adwaita Sans font | None | Octicons: MIT; Adwaita Sans: SIL OFL 1.1 |
| `docs/discord-button.png` | The Discord button on the store page; drawn in forever-core with Discord's logo from [Simple Icons](https://simpleicons.org) and the Adwaita Sans font | None | Simple Icons: CC0; Adwaita Sans: SIL OFL 1.1; the logo is Discord's, used to link to a Discord server |

CI tools (StyLua, ruff, luacheck, shellcheck, shfmt, lua-language-server, actionlint, zizmor, gitleaks, the BigWigs
packager) are pinned in `.github/workflows/` and `tools/typecheck.sh`, except luajit and luacheck, which come from the runner's apt; they build and check the addon and are never
part of it.

## Players

Credit for the reports and requests behind the addon.

| Who | What | Notes |
|---|---|---|
| [Ironship](https://github.com/Ironship) | Less background work on quest pins while the world map is closed | GitHub, #1831 |
| [Ironship](https://github.com/Ironship) | The route line stays on its stops in OpenMap's controller view | GitHub, #1830 |
| [Ironship](https://github.com/Ironship) | Route dots and jump marks stay sharp on a zoomed map | GitHub, #1829 |
| [Ironship](https://github.com/Ironship) | Following a party member works again after stopping | GitHub, #1823 |
| [wonderer80](https://github.com/wonderer80) | Lifts, the tram, portals and piers named in your language | GitHub, #1774 |
| [diegodiaz1256](https://github.com/diegodiaz1256) | The arrow and compass keep a place in each Edit Mode layout | GitHub, #1810 |
| [babyhuey](https://github.com/babyhuey) | The compass marks only where steps end again, with that setting on | GitHub, #1877 |
| rakmarok | The compass marks only where steps end again, with that setting on | Discord, #1872 |
| TT\_El\_Barto | No lone Quests tab on the world map with the Nearby services tab off | CurseForge, #1875 |
| [monbyte](https://github.com/monbyte) | Journeys to spots between zones where the game names only the continent | GitHub, #1881 |
| user\_w5bo7tszfxt86tzt91556 | The arrow moves on from a bend passed beside a sloped path | CurseForge, #1873 |
| rakmarok | A minimap town service pin no longer errors after a profession change | Discord, #1878 |
| user\_qzo3ysqfahi3ky3a | Journeys pause inside dungeons and raids even when the destination is inside | CurseForge, #1866 |
| [nikileg](https://github.com/nikileg) | Walks to dungeon doors under hills end at the door | GitHub, #1827 |
| [kolick123](https://github.com/kolick123) | Follow the current walk with a trail of lights on the ground ahead | GitHub, #1578 |
| [icouldonlygetthisname](https://github.com/icouldonlygetthisname) | Follow Zygor only while the guide window is open | GitHub, #1598 |
| [icouldonlygetthisname](https://github.com/icouldonlygetthisname) | Follow Zygor to the step's goal, not its route hop | GitHub, #1599 |
| [kabushiki](https://github.com/kabushiki) | Permanent cooking fires in Nearby services | GitHub, #1542 |
| [babyhuey](https://github.com/babyhuey) | Opt-in setting that takes the journey's next flight | GitHub, #1559 |
| [rml9ty](https://github.com/rml9ty) | Companion addons can register custom one-way portal routes | GitHub, #1562 |
| user\_bn55z02pxfp9jguy | Routes stay in Timbermaw Hold after a fight | CurseForge, #1814 |
| n0kz | Display-bar launcher with shift-click to resume the RestedXP guide | CurseForge thread 100074385, #1534 |
| [Gieryic](https://github.com/Gieryic) | Walks with Follow roads on calculate in a fraction of the time | GitHub, #1330 |
| 97Buckeye | Walks with Follow roads on calculate in a fraction of the time | CurseForge thread 8783352, #1330 |
| [Ambushfall](https://github.com/Ambushfall) | Ironforge map clicks end on the city floor | GitHub, #1793 |
| user_ly2uawd9cubkvyzq | Walks with Follow roads on calculate in a fraction of the time | CurseForge thread 8784466, #1330 |
| Enel3008 | Walks with Follow roads on calculate in a fraction of the time | CurseForge thread 100000263 (adventure-guide-forever), #1330 |
| irspeshal | A TomTom waypoint you stopped following no longer starts a journey again at login | CurseForge thread 100081800, #1547 |
| reallysketch | A RestedXP route no longer drops between waypoints | Discord, #1520 |
| pala1 | RestedXP guides keep one destination while the step stays | Discord, #1520 |
| KonungrJoe | /path clear ends the current journey | CurseForge |
| user_g6ekag6wehbsf49n | The report menu opens over map pins, so map marks can be cleared | CurseForge |
| [colsephiroth](https://github.com/colsephiroth) | Journey-key clicks on Questie minimap icons plan a journey | GitHub, #1496 |
| xalic | No Lua error hovering Questie minimap icons | Discord thread 1577993580763553812, #1498 |
| [brentpaterson](https://github.com/brentpaterson) | Engineering teleporters in journeys | GitHub, #1484 |
| aedionek | Mage teleports with the reagent economy on | CurseForge comment 100060598, #1501 |
| [wfournier](https://github.com/wfournier) | Steadier routes near a quest zone's edge | GitHub, #1483 |
| girad0r | General goods vendors are no longer listed as reagent vendors | Discord, #1869 |
| deathmvp1 | The first segment stays put while you walk | CurseForge comment 100040263, #1483 |
| TheoTheFox | The first segment stays put while you walk | CurseForge comment 100043141, #1483 |
| Winkles494 | Nearby services stay on your side's towns | CurseForge comment 100048101, #1499 |
| ale1max | Less memory over a long session | CurseForge comment 100045516, #1500 |
| GamingExports | Destinations picked in combat are queued and their line shows | CurseForge comment 100017277, #1413 |
| fredranger | Flight times only count flights flown from end to end | Discord, #1421 |
| static2290 | Start Journey stops while following a map pin | Discord, #1410 |
| static2290 | Add Journey stops directly from the map | Discord, #1411 |
| static2290 | Remember Journey stops and resume the remaining route | Discord, #1412 |
| [hailtohell](https://github.com/hailtohell) | Other addons can draw walks from your floor | GitHub, #1409 |
| forleong | TomTom arrow handoff with the RestedXP bridge | CurseForge thread 100011835, #1390 |
| Rhyaz | The arrow follows the focused quest, and Nearby services bring it back | CurseForge thread 100030065, #1461 |
| Kleator1 | English zone names work in /way on other languages | CurseForge thread 100029532, #1462 |
| xh43k | A switch for routing to the map pin | Discord, #1391 |
| Nedula | Minimap walking route size | CurseForge thread 8778371; #1281 |
| alexaroth | One destination pin on OpenMap | Discord; #1267 |
| alexaroth | Routes to the zone clicked in OpenMap | Discord; #1268 |
| icouldonlygetthisname | Arrow choice for RestedXP journeys | GitHub, #1265 |
| user\_u3k9hweaatfhnjs0 | Profession trainer icons, weapon masters and service filters | CurseForge comment 8734926, thread 8731864; #952 |
| treadpool | Undercity journeys leave the city by a lift | CurseForge thread 8729181; #923 |
| user\_g496wu46adiwjuc5 | Hearthstone map button respects Use Hearthstone | CurseForge thread 8732965; #951 |
| emmiehbun | Walking routes over Westfall ridges | CurseForge thread 8733369; #950 |
| VolomonBeddarm | Walking routes up impassable Barrens terrain | CurseForge thread 8724226; #897 |
| VolomonBeddarm | Uphill guidance around Barrens ridges | CurseForge thread 8724226; #1732 |
| zhega | Nearby services can show only learned professions | CurseForge thread 8727763, #914 |
| [catubba](https://github.com/catubba) | Journey legs name where they start and end; journey and guidance places carry height | GitHub; #782, #959 |
| Hatemost | Resume the RestedXP guide from a macro | CurseForge thread 8697686; #786 |
| JaidyEU | Resume the RestedXP guide from a macro | CurseForge thread 8722510; #786 |
| [Chulf58](https://github.com/Chulf58) | Walking times between places for other addons | GitHub; #913 |
| [Chulf58](https://github.com/Chulf58) | Walking paths for other addons to guide along | GitHub; #1026 |
| [embiem](https://github.com/embiem) | Separate Hearthstone and class teleport switches | GitHub; #775 |
| [InfamousMunky](https://github.com/InfamousMunky) | The Hearthstone switch outside settings | GitHub; cjber/adventure-guide-forever#707 |
| user_6q0jf3zanigk317s | Journeys avoid opposing-faction guarded lifts | CurseForge thread 8726893, #911 |
| kaelr1 | Transmogrifiers in Nearby services and map pins | Discord, #909 |
| user\_lsqt69ps7bgb5p7e | Journeys with several chosen stops | CurseForge thread 8705002, #846 |
| Enel3008 | Choose how strongly journeys prefer roads | CurseForge thread 8705155, #848 |
| user\_lsqt69ps7bgb5p7e | Farming tours through GatherMate2 recorded locations | CurseForge; thread 8705002; #847 |
| [azure463](https://github.com/azure463) | Choose whether journeys use water walking | GitHub; #878 |
| AsimRamay | Journeys recover after walking away without boarding a boat | GitHub; #764 |
| nookie909 | Reported the removed Stormwind to Dalaran portal | CurseForge; thread 8682913; #684 |
| Zerhathos | Reported a navigation marker remaining with the arrow off | CurseForge; thread 8706138; #881 |
| jakerist | Destination pin step line follows the journey | GitHub; #875 |
| cobalt\_44 | Nearby services tab can be hidden | CurseForge; #767 |
| Xeteskian | Nearby services tab can be hidden | CurseForge; #767 |
| DaFrozenMage | Nearby services tab can be hidden | CurseForge; #767 |
| user\_zbqhuuoypkkr46x1 | Nearby services tab can be hidden | CurseForge; #767 |
| Fitz | Walks checked at both ends | GitHub; #144 |
| TRDeadbeat | Gamepad interface no longer freezes or blocks | CurseForge; #158 |
| tallsmartman | Gamepad interface no longer freezes or blocks | CurseForge; #158 |
| Sol\_Deus | Gamepad interface no longer freezes or blocks | CurseForge; #158 |
| Zavian | Shift-click map pins no longer block chat links | GitHub; #134 |
| Osipanda | Routes use Forever's new boats | GitHub; #84 |
| Nightwind416 | Movable tracker and compass | GitHub; #76 |
| wfournier | Tracker and compass scale | GitHub; #122 |
| The\_\_\_Fast | Fixed a phantom flight path | CurseForge |
| The\_\_\_Fast | A minimum Hearthstone saving | CurseForge |
| cidolfus27 | Journeys follow RestedXP guides | CurseForge |
| Alex21xx | Choice of yards or metres | CurseForge; 1.14.0 |
| Alex21xx | Resume guide returns to the current step | CurseForge; 1.14.0 |
| Alex21xx | Complete this step ticks a step off | CurseForge; 1.14.0 |
| Alex21xx | Minimap button opens the settings | CurseForge; 1.14.0 |
| Alex21xx | Right-click a flight master marks it known | CurseForge; 1.14.0 |
| Alex21xx | Connecting flights only through known points | CurseForge; 1.15.0 |
| o0saw0o | Hide journey steps and arrow, keep the map route | CurseForge |
| Merlinqt | Map icon sizes | CurseForge |
| Maggew | Fixed the division-by-zero route error | CurseForge; 1.15.0 |
| Maggew | Destination pin names the current step | CurseForge; 1.15.0 |
| Maggew | Optional background behind the compass | CurseForge; 1.15.0 |
| Maggew | Finer compass placement | CurseForge; #160 |
| Maggew | Arrow keys nudge the compass | CurseForge; 1.17.0 |
| team\_Brigade | Hide the empty tracker's title | CurseForge |
| phear | Hide the empty tracker's title | CurseForge |
| Testvonfarkle | Hide the empty tracker's title | CurseForge |
| rydoc | Fixed the Journey collapsing into the quest tracker | CurseForge |
| Joster91 | Fixed the Journey overlapping the quest tracker | CurseForge |
| Joster91 | No more waypoint spam at level-up | CurseForge; #245 |
| deathmvp1 | Guidelime guides can lead the journey | CurseForge; #506 |
| saikoso | Fixed the missing Dalaran–Stormwind portal route | CurseForge; #226 |
| Ragnarok11B | Quest tracker movable after hiding journey steps | CurseForge; #227 |
| GenericP | Plan to a spot under a Questie icon | CurseForge |
| GenericP | Journeys start from TomTom waypoints | CurseForge |
| [Brainc3ll](https://github.com/Brainc3ll) | Eight French translation lines | GitHub; cjber/legacy-forever#99 |
| [Mouchoir](https://github.com/Mouchoir) | Fixed the arrow hidden behind the game's marker (code) | GitHub; #224, PR #225 |
| [z1ck](https://github.com/z1ck) | Travel journal starts off | GitHub; #269, #270 |
| Oxds | Walking route line colour | CurseForge; #411 |
| sean16981 | Key bindings for journey actions | GitHub; #412 |
| Stiandresius | Zeppelin pin no longer vanishes when zoomed | CurseForge; #393 |
| Stiandresius | Zeppelins get their own dock icon | CurseForge; #394 |
| Stiandresius | Zeppelin pin drawn in the right zone | CurseForge; #414 |
| aryaxo | Hint when a flight would be quicker | GitHub; #539 |
| Exo\_NA | Unknown flight points no longer marked as known | CurseForge; #555 |
| legortiz | Unknown flight points no longer marked as known | CurseForge; #555 |
| JohnChrin | First journey after login no longer stalls | GitHub; #317 |
| wheelbarrel00 | Column stays clear of EQ Objective Tracker's list | GitHub; #395 |
| lkshrk | Tracker header no longer opens the map in combat (code) | GitHub; #444, PR #445 |
| HeartOfD2 | Waypoint UI bends land on the route | GitHub; #454 |
| rml9ty | Long journeys to another continent appear | GitHub; #516 |
| hwalflor | Lighter map redraw while zooming | GitHub; #529 |
| chris-chrysos | Flights only between known flight points | GitHub; #537 |
| Quantity-4 | Unknown flight points no longer marked as known | GitHub; #555 |
| Bolton\_wow | Unknown flight points no longer marked as known | CurseForge; 8673972 |
| Aldericdevir | Journeys to quests with only a start pin | GitHub; #629 |
| joaocjesus | Controller route waits for the map to close (code) | GitHub; #581, PR #580 |
| jakerist | Destination pin points the right way | GitHub; #624 |
| MacieGx | Stop right-clicks work first time (code) | GitHub; #542, PR #533 |
| MacieGx | Walks start and end on your floor (code) | GitHub; PR #574, PR #696 |
| MacieGx | Nearby goods suit your level (code) | GitHub; PR #601 |
| MacieGx | Your own profession trainers come first (code) | GitHub; PR #704 |
| borick7318 | Metres match the game's distances | Discord; #668 |
| cotijelucie | Hide travel marks on the world map | Discord; #635 |
| cotijelucie | Town services drawn on the world map and a map checkbox for each Nearby service | Discord; #739, #866 |
| sampconrad | Arrow becomes a pin on arrival | CurseForge; #627 |
| jixxor | Stormwind walks follow the streets | Discord; #602 |
| Gaafah | Option to hide the walking line | CurseForge; #576 |
| \_spada | Journey steps can leave the tracker | Discord; #563 |
| vladsnz | No second marker beside the character | CurseForge; #531 |
| macwire | Option to follow roads | CurseForge; #498 |
| scraak | Routes through a party mage's portals | CurseForge; #353 |
| overspark | In-world destination pin | CurseForge; #271 |
| TeeRKee | Route for the tracked quest on the minimap | GitHub; #466 |
| Speaker1264 | Combat Text taint fixed | GitHub; #457 |
| SuubzTV | Fixed the RestedXP guidance regression | CurseForge; #458 |
| Fel7 | Build a path returns to the quest menu | CurseForge; #459 |
| kragmars | Objective lines under the arrow and pin | Discord; #660 |
| spidersylar | Known flight points kept per character | CurseForge; #685 |
| Acem | Known flight points kept per character | CurseForge; #685 |
| tgkGate | Fixed the path job yield error | CurseForge; #717 |
| user\_efwsfml273dlvfm5 | Fixed the remaining path job yield error | CurseForge; #803 |
| IronmanBG | Plan journey back in Kaliel's Tracker | CurseForge; #718 |
| vladsnz | Quest list More options works with a controller | CurseForge; #788 |
| vcatalin | ForeverCore bundled in the download again | GitHub; #731 |
| sdtom | Town service pins wear their own icons | CurseForge; #794 |
| Bervath | Town service pins wear their own icons | CurseForge; #794 |
| Blast22 | Guidance no longer flickers between two objectives | CurseForge; 8693782 |
| user_sggieekz05hc7uxt | Guidance no longer flickers between two objectives | CurseForge; 8685196 |
| kindguydev | Guidance no longer flickers while a guide re-points | Discord; #693 |
| kindguydev | Guidance no longer restarts when another addon points at the same destination | Discord; #826 |
| user_sggieekz05hc7uxt | Guidance no longer restarts when another addon points at the same destination | CurseForge; 8685196 |
| [hervad](https://github.com/hervad) | No more short hitches during play | GitHub; #759 |
| [caghanpekin-prog](https://github.com/caghanpekin-prog) | No more brief stutters during play | GitHub; #772 |
| Zwaffelmagic | Clear the destination on arrival | CurseForge; #733 |
| CptShooter | Hide the objective lines under the arrow | CurseForge; #691 |
| user\_10oietw0rdrgk4le | Hovering the minimap map pin no longer errors | CurseForge; #824 |
| ubrider | Hovering the minimap map pin no longer errors | CurseForge; #824 |
| ubrider | Manual destinations keep priority over RestedXP updates | CurseForge; #905 |
| adamjford | Walking guidance to the reachable approach in Riverglades | #1491; #1732 |
| ubrider | Steering room on uphill walking routes | CurseForge thread 8777833; #1283, #1732 |
| Drusangus | An arrow pointing straight to the destination | CurseForge; #904 |
| Drusangus | Native navigation for direct destination guidance | CurseForge thread 8721920; #940 |
| cwebbx | Journeys start from a focused quest or map pin | CurseForge; #687 |
| lone\_viking1921 | Journeys start from a focused quest or map pin | CurseForge; #687 |
| Nivlemoth\_Nathrezim | Horde walks stay out of Southshore | CurseForge; #719 |
| Lůca [Luutsa] | Town services of the same kind share one icon | Discord; #812 |
| esc\_return | Arrow follows the walk with only step ends marked | Discord; #817 |
| MrOxiMoron | The game's quest markers can stay on the map during a journey | CurseForge; #871; thread 8698185 |
| Zhiroc | A choice of key for planning a journey from a map click | CurseForge; #882; thread 8712334 |
| Zhiroc | Clarify how map clicks choose quest givers and flight masters as destinations | CurseForge; #1290; thread 8778592 |
| Crypa7 | Walk to a new flight master before flying | CurseForge; #868; thread 8706618 |
| ghuff07 | Dugi Guides can lead the journey | CurseForge; #689 |
| nimri82 | The public guidance point for RestedXP-Navigator | CurseForge; #777 |
| [cmartin303](https://github.com/cmartin303) | Short walks through Ironforge keep nearby doorways | GitHub; #910 |
| [lukehmu](https://github.com/lukehmu) | Journey clicks in the corners of a square minimap | GitHub; #1152 |
| [cmartin303](https://github.com/cmartin303) | Walks from a pier can start on it | GitHub; #889 |
| [cmartin303](https://github.com/cmartin303) | Followed roads hold through bends and gaps | GitHub; #891 |
| [cmartin303](https://github.com/cmartin303) | Faint and narrow roads stay connected | GitHub; #893 |
| Hex_512 | A turned-off ForeverCore is named when you try Shortest Path | CurseForge; #996 |
| klessky92\_ | A turned-off ForeverCore is named when you try Shortest Path | CurseForge; #996 |
| user\_nj1mf9vmj5vyv6iu | Walking directions while long routes are checked | CurseForge; #997 |
| [ScottWilson0903](https://github.com/ScottWilson0903) | Druid flight path used for Alliance journeys | GitHub; #1010 |
| mrhumid | Loch Modan walks use the Dun Algaz tunnel | Discord; #1011 |
| PrinceOfPromise | Loch Modan walks use the Dun Algaz tunnel | CurseForge thread 8761572; #1011 |
| user\_0dz6gz97l7u8znua12954 | No empty Boats header near enemy docks | CurseForge; #1017 |
| [Gieryic](https://github.com/Gieryic) | Adjustable off-path tolerance for walking | GitHub; #1033 |
| borick7318 | Click the cast prompt's icon to travel | Discord; #1035 |
| row023 | Trade District walks start on the street | Discord; #1046 |
| FalconDS9 | Only your chosen key plans a map journey | CurseForge; #1050 |
| karrier\_user\_slouyac50poxg707 | Only your chosen key plans a map journey | CurseForge thread 8693411; #1050 |
| kaelr1 | Boat rows show the right destinations | Discord; #1057 |
| Marlynnie | Theramore routes no longer sail off and back | CurseForge thread 8749092; #1062 |
| vibblez | Hinterlands walks take the direct path | Discord; #1063 |
| dumbdavid | Journey clicks say when journeys are off | Discord; #1076 |
| user\_8hw6almdkhj2amgo | Forever's trainers listed in Nearby services | CurseForge; #1082 |
| user\_pznv13y5espypdlg | A switch to hide the cast prompt | CurseForge; #1086 |
| Pharadigm | Shift-click shows the Waypoint UI marker again | CurseForge; #1092 |
| [smsunarto](https://github.com/smsunarto) | Waypoint UI markers start with journeys (code) | GitHub; PR #1009 |
| \_spada | Long walks no longer lose to short flights | Discord; #1102 |
| [itsthatguy](https://github.com/itsthatguy) | Lighter processor use on walking journeys (code) | GitHub; PR #1097 |
| KariArisu | Arrow returns beside Waypoint UI's marker | CurseForge; #1124 |
| user\_391rfqgumztl83m4 | No journey tooltip covering the minimap | CurseForge thread 8757234; #1128 |
| Banantwist | No journey tooltip covering the minimap | CurseForge thread 8757234; #1128 |
| znke | No journey tooltip covering the minimap | CurseForge thread 8757685; #1128 |
| Freaky\_Fred1 | Waypoint stays at the step's destination | CurseForge; #1138 |
| user\_qtzuiuer28ngqgnt | Journeys no longer load forever | CurseForge; #1141 |
| syrieal | A switch to hide the Shift-click hint | CurseForge; #1142 |
| [lukehmu](https://github.com/lukehmu) | Clearer label for the journeys setting | GitHub; #1150 |
| [lukehmu](https://github.com/lukehmu) | World map icons hide in combat | GitHub; #1151 |
| user\_mtserwgidj8lchpp | Switch off map pins and route lines | CurseForge; #1153 |
| .r.c.j | Stormwind walking routes plan sooner | Discord; #1154 |
| PrinceOfPromise | Nearby travel times show sooner after reload | CurseForge; #1159 |
| user\_lcyuz0oeo02at06036285 | No second arrow beside the character | CurseForge; #1161 |
| TT\_El\_Barto | Flight masters keep other networks' known points | CurseForge; #1165 |
| [AdrianOrenstein](https://github.com/AdrianOrenstein) | Casting no longer causes route lag spikes | GitHub; #1233 |
| [rml9ty](https://github.com/rml9ty) | A switch for the minimap journey key hint | GitHub; #1241 |
| antarek | Trainer journeys skip trainers with nothing left | CurseForge; #1245 |
| user\_lfc6afjgqiurfo3964026 | RestedXP keeps its own steady arrow | CurseForge thread 8765918; #1246 |
| lumpi_lumpi | Follow Zygor guides | Discord; #1247 |
| [HeartOfD2](https://github.com/HeartOfD2) | RestedXP journeys mark each bend again | GitHub; #1254 |
| Bervath | RestedXP journeys mark each bend again | CurseForge thread 8771732; #1254 |
| [JanitorHead](https://github.com/JanitorHead) | Shift-click past the map's edge passes on (code) | GitHub; PR #1274 |
| jaidy_ | Arrow returns for standalone RestedXP guides | Discord; #1296 |
| bradeckz | Arrow returns for standalone RestedXP guides | Discord; #1296 |
| EPSH | Arrow returns for standalone RestedXP guides | CurseForge thread 8771759; #1296 |
| alexaroth | Flight master pins across OpenMap's stitched view | Discord; #1299 |
| therealdoctordave | Arrow off leaves no TomTom marker | Discord; #1301 |
| alexaroth | The route stays on the map in combat | Discord; #1302 |
| [hwalflor](https://github.com/hwalflor) | Add-ons can hide the route arrow (API) | GitHub; #1308 |
| xh43k | Minimap trail switch is easier to find | CurseForge thread 8783179; #1309 |
| TechnoHunter | No tracker error from repeated departures | CurseForge thread 8785047; #1310 |
| konasek20 | No tracker error from repeated departures | Discord; #1310 |
| jaidy_ | Routed arrow keeps leading after quest turn-ins | Discord; #1311 |
| Zhiroc | One right-click clears a journey | Discord; #1312 |
| [farbod21](https://github.com/farbod21) | Readable tracker text beside shrunken fonts | GitHub; #1334 |
| thefarbod | Readable tracker text beside shrunken fonts | Discord; #1335 |
| xh43k | Ctrl-click map pins plan journeys with OpenMap | Discord; #1336 |
| xh43k | Clearing quest focus ends its journey | Discord; #1340 |
| xh43k | Quick Nearby services button on the map | Discord; #1342 |
| [SelkieMoejun](https://github.com/SelkieMoejun) | Tracker text stays readable with EllesmereUI | GitHub; #1343 |
| xh43k | Deleting a map pin ends its journey | Discord; #1348 |
| aoulacg23211 | Older saves keep their RestedXP arrow | CurseForge thread 100007129; #1349 |
| forleong | Option to use TomTom's arrow for journeys | CurseForge; #1350 |
| geno1 | Custom road allowance no longer slows routes | Discord; #1355 |
| wesslan | Tracker text keeps its shadow | CurseForge thread 100006133; #1357 |
| JRBVoodoo | One pin for OpenMap quest routes | CurseForge; #1366 |
| user\_tr1cy1rhqvkqen5u63977 | Walking routes can be dotted or solid | CurseForge thread 100001405; #1367 |
| xh43k | Mailboxes in Nearby services | CurseForge thread 100002349; #1368 |
| Rayve0Black | Mailbox icons on the world map | CurseForge thread 100013325; #1373 |
| Wraith12 | Skip a farming stop from the tracker | CurseForge; #1394 |
| kaelr1 | Hide the journey tracker from its menu | Discord; #991 |
| puglife_636 | The screen compass starts off | CurseForge thread 8735296; #985 |
| markits | Each town service has its own map icon | CurseForge thread 8736988; #985 |
| user\_h1s2g8ruvulbm6909075 | ForeverCore ships inside Shortest Path | CurseForge thread 8754508 |
| Crazy\_Yew\_Trees | Routes keep out of zones far above your level | CurseForge thread 8716692; #897, #1007 |
| schmelbertina | Routes keep out of zones far above your level | CurseForge thread 8719289; #897, #1007 |
| [bhuddleston42](https://github.com/bhuddleston42) | Held guide stops keep their arrival pin when starting inside the area | GitHub pull request |
| westor3 | Walks to another addon's portal are timed as their own walk | CurseForge, #1804 |
| says_ | Lower frame rate while a route is worked out | CurseForge, #1805 |
| glorifik | Lower frame rate while a route is worked out | CurseForge, #1805 |
| Dentrium | Lower frame rate while a route is worked out | CurseForge, #1805 |
| [jakobdylanc](https://github.com/jakobdylanc) | Cooking fires stand where they should | GitHub pull request; #1892 |
| [jakobdylanc](https://github.com/jakobdylanc) | Journeys count your mount's speed before you mount | GitHub pull request; #1893 |
| [jakobdylanc](https://github.com/jakobdylanc) | The arrow catches up after a shortcut | GitHub pull request; #1894 |

## Inspired by

Credit for the addons and projects an idea came from.

| Who | What | Notes |
|---|---|---|
| [Polestar](https://github.com/fitzforge/polestar) by Fitz | Ideas for many features | The optional in-world ground trail, including its reference field of view and standing camera height, hearthstone learning, journeys after `/reload`, the fallback arrow, flight tooltips, instance routing, compass time, minimap rim, own map frames, the shared report window and tooling, and, for caves and cities, placing each service on its own floor, lifts as wait steps, and walking to a cave's mouth before its inside. GPL-3.0. Inspired only; no code was copied. Fitz is welcome to use our code. |
| [AzerothGPS](https://github.com/AzerothGPS/AzerothGPS) | Caves and cities as a test target | Its per-floor Undercity guide and its cave and mine catalogue, as the places every walk must reach. Inspired only; no code or data was copied. |
| Ding! by Yendi | Walks that keep out of zones far above your level | Inspired only; no code was copied. |
| Travelcraft (CurseForge) | Rides that shorten walks through high-level zones | #1007. Inspired only; no code was copied. |
| [BV Addon Suite - Routing](https://www.curseforge.com/wow/addons/bv-addon-suite-routing) | Walks that start on the floor you are standing on | Its idea of working out the player's height from the game's range checks to nearby NPCs, instead of guessing a surface. All rights reserved; inspired only, no code was copied. |
| ReavyTools by Reavy (CurseForge) | Start a Shortest Path journey from Zygor's guide | No licence included in the distribution. Ideas only. |
| Zygor's Tweaks by ScaryLarryGames (CurseForge) | Read the active waypoint from Zygor's arrow and follow pointer changes | All rights reserved. Ideas only. |
| [Azeroth Waypoint](https://www.curseforge.com/wow/addons/azerothwaypoint) by MorningStarGG | Refresh the waypoint title when Zygor's step changes | GPL-3.0. Ideas only. |

Thanks also to everyone else who reported a bug or asked for a feature, here or on CurseForge.
