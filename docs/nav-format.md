# Walking mesh format

A per-tile triangle mesh that replaces the 8-direction cell grid. Producer: `tools/baker/mesh_in.py` (reads Detour tiles)
feeding `tools/baker/mesh_gen.py` and `tools/pack_mesh.py` (encode). Consumer: `Routing/Mesh.lua` (lazy decode).
All integers are little endian. All coordinates are in the world frame (X north, Y west, Z up), yards.

## 1. Addressing

- Tile edge `TILE` = 533.33333 yd. Tile `(row, col)` has origin `((31-row)*TILE, (31-col)*TILE)` in world (X, Y).
- Tile side numbers: 0 = -X (neighbour row+1), 1 = +X (row-1), 2 = -Y (col+1), 3 = +Y (col-1). `side ^ 1` is the opposite side.
- A map is a directory of tiles; a tile is empty when it has no directory entry.

## 2. Lattice

Every vertex is rounded to a lattice. The detail mesh is not on it exactly: measured rounding error is at most 0.42 step.

- XY: `x = (ix - 16) / 15` yd from the tile origin, `ix` in `0..8031` (13 bits). Unit is the 1/15 yd Recast cell step;
  `TILE_STEPS` = 8000, `XY_BIAS` = 16 so a vertex may lie 16 steps outside the tile.
- Z: `z = z_base + iz / 2` yd, `iz` is an unsigned varint (0.5 yd steps). `z_base` is stored per tile as int32 in 1/256 yd.
- Quantised, not lossless: xy error is at most half a step (0.033 yd, measured 0.028 on the crop tiles); z is 0.5 yd stepped
  from 1/256 yd `z_base`, error at most 0.25 yd (measured 0.002, the detail heights sit on the same grid).

## 3. Container and tile blob

The unit is one blob per tile, `<map>_<row>_<col>.spm` (`tools/pack_mesh.py`). The blob is compressed with one zlib
block (the client's native inflate); `tools/pack_mesh.py` base64-encodes blobs into Lua string literals,
`ShortestPathForeverMesh[map].tiles[row * 100 + col] = "..."`, in chunk files of at most 512 KiB base64 that hold whole
tiles, and a per-map `Mesh<map>.lua` maps each tile to its chunk. Chunk files are listed in the .toc and loaded on demand.
There is no file level directory, offset or block alignment: a blob is read whole, then decoded section by section.
Bit fields below pack least significant bit first, into the stated number of bytes, before the next field starts on a
byte boundary.

```
blob     magic "SPM1" (4) | version u8 = 1 | coding u8 | flags u8 (bit 0: has falls) | z_base i32 (1/256 yd)
         | sizes: varints for S0, S1, S2, S3 byte lengths, then S0 S1 S2 S3
```

A tile decodes alone, with one exception: gate peers (4.3) name the neighbour's gate by side and index, and are resolved
only when that neighbour's S2 is decoded. The router needs S1 to enter a tile, S2 to cross a border, S3 only when falls
are enabled, so each section is decoded on first use.

### Tile sections

```
S0 counts   nv | nt | npieces | njoins | ngates | nfalls | nnodes | nedges   (varints)
S1 geometry vertices, triangles, per-triangle attributes
S2 gates    border gate rows, joins
S3 graph    fall and jump records, gate graph edges
```

## 4. Sections

### 4.1 Vertices (S1a)

Vertices are numbered in order of first use by the triangle list (4.2), so index coding needs no vertex sort. Each
vertex is `dix` (zigzag varint, ix minus the previous vertex's ix), `diy` (zigzag, same), `diz` (zigzag, iz minus the
previous vertex's iz). One vertex per lattice point per surface.

### 4.2 Triangles (S1b)

Triangles are listed in a depth first walk of the adjacency (the encoder's choice, stored as the order). Indices use high-water coding: per corner a varint `k`;
`k = 0` means "the next never-used vertex", else `k` means `highwater - k + 1`. Winding is counter-clockwise in the
(X, Y) plane (the extractor's axis swap flips handedness; `mesh_in` fixes it, the encoder never reorders corners).
The three corners are stored as a rotation with the smallest index first.

Per-triangle attribute stream (one byte-aligned run, or range coded with context = neighbour's value):

One byte per triangle: bits 0-1 class (0 ground, 1 steep, 2 shallow water, 3 ocean), bits 2-5 layer (count of surfaces
under the triangle's centre, 0 = lowest, capped at 15), bit 6 has_above, bit 7 reserved 0. Then, in separate streams:
`piece` (varint, connected component id in order of first use) and `above` (varint, one per triangle with has_above set:
the height step in 0.5 yd units to the next surface over the triangle's centre).

The steep flag is class 1. A steep triangle may be left only downhill: the router permits a move that leaves a steep
triangle only when the exit point is lower than the entry point. Unwalkable ground (liquid bed, area 0 or flag 0x40)
is not stored.

Adjacency is not stored; the decoder recovers it from shared directed edges `(a, b)` and `(b, a)` with a hash of edge keys.
The height pair `(z of triangle, above)` lets the router tell stacked tiles apart: a stacked surface is reachable only
when its own height pair brackets the walker's height.

### 4.3 Gates and joins (S2)

A gate is a maximal run of border edges on one side of the tile at one floor.

```
gate: byte (bits 0-1 side, bits 2-5 floor) | lo varint | hi varint | z0 varint | z1 varint | npeers varint | peers
peer: gate_index varint | lo varint | hi varint        // overlap interval along the shared border, in steps
```

`lo`/`hi` are lattice steps along the border; `z0`/`z1` the surface height at `lo` and `hi` in 0.5 yd units. `floor` ranks
gates on a side by the number of lower overlapping edges (deterministic, no climb threshold). Peers are matched by overlap
of at least 2 steps and a step-height difference of at most 2.0 yd. Each tile stores its own rows and the peers it found, so a peer reference is symmetric and needs the neighbour's S2 only to
follow it.

A join links triangles that touch without sharing a vertex (T-junctions, seams across polygons):

```
join: tri_a varint | edge_a u2 | tri_b varint | edge_b u2
```

Found geometrically by collinear overlap within 1 step with a step-height tolerance of 2.0 yd. Joins count as adjacency.

### 4.4 Gate graph, falls and jumps (S3)

The graph links the tile's border gates and its fall ledges, so a route crosses a tile without decoding S1.

Nodes, numbered in this order: every gate (index into S2), every fall start ledge, every fall landing in this tile.
A node is `(kind u8: 0 gate, 1 ledge, 2 landing) | ref varint` (the gate index, or the fall index).

Edges are sorted by `from`, then `to`; `from` is a delta against the previous edge's from (varint), `to` a varint, then
`cost` (varint, centi-seconds of walking at the player's speed, from the in-tile exact search at bake time),
then one flag byte: bits 0-1 fall class (0 safe, 1 damaging, 2 lethal, only for edges that are falls), bit 2 steep
(the walk crosses steep ground, downhill only), bit 3 jump. Edges are directed; a walkable edge is stored in both
directions unless it crosses steep ground.

Fall record, one per off-mesh connection that resolved at encode time:

```
fall: kind_class byte (bit 0 jump, bits 1-2 class) | start_tri varint | end_side byte (7 = this tile) | end_tri varint
      | height varint (0.25 yd) | cost varint (centi-seconds)
```

Class from the fall height `h` yd: safe below 14.57, lethal at 69.03 or more (damage fraction `0.018*h - 0.2426` reaches 1),
damaging between. Cost is `gen_nav.drop_cost` (the horizontal run plus the fall time). The runtime takes `safe` always,
`damaging` when the plan allows it, and `lethal` never. The encoder resolves landings (`mesh_in.resolve_landings`, among the
tiles it has) and writes `end_side` and `end_tri`; a fall whose start or landing resolves to no triangle is not written,
which matches Detour leaving that connection unlinked.

## 5. Integer coding

- varint: 7 bits per byte, high bit continues, little endian. zigzag: `(n << 1) ~ (n >> 31)`.
- `coding` 0 = every stream is plain varints or bytes as above. Other values are reserved for `tools/baker/mesh_gen.py` to
  define (an entropy coder over the geometry streams); until it does, decoders must refuse a blob with a coding they
  do not know. The extractor side (`mesh_in`) does not depend on it.
- Lua: integers only. Reads use `string.byte`, the WoW `bit` library and the native decompressor. No `string.unpack`.

## 6. Decode and heap

Per dense tile (about 23k triangles, 17k vertices) the decoded arrays are three flat Lua arrays for triangles,
two for vertices, and the attribute arrays, about 16 B per table slot, so roughly 2 to 3 MB per tile (an estimate for `Routing/Mesh.lua` to replace with a measurement). The cache
holds a few decoded tiles (the count follows the measured size) and evicts the least recently used; the whole Lua heap stays under 50 MB.
Decode is a coroutine that yields every work budget slice (about 1 ms) so a frame never exceeds the 3 ms worst-frame budget.

## 7. Producer notes

`mesh_in.read_mesh((row, col))` yields a `TileMesh`: verts, tris (CCW), `cls`, `layer`, `above`, `piece`, `poly`, `adj`,
`joins`, `gates`, `falls`, and `stats`. `match_gates(meshes)` fills gate peers; `resolve_landings(meshes)` resolves fall ends.

### 7.1 Patch for longer falls and jumps

The Detour tiles hold no walls and no null spans, so falls longer than 14.57 yd (the extractor's current reach) and
short-gap jumps cannot be derived from them. The extractor patch (`tools/baker/trinitycore-nav.patch`, drop generation
near its line 526 to 720) must:

1. Raise the maximum fall reach from 14.57 yd to 100 yd, keeping the column clearance test so a landing under a roof
   is not offered.
2. Emit short gap jumps (a horizontal gap the player crosses by jumping) as off-mesh connections with flag bit 0 set; falls
   keep flag bit 0 clear. The jump constants (maximum gap, rise) are not verified against the client and need an in-game
   measurement before they are baked.
3. Respect the heightfield border limit so that connections never reference cells outside the baked tile.

`mesh_in.build_falls` already reads the kind from flag bit 0 and the class from the height, so no format change follows
from the patch. The patch is not applied in this change.
