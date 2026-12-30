# Shortest Path Forever baker

Bakes walking maps from a WoW: Forever client, installed or read from Blizzard's download servers. `tools/pack_nav.py` compresses them into `Nav/` inside the
main addon, where `PathGrid.lua` decodes them on demand with the client's native zlib decoder, in blocks of at
most 16 KiB. The extractor is TrinityCore at the commit in `trinitycore.rev`, with three patches: `trinitycore-client.patch` for Forever tables and local CASC reads,
`trinitycore.patch` for bounded terrain and model extraction, and `trinitycore-nav.patch` for navigation
completeness, the player's own slope and step limits, liquid hazards and ledge drops.

## Usage

```sh
WOW="$HOME/Games/battlenet/drive_c/Program Files (x86)/World of Warcraft" MAPS="0 1 2991" tools/baker/bake.sh
```

Without an installed client, `CDN=1` reads the live build from Blizzard's download servers instead:

```sh
CDN=1 OUT="$HOME/spf-bake" MAPS="0 1 2991" tools/baker/bake.sh
```

It needs curl, saves the build's `versions` and `cdns` lists in `OUT/client` and caches there the files the extractors
ask for. The saved lists pin the build, so use a fresh `OUT` for a newer one.

`bake.sh` needs Ninja (`ninja-build`); CMake's Makefile generator is not used, so the build recipe does not depend on
the generator a machine happens to prefer.

Requires Linux, git, CMake, Ninja, a C++ compiler, Python 3.10+, LuaJIT, and TrinityCore's development dependencies:
Boost, OpenSSL, zlib, bzip2 and readline. On Debian/Ubuntu install `build-essential cmake ninja-build git
libboost-all-dev libssl-dev zlib1g-dev libbz2-dev libreadline-dev`. The tools build without the server,
scripts, database or jemalloc. Python uses only the standard library.

An installed client is read only. CASC reads use its storage, or the servers with `CDN=1`, and built-in keys. Missing required geometry, files or liquid-table keys
fail extraction, except a model, WMO or WMO group the build does not ship (CascLib `ERROR_FILE_NOT_FOUND`): the game has no
collision for it either, so it is skipped, logged once as `SPF-MODEL-NOT-IN-BUILD` and recorded in the map's metrics and
provenance, while every other failure stays fatal. Inaccessible Map table sections are skipped and logged; the selected map and its parent
metadata must still exist. Build sources come from GitHub, client files only from Blizzard, and encryption keys are never downloaded.
All sources, builds, logs and output stay under `OUT`, which must be outside the game install.

| Variable | Default | Meaning |
|---|---|---|
| `WOW` | the Wine path above | install root holding `.build.info`; unused with `CDN=1` |
| `CDN` | `0` | `1` reads the client from Blizzard's download servers into `OUT/client` |
| `PRODUCT` | `wowf` | the client's product code |
| `MAPS` | `0 1 2991` | space-separated map IDs |
| `MAP_NAME` | known map title | name of an additional map |
| `THREADS` | `8` | native extraction and navigation workers |
| `JOBS` | `6` | build and Python rasterizer workers |
| `OUT` | `tools/baker/work` | sources, builds, extraction scratch and output |
| `ROWS`, `COLS` | whole map | inclusive tile bounds, each written as `"lo hi"` |
| `BUILD_ONLY` | `0` | `1` builds tools without requiring a client, as CI does |

A small crop, with neighbouring tiles extracted for collision at its edges:

```sh
OUT=/tmp/spf-terrain MAPS=0 ROWS="48 49" COLS="30 31" THREADS=2 JOBS=2 tools/baker/bake.sh
```

The stages are `mapextractor`, `vmap4extractor`, `vmap4assembler`, `mmaps_generator`, `gen_nav.py` and
`pack_nav.py`. Each extraction gets a fresh `extract<map>-*` scratch directory. Navigation tiles live in
`trinity<map>/mmaps`; the bundle lives in `addons/ShortestPathForever/Nav/`, laid out as the main addon's
`Nav/` directory. Scratch directories are retained for inspection and can be removed after a successful bake. The script never copies output into the game or the repository.

## Completeness and repeatability

The map extractor inventories selected tiles from the WDT before converting their ADTs. `trinity.py` records
the active client version, product, pinned source, patch and binary hashes, commands, crop and expected tiles
in `source.json` before navigation generation. It also records the skipped Map table sections and the models the build
does not ship, which extraction skips and logs as `SPF-MODEL-NOT-IN-BUILD`. Every expected tile needs a terminal `ok` or `empty` status;
missing and failed statuses block Python generation. The tile files must exactly match the `ok` statuses.
The portable recipe hashes source, patches, build and commands. Exact binary hashes remain in provenance,
so rebuilt executables still require a fresh `OUT`. Worker counts can change when resuming.
A different build, recipe or crop requires a fresh `OUT`. Files without provenance cannot be resumed.

Each map's header names its build, TrinityCore commit and recipe, and a `Generator` digest over `gen_nav.py` and
the baker modules it imports. CI runs `tools/check_nav.py`, which recomputes both from the checkout and fails when a
change to the pin, a patch, an extractor command or the generator code leaves a map stale: rebake the maps in the
same PR. The daily data refresh runs it with `--build` against the newest Forever build and keeps the issue "Walking
maps are behind the client" open until the maps are rebaked from that build.

A rerun extracts inputs afresh and resumes navigation tiles with terminal statuses. It verifies completeness
before generating or packing a map. The generator writes raw Lua into the scratch directory, and the packer
builds a complete bundle there: the baked map plus every other map `Nav.xml` in `OUT` lists, each one
validated. Only that complete bundle replaces the files under `addons/`, as one batch that is rolled back if a
replace fails; files it leaves out are removed afterwards, and an unrecognised file in the output stops the
publish. Native stages record fresh-process wall time, CPU and Linux largest-process
peak RSS in `trinity<map>.metrics.json`; `nav<map>.metrics.json` adds Python phase timings and input/output hashes.
Peak RSS does not measure aggregate concurrent memory. `bake<map>.log` retains commands and stage output.

To generate from existing terrain independently:

```sh
NAV_MM=/path/to/mmaps python3 tools/baker/gen_nav.py /tmp/Nav0.lua --map 0 --name "Eastern Kingdoms" \
  --require-complete --metrics /tmp/nav0.json
```

An existing source manifest is always validated and supplies the source label, including for direct generator runs.
Historical Mappster tiles use the same pinned Detour layout. They remain usable without `--require-complete`,
but lack an authoritative tile inventory and cannot prove extraction completeness. The generator keeps their
original source label by default; new TrinityCore bakes supply their own source and recipe label.
A bake never regenerates the walking maps shipped in the repository.

For a graph-only change, the stored grids can supply the graph builder without extracting or rasterizing terrain:

```sh
python3 tools/refresh_nav_graph.py Nav/Nav0.lua "$HOME/.cache/agent-scratch/spf-graph/Nav0.lua" --jobs 1
```

Repeat for each map, then pass the resulting raw files to `tools/pack_nav.py`. The output directory must exist.
`--inspect` counts the entrances and changed clusters without running the intra-cluster searches. Grid, height,
floor and terrain fields stay byte-identical. The graph uses stored heights and whole-yard drop costs, as the
runtime does, so its costs can differ from a native bake's unrounded intermediate costs.

The original `Generator` stays attached to the collision fields. `Graph generator` hashes the current generator,
refresh decoder, packed reader, road data and compatibility declaration; `Graph input` hashes the collision fields.
`tools/check_nav.py` verifies these hashes. `graph_compatibility.json` permits only reviewed exact producer
transitions with unchanged collision output. Any further producer edit invalidates that declaration. A geometry
change requires a terrain bake, rather than a graph refresh.

## Walking maps

The Python generator builds HPA* graphs and 8-yard grids from Detour polygons. It keeps overlapping walkable
floors, drops underwater floors, and stores directed costs for ordinary swimming and walking on water.
Ground a player cannot reach is removed over the supplied crop or map: every disconnected component that holds
none of the map's fixed places with a height (flight masters, docks and lift ends, portal ends and teleport landings,
read from `Data/` by `places.lua`), and small components such as rooftops. Ground in a kept component that
no place enters, or that has no return walk, stays only where the grid holds a way out of it: a mountaintop with a way
down stays, the sealed terrain under Stormwind goes. A dry boarding lip within a walking cell and a step of a lift
stop is kept regardless of component size.
Inside each ADT, overlapping open edges at Recast's subtile seams become portals when both ends are within a
player step. A crop holding no fixed place is refused, and a crop has different global pruning from a continent;
compare identical bounds when measuring.

The bake uses the player's own collision limits, not a server creature's:

| Limit | Setting | Player (source) |
|---|---|---|
| Walkable slope | `walkableSlopeAngleNotSteep` 50 | a face is walkable while its normal's z is above cos 50 (benilla-re `systems/collision/walking.md`, cos 50 `0x3f248dbb`; the Forever client's float pool holds the same constant) |
| Steep ground, walked down only | `walkableSlopeAngle` 61.6 | the settle sweep reaches `t * tan 61.6 + 1/36` below the move (tan 61.6 `1.8493990`, also in the Forever client's pool); ground from 50 to 61.6 degrees is `NAV_AREA_GROUND_STEEP`, area 10 |
| Step height | `walkableClimb` 4 x `ch` 0.5 = 2.0 yd | H = 2.0 yd (`0x617430` in the 1.12.1 client; the same value in Forever's build) |
| Agent clearance | `walkableHeight` 3 x 0.5 = 1.5 yd | close to the 1.6 yd the older 0.533 yd voxel reached; a player is not a tall creature |
| Falling | `NAV_DROP_REACH` 14.57 yd | fall damage starts here (TrinityCore `Player::HandleFall` at the pinned commit) |

The horizontal cell is 0.2667 yd to preserve narrow doorways at the same 0.5333-yard agent radius. The vertical cell
is 0.5 yd so the player's 2-yard step is four vertical cells. The nav patch also corrects Recast's span merge in
`dep/recastnavigation`: a merged span keeps the area of the surface on top, so a low unwalkable face rasterized under a
stair tread no longer turns the tread unwalkable and cuts the stair (the Undercity stairs were cut this way). Ground
below the top liquid surface of its own voxel column is a bed nobody stands on: the patched `TileBuilder` gives it
`NAV_AREA_UNDER_LIQUID` (area 7) and flag `0x40`, so Recast splits it into polygons of its own and the generator never
joins sealed terrain to the world through a canal floor (Stormwind's under-city ground was reached this way). Slope
never changes speed, so no slope cost is charged. Ground from 50 to 61.6 degrees is `NAV_AREA_GROUND_STEEP` (area 10),
which the generator keeps as a distinct layer and turns into downhill-only steps: its search between cells never
climbs through it, so a route goes around a face the player would slide back down. A
landing between 2.0 and 14.57 yards below a ledge is baked as a one-way Detour
off-mesh connection (`DT_OFFMESH_CON_BIDIR` never set) by the patched `TileBuilder`, which looks outwards from every
walkable span with no walkable neighbour, rejects a landing whose fall column or path crosses a wall or a shelf, and
emits one connection per ledge run. A connection belongs to the tile its start is in, as Detour requires, so its
landing may lie in the next tile; the heightfield border bounds how far out it can be. The connection carries the two
floor surfaces, and the generator charges the walk plus free fall's time at the client's gravity (19.2911 yd/s²) run
at 7 yd/s. `tools/baker/check_drops.py` compiles and exercises that helper alongside `check_hazards.py`.

Maps are written in format 4. Base cells and floors store outgoing masks in eight directions. Diagonals come
from the navmesh walk, and each direction that reaches a floor stores the exact set of layers it reaches.
Base-to-base masks share runs through a per-cluster palette. The floor field groups its landing sets after the
headers so zlib can compress them together. Slope is part of the navmesh walk, so the map needs no steep flag
or per-step height test. Dry refinement checks sparse annotations for steps that require water between
dry endpoints. Drops store [node, x, y, layer, cost in whole yards]. An offset of (0, 0) lets a drop
land on another layer of the same cell. The tile graph stores directed edges and their costs. The runtime
continues to decode formats 1 through 3.

A node stands at its cell's centre. Where a model's wall separates the centre from the surface's own anchor, the
floor field stores the node's standing point instead, after the drops: `@`, a count, the node deltas, then an x and
a y for each in 64ths of a cell. The generator picks the nearest such point to the anchor that collision leaves joined
to it, measured from the source floor inside the three voxels Recast keeps clear, and a surface whose anchor is
walled off yields its place to an equal one that stands clear. Ground that reaches only part of a cell whose centre
lies inside a hillside stores no point and makes no floor. `PathGrid.spot` gives the point to snapping, connectors
and drawn waypoints, and no pulled segment passes through such a node.

Straight dry steps keep the grid length. For a step without a straight dry segment, the baker checks the
two stored standing points on the native polygons, separately in each direction. A missing centre can
project onto the same layer within its cell. The search follows clipped portals in the local bounding
box, then pulls straight legs through them. Only the horizontal running yards count. A direction without
a local dry walk can be removed when two surviving steps in the cluster still reach the same landing.
Where that proof is missing, the original connection between the raster anchors remains.

The entrance graph and the local grid both use the same whole-yard price for a longer walk. In format 4
a `[` after the base masks introduces these prices. Base steps are indexed by node and direction.
Floor steps share the order of the landing sets, with a symbol for clearance or the measured price.
When a bend leaves the cell-wide strip around a step, one more symbol marks its widest turn on an
8 by 8 grid centred between the cells. A doorway can also require a turn inside that strip. For a
single bend between supported endpoints, the baker tests the surrounding grid positions and records
the shortest one whose two legs are clear on the mesh. Drawing keeps the ends of a priced walk and
shows its turn.

A fall is stored only where the drop between its two standing points is clear of original collision. When the nodes'
usual places put a ledge or floor in the way of a fall that is clear at its real ledge and landing, the generator
moves the landing, then the ledge, to the nearest clear point beside the real one. That point lies in the node's cell
on a navmesh polygon the real end joins, dry or water as the node is, within a 2-yard step of it, and the cell's own
walk joins it to the surface's anchor with no collision between them. Steep ground is walked downhill only: from a
landing to the anchor, and from the anchor to a ledge. A real end across the cell border uses the polygon's nearest
point inside the cell. A node with a fall that is already clear keeps its place, and a fall no standing point clears is
dropped. The 14.57 yard limit applies to the real heights: a stored level is one height for its whole cell, so on a
slope the two levels can be further apart than the real ledge and landing.

A cell's floors are first chosen at least 3 yards apart, so a street that runs closer than that to another floor of its cell, such
as a lane under a kerb, usually has none. Once no pocket is left without an exit, the generator finds the parts of
the assembled grid that no walk joins both ways, and gives such a street a floor where it walks from one part to
another. It rasterizes those tiles again and repeats until no street joins anything more.

The generator emits raw base64 cluster fields. `pack_nav.py --root <addon root> NavN.lua...` compresses them
with zlib into blocks that expand to at most 16 KiB and bundles them under `Nav/`, each Lua file at most
512 KiB, with a `Nav.xml` that lists every file. Maps already in the bundle and not named on the command line
are kept. The main addon's TOC loads `Nav/Nav.xml`; `PathGrid.lua` decodes fields on demand, with asynchronous
checkpoints between blocks. Packing a bundle again leaves it unchanged. Offline Lua tools load the same
bundle through `tools/load_nav.lua`.

Each cluster also carries a terrain field: the cells whose ground is one of their floors, sampled from the
extractor's `maps/` directory (`NAV_MAPS`) at the centre of every walking-map cell with the same layout as the
walking grid and quantized to the grid's 2-yard step. A cell with no floor is left out: it has one place to stand,
and the route walks the player onto it. A cell with floors takes the layer nearest the terrain at its centre (ties
to the base) and stores an exception only when that ground layer is not the base; a cell with floors over an ADT
hole or with no extracted tile stores the no-ground marker. `PathGrid.ground` snaps a stop to its cell's nearest
surface, takes the stored ground layer (or the base when the cell is left out), and says "up" above it and "down"
below it; a floorless cell and a no-ground cell say nothing. A cluster's exceptions are decoded on the first hover
rather than with its walking fields, so a tower top reads "up" and a city floor under the ruins reads "down"
without route decoding paying for the field. `gen_nav.py` emits it for a fresh bake; an existing bundle's walking
fields can gain it without being re-baked:

```sh
python3 tools/baker/terrain_field.py --root . --maps-dir /path/to/extract/maps --maps 0 1 2991
```

This rewrites only the `terrain` field, leaving graph, grid, height and floor byte-identical. `tools/baker/terrain.py`
reads the pinned extractor's format (flat, float, uint16 and uint8 heights, and holes).

For packed format 4 floor data, a leading `:` introduces columns. Each floor has a kind, two bytes of
height delta from the preceding floor (modulo 4096), and a direction mask. The original cell deltas
follow these columns. Base link records likewise group their masks before their cell deltas. Overrides
and explicit landing sets retain their bake order up to `|`. Priced links then store their node deltas,
packed x and y offsets, layers and costs in columns. The grid reader indexes these columns directly.

The packer also compacts the format 4 clearance tail. After the floor and drop
records, `!` introduces two byte planes for layer-zero landings, one for blocked directions and one for
centre-line-only directions. Each byte is one source node's mask. The remaining records keep their
original encoding. A `~` tail has a pair of planes for each represented layer. A `^` tail starts with
the number of layer planes, followed by their masks and any sparse upper-layer records. Its base-cell
masks group the two directions of each edge in one byte. Reverse bits rotate within the cluster, which
preserves one-way and boundary steps. The packer compares the compressed layouts per cluster. Unpacking
for a graph refresh restores every floor, link and clearance record in bake order.

Format 4 stores cover at each walkable layer's anchor. The baker records the ADT surface and the nearest
overhead collision surface from WMO or doodad geometry in the extraction's sibling `vmaps/` directory.
A layer can have both kinds of cover, such as a cave with a WMO ceiling under the terrain. Both heights
are quantized to one eighth of a yard. For a decoded cell, `PathGrid.ceiling` returns the terrain height
and source when terrain covers the layer, with a third return value for the structure height when present.
When only a structure covers the layer, it returns the structure height and source.

Boat and zeppelin walking endpoints are generated from nearby dry boarding surfaces in the bundled map.
Their transport coordinates supply the timetable. Lift walking endpoints use the nearest dry, nonsteep native polygon
within one walking cell horizontally and one player step vertically of the car. The car position seeds the terrain
bake and supplies the timetable. The native lip supplies the floor probe and walking costs.

After intentionally replacing shipped terrain, regenerate boarding endpoints and fixed-place walking costs from the repository root:

```sh
python3 tools/bake_lift_boarding.py "$OUT"
python3 tools/gen_transit.py --offline
python3 tools/gen_routes.py --offline
luajit tools/bake_walks.lua > Data/Walks.lua
luajit tools/bake_walk_zones.lua > Data/WalkZones.lua
```

TrinityCore replaces terrain extraction only. Route timings, lifts, portals and teleport destinations still
use the separately pinned CMaNGOS sources documented in `AGENTS.md`.

## Capital trail coverage

`tools/check_trail_coverage.lua` compares the maps with Polestar's recorded trails in the six capitals. A record's XY
comes from players, so it says where a capital has ground to walk on; its height is Polestar's own grid node's and is
never read. The ground at each record comes from the original navmesh instead:
`python3 tools/gen_trail_streets.py "$OUT"`, run from the repository root with complete map 0 and 1 extracts, lists in
`tools/trail_streets.tsv` the streets inside every 4.17 yard Polestar cell behind a record. A street is ground or water
a player can reach from the city and come back from, on foot, swimming, or by the city's own lifts and teleports.

- A record passes when, in every Polestar cell behind it, the maps hold a floor within 3 yards of some street, at any
  height, in the Nav cell the street lies in. Water needs a floor the maps swim, and ground one they walk.
- It fails as a gap when no floor holds a street there, and as bare when the cell has no street.
- Adjacent records' streets within 3 yards of each other's height, each in its record's own Nav cell, must have a
  route between them.

`tools/trail_coverage_allow.lua` holds each capital's count; a bake may only lower it. Generate the table again when
the extract or `tools/RoadTrails.lua` changes.

## Licences

| Component | Licence | Use |
|---|---|---|
| This baker | GPL-3.0-or-later | committed tools, excluded from the addon zip |
| [TrinityCore](https://github.com/TrinityCore/TrinityCore/tree/e3916b2adcf2f8a70ae33817fc57b6c0266e2fb0) | GPL-2.0-or-later | fetched and patched at build time, not shipped |
| CascLib | MIT | TrinityCore's pinned vendored dependency |
| Recast/Detour | zlib | TrinityCore's pinned vendored dependency |
| [WoWDBDefs](https://github.com/wowdev/WoWDBDefs/tree/7539907c14f9ac88c6db20f5fa699425ad35ac84) | CC BY-SA 4.0 | reference for supported Forever table layouts |
| Generated navigation Lua | GPL-3.0-or-later | derived walkable cells; Blizzard's EULA applies to client source data |

See [the benchmark report](../../docs/tooling-benchmarks.md) for measurements and
[live verification](../../docs/live-navigation-verification.md) for checks requiring the client.
