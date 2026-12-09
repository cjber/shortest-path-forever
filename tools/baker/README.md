# Shortest Path Forever baker

Bakes the walking mesh from a local WoW: Forever client. `bake.sh` extracts the client's terrain with TrinityCore at the
commit in `trinitycore.rev`, with two patches: `trinitycore-client.patch` for Forever tables and local CASC reads, and
`trinitycore.patch` for bounded terrain and model extraction. Only its extractors are built.

## Usage

```sh
WOW="$HOME/Games/battlenet/drive_c/Program Files (x86)/World of Warcraft" MAPS="0 1 2991" tools/baker/bake.sh
```

`bake.sh` needs Ninja (`ninja-build`); CMake's Makefile generator is not used, so the build recipe does not depend on
the generator a machine happens to prefer.

Requires Linux, git, CMake, Ninja, a C++ compiler, Python 3.10+, LuaJIT, zopfli (the pack's deflater), and
TrinityCore's development dependencies: Boost, OpenSSL, zlib, bzip2 and readline. On Debian/Ubuntu install
`build-essential cmake ninja-build git zopfli libboost-all-dev libssl-dev zlib1g-dev libbz2-dev libreadline-dev`. The tools build without the server,
scripts, database or jemalloc. Python uses only the standard library.

The client install is read only. CASC reads use local storage and built-in keys. Missing required geometry, files or liquid-table keys
fail extraction, except a model, WMO or WMO group the build does not ship (CascLib `ERROR_FILE_NOT_FOUND`): the game has no
collision for it either, so it is skipped, logged once as `SPF-MODEL-NOT-IN-BUILD` and recorded in the map's metrics and
provenance, while every other failure stays fatal. Inaccessible Map table sections are skipped and logged; the selected map and its parent
metadata must still exist. Build sources come from GitHub, but client files and encryption keys are never downloaded.
All sources, builds, logs and output stay under `OUT`, which must be outside the game install.

| Variable | Default | Meaning |
|---|---|---|
| `WOW` | the Wine path above | install root holding `.build.info` |
| `PRODUCT` | `wowf` | active product in `.build.info` |
| `MAPS` | `0 1 2991` | space-separated map IDs |
| `MAP_NAME` | known map title | name of an additional map |
| `THREADS` | `8` | native extraction workers |
| `JOBS` | `6` | build workers |
| `OUT` | `tools/baker/work` | sources, builds, extraction scratch and output |
| `ROWS`, `COLS` | whole map | inclusive tile bounds, each written as `"lo hi"` |
| `BUILD_ONLY` | `0` | `1` builds tools without requiring a client, as CI does |

A small crop, with neighbouring tiles extracted for collision at its edges:

```sh
OUT=/tmp/spf-terrain MAPS=0 ROWS="48 49" COLS="30 31" THREADS=2 JOBS=2 tools/baker/bake.sh
```

The stages are `mapextractor`, `vmap4extractor` and `vmap4assembler`. Each extraction gets a fresh `extract<map>-*`
directory holding `maps/`, `vmaps/` and `dbc/`, the input of the mesh bake below. The script never copies output into
the game or the repository.

## Completeness and repeatability

The map extractor inventories selected tiles from the WDT before converting their ADTs. `trinity.py` records
the active client version, product, pinned source, patch and binary hashes, commands, crop and expected tiles
in `source.json` beside the extraction. It also records the skipped Map table sections and the models the build
does not ship, which extraction skips and logs as `SPF-MODEL-NOT-IN-BUILD`.
The portable recipe hashes source, patches, build and commands; exact binary hashes remain in provenance.

Every run extracts afresh. Native stages record fresh-process wall time, CPU and Linux largest-process peak RSS in
`metrics.json` beside the extraction. Peak RSS does not measure aggregate concurrent memory. `bake<map>.log` retains
commands and stage output.

## Walking mesh

The walking map is a triangle mesh per tile, in the format [docs/nav-format.md](../../docs/nav-format.md)
describes. From an extraction, the bake runs in four steps, each resuming where a stopped run left off:

```sh
python3 -m tools.baker.raw_extract extract --extract OUT/extract0-* --map 0 --out RAWDIR   # every surface triangle, per tile
python3 tools/baker/surface_bake.py RAWDIR SURFDIR --maps 0 1 2991                      # compiled surfaces
python3 tools/baker/mesh_bake.py SURFDIR RAWDIR MESHDIR --maps 0 1 2991 --root PACK     # falls, portals, prune, encode, pack
```

`raw_extract.py` writes the exact triangles the client collides with and stands on: terrain, ADT and WMO liquid, and
WMO and M2 collision, nothing voxelised.

A tile is a quarter of an ADT tile's side (1600/12 yards): each ADT tile is cut 4 x 4, and every piece is a tile of its
own on a 256 x 256 grid. Row and column count down from tile 127 at world (0, 0), a tile's key is `row * 1000 + col`,
and its files are named `<row>_<col>` (`tools/baker/grid.py` defines the grid, `surface_build_geometry.h` and the
runtime's `MeshTile` repeat its constants). The cut is the last step of `raw_extract.py`'s `extract`; a tree of
ADT-tile files from an earlier extraction converts with `python3 -m tools.baker.raw_extract split OLDDIR --out RAWDIR`. A raw file's version names its grid, so
the bake refuses an unsplit ADT-tile tree, whose tile names are valid on both grids.

`surface_bake.py` builds each tile's walkable surfaces from them (compiled
`surface_build.cpp`). `mesh_bake.py` then bakes every tile's steps and falls (`surface_falls.cpp`) and step portals
(`mesh_portals.cpp`), drops what no route can use from the shipped places `mesh_seeds.lua` lists (`mesh_prune.py`),
encodes each tile (`mesh_gen.py`, its gate graph costed by the runtime's own search compiled as `mesh_flood.cpp`) and
packs the blobs (`mesh_blocks.py`). Both bake drivers start a tile only while the machine can hold it, and keep
MemAvailable above `--floor-gb`.

The pack under `PACK` is `Data/MeshIndex.lua` and `Mesh/`. Each map's tile blocks and far blocks are the
`Tiles<nnn>.lua` and `Far<nnn>.lua` files of one LoadOnDemand addon, `Mesh/ShortestPathForeverMesh<map>/`, with its TOC and a copy of
`LICENSE`; `.pkgmeta` moves it beside the main addon, and the client loads it on entering that continent.
Routes inflate individual compressed tiles as they need them. After an Interface bump,
`python3 tools/baker/mesh_blocks.py --tocs` rewrites the TOCs and licences without a rebake.

The bake uses the player's own movement limits (`player.py`): ground from 50 to 61.6 degrees is steep and walked only
downhill, a step reaches 2.0 yards, and a fall hurts past 14.57 yards. A fall costs the walk plus free fall's time at
the client's gravity (19.2911 yd/s²) run at 7 yd/s; slope never changes speed.

A finished pack is imported with one command from the repository root. It replaces `Mesh/` and `Data/MeshIndex.lua`,
and regenerates these files from the checkout's copy of the pack: `Data/Walks.lua` (`tools/bake_mesh_walks.lua`, the runtime's own search), `Data/WalkZones.lua`
(`tools/bake_walk_zones.lua`, which reads only the walks' keys), and `Data/Heights.lua` and `Data/IdleSpawns.lua`
(`tools/gen_heights.py`):

```sh
python3 tools/baker/mesh_import.py PACK
```

`tools/check_package.py` checks that the manifest loads every indexed mesh file and that the release contains a
single addon folder.

TrinityCore replaces terrain extraction only. Route timings, lifts, portals and teleport destinations still
use the separately pinned CMaNGOS sources documented in `AGENTS.md`.

## Licences

| Component | Licence | Use |
|---|---|---|
| This baker | GPL-3.0-or-later | committed tools, excluded from the addon zip |
| [TrinityCore](https://github.com/TrinityCore/TrinityCore/tree/e3916b2adcf2f8a70ae33817fc57b6c0266e2fb0) | GPL-2.0-or-later | fetched and patched at build time, not shipped |
| CascLib | MIT | TrinityCore's pinned vendored dependency |
| [WoWDBDefs](https://github.com/wowdev/WoWDBDefs/tree/7539907c14f9ac88c6db20f5fa699425ad35ac84) | CC BY-SA 4.0 | reference for supported Forever table layouts |
| Generated walking mesh | GPL-3.0-or-later | derived walkable triangles; Blizzard's EULA applies to client source data |

See [live verification](../../docs/live-navigation-verification.md) for checks requiring the client.
