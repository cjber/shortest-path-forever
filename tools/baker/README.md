# Shortest Path Forever baker

Bakes the walking mesh from a local WoW: Forever client. `bake.sh` extracts the client's terrain with TrinityCore at the
commit in `trinitycore.rev`, with three patches: `trinitycore-client.patch` for Forever tables and local CASC reads,
`trinitycore.patch` for bounded terrain and model extraction, and `trinitycore-nav.patch` for the reference navmesh's
completeness, the player's own slope and step limits, liquid hazards and ledge drops.

## Usage

```sh
WOW="$HOME/Games/battlenet/drive_c/Program Files (x86)/World of Warcraft" MAPS="0 1 2991" tools/baker/bake.sh
```

`bake.sh` needs Ninja (`ninja-build`); CMake's Makefile generator is not used, so the build recipe does not depend on
the generator a machine happens to prefer.

Requires Linux, git, CMake, Ninja, a C++ compiler, Python 3.10+, LuaJIT, and TrinityCore's development dependencies:
Boost, OpenSSL, zlib, bzip2 and readline. On Debian/Ubuntu install `build-essential cmake ninja-build git
libboost-all-dev libssl-dev zlib1g-dev libbz2-dev libreadline-dev`. The tools build without the server,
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
| `THREADS` | `8` | native extraction and navigation workers |
| `JOBS` | `6` | build workers |
| `OUT` | `tools/baker/work` | sources, builds, extraction scratch and output |
| `ROWS`, `COLS` | whole map | inclusive tile bounds, each written as `"lo hi"` |
| `BUILD_ONLY` | `0` | `1` builds tools without requiring a client, as CI does |

A small crop, with neighbouring tiles extracted for collision at its edges:

```sh
OUT=/tmp/spf-terrain MAPS=0 ROWS="48 49" COLS="30 31" THREADS=2 JOBS=2 tools/baker/bake.sh
```

The stages are `mapextractor`, `vmap4extractor`, `vmap4assembler` and `mmaps_generator`. Each extraction gets a fresh
`extract<map>-*` directory holding `maps/`, `vmaps/` and `dbc/`, the input of the mesh bake below. Detour navigation
tiles live in `trinity<map>/mmaps`: they are not shipped, only walked by `tools/nav_reference.py` as a reference the
planner's costs are checked against. The script never copies output into the game or the repository.

## Completeness and repeatability

The map extractor inventories selected tiles from the WDT before converting their ADTs. `trinity.py` records
the active client version, product, pinned source, patch and binary hashes, commands, crop and expected tiles
in `source.json` before navigation generation. It also records the skipped Map table sections and the models the build
does not ship, which extraction skips and logs as `SPF-MODEL-NOT-IN-BUILD`. Every expected tile needs a terminal `ok` or `empty` status;
missing and failed statuses fail the run. The tile files must exactly match the `ok` statuses.
The portable recipe hashes source, patches, build and commands. Exact binary hashes remain in provenance,
so rebuilt executables still require a fresh `OUT`. Worker counts can change when resuming.
A different build, recipe or crop requires a fresh `OUT`. Files without provenance cannot be resumed.

A rerun extracts inputs afresh and resumes navigation tiles with terminal statuses. Native stages record
fresh-process wall time, CPU and Linux largest-process peak RSS in `trinity<map>.metrics.json`. Peak RSS does not
measure aggregate concurrent memory. `bake<map>.log` retains commands and stage output.

## Walking mesh

The walking map is a triangle mesh per 533-yard tile, in the format [docs/nav-format.md](../../docs/nav-format.md)
describes. From an extraction, the bake runs in four steps, each resuming where a stopped run left off:

```sh
python3 -m tools.baker.raw_extract --extract OUT/extract0-* --map 0 --out RAWDIR       # every surface triangle
python3 tools/baker/surface_bake.py RAWDIR SURFDIR --maps 0 1 2991                      # compiled surfaces
python3 tools/baker/mesh_bake.py SURFDIR RAWDIR MESHDIR --maps 0 1 2991 --root PACK     # falls, portals, prune, encode, pack
```

`raw_extract.py` writes the exact triangles the client collides with and stands on: terrain, ADT and WMO liquid, and
WMO and M2 collision, nothing voxelised. `surface_bake.py` builds each tile's walkable surfaces from them (compiled
`surface_build.cpp`). `mesh_bake.py` then bakes every tile's steps and falls (`surface_falls.cpp`) and step portals
(`mesh_portals.cpp`), drops what no route can use from the shipped places `mesh_seeds.lua` lists (`mesh_prune.py`),
encodes each tile (`mesh_gen.py`, its gate graph costed by the runtime's own search compiled as `mesh_flood.cpp`) and
packs the blobs (`mesh_blocks.py`). Both bake drivers start a tile only while the machine can hold it, and keep
MemAvailable above `--floor-gb`.

The pack under `PACK` is `Data/MeshIndex.lua` and the LoadOnDemand block addons in `Mesh/`, which `.pkgmeta` moves to
the top level of the release. `Routing/MeshTile.lua` loads a block on its first tile.

The bake uses the player's own movement limits (`player.py`): ground from 50 to 61.6 degrees is steep and walked only
downhill, a step reaches 2.0 yards, and a fall hurts past 14.57 yards. A fall costs the walk plus free fall's time at
the client's gravity (19.2911 yd/s²) run at 7 yd/s; slope never changes speed.

A finished pack is imported with one command from the repository root. It replaces `Mesh/` and `Data/MeshIndex.lua`,
rewrites `.pkgmeta`'s `move-folders` for every block, and regenerates what is baked from the checkout's copy of the
pack: `Data/Walks.lua` (`tools/bake_mesh_walks.lua`, the runtime's own search), `Data/WalkZones.lua`
(`tools/bake_walk_zones.lua`, which reads only the walks' keys), and `Data/Heights.lua` and `Data/IdleSpawns.lua`
(`tools/gen_heights.py`):

```sh
python3 tools/baker/mesh_import.py PACK
```

`tools/check_package.py` builds its list of addons from the imported `Data/MeshIndex.lua` and requires each block's TOC
and files, so a package missing a block fails.

TrinityCore replaces terrain extraction only. Route timings, lifts, portals and teleport destinations still
use the separately pinned CMaNGOS sources documented in `AGENTS.md`.

## Licences

| Component | Licence | Use |
|---|---|---|
| This baker | GPL-3.0-or-later | committed tools, excluded from the addon zip |
| [TrinityCore](https://github.com/TrinityCore/TrinityCore/tree/e3916b2adcf2f8a70ae33817fc57b6c0266e2fb0) | GPL-2.0-or-later | fetched and patched at build time, not shipped |
| CascLib | MIT | TrinityCore's pinned vendored dependency |
| Recast/Detour | zlib | TrinityCore's pinned vendored dependency |
| [WoWDBDefs](https://github.com/wowdev/WoWDBDefs/tree/7539907c14f9ac88c6db20f5fa699425ad35ac84) | CC BY-SA 4.0 | reference for supported Forever table layouts |
| Generated walking mesh | GPL-3.0-or-later | derived walkable triangles; Blizzard's EULA applies to client source data |

See [live verification](../../docs/live-navigation-verification.md) for checks requiring the client.
