"""The tile grid, defined once for the Python baker (the C++ twin is the constants of surface_build_geometry.h, the Lua
one tools/mesh_grid.lua).

The client's terrain comes in ADT tiles of 1600/3 yards, 64 along each continent edge. The walking mesh cuts each ADT
into SUBDIV x SUBDIV sub-tiles and treats every sub-tile as a tile of its own: a GRID x GRID continent, whose rows and
columns count down from the world's origin, and whose key row * KEY + col names a tile in the pack and in Data/.
"""

ADT_GRID = 64  # ADT tiles per continent edge
ADT_TILE = 1600 / 3  # yards, one ADT tile
ADT_TILE_STEPS = 8000  # lattice steps across an ADT tile (ADT_TILE * XY_STEPS)
SUBDIV = 4  # sub-tiles along an ADT tile's side

GRID = ADT_GRID * SUBDIV  # tiles per continent edge
TILE = ADT_TILE / SUBDIV  # yards, one tile
TILE_STEPS = ADT_TILE_STEPS // SUBDIV  # lattice steps across a tile
ADT_EDGE = ADT_GRID // 2  # the row (and column) whose high edge is world 0, for ADT tiles
EDGE = GRID // 2  # the same for tiles
ORIGIN = (
    EDGE - 1
)  # the row (and column) of the tile whose minimum corner is (0, 0) from below: tile_origin = (ORIGIN - row) * TILE
KEY = 1000  # a tile's key is row * KEY + col; KEY > GRID
