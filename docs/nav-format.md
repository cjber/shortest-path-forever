# Walking mesh format, version 2

A per-tile triangle mesh that replaces the 8-direction cell grid. Producers: `tools/baker/surface_gen.py` builds a
tile from the client's raw triangles, and `tools/baker/mesh_in.py` reads a Detour tile; both yield a
`mesh_in.TileMesh`, which `tools/baker/mesh_gen.py` and `tools/pack_mesh.py` encode. Consumer: `Routing/MeshTile.lua`
(lazy decode) and `Routing/Mesh.lua` (search). All integers are little endian. All coordinates are in the world frame
(X north, Y west, Z up), yards.

## 1. Addressing

- Tile edge `TILE` = 533.33333 yd. Tile `(row, col)` has origin `((31-row)*TILE, (31-col)*TILE)` in world (X, Y).
- Tile side numbers: 0 = -X (neighbour row+1), 1 = +X (row-1), 2 = -Y (col+1), 3 = +Y (col-1). `side ^ 1` is the
  opposite side.
- A map is a directory of tiles; a tile is empty when it has no directory entry.

## 2. Lattice

Every vertex is rounded to a lattice.

- XY: `x = (ix - 16) / 15` yd from the tile origin, `ix` in `0..8031`. The unit is the 1/15 yd Recast cell step;
  `TILE_STEPS` = 8000, `XY_BIAS` = 16 so a vertex may lie 16 steps outside the tile. Rounding error is at most half a
  step (0.033 yd).
- Z: `z = z_base + iz / 2` yd, `iz` an unsigned varint (0.5 yd steps). `z_base` is stored per tile as int32 in 1/256 yd,
  at or below the tile's lowest vertex, so `iz` is never negative. Rounding error is at most 0.25 yd.

Counts and indices have no width limit in the stored format: every one is a varint. A dense raw tile holds 90k to
422k triangles before simplification (2.1), so a decoder must hold vertex and triangle indices of 2^16 and more.

### 2.1 Terrain simplification

The raw terrain is a fixed grid (65,536 triangles per tile) that is mostly far flatter than its density. Before the
adjacency, joins, pieces, stacking and gates are derived, the producer applies `mesh_in.simplify` with this bound:

- Terrain triangles: the simplified surface stays within **0.25 yd vertically** of the welded lattice surface at
  every point of the footprint.
- Every other source (WMO, doodad, liquid): 0, so only exactly coplanar vertices go.

The 0.25 yd bound is half the 0.5 yd z step. With the 0.25 yd z rounding of 2, a stored terrain height is within
0.5 yd (one z step) of the client's surface, a quarter of the client's 2.0 yd step. It is safe for every decision
the format makes from heights:

- Climbs never read an interior height. A gate's `z0`/`z1`, a join's step-height test and a gate peer's step-height
  test use vertices on open edges, and simplification removes only vertices whose star is a closed fan. Borders,
  open edges, joins, pieces and gate rows are identical before and after: closed fans only and the two refusals
  below guarantee it, and it was measured identical on the crop tiles in the table.
- Stacking (4.2) counts a surface as under or over another when their planes differ by more than one z step. Two
  floors over one point are at least the player's height (2.03 yd, 4.06 steps) apart, because the builder cuts a
  floor where any face lies lower than that over it (`surface_gen.covered`). Each moves at most one z step in total,
  so the gap stays above two steps: the surfaces over and under any point keep their order and count.
- A triangle's class (ground, steep, water, ocean) is kept: a refill triangle must classify as the triangles it
  replaces.
- Off-mesh ends attach within one step (2.0 yd) vertically. The 0.5 yd total error can move an attach decision
  only for an end within 0.5 yd of that limit, the same margin the z rounding alone already allows.

The error is exact, not sampled: the difference of two piecewise planar surfaces over one footprint peaks at a corner
of their overlay, so `simplify` evaluates it in integer arithmetic at every input vertex inside a refill triangle and
at every crossing of a refill diagonal with an input edge, always against the input surface, not the current one.
A vertex goes only when its star is a closed fan of one class and one bound, winding once around it; the hole is
refilled by ear clipping, and vertices go in order of least error. A refill is refused when one of its triangles
would hold two open edges (each star triangle holds at most one, and joins pair edges of two triangles) or when a
refill diagonal repeats, either way, an edge a live triangle already holds (it would pair with that surface).

Measured on crop tiles of the raw extract (rawtri v2, welded by `surface_gen.build_surface` with the simplification
as the only merge), with mesh_gen's encoders (S1 coding 0 and 1, S2) under zlib level 9. "Welded" is the surface
before this stage:

| tile | triangles welded / simplified | terrain triangles | vertices | S1 coding 1, zlib | S1 coding 0, zlib | S2, zlib | simplify |
|---|---|---|---|---|---|---|---|
| 54_33 | 142,877 / 103,203 (-28%) | 107,493 / 70,403 (-35%) | 110,543 / 85,171 | 328,179 / 307,604 B (-6%) | 403,962 / 362,947 B (-10%) | 78,283 / 77,451 B | 264 s, 472 MB |
| 54_34 | 185,499 / 159,467 (-14%) | 104,955 / 87,551 (-17%) | 168,362 / 143,560 | 554,022 / 530,132 B (-4%) | 668,357 / 615,863 B (-8%) | 135,008 / 133,796 B | 108 s, 626 MB |

On both tiles the open edges (by piece), joins, gates and piece count are identical before and after, and the
largest error is exactly 0.25 yd. The stage mostly shrinks the resident mesh (6), not the download: the predicted
S1 coding already stores a flat grid cheaply. What limits it is the open edges, which keep their vertices. On 54_33,
of the 72,277 vertices whose star is all terrain, 41,380 lie on an open edge (terrain is cut by every face over it
and by its steep and ground pieces), 1,880 join two classes, and of the 29,017 closed one-class fans 18,545 go and
10,472 stay (their bound or a guard above refuses them).

## 3. Container and tile blob

The unit is one blob per tile. The blob is one zlib stream (the client's native inflate) holding the header and all
four sections; nothing precedes or follows it. `tools/pack_mesh.py` writes each blob as a raw Lua string literal
(printable ASCII as is, every other byte as a `\ddd` escape), `T[row * 100 + col] = "..."`, into one LoadOnDemand addon
per block of `side` x `side` tiles, `ShortestPathForeverMesh<map>_<brow>_<bcol>`. The main addon's
`Data/MeshIndex.lua` lists every tile and the side, `ShortestPathForeverMesh[map] = { side, index, tiles }`, so a
decoder loads a block on its first tile and never for a tile the index lacks. A decoder inflates the literal, then
reads the header below from the inflated bytes.

```
inflated  magic "SPM1" (4) | version u8 = 2 | coding u8 | flags u8 (bit 0: has falls) | z_base i32 (1/256 yd)
          | sizes: varints for S0, S1, S2, S3 byte lengths, then S0 S1 S2 S3
```

A decoder refuses a version or coding it does not know. Bit fields pack least significant bit first.

A tile decodes alone, with one exception: gate peers (4.3) name the neighbour's gate by side and index, and are
resolved only when that neighbour's S2 is decoded. The router needs S1 to enter a tile, S2 to cross a border, S3 only
when falls are enabled, so each section is decoded on first use.

### Tile sections

```
S0 counts   nv | nt | npieces | njoins | ngates | nfalls | nnodes | nedges   (varints)
S1 geometry vertices, triangles, per-triangle attributes
S2 gates    border gate rows, joins
S3 graph    fall and jump records, gate graph edges
```

## 4. Sections

### 4.1 Vertices (S1a)

Vertices are numbered in order of first use by the triangle list (4.2). In coding 0 each vertex is `dix` (zigzag
varint, ix minus the previous vertex's ix), `diy` (zigzag, same), `diz` (zigzag, iz minus the previous vertex's iz).
One vertex per lattice point per surface.

### 4.2 Triangles (S1b)

Triangles are listed in a depth first walk of the adjacency (`mesh_gen.layout`). In coding 0, indices use high-water
coding: per corner a varint `k`; `k = 0` means "the next never-used vertex", else `k` means `highwater - k + 1`.
Winding is counter-clockwise in the (X, Y) plane. The three corners are stored as a rotation with the oldest corner
first.

Per triangle, one attribute byte: bits 0-1 class (0 ground, 1 steep, 2 shallow water, 3 ocean), bits 2-5 layer (count
of surfaces more than one z step under the triangle's centre, capped at 15), bit 6 has_above, bit 7 reserved 0. Then,
in separate streams: `piece` (varint, connected component id in order of first use) and `above` (varint, one per
triangle with has_above set: `iz` of the nearest surface more than one z step over the triangle's centre).

A steep triangle (class 1) may be left only downhill: the router permits a move that leaves a steep triangle only when
the exit point is lower than the entry point (8.1). Unwalkable ground is not stored.

Adjacency is not stored; the decoder recovers it from shared directed edges (`mesh_in.adjacency`). A triangle's edge
`(a, b)` links to the triangle holding `(b, a)` only when exactly one triangle holds `(a, b)` and exactly one holds
`(b, a)`. A directed edge held by two or more triangles is folded ground, where which holder meets the reverse is
ambiguous: every holder of it and of its reverse is a wall, linked to nothing, by adjacency or by a join. A wall on a
tile border is still a border edge and belongs to its gate (4.3). The height pair `(z of triangle, above)` lets the
router tell stacked surfaces apart.

Coding 1 (`mesh_gen.encode_s1`) replaces the corner indices by the walk's decisions and predicts positions; its
stream layout is defined in that function's docstring. Every count and index in it is a varint, as in coding 0.

### 4.3 Gates and joins (S2)

A gate is a maximal run of border edges on one side of the tile at one floor, piece and class.

```
gate: side_floor varint (side | floor << 2) | lo varint | hi varint | z0 varint | z1 varint | npeers varint | peers
peer: gate_index varint | lo varint | hi varint        // overlap interval along the shared border, in steps
```

`lo`/`hi` are lattice steps along the border; `z0`/`z1` the surface's `iz` at `lo` and `hi`.

`floor` is the number of distinct surfaces under the gate on its side (`mesh_in.floors`). It counts the distinct
pieces with a border edge on that side that overlaps the gate's edge by at least `SEAM_OVERLAP` (2 steps) and is
lower at the middle of the overlap. The comparison is exact in integers: with the overlap `[l, r]`, an edge
`(lo, hi, z0, z1)` has height `2*z0*(hi-lo) + (l+r-2*lo)*(z1-z0)` scaled by `2*(hi-lo)`. Many short edges of one
surface count once, so the floor does not grow with the number of edges, and a varint holds any count.

Peers are matched by overlap of at least 2 steps and a height difference of at most 2.0 yd at the overlap's middle.
Each tile stores its own rows and the peers it found, so a peer reference is symmetric and needs the neighbour's S2
only to follow it. A decoder that rebuilds floors (to look up a gate by its geometry) uses this rule exactly.

A join links two triangle edges that overlap on one line without sharing vertices (T-junctions, seams across
polygons, the edges of a riser strip, 7.2). An edge is the key `tri * 3 + edge` in stored numbering, where `edge` is
the stored rotation's edge index (corners `edge` to `edge + 1`). Each join is stored once with `key_a < key_b`;
joins are sorted by `key_a`, then `key_b`:

```
join: key_a delta varint (key_a minus the previous join's key_a, 0 for the first) | key_b - key_a varint
```

Joins are found geometrically (`mesh_in.overlap`): two open edges running opposite ways whose ends lie within one
step of the longer edge's line, overlapping by at least `SEAM_OVERLAP`, with ends at most 2.0 yd apart in height.
The test is symmetric in the two edges, and only open edges take part: a folded ground wall (4.2) is never joined.
Joins count as adjacency.

### 4.4 Gate graph, falls and jumps (S3)

The graph links the tile's border gates and its fall ledges, so a route crosses a tile without decoding S1.

Nodes, numbered in this order: every gate (index into S2), every fall start ledge, every fall landing in this tile.
A node is `(kind u8: 0 gate, 1 ledge, 2 landing) | ref varint` (the gate index, or the fall index).

Edges are sorted by `from`, then `to`; `from` is a delta against the previous edge's from (varint), `to` a varint,
then `cost` (varint, centi-seconds of walking at the player's speed, from the in-tile exact search at bake time),
then one flag byte: bits 0-1 fall class (0 safe, 1 damaging, 2 lethal, only for edges that are falls), bit 2 steep
(the walk crosses steep ground, downhill only), bit 3 jump. Edges are directed; a walkable edge is stored in both
directions unless it crosses steep ground.

Fall record, one per off-mesh connection whose start and landing both resolved:

```
fall: kind_class byte (bit 0 jump, bits 1-2 class) | start_tri varint | lx varint | ly varint
      | drow zigzag | dcol zigzag | end_tri varint | ex varint | ey varint
      | height varint (0.25 yd) | cost varint (centi-seconds)
```

- `(lx, ly)` is the ledge: a lattice point of `start_tri` (closed), in this tile's steps.
- `(drow, dcol)` is the landing tile minus this tile; `(0, 0)` is this tile. Any tile is expressible, diagonal and
  farther ones included.
- `end_tri` is in the landing tile's stored numbering, and `(ex, ey)` is the landing: a lattice point of `end_tri`
  (closed), in the landing tile's steps.
- The height of a ledge or landing is its triangle's plane at that point. A runtime uses these points, not a
  nearest-point search.

The producer resolves each end to a triangle of the mesh (`mesh_in.snap`). The candidates are Detour's attach box:
the triangles within the connection's radius of the end in plan whose surface there is within one step (2.0 yd) up or
down. Of those the nearest to the end in space wins, computed in exact rational arithmetic, ties to the smaller
triangle index; a landing seen from several tiles goes to the nearest, ties to the smaller `(row, col)`
(`mesh_in.resolve_landings`). The producer then stores the lattice point of that triangle nearest the plan position of
the nearest point, ties to the smaller `(x, y)` (`mesh_in.lattice_point`). A fall whose start or landing
resolves to no triangle among the tiles the encoder has is not written, which matches Detour leaving that connection
unlinked.

Class from the fall height `h` yd: safe below 14.57, lethal at 69.03 or more (damage fraction `0.018*h - 0.2426`
reaches 1), damaging between. Cost is `gen_nav.drop_cost` (the horizontal run plus the fall time). The runtime takes
`safe` always, `damaging` when the plan allows it, and `lethal` never.

## 5. Integer coding

- varint: 7 bits per byte, high bit continues, little endian, any width. zigzag stores a signed `n` as the varint
  `2n` when `n >= 0` and `-2n - 1` otherwise.
- `coding` 0 is plain varints and bytes as above; `coding` 1 is defined by `mesh_gen.encode_s1` for S1, with S0, S2
  and S3 as in coding 0. Decoders refuse a coding they do not know.
- Lua: integers only (exact up to 2^53). Reads use `string.byte`, the WoW `bit` library and the native decompressor.
  No `string.unpack`.

## 6. Decode and heap

A decoded tile holds its arrays resident. C2 measured 1,601 KB for a 42,184 triangle tile with 16-bit index
arrays, about 38 bytes per triangle. The measured crop tiles hold 103k and 159k triangles after simplification
(2.1): 3.9 and 6.1 MB at that rate, and about 4.5 to 8 MB once the vertex, adjacency and bucket arrays are wide
enough for indices of 2^16 and more (two more bytes per index, about six indices per triangle). Denser tiles are
unmeasured and larger. This is an estimate from those counts, not a measurement: the decoder's owner measures the
heap per simplified tile and sets the cache size from it.

Decode is a coroutine that yields every work budget slice (about 1 ms) so a frame never exceeds the 3 ms worst-frame
budget. The cache holds the decoded tiles the heap budget allows and evicts the least recently used; the whole Lua heap
stays under 50 MB.

## 7. Producer notes

`mesh_in.read_mesh((row, col))` and `surface_gen.build_tile(raw_dir, map_id, (row, col))` yield a `TileMesh`: verts,
tris (CCW), `cls`, `layer`, `above`, `piece`, `poly`, `adj`, `joins`, `gates`, `falls`, and `stats`.
`match_gates(meshes)` fills gate peers; `resolve_landings(meshes)` resolves fall landings, across any of the given
tiles, and sets `Fall.landing`; `build_falls` sets `Fall.ledge`.

### 7.1 The raw surface, in order

1. Weld the floor faces onto the lattice (2).
2. `mesh_in.simplify` with the bounds of 2.1. With a bound of 0 it removes exactly the coplanar vertices, so it is
   also the coplanar merge for non-terrain sources.
3. Emit riser strips (7.2).
4. Derive adjacency, joins, pieces, stacking and gates.

### 7.2 Riser strips

A riser is a raw face that is not a floor (steeper than the steep limit) and connects two floors within one step: its
lowest edge lies on an open edge of one floor and its highest edge on an open edge of another, and its top is at most
2.0 yd (`STEP_UP`) above its bottom. A riser that leans back (its normal has a positive Z) puts the two floors' edges
apart in plan, so no join links them.

The builder emits each such riser face as ground triangles on the lattice, with the riser's bottom and top edges on
the two floors' open edge lines. The strip then links to each floor by shared vertices or by the ordinary join
(4.3), so the format needs no offset join and the runtime walks the strip as ground. A riser made of several faces is
emitted face by face; the rise limit applies to the whole riser, bottom to top. A vertical or forward-leaning riser
already puts the two edges on one line in plan, where the join's 2.0 yd height test links them. Strip triangles have
bound 0 in `simplify`, and the builder's classify returns ground for them.

### 7.3 Patch for longer falls and jumps

The Detour tiles hold no walls and no null spans, so falls longer than 14.57 yd (the extractor's current reach) and
short-gap jumps cannot be derived from them. The extractor patch (`tools/baker/trinitycore-nav.patch`, drop
generation near its line 526 to 720) must:

1. Raise the maximum fall reach from 14.57 yd to 100 yd, keeping the column clearance test so a landing under a roof
   is not offered.
2. Emit short gap jumps (a horizontal gap the player crosses by jumping) as off-mesh connections with flag bit 0 set;
   falls keep flag bit 0 clear. The jump constants (maximum gap, rise) are not verified against the client and need
   an in-game measurement before they are baked.
3. Respect the heightfield border limit so that connections never reference cells outside the baked tile.

`mesh_in.build_falls` reads the kind from flag bit 0 and the class from the height, so no format change follows from
the patch. The patch is not applied in this change.

## 8. Known limitations

### 8.1 A level step on steep ground

A move `d` (in plan) across a steep triangle is walkable only when `n . d > 0`, `n` being the horizontal part of the
triangle's normal, which points downhill (`Mesh.Downhill`): steep ground is walked strictly downhill, and a level step
along its contour (`n . d = 0`) is refused. `Mesh.Descends` in `Routing/Mesh.lua` is the one definition; the search, its
sight test and `Routing/MeshSight.lua` call it, and the bake's gate graph costs come from the same search
(`tools/baker/mesh_costs.lua`). The bake's pruning (`tools/baker/mesh_prune.py`) states a looser rule that admits a
level step, so it keeps every triangle this rule walks. No authoritative public source was found for what the client
does with a level step on ground from 50 to 61.6 degrees, so the stricter side is chosen: the mesh never offers a walk
the client might refuse.

The consequence is that a steep strip whose downhill direction runs across the way is never crossed, however narrow. In
the crop fixture (rows 52 to 55, columns 31 to 35), the reference walk from tile 54_33 to 53_33 drops 14 yd in 54_32 and
lands beside a strip of two steep triangles 4 steps (0.27 yd) wide; crossing it needs a level step, so the mesh has no
walk for that pair. Changing the inequality to `>= 0` would not walk it on its own: the search's successors bend only at
corners, and that walk bends inside the strip's entry edge.

Switch to baked descent edges (the bake walking each such strip and storing the crossing as an edge) when more than 2
percent of the crop fixture's reference pairs (`tests/mesh_fixture.py`) fail this way, or when any pair from an issue or
any pair with an end in tile 54_33 does.
