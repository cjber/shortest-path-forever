<p align="center"><img src="https://raw.githubusercontent.com/cjber/shortest-path-forever/main/media/icon-400.png" width="96" alt=""></p>

<h1 align="center">Shortest Path Forever</h1>

<p align="center">
Plan journeys in WoW: Forever, on foot, by air, by sea and through portals.<br>
<a href="https://github.com/cjber/shortest-path-forever/actions/workflows/ci.yml"><img src="https://github.com/cjber/shortest-path-forever/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
<a href="https://github.com/cjber/shortest-path-forever/releases/latest"><img src="https://img.shields.io/github/v/release/cjber/shortest-path-forever" alt="Latest release"></a>
<a href="https://www.curseforge.com/wow/addons/shortest-path-forever"><img src="https://img.shields.io/curseforge/dt/1708599?label=CurseForge%20downloads" alt="CurseForge downloads"></a>
<br><br><a href="https://github.com/sponsors/cjber"><img src="docs/github-sponsors-button.png" alt="Sponsor me on GitHub"></a> <a href="https://ko-fi.com/cjber"><img src="https://ko-fi.com/img/githubbutton_sm.svg" alt="Support me on Ko-fi"></a>
</p>

Click the world map or minimap with your journey key held (Shift by default), or choose a quest, to plan a journey. Shortest Path Forever gives directions in the objective tracker and on both maps.

Need a vendor, a trainer or an inn? The **Nearby services** tab on the world map finds the closest one, tells you how long it takes to get there, and takes you there in one click. Search for any item to see who sells it.

## Known limitations

- Flight times with Frequent Flier are estimated until players confirm them.
- Walking maps are built ahead of time, so patched terrain can route wrongly until an update.
- The game names your bind point but not where it is, so the Hearthstone counts once you bind or hearth with the addon on.
- A departure shows "no sighting yet" until you have ridden that route or a supported companion addon has recent boat or zeppelin timings.
- The game cannot show another player's spells, so you list a party mage's portals yourself in the settings (Party mage portals).

![A walking route on the Darkshore map, following the road south from Auberdine to its destination pin](docs/screenshots/darkshore.png)

Shift-click the map and the route draws itself: here the walk from Auberdine follows the road south through Darkshore.

## Features

- **Find nearby services.** A tab in the world map's quest log lists the nearest vendor, trainer, battlemaster, inn, bank, auction house, flight master, stable and repair, with the travel time to each, and every dungeon and raid door on your continent. Search for an NPC, an item or an instance, then click a row to start the journey. Needs QuestieDB; class trainers also use Tweaks Forever.
  ![The Nearby services tab in the world map's quest log](docs/screenshots/services.png)
  `/spfnear` and the map's top-right Nearby services button open the same panel.
- **Plan a journey.** Click the world map or minimap with your journey key held (Shift by default), choose *Plan journey* on a quest, or type `/way [zone] x y`. Routes combine walking, flights, boats, zeppelins, lifts, the tram, portals and teleports, and replan as you move. Walks go round zones far above your level and the other faction's towns.
  ![Journey steps from Auberdine to Silithus](docs/screenshots/tracker.png)
  The tracker shows each step, with time and distance remaining.
- **Follow your guide.** Journeys follow RestedXP's, Guidelime's or OpenXP's current step by default, without TomTom or a bridge addon. Dugi Guides, Mountbound, TomTom and FojjiCore can send destinations too.
- **Choose your guidance.** Keep the route on both maps while hiding the tracker section or the direction arrow. Move and scale the arrow, choose whether its label shows distance, time or both, and set how close counts as arrived.
  ![Route and native waypoint on the minimap](docs/screenshots/minimap.png)
  Breadcrumbs show the walking route; `/path trail` adds optional lights on the ground ahead.
- **See flights and departures.** Flight maps highlight your next flight, flight masters list their flights and times, and dock tooltips show destinations and departures. Your rides improve the estimates for every character on your account.
  ![A smooth flight line leaving Stormwind](docs/screenshots/flight.png)
  Flight lines follow the route between flight points.
- **Travel prompts and alerts.** Hearthstone and teleport steps show the item or spell to use. A banner, transport sound and taskbar flash warn before your boat arrives.
- **Compass and corpse routes.** The compass marks turns, stops and your destination. As a ghost, a red route leads to your body, and your journey resumes when you are alive.
  ![The compass with turns and destination](docs/screenshots/compass.png)
  When the next turn is behind you, the compass and the arrow dim until you turn back.
- **A private travel journal.** `/path stats` reports this character's approximate walking distance, completed journeys and transport use.

More detail: [features](docs/features.md) and [API](docs/api.md).

## Install

Install it from [CurseForge](https://www.curseforge.com/wow/addons/shortest-path-forever), or download the zip from
[Releases](https://github.com/cjber/shortest-path-forever/releases). Everything it needs comes inside the download. To install the zip by hand, extract it into
the WoW: Forever client's `Interface/AddOns/` folder (`_forever_` on the live client, `_classic_beta_` on the beta) so you end up with `AddOns/ShortestPathForever/ShortestPathForever.toc`.

## Usage

Alt-click a Questie icon on the world map to choose its spot as the destination. Shift-click works on empty map space and Shortest Path icons. Choose Alt as *Key to plan a journey* in Guidance and that one key works everywhere. With the gamepad interface on, Shortest Path never opens the world map or a menu itself; it asks you to.

Placing the game's map pin starts a journey; **Route to your map pin** in **Guidance** turns that off.

The settings have five pages: **Guidance** (the tracker, your journey key, guide addons and route choices), **Map marks** (icons, sizes and route lines), **Party mage portals**, **Alerts** and **Interface** (the arrow and compass). [docs/features.md](docs/features.md) has the detail.

Right-click a flight master icon to mark its flight path as known if a flight map missed it.

| Command | What it does |
|---|---|
| `/path` | Open the settings (also in Settings → AddOns, the addon compartment and a display bar's launcher) |
| `/path clear` | End the current journey |
| `/path trail` | Switch the ground trail on or off |
| `/path report` | Show a report to paste into a bug report: versions, your journey, your ride, errors from earlier sessions, recent log lines |
| `/forever debug` | Keep a detailed log for this session, and show it to copy with `/forever debug show` |
| `/path issue` | Show a filled-in GitHub issue link, selected for copying, to report a bug or request a feature |
| `/path perf` | Print this addon's CPU and memory use |
| `/spfnear` | Open the Nearby services tab; add a service such as `repair`, `flight` or `class` (your class trainer) to route to the nearest one |

## Move the tracker

The Forever column sits under the game's quest tracker by default and follows it when you move that tracker in Edit Mode. Drag a section's heading to put the column anywhere; it stays there after `/reload`. Right-click a heading for **Lock the tracker**, which stops dragging. The column hides while nothing is tracked.

![The Forever column dragged away from the quest tracker](docs/screenshots/detached.png)

Moving it moves only the Forever sections; the game's quest tracker keeps its own position.

## Works alongside

Other addons can plan and guide journeys through `ShortestPathForever.API`, ask for travel times, and subscribe
to journey changes. [docs/api.md](docs/api.md) has the calls and what they return.

With *Follow RestedXP guides* on (the default), Shortest Path plans each step and RestedXP keeps its own arrow. Leave RestedXP's TomTom option off.

With OpenMap on, the route draws across its stitched world map. Your journey key plans a journey even with TomTom installed.

<!-- forever-family:start -->

## The Forever addons

Each one works on its own, and they work together when you install more than one.

| Addon | What it does | Issues |
|---|---|---|
| [Shortest Path Forever](https://www.curseforge.com/wow/addons/shortest-path-forever) | Plans journeys on foot, by air, by sea and through portals, with directions in the tracker. | [Issues](https://github.com/cjber/shortest-path-forever/issues) |
| [Adventure Guide Forever](https://www.curseforge.com/wow/addons/adventure-guide-forever) | Suggests quests for your level and routes you from one to the next. | [Issues](https://github.com/cjber/adventure-guide-forever/issues) |
| [SkillUp Forever](https://www.curseforge.com/wow/addons/skillup-forever) | Shows skill-up chances, recipe costs and levelling routes in the Professions window. | [Issues](https://github.com/cjber/skillup-forever/issues) |
| [Legacy Forever](https://www.curseforge.com/wow/addons/legacy-forever) | Shows your unfinished Legacy challenges on the world map and tracks the ones you choose. | [Issues](https://github.com/cjber/legacy-forever/issues) |
| [Tweaks Forever](https://www.curseforge.com/wow/addons/tweaks-forever) | Adds quest automation, rare alerts and merchant options to the game's settings. | [Issues](https://github.com/cjber/tweaks-forever/issues) |
| [Field Guide Forever](https://www.curseforge.com/wow/addons/field-guide-forever) | Keeps a cosmetic journal of the creatures you kill, zone by zone. | [Issues](https://github.com/cjber/field-guide-forever/issues) |
| [Commissions Forever](https://www.curseforge.com/wow/addons/commissions-forever) | Lists your commission turn-ins, the materials in your bags and the next NPC to visit. | [Issues](https://github.com/cjber/commissions-forever/issues) |
| [Macro Assist Forever](https://www.curseforge.com/wow/addons/macro-assist-forever) | Adds a macro window with every macro in one list, a mono editor with live checks, and history. | [Issues](https://github.com/cjber/macro-assist-forever/issues) |

Bug reports, feature requests and pull requests are welcome on each addon's GitHub. Everyone whose report or idea ships is thanked by name on the Thanks page in game, in the store page and in the changelog, unless they ask not to be.

For help, ideas and each day's release notes, join [cjber's Workshop on Discord](https://discord.gg/FpHugGxRJY).

<!-- forever-family:end -->

Installed together, Adventure Guide, SkillUp, Legacy and Tweaks send Shortest Path their destinations, and their tracker sections share one column beside the game's quest tracker.

## Reporting problems

Type `/path report` while the journey is on screen and paste it into a [wrong route issue](https://github.com/cjber/shortest-path-forever/issues/new?template=wrong_route.yml) or a [bug report](https://github.com/cjber/shortest-path-forever/issues/new?template=bug_report.yml). The addon is machine translated into German, French, Spanish, Brazilian Portuguese, Russian, Korean and Chinese; send corrections through the [translation form](https://github.com/cjber/shortest-path-forever/issues/new?template=translation.yml).

## Development

Run `tools/typecheck.sh` for LuaLS and static checks, and `luajit tests/<name>_spec.lua` for a focused check; CI runs the full suite. [tests/README.md](tests/README.md) describes the test layers. Releases follow [.agents/skills/release/SKILL.md](.agents/skills/release/SKILL.md). [Contributing](https://github.com/cjber/.github/blob/main/CONTRIBUTING.md), [AGENTS.md](AGENTS.md) and [security reports](https://github.com/cjber/.github/blob/main/SECURITY.md).

## Credits

Travel data comes from [wago.tools](https://wago.tools), [CMaNGOS](https://github.com/cmangos/classic-db) (GPL-3.0) and [InFlight](https://github.com/LudiusMaximus/InFlight) (MIT). Thanks to Fitz for [Polestar](https://github.com/fitzforge/polestar), which inspired the ground trail and supplies player-recorded capital trails used with permission (GPL-3.0-or-later).

<!-- forever-credits:start -->

Thanks to xh43k, Alex21xx, Maggew, Ironship, alexaroth, MacieGx, cmartin303, icouldonlygetthisname, rml9ty, static2290, kaelr1, Stiandresius, ubrider, Zhiroc, lukehmu, jakobdylanc, babyhuey, rakmarok, TT_El_Barto, Gieryic, Enel3008, wfournier, deathmvp1, forleong, VolomonBeddarm, Chulf58, user_lsqt69ps7bgb5p7e, jakerist, The___Fast, Joster91, GenericP, HeartOfD2, hwalflor, borick7318, cotijelucie, _spada, vladsnz, Bervath, user_sggieekz05hc7uxt, kindguydev, Drusangus, PrinceOfPromise, jaidy_, wonderer80, diegodiaz1256, monbyte, user_w5bo7tszfxt86tzt91556, user_qzo3ysqfahi3ky3a, nikileg, kolick123, kabushiki, user_bn55z02pxfp9jguy, n0kz, 97Buckeye, Ambushfall, user_ly2uawd9cubkvyzq, irspeshal, reallysketch, pala1, KonungrJoe, user_g6ekag6wehbsf49n, colsephiroth, xalic, brentpaterson, aedionek, girad0r, TheoTheFox, Winkles494, ale1max, GamingExports, fredranger, hailtohell, Rhyaz, Kleator1, Nedula, user_u3k9hweaatfhnjs0, treadpool, user_g496wu46adiwjuc5, emmiehbun, zhega, catubba, Hatemost, JaidyEU, embiem, InfamousMunky, user_6q0jf3zanigk317s, azure463, AsimRamay, nookie909, Zerhathos, cobalt_44, Xeteskian, DaFrozenMage, user_zbqhuuoypkkr46x1, Fitz, TRDeadbeat, tallsmartman, Sol_Deus, Zavian, Osipanda, Nightwind416, cidolfus27, o0saw0o, Merlinqt, team_Brigade, phear, Testvonfarkle, rydoc, saikoso, Ragnarok11B, Brainc3ll, Mouchoir, z1ck, Oxds, sean16981, aryaxo, Exo_NA, legortiz, JohnChrin, wheelbarrel00, lkshrk, chris-chrysos, Quantity-4, Bolton_wow, Aldericdevir, joaocjesus, sampconrad, jixxor, Gaafah, macwire, scraak, overspark, TeeRKee, Speaker1264, SuubzTV, Fel7, kragmars, spidersylar, Acem, tgkGate, user_efwsfml273dlvfm5, IronmanBG, vcatalin, sdtom, Blast22, hervad, caghanpekin-prog, Zwaffelmagic, CptShooter, user_10oietw0rdrgk4le, adamjford, cwebbx, lone_viking1921, Nivlemoth_Nathrezim, Lůca [Luutsa], esc_return, MrOxiMoron, Crypa7, ghuff07, nimri82, Hex_512, klessky92_, user_nj1mf9vmj5vyv6iu, ScottWilson0903, mrhumid, user_0dz6gz97l7u8znua12954, row023, FalconDS9, karrier_user_slouyac50poxg707, Marlynnie, vibblez, dumbdavid, user_8hw6almdkhj2amgo, user_pznv13y5espypdlg, Pharadigm, smsunarto, itsthatguy, KariArisu, user_391rfqgumztl83m4, Banantwist, znke, Freaky_Fred1, user_qtzuiuer28ngqgnt, syrieal, user_mtserwgidj8lchpp, .r.c.j, user_lcyuz0oeo02at06036285, AdrianOrenstein, antarek, user_lfc6afjgqiurfo3964026, lumpi_lumpi, JanitorHead, bradeckz, EPSH, therealdoctordave, TechnoHunter, konasek20, farbod21, thefarbod, SelkieMoejun, aoulacg23211, geno1, wesslan, JRBVoodoo, user_tr1cy1rhqvkqen5u63977, Rayve0Black, Wraith12, puglife_636, markits, user_h1s2g8ruvulbm6909075, Crazy_Yew_Trees, schmelbertina, bhuddleston42, westor3, says_, glorifik, Dentrium and everyone who reported a bug or asked for a feature.

<!-- forever-credits:end -->

## Licence

GPL-3.0-or-later. Inputs: [THIRD_PARTY.md](THIRD_PARTY.md).

Made by Cillian Berragan · [cillian.dev](https://cillian.dev) · [GitHub](https://github.com/cjber) · [Twitter](https://twitter.com/cjberragan)

Built with AI assistance.
