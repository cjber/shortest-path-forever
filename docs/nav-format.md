# Walking mesh format, version 10

A per-tile triangle mesh, the walking map. Producer: `tools/baker/surface_gen.py` (compiled as
`surface_build.cpp`) builds a tile from the client's raw triangles as a `mesh_in.TileMesh`, which `tools/baker/mesh_gen.py` encodes and `tools/baker/mesh_blocks.py` packs. Consumer: `Routing/MeshTile.lua`
and `Routing/MeshGeometry.lua` (lazy decode) and `Routing/Mesh.lua` (search). All integers are little endian. All coordinates are in the world frame
(X north, Y west, Z up), yards.

## 1. Addressing

- A tile is one of the 4 x 4 sub-tiles of a client ADT tile (`tools/baker/grid.py`): tile edge `TILE` = 133.33333 yd,
  256 tiles along a continent edge. Tile `(row, col)` has origin `((127-row)*TILE, (127-col)*TILE)` in world (X, Y).
- Tile side numbers: 0 = -X (neighbour row+1), 1 = +X (row-1), 2 = -Y (col+1), 3 = +Y (col-1). `side ^ 1` is the
  opposite side.
- A map is a directory of tiles; a tile is empty when it has no directory entry.

## 2. Lattice

Every vertex is rounded to a lattice.

- XY: `x = (ix - 16) / 15` yd from the tile origin, `ix` in `0..2031`. The unit is 1/15 yd;
  `TILE_STEPS` = 2000, `XY_BIAS` = 16 so a vertex may lie 16 steps outside the tile. Rounding error is at most half a
  step (0.033 yd).
- Z: `z = z_base + iz / 2` yd, `iz` an unsigned varint (0.5 yd steps). `z_base` is stored per tile as int32 in 1/256 yd,
  at or below the tile's lowest vertex, so `iz` is never negative. Rounding error is at most 0.25 yd.

**Weld.** The builder puts the floor faces on the lattice by snap rounding (`surface_gen.weld`, compiled in
`surface_build_weld.h`; the two are one definition and write identical tiles). A cell is the square of plan points
that round to one lattice point. A cell holding a corner of any kept floor polygon is hot, and its anchor is the least
`(x, y)` of the corners in it. Each polygon edge is redrawn through the lattice point of every hot cell its exact
segment crosses, in order along the edge. A vertex is that lattice point at the height of the edge's own face plane at
the cell's anchor, rounded to the z lattice. Faces at different heights in one cell keep different vertices, and two
faces' rings that cross the same hot cells along a shared boundary share those vertices, so their triangles share
edges instead of meeting at a join. The weld merges no corner across faces by height, and so no vertex takes another
face's height.

Counts and indices have no width limit in the stored format: every one is a varint. A dense raw tile holds 90k to
422k triangles before simplification (2.1), so a decoder must hold vertex and triangle indices of 2^16 and more.

### 2.1 Simplification

The raw terrain is a fixed grid (65,536 triangles per tile) that is mostly far flatter than its density. Before the
adjacency, joins, pieces and gates are derived, the producer applies `mesh_in.simplify` with this bound:

- Ground triangles of every source: the simplified surface stays within **181/256 yd (0.707 yd)**, vertically, of
  the welded lattice surface at every point of the footprint.
- Steep and liquid: 0, so only exactly coplanar vertices go. A liquid floor has no slope limit, so no height bound
  follows; steep ground's reader admits no error past rounding (below).

The bound is derived from the readers of a stored height away from open edges (`surface_gen.simplify_bound`). Each
sets a ceiling the stored height's whole error `E` (2.2) must stay strictly under:

- Floor order. Two floors over one point are at least the collision height `H` = 2.03128 yd apart, because the builder
  cuts a floor where any face lies lower than that over it (`surface_gen.covered`), and the runtime picks among the
  floors over a point by their stored heights (`MeshTile.Locate`, `MeshTile.Stack`). They keep their order while their
  two errors stay under `H`: `E < H / 2` = 1.01564 yd on each.
- Steep rise (8.1). Steep ground is left only where the stored surface falls, so along such a walk the client's
  surface can rise by two errors. No source says the client climbs any rise across steep ground, so no simplify
  error is allowed there: steep keeps lattice rounding's error alone.

Lattice rounding spends `h + |g| r` of ground's ceiling (2.2): 0.30618 yd. The rest is 0.70946 yd, irrational
because `r` is. The bound is the largest multiple of the unit `z_base` is stored in (1/256 yd) strictly under it, found
by comparing squares exactly. Simplification removes vertices and never moves one, so a stored height's whole error is
the weld's vertex error plus this bound: `E` = 1.01321 yd on ground and 0.33718 yd on steep (2.2 leaves liquid floors
out of `E`). Floor order then holds for every pair: 2 * 1.01321 and 1.01321 + 0.33718 are under `H`. The other readers
of heights take `E` as a tolerance and set no ceiling:

- Climbs read no simplified height. A gate's `z0`/`z1`, a join's step-height test and a gate peer's step-height
  test use vertices on open edges. The ends of every open edge on a tile side and of every join are frozen, so
  borders and joins are identical before and after. Elsewhere an open edge loses a vertex only to a chord that lies
  exactly on the surface it replaces (below), so every height along an open edge keeps the vertex bound.
- A triangle's class (ground, steep, water, ocean) is kept: a refill triangle must classify as the triangles it
  replaces.
- The height band (`Band.Holds`) widens by `E`, so a floor whose client height may lie in the band is held.
- Off-mesh ends attach within one step (2.0 yd) vertically, and the falls stage (4.4) classes a contact as a step or
  a fall by its landing's stored height. Each decision can change only for a point within `E` of its limit.

The error is exact, not sampled: the difference of two piecewise planar surfaces over one footprint peaks at a corner
of their overlay, so `simplify` evaluates it in integer arithmetic at every input vertex inside a refill triangle and
at every crossing of a refill diagonal with an input edge, always against the input surface, not the current one.
A vertex goes only when its star is a closed fan of one class and one bound, winding once around it, whatever the
sources of the faces under it: a floor's readers ask its class and stored height, never whether it is terrain, a
building or an object, so a seam between two coplanar floors of different sources goes like any other; the hole is refilled by ear clipping, and vertices go in order of least error. A refill is refused when one of its triangles
would hold two open edges (each star triangle holds at most one, and joins pair edges of two triangles) or when a
refill diagonal repeats, either way, an edge a live triangle already holds (it would pair with that surface).

An outline vertex `v` (its star an open fan of one class and one bound, from outline neighbour `b` round to `a`)
goes by the same refill with the chord `a -> b` as one more open edge, when all of these hold:

- `v` is not frozen (the ends of an open edge on a tile side or of a join, found on the welded surface).
- The corner is convex or straight with every star vertex within the wedge `b, v, a`, so the chord cuts the sliver
  `a, v, b` away or leaves a straight edge unchanged.
- On an ordinary outline, `v` and every outline vertex already removed between `a` and `b` lie on the chord or
  within 0.3 yd to its right (`mesh_in.OUTLINE_IN`). Paired join chords can move together within that tolerance.
- No live triangle holds the chord either way.

The refill's error check (above) covers the chord where it crosses input edges, so its heights stay within the bound.
The inward tolerance sits under the body's radius and matches the outline gap of an independent walking map of the
same terrain (90% of its outline within 0.33 yd of ours). Keeping ordinary refills within the welded footprint
preserves its clearance. The circumscribed body polygon touches the collision circle along each side and supplies
no uniform clearance for an outward refill.

The original outline tolerance was measured on crop tiles of the raw extract (rawtri v2, welded by
`surface_gen.build_surface` with simplification as the only merge), using mesh_sections' encoders (S1 coding 0
and 1, S2) under zlib level 9. "Welded" is the surface before this stage:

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

### 2.2 Error bounds of the bake's simplifications

Each bound below follows from the client's rules and the producer's code alone; where it does not, the row says so
and nothing should rely on it. Client rules used: the lattice (15 steps per yd in plan, 2 per yd in height), the
2.0 yd step, ground walkable up to 50 degrees (slope gradient `|g| <= tan 50 = 1.19175`), steep ground from 50 to 61.6
degrees walked downhill only (`|g| <= 1.8494`), the player's capsule (radius 0.389 yd, height 2.03128 yd) and the
14.57 yd safe drop. Write `s = 1/30` yd (half a plan step), `r = sqrt(2)/30 = 0.0471` yd (the largest plan move of a
rounded point) and `h = 0.25` yd (half a z step).

| stage | walkable set | height | status |
|---|---|---|---|
| Lattice rounding of vertices | a point moves at most `r` in plan | at a vertex, `h + |g| r`: 0.306 yd on ground, 0.337 yd on steep | derived |
| Weld, plan (`surface_gen.weld`) | adds a band at most `r` = 0.047 yd wide along an open edge; removes at most `r` plus the body polygon's overshoot (0.032 yd), 0.079 yd | | derived |
| Weld, heights | none in plan | a vertex is within `h + |g| r` of its own face's plane, plus the floating-point tie term (per face under 2.5e-11 yd on the crop tiles' floors) | derived; the tie term measured per face, no all-tile bound derived |
| Weld, loops dropped whole | removes the loop's area | | not derived (no bound); measured 0 |
| Coplanar merge (simplify, bound 0) | unchanged | unchanged | derived, exact |
| Simplify (2.1) | an ordinary outline cuts away at most 0.3 yd from the welded outline; a paired seam can shift within 0.3 yd | within 181/256 yd on ground, 0 on steep, of the welded surface; exact along open edges | derived, exact |
| Decode polygon merge (`Routing/MeshPoly.lua`) | unchanged; lengths exact | unchanged | derived, exact |
| Reachability prune (`mesh_prune.py`) | adds no triangle; removes what no route reaches or leaves by the runtime's moves, no yard bound | unchanged | exact to the runtime's moves |
| Join test (`surface_gen.seam`, `surface_gen.round_seams_apart`) | links open edges on one lattice line, running opposite ways and overlapping | never joins a source step over 2.0 yd; can miss one within 2.0 yd that stores over it, each end rounded by up to `h + |g| r` | exact one way |

The arguments:

- **Lattice rounding.** Rounding to the nearest lattice point moves a point at most `s` on each plan axis and `h` in
  height. A vertex keeps its own face's plane to within `h` plus the plane's rise over the plan move, `|g| r`.
- **Weld, plan.** The weld is snap rounding (2): each edge is redrawn through the lattice points of the hot cells its
  exact segment crosses, so the redrawn edge stays within `s` of the exact one on
  each axis. The welded outline therefore lies within `r` of the exact outline: it can add at most that band and
  remove at most that band. The capsule cut (`surface_gen.covered`) uses an 8-sided polygon around the 0.389 yd
  radius whose corners overshoot the circle by 0.0321 yd, at most half a plan step by construction; it only removes
  ground.
- **Weld, heights.** A vertex lies at its cell's lattice point at its own face's plane height at the cell's anchor,
  rounded to the z lattice. The anchor is in the cell, at most `r` from the lattice point in plan, so the vertex is
  within `h + |g| r` of its own face's plane at the lattice point: the lattice rounding bound. Only a rounding tie
  evaluated in floating point can add to it, by at most the plane evaluation's own error. That error, bounded per face
  from the plane's double coefficients, the evaluation, the height base and the anchor's cell, is under 2.5e-11 yd on
  every floor face of the crop tiles below. It grows with the coordinates and the face's gradient, so a bound over
  every floor face follows from the map's extent and the slope limits; it is not derived here.
- **Weld, loops dropped whole.** A loop that collapses or cannot be refilled is dropped with its whole area. Nothing
  bounds that area. The builder counts both cases, and both were 0 on every crop tile below.
- **Coplanar merge and simplify.** Both remove vertices and never move one, keep each triangle's class, and bound
  the height change exactly as 2.1 states: 181/256 yd on ground, 0 on steep and liquid. A closed fan's removal keeps
  the plan set. An ordinary outline chord can cut up to 0.3 yd inward and cannot add walkable area. Its inward
  bound relative to the clipping result is `r` plus 0.3 yd, and its outward bound is the weld's `r`. A paired seam
  can shift within 0.3 yd, keeping the two sides joined.
- **Decode polygon merge.** The decoder merges non-steep triangles of one class and piece across shared edges into
  strictly convex polygons. The search's cost is plan distance (`Mesh.dist`), so the walkable set and every length
  are unchanged; steep triangles stay single, so the downhill rule (8.1) reads the same normals.
- **Prune.** It never adds a triangle, but re-deriving adjacency, joins and gates after it can create a link: a wall
  edge left with one holder, or an edge freed to join another. It keeps a triangle a seed (border edge, shipped point,
  a neighbour's fall landing here) reaches, or that reaches a target (border edge, shipped point, a fall into a
  neighbour), so a hilltop or roof no walk climbs onto stays while it can be walked or fallen off. Its moves are the
  runtime's: shared edges, corners and joins, steep ground strictly downhill (8.1), the baked steps and falls (4.4)
  and swimming. A set with no yard bound goes: ground nothing reaches and nothing leaves, such as the floor inside a
  solid block. It is lossless because every move the route search makes is a prune move.
- **Join test.** Two open edges join when all four ends lie exactly on one lattice line, the edges run opposite ways
  along it and overlap, and their heights at the overlap's ends differ by at most `STEP_UP` (2.0 yd), compared in
  integers (4.3). No tolerance is involved: the weld redraws every edge through the hot cells it crosses, so two
  boundaries that meet in the client meet on shared lattice points or on one lattice line. The heights at the ends are
  rounded to the lattice, up to `h + |g| r` per edge, so a step over 2.0 yd on the source faces can store within it.
  `round_seams_apart` takes each seam whose stored heights pass but whose faces' heights at an end (each face's plane
  at the end's lattice point) do not, and rounds the higher edge's vertices there up and the lower edge's down until
  the stored step is over 2.0 yd too; a triangle with a moved vertex is classed again on its stored corners. So no
  join crosses a source step over the step up. The other way stays: a source step within 2.0 yd whose stored ends
  round over it is not joined.
- **Liquid floors.** Water and ocean floors carry no slope limit, so `|g|` and with it the vertex bound are not
  derived on them.
- **No floor past 61.6 degrees.** A face steeper than 61.6 degrees is no floor, not even steep ground: after a move of
  `t` the client's settle sweep reaches only `t * tan 61.6 + 1/36` below it (#639), so on a steeper face the body
  loses the ground and falls. A descent there is a fall record (4.4), not a walk. A mesh that keeps such faces as a
  steep class holds more area and fewer outline vertices than this one; the difference is this rule, not a tolerance.

**The combined bound `E`.** A stored height on a ground or steep floor face is within `E` of the client's surface: the
vertex bound plus the simplify bound of 2.1, 1.01321 yd on ground and 0.33718 yd on steep, under the ceilings of 2.1
by construction. Heights along open edges keep the vertex bound: open-edge vertices never move, and a chord that
replaces some lies exactly on the surface it replaces. Liquid floors carry no slope
limit, so `E` is not derived on them. What follows from `E`, for ground and steep floor faces:

- Floors over one point keep their order: two errors sum to at most 2.02642 yd, under `H` = 2.03128 yd.
- A 2.0 yd step test on stored open-edge heights (joins, gate peers) can accept a client step up to
  2.0 + 2 * 0.337 = 2.674 yd or refuse one down to 1.326 yd.
- An off-mesh end's attach decision, and a falls-stage contact's class, can change only within `E` of its limit.
- Along a path the mesh admits on steep ground the stored surface falls strictly, so the client's surface can rise
  by less than `2E` = 0.674 yd along it, lattice rounding's alone, since steep ground is not simplified. This
  follows exactly from `E` and adds to the unsourced choice of 8.1.

**Measured weld height and prune.** On 22 crop tiles of the raw extract (rows 52 to 55, columns 31 to 35, plus 51_33
and 51_34), every corner of every welded triangle was compared with its own raw face's plane, before simplification,
in exact arithmetic (`tools/surface_weld_test.py`). None of 9,699,222 terrain corners or 6,375,060 corners on other
sources exceeds `h + |g| r` for its own face. The largest errors are 0.305 yd on ground and 0.334 yd on steep, both
on terrain, and 0.271 yd on water. No loop was dropped on any tile. The prune removed 27.6% of the triangles and 8.4%
of the plan area (7.8% of ground, 17.4% of steep, 1.3% of water) and added no triangle and no shared edge. Of the
90,896 joins left after it (98,312 before), 5 are new: in each, a steep triangle's edge whose neighbour the prune
removed lies on the same two lattice points as an open edge running the other way, with stored heights exactly 2.0 yd
(`STEP_UP`) apart at both ends.

## 3. Container and tile blob

The unit is one blob per tile. The blob is one zlib stream (the client's native inflate) holding the header and all
four sections; nothing precedes or follows it. `tools/baker/mesh_blocks.py` writes each blob as a raw Lua string
literal of its raw bytes, `T[row * 1000 + col] = "..."`: only NUL, LF, CR, `"` and `\` are escaped (`\0`, `\n`, `\r`,
`\"`, `\\`; a NUL before a digit as `\000`), so a literal is about 1.02 bytes per blob byte. Per map it orders
the tiles along a Hilbert curve over (row, col) and writes Lua scripts of up to 1.5 MB. A map's tile scripts are
the files of its LoadOnDemand addon `Mesh/ShortestPathForeverMesh<map>/`; the main addon's TOC loads the far blocks
through `Mesh/Mesh.xml` after `Data/MeshIndex.lua`. The far
copies (4.6), each a tile's gate graph alone, go 4 x 4 tiles to a zlib stream keyed by the group's first tile (row and
col multiples of 4). The packer picks the layout that produces the shorter stored Lua literal:

- Tile order: a varint byte length for each of the 16 tiles in row-major order (0 for a tile with none), then the
  copies in that order.
- Field order: an initial byte of 1 (a tile blob is always longer than one byte), then varint byte lengths for all
  fields, then their bytes in the same order. Each field visits the 16 slots in row-major order. The fields are
  the tile header's first 11 bytes joined to S0, S1, S2, and each of the eleven S3 columns in format order.
  Missing tiles have zero lengths throughout. The reader restores the section and column lengths for the requested
  tile. Grouping matching fields makes their repeated bytes available to deflate.

The index lists each tile and far group as runs of consecutive keys within one script, `first, count, block`.
At login it expands the runs into each map's `index` and `far.index`; the scripts populate `tiles` and
`far.tiles` with compressed strings. The decoder reads a string only when a route needs its tile.
A decoder inflates the literal, then reads the header below from the inflated bytes.

```
inflated  magic "SPM1" (4) | version u8 = 10 | coding u8 | flags u8 (bit 0: has records, bit 1: far copy,
          bit 2: graph in the far copy, bit 3: S1 ends in the swept bits,
          bit 4: S2's gate rows in the far copy, bit 5: S1 ends in the terrain runs,
          bit 6: gate rows carry a midpoint direction) | z_base i32 (1/256 yd)
          | sizes: varints for S0, S1, S2, S3 byte lengths, then S0 S1 S2 S3
```

A decoder refuses a version or coding it does not know. Bit fields pack least significant bit first.
The coding byte's bit 0 selects the geometry encoding (0 or 1). For finished near tiles, bit 1 replaces
coding-1 class bytes in S1 with four two-bit values per byte. Bit 2 stores S3's reach arc endpoint stream
as a varint length of the source deltas, the source deltas, then the targets. The arc flags and arc ordering
are unchanged. The packer compares the original and applicable alternatives by quoted Lua size.

A tile decodes alone, with one exception: gate peers (4.3) name the neighbour's gate by side and index, and are
resolved only when that neighbour's S2 is decoded. The router needs S1 to enter a tile, S2 to cross a border, S3 to
plan a corridor or take a step or fall, so each section is decoded on first use.

### Tile sections

```
S0 counts   nv | nt | npieces | ngates | nfalls | nincoming | nnodes | nedges | ncomp | narcs | nportals
            [| terrain runs' byte length, flags bit 5]   (varints)
S1 geometry vertices, triangles, per-triangle classes, pieces and components, then a finished blob's swept bits and
            terrain runs (4.7)
S2 gates    border gate rows, portals
S3 graph    step and fall link rows, incoming list, gate graph nodes and edges, reach arcs
```

## 4. Sections

### 4.1 Vertices (S1a)

Vertices are numbered in order of first use by the triangle list (4.2). In coding 0 each vertex is `dix` (zigzag
varint, ix minus the previous vertex's ix), `diy` (zigzag, same), `diz` (zigzag, iz minus the previous vertex's iz).
One vertex per lattice point per surface.

### 4.2 Triangles (S1b)

Triangles are listed in a depth first walk of the adjacency (`mesh_layout.layout`). In coding 0, indices use high-water
coding: per corner a varint `k`; `k = 0` means "the next never-used vertex", else `k` means `highwater - k + 1`.
Winding is counter-clockwise in the (X, Y) plane. The three corners are stored as a rotation with the oldest corner
first.

Per triangle, one class byte: 0 ground, 1 steep, 2 shallow water, 3 ocean. Then, in a separate stream, `piece`
(varint, connected component id in order of first use, over shared edges, joins and the tile's own steps), then
`comp` (a varint per triangle, 4.5), which ends S1 in either coding but for a finished blob's swept bits and terrain
runs (4.7).

A steep triangle (class 1) may be left only downhill: the router permits a move that leaves a steep triangle only when
the exit point is lower than the entry point (8.1). A triangle's class follows its stored corners: a steep face's triangle
whose three corners round to one height is stored as ground, since a level triangle has no downhill to leave by and
`floor_class` gives a level triangle ground. Unwalkable ground is not stored.

Adjacency is not stored; the decoder recovers it from shared directed edges (`mesh_in.adjacency`). A triangle's edge
`(a, b)` links to the triangle holding `(b, a)` only when exactly one triangle holds `(a, b)` and exactly one holds
`(b, a)`. A directed edge held by two or more triangles is folded ground, where which holder meets the reverse is
ambiguous: every holder of it and of its reverse is a wall, linked to nothing, by adjacency or by a join. A wall on a
tile border is still a border edge and belongs to its gate (4.3).

Coding 1 (`mesh_sections.encode_s1`) replaces the corner indices by the walk's decisions and predicts positions; its
stream layout is defined in that function's docstring. The decisions, corners and position residuals go through an
adaptive binary range coder (`mesh_range`), whose stream is a varint byte count and then the bytes; the class bytes,
pieces and components follow it as in coding 0. Each coded bit has a probability of being 0 out of
2048, kept per context and moved toward each bit coded under it by 1/32 of the distance; the coder keeps a 32-bit
range and emits a byte whenever the range falls under 2^24, so a decoder needs only integers below 2^53. Its first
byte is always 0. A signed value is its slot (the bit length of its magnitude) as a 5-bit tree, then for a nonzero
value its sign, its two bits below the leading one under contexts of the slot, and its other bits at even odds. A
decision's context is its edge's index, the decision that placed the edge's triangle and the previous decision; a
residual's is its kind and a slot or neighbour count before it (`encode_positions`). Contexts only change the
coded size. Coding 1 stores `piece` once per walk, since a walk crosses only shared edges,
and `comp` once per region of non-steep triangles joined by shared edges, since a component unions them; steep
triangles take `comp` 0 from their class. Both are numbered by first use: 0 for the next new value, else value + 1.

### 4.3 Gates, joins and portals (S2)

A gate is a maximal run of border edges on one side of the tile at one floor, piece and class, each edge starting
within `BORDER_TOLERANCE + 1` steps along the border and `STEP_UP` (2.0 yd) in height of where the run ends; of
several such runs an edge goes on the nearest in height, ties to the smaller `lo`. Stacked edges too short to count
under one another (`SEAM_OVERLAP`) so stay in separate gates: every edge of a gate is reached from each of its peers.
A gate's edges face out of the tile, their triangles on the tile's side (`mesh_in.faces_out`): an open edge within
`BORDER_TOLERANCE` of the line that faces in is the inner rim of a sliver along the border, crossed into the tile and
not across the seam, so it is no gate's edge. No two rows share a `(side, floor, lo, hi, z0, z1)` key; the encoder
refuses a tile where two would.

```
gate: side_floor varint (side | floor << 2) | lo varint | hi varint | z0 varint | z1 varint | npeers varint | peers
peer: gate_index varint | lo varint | hi varint        // a stretch of the shared border, in steps
```

`lo`/`hi` are lattice steps along the border; `z0`/`z1` the surface's `iz` at `lo` and `hi`.

When bit 6 is set, the first varint is `side | direction << 2 | floor << 4`. Direction 0 means no constraint,
1 means downhill in increasing border coordinates, 2 means downhill in decreasing coordinates, and 3 means level
steep ground. A steep midpoint can take its direction from one exact seam edge, or from a continuous run of
exact seam edges with the same grade sign when the midpoint is a shared vertex. The coarse graph
clips each straight midpoint-to-midpoint crossing to the split points that respect both approaches. The detailed
graph still uses the original peer interval to follow the actual triangles.

`floor` is the number of distinct surfaces under the gate on its side (`mesh_in.floors`). It counts the distinct
pieces with a border edge on that side that overlaps the gate's edge by at least `SEAM_OVERLAP` (2 steps) and is
lower at the middle of the overlap. The comparison is exact in integers: with the overlap `[l, r]`, an edge
`(lo, hi, z0, z1)` has height `2*z0*(hi-lo) + (l+r-2*lo)*(z1-z0)` scaled by `2*(hi-lo)`. Many short edges of one
surface count once, so the floor does not grow with the number of edges, and a varint holds any count.

A gate has a peer for each stretch of at least 2 steps (`SEAM_OVERLAP`) where its edges and the far gate's
overlap and differ in height by at most 2.0 yd (`mesh_in.match_gates`), found exactly from the edges' own heights,
a gap the run steps over (up to `BORDER_TOLERANCE + 1`) spanned from height to height. A run's `z0`/`z1` line is
no height for it: a run may climb many yards along the border. The stretch's ends round inward to whole steps.
Each tile stores its own rows and the peers it found, so a peer reference is symmetric and needs the neighbour's S2
only to follow it. A decoder that rebuilds floors (to look up a gate by its geometry) uses this rule exactly.

A gate is always the whole run that rule makes: `MeshTile.Bind` regroups a tile's border edges by the same rule
(`mesh_in.build_gates`) and binds each stored row by its exact `(side, floor, lo, hi, z0, z1)` key, so a row grouped
any other way binds to no edge. Changing the grouping is a format change: the producer and `Bind` move together.

A join links two open triangle edges that overlap on one lattice line (a seam between surfaces whose shared
boundary rounds to different heights). Joins are not stored: the decoder derives them from S1 by the producer's rule
(`surface_gen.seam`), and the encoder (`mesh_sections.check_joins`) refuses a tile whose stored geometry derives any
other set. Two open edges `a -> b` and `c -> d`, neither on a tile side nor a folded ground wall (4.2, an edge whose vertex
pair another open edge also holds), join when all four ends lie on one lattice line (every cross product is 0 in
integers), the edges run opposite ways along it, their intervals along the line's major axis overlap in more than a
point, and at both ends of the overlap their heights differ by at most `STEP_UP` (2.0 yd), each height interpolated
along its own edge and compared by cross-multiplying, so no rounding enters. The test is symmetric in the two edges,
so a derived join always has all four ends on its line, which the search needs to carry a cone across it. An edge is
the key `tri * 3 + edge` in stored numbering, where `edge` is the stored rotation's edge index (corners `edge` to
`edge + 1`).
Joins count as adjacency.

A portal is a step (4.4) stored as two facing open edges of one triangle each, the ledge and the landing, rather than
as one point on each. Its stretches are the two whole edges: every straight crossing from a point of the ledge to a
point of the landing is walkable. Portals follow the gates, one per ledge, as three runs over the tile's open edges
(no neighbour, not joined, not on the tile border) taken in key order. The section is empty when `nportals` is 0:

```
ledges:  one bit per open edge, LSB first, set where the edge is a portal's ledge; portals are in ledge order
ranks:   varint per portal: the landing's place among its ledge's landings
flags:   one bit per portal, LSB first
```

A ledge's landings are the open edges the producer may pick, derived from the geometry alone: every other open edge
facing the ledge (each edge's ends on or outward of the other's line, not both on it), with every pair of ends, one
from each edge, within `STEP_UP` in height, and both ledge ends within `PORTAL_REACH` steps of the landing's box on
each axis. `PORTAL_REACH` is 8, the steps' radius (below) plus a lattice cell's diagonal, rounded up. They are ranked
by the squared distance between the doubled edge midpoints, then key. The bake refuses a portal whose landing is not
among them.

Keys are `tri * 3 + edge` in stored numbering, as for joins. Flags bit 0: the step is walkable both ways. An edge pair
is stored once: when each edge is a step's ledge with the other its landing, the row whose ledge has the lower key
stays, with bit 0. A decoder refuses a tile that stores a pair twice.

The search crosses a portal straight, from any point of the ledge edge to any point of the landing edge, costing the
gap as the ground before it (`Routing/Mesh.lua` `crossPortal`). A walk the edges bound bends at an edge's end, which
the search roots whether or not the mesh marks it a corner. A forward search crosses from ledge to landing, and
from landing to ledge only when the step is walkable both ways (flags bit 0). A reverse search crosses the other way
round. The line of sight (`Routing/MeshSight.lua`) crosses the same way, or either way when measuring a line the
search walked.

The bake (`tools/baker/mesh_portals.cpp`) tries each step within the tile. Its ledge is the step's edge. The
landing edges tried are the open edges (not on the tile border, not joined) of the landing's star: the landing
triangle, and the ground triangles reached from it across edges through the step's stored landing point. They are
tried nearest the step's landing first. The first that passes every test, each exact in the lattice's integers and
rationals, is the portal:

- Facing: both landing ends lie on or outward of the ledge's line, both ledge ends on or outward of the landing's, and
  not both landing ends on the ledge's line. The four ends then make a convex quad with area holding every crossing.
- Height: every pair of ends, one from each edge, differs by at most `STEP_UP` (2.0 yd). Heights are linear along
  each edge, so the four pairs bound every crossing's rise.
- Width: both ledge ends lie within the steps' radius of the landing edge in plan (distance to a segment is convex,
  so the ends bound the edge); the way back also needs both landing ends within the radius of the ledge.
- Walls: no raw face but liquid meets the convex hull of the body standing at the four ends: the build's body
  polygon from `STEP_UP` to the collision height over each end's height. A body crossing straight from a ledge point
  to a landing point is a convex combination of the four. A face that only touches the hull refuses the portal.
- The way back (flags bit 0) also needs the portal's landing triangle to be ground, or steep ground the landing edge
  leaves without climbing the face.

A portal admits a step within the tile when it leaves the step's ledge triangle into the step's landing triangle or a
ground triangle of its star, and the step's straight walk from its ledge point to its landing point crosses the
portal's ledge edge, then (or at the same point) its landing edge. The walk is then one of the portal's crossings and a
free walk on ground to the landing point, which leads into the landing triangle at no length, so the step is not
stored as a record (4.4).

### 4.4 Gate graph, steps and falls (S3)

The graph links the tile's border gates and the ends of the steps and falls that cross its border, so a route crosses
a tile without decoding S1. S3 holds the records (as link rows), the incoming list, the nodes, the edges and the reach
arcs (4.5), stored column by column: the byte length of each column as a varint, in the order below, then the columns
in that order. A column holds one field of every row or entry in turn, so like values sit together.

| columns | fields |
|---|---|
| `keys`, `counts`, `flags`, `first` | each link row's key delta, count, flags byte and first `end_tri` |
| `codes`, `escapes` | each link row's landing codes, and the zigzag delta after each code 4 |
| `far`, `derived`, `dx`, `dy` | each record's `height` and `cost` (into another tile only), derived byte, `dx dy` |
| `inc_tile`, `inc_ref`, `inc_land` | each incoming entry's `drow dcol`, `record end_tri`, `ex ey` |
| `node_kind`, `node_ref` | each node's kind byte and ref |
| `edge_ends`, `edge_cost`, `edge_flag` | each edge's `from` delta and `to`, cost, flag byte |
| `arc_ends`, `arc_flag` | each arc's `from` delta and `to`, flag byte |

The layouts below give each entry's fields in order; each field is read from its own column. Coding 1 stores the ten
record columns (`keys` to `dy`) as one range coded stream (the coder of 4.2) in `keys`, the other nine empty, and a tile
without records stores no stream. The stream holds every value of the link rows in decode order: per row its key delta,
count, flags, then per record its derived byte, `dx dy` where stored and `height cost` where stored, then the first
stored `end_tri` and the landing codes, each code 4 followed by its escape. Each column codes under its own value
models, one per context, the context being the slot (at most 8) of the column's previous value
(`mesh_sections.RecordColumns`).

Nodes, numbered in this order: every gate (index into S2), the ledge of every record that lands in another tile, and
every entry of the incoming list. A node is `(kind u8: 0 gate, 1 ledge, 3 incoming landing) | ref varint` (the gate
index, the record index, or the incoming index). Kind 2 is unused. A record within the tile is no node: its ledge and
landing are inside the walks the edges cost.

Incoming list, one entry per record of another tile that lands in this one, by source tile (row, then col) and then
record index:

```
incoming: drow zigzag | dcol zigzag | record varint | end_tri varint | ex varint | ey varint
```

`(drow, dcol)` is the source tile minus this tile, `record` the record's index in the source's S3, `end_tri` and
`(ex, ey)` the landing in this tile's stored numbering and steps, as the source's record holds them. The landing is
written in both tiles so that this tile's nodes decode without the source. A route at a kind 1 ledge takes its record
to the landing tile's kind 3 node for that record, at the record's cost: a step always, a fall under a policy that
allows it.

Edges are sorted by `from`; `from` is a delta against the previous edge's from (varint), `to` a varint, then `cost`
(varint, centi-seconds of walking at the player's speed, from the in-tile exact search at bake time), then one flag
byte: bit 0 `falls` (the walk takes falls within the tile), bits 1-7 zero. In coding 0 a node's edges are sorted by
`to`. In coding 1 an edge whose two nodes are each a gate or an incoming landing is priced against `bound`, the
centi-seconds of running the straight line between the nodes' nearest points, `floor(sqrt(D2) * 100 / (XY_STEPS * RUN))`
= `floor(isqrt(400 D2) / 21)` with `RUN` 7 yd/s, exact in integers (`mesh_sections.edge_bound`). `D2` is the squared
distance in steps between the two places: a gate's span on its side of the tile (`x` or `y` on `XY_BIAS` or `XY_BIAS +
TILE_STEPS`, `lo .. hi` along it), an incoming landing `(ex, ey)`. A node's edges then form two runs: those so priced,
sorted by `cost - bound`, then those with a ledge end, sorted by `cost`, ties by `to`. The first edge of a run stores
`cost - bound` (zigzag) or `cost` (varint), each later one its increment over the one before (varint, never negative in
that order; `mesh_sections.edge_order`). An edge with a ledge node has no `bound`, since a full tile reads its ledge off
S1. Edges are directed. A walk starts at a gate or an incoming landing and ends at a gate or a ledge: it never leaves by
a landing or enters by a ledge.

Two cost sets are written. Walking edges (bit 0 clear) are the in-tile search with no falls (steps included: a step
is walking) between the nodes of one piece, kept only where no path of the kept walking edges matches them. Falls
edges (bit 0 set) are the search with every fall within the tile, between any two nodes of the tile, kept only where
no path of the kept walking and falls edges together matches them. So the walking edges alone keep every walking
distance, and all edges every distance with falls. Every fall written is safe (below `FALL_SAFE`, no damage), so a
policy allows every fall or none and one falls set is exact: a route takes falls edges only under a policy that
allows falls (`mesh_gen.graph_edges`, `tools/baker/mesh_flood.cpp`). The cost search takes every step's record,
stored or admitted by a portal, and crosses no portal, so each edge costs a walk the runtime also finds; across a
portal the runtime may find one no dearer.

A tile with liquid ground may also store swim edges: the same two cost sets from the same search costed by a swimmer
(`Routing/Mesh.lua` under `opts.rate`: each step of a polygon whose first triangle is class 2 or more costs
`MeshTile.SWIM`, every other step 1, the walk bending at shore vertices too), pruned the same way. They follow the
edges in the same three columns, laid out as the edges are, their `from` deltas starting again at node 0; `nedges`
counts the edges alone, so the swim edges are the entries of `edge_flag` past `nedges`. A tile where every swum cost
equals its walking cost stores none, and a swimmer reads its edges (`MeshTile.Edges` with `swim`).

Records, one per step or fall of the tile but the steps a portal admits (4.3), stored as link rows. A record leaves
an edge of `start_tri` (its ledge edge, stored key `3 start_tri + e`) and lands on `end_tri`. An edge holds at most one
fall and one step onto each floor in reach (`tools/baker/surface_falls.py`). A link row is a run of records of one kind landing in this tile, each
leaving the outline edge after the one before; a record into another tile, or a second step from an edge that already
leads a row, is a row of its own:

```
link row: key delta varint | count varint | flags u8 (bit 0 step, bits 1-2 drow + 1, bits 3-4 dcol + 1)
          | per record: derived u8 [| ledge dx zigzag | ledge dy zigzag] [| dx zigzag | dy zigzag]
            [| height varint | cost varint]
          [| first stored end_tri zigzag (against key / 3)]
          | a landing code u8 per later stored end_tri (0 the previous stored end_tri, 1-3 the triangle across its
          edge 0-2, 4 then a zigzag delta against it)
```

- Rows are sorted by their first ledge edge's key (a delta against the previous row's key), then kind, then landing
  tile and triangle. Records are numbered in row order, so the record index the nodes and the incoming list use is a
  record's place in this expansion.
- The outline edge after edge e of triangle t: turn about the edge's end vertex v, from edge e + 1 of t across each
  edge at v to the triangle beyond, until an edge with no triangle across it. That edge is the next, unless it is
  joined; a turn that comes back to t ends the outline (`mesh_layout.outline_next`, `outlineNext` in
  `Routing/MeshGraph.lua`). A row's second and later records leave these edges in turn.
- The ledge `(qx, qy)` is the ledge edge's ledge point, the lattice point of `start_tri` (closed) nearest the edge's
  midpoint, ties to the smaller `(x, y)` (`mesh_in.ledge_point`), plus the ledge delta when derived bit 2 is set:
  then the record stores its ledge less that point in global steps (`ledge dx`, `ledge dy`, in the dx and dy
  columns ahead of the landing's). A step on ground can use this delta when its midpoint would put the stored
  move out of reach. A record on steep ground stores the lattice point of
  `start_tri` nearest where the body leaves the edge, when that is not the ledge point: the lowest point of the edge
  on the lattice (its lower end or a lattice-line crossing) that still meets the landing within the body's radius. The
  body reaches a steep triangle only below the height it entered at and slides downhill along the edge, so a ledge
  higher than that point would lose the fall for a route reaching the triangle lower.
- `(dx, dy)` is the landing less the ledge in global steps, so the landing is a lattice point of `end_tri` (closed)
  at `(qx + dx, qy + dy)`. The derived byte (0 for a record into another tile) says what a record in the tile leaves
  to the falls stage's contact rule, run in doubles on tile-local steps and heights in yards over the tile's base with
  the operations of `tools/baker/mesh_landing.py` in their order (`landingTriangle`, `contactOn` and `landingPoint` in
  `Routing/MeshGraph.lua`). Bit 1: no stored `end_tri`; it is the landing triangle. Bit 0: no `(dx, dy)`; the landing
  is the lattice point of `end_tri` (closed) nearest the contact.
- The contact on a triangle: its part strictly on the outer side of the ledge edge's line, that part's point nearest
  the edge in plan, of equally near ones the one nearest the edge's midpoint. The landing triangle: of the stored
  triangles whose contact lies within `mesh_landing.REACH2` of the edge and no higher than a step over the edge's
  midpoint, those of the record's kind (a step lands within a step below the midpoint, a fall lower), the highest
  contact, then the nearest the edge's midpoint, then the smallest index. Values within `mesh_landing.EPS` of each other count as equal,
  so the choice does not depend on the order triangles are met.
- The encoder sets a bit only where the rule gives the stored value and no comparison deciding it lies near the edge
  of an `EPS` window (`mesh_landing.Fragile`), and for bit 0 where the next lattice point is `mesh_landing.GAP` steps
  farther from the contact: margins no rounding difference between runtimes crosses. Any other landing is stored. `(drow, dcol)` is the landing tile minus this tile, one of the
  eight neighbours or `(0, 0)`; `end_tri` is in the landing tile's stored numbering.
- A record's height is the difference of its ledge's and landing's heights on their triangles' planes at those
  points. The falls stage judges `FALL_SAFE` on that height (`tools/baker/surface_falls.cpp`), so every reader sees
  the height the bake accepted.
- A record into another tile is a row of its own and stores `height` (0.25 yd, 0 for a step up) and `cost`
  (centi-seconds of running), so the corridor reads it without either tile's geometry.
- A record in the tile stores neither: it derives `height`, and its cost in steps is the run `sqrt(dx^2 + dy^2)`,
  plus for a fall `RUN * sqrt(2 height / GRAVITY) * XY_STEPS` (`RUN` 7.0 yd/s, `GRAVITY` 19.2911 yd/s^2), the
  fall's air time at the player's speed (`player.drop_cost`). The producer refuses an in-tile fall whose height is
  not above 0 and below `FALL_SAFE` (`tools/baker/mesh_flood.lua`).
- A runtime uses these points, not a nearest-point search.

A step links an open edge that no join links to the surface just past it, within `STEP_UP` (2.0 yd) of the edge: the
walk across a gap or onto a ledge the lattice does not put on the edge's line. The runtime takes every step under
every fall policy, with no damage. A reverse search takes a step or an allowed fall within the tile from its landing
back to its ledge. Every open edge with a step contact writes its step, also one onto a triangle the walk reaches round a corner
the two share: the step enters its landing at the landing's own height, where steep ground (walked strictly downhill)
reaches more than an entry at the corner's height, and it crosses the notch at the corner straight, shorter than the
walk round it.

The producer takes the ledge edge and both triangles from the falls stage (`tools/baker/surface_falls.cpp`), which finds
the step and the fall on them: the ledge's edge belongs to `start_tri`, and of the surfaces past that edge within the
radius and no more than `STEP_UP` above it, the step lands on the highest within `STEP_UP` below it and the fall on the
highest lower than that, the nearest the edge's midpoint in plan of equally high ones, then the smaller `(row, col)`
and triangle. The body test one lattice step past the edge can refuse either move. A step is also refused when a
raw wall crosses its stored centerline above both floor heights and below the body's collision height. A point
supported by the representative original carved floor patch uses that floor when it is higher than the stored one.
A fall is refused if the body disk along its stored chord intersects an intervening raw solid floor, excluding the
endpoint supports and their height bounds, or the body's vertical axis crosses a raw solid wall within the flight height
bounds. An outward exit across the wall below a raw
departure edge may cross that edge within the departure's lattice rounding distance. A fall through a gap narrower than
the body is not written: a hole of the tile's surface (a ring of open and wall edges on no tile border, winding 0 or -1 at every plan
point, so it bounds one gap even where two levels touch along a step) every point of which lies strictly within the
radius of its ring, decided exactly by branch and bound, gives no fall landing below the ring's lowest corner. The
body's axis cannot stand over such a gap clear of the rim, so the body rests on it. A tie at the radius counts as
passable. A step's stored endpoints must be within the same plan radius and at most STEP_UP apart in height.
The ledge uses the body's departure on steep ground and when a ground step needs it to meet those limits. The
landing is stored at the triangle's point nearest the end in space, computed in exact rational arithmetic with heights in plan steps, rounded to the triangle's lattice point nearest that
point in plan, ties to the smaller `(x, y)` (`mesh_in.end_point`). Every landing's tile has a surface and is encoded;
the encoder refuses a landing on a triangle its tile's prune dropped, since the prune seeds every landing it is given.

The bake uses TrinityCore’s `Player::HandleFall` model. It classifies a drop under 14.57 yd as safe and a drop at
or above 69.03 yd as lethal (the damage fraction `0.018*h - 0.2426` reaches 1). The intervening heights are
classed as damaging. Calibration against the Forever client is tracked in #1474. The falls stage writes only the
safe class, and the encoder refuses a record of any other
class or of a kind other than step or fall (`mesh_layout.fall_records`), so a link row stores no class.

### 4.5 Reachability (S1 comp, S3 arcs)

Components and arcs come from the runtime's own search, the reach search of `tools/baker/mesh_flood.cpp`
(`tools/baker/mesh_units.py`). A unit is a maximal set of non-steep polygons joined by shared edges. The search runs
from each unit as a whole, every point of it a start at no cost, and from each gate and incoming landing, and stops
where it first touches another unit or sees a gate or a ledge. Each contact is a directed edge from its source to
what it touched, found once with no falls and once with the tile's falls. A component is a strongly connected
component of the units under the edges found with no falls: units that reach each other both ways across joins,
steps or portals. The edges found only with falls are then taken between components, and an arc only they make
carries the FALLS bit. S1's `comp` stream holds one varint per stored triangle, in either coding: 0 on steep ground,
else its component, numbered from 1 in order of first use in stored order.

The arcs follow the edges in S3, sorted by `from`, then `to`:

```
arc: from varint (delta against the previous arc's, the first against 0) | to varint | flag u8 (bit 0 falls)
```

Vertices 1 to `ncomp` are components, and `ncomp + 1 + n` is S3 node `n`. An arc `a -> b` exists when the search
from `a` reaches `b`: a point of a component's triangles, a gate's edge or a ledge's point, over steep ground
(strictly downhill, 8.1), joins, the tile's steps and portals and, with bit 0 set, its falls. A walk from a component
stops at every other one, so a route through several components takes an arc per component. No arc leaves a ledge,
enters a landing or returns to its start, and bit 0 is set only on an arc no walk without falls makes. The walking
arcs between components form a DAG.

Every arc is a walk the runtime's search takes, so a router prunes a target no arc reaches. An arc between two nodes
must also be an edge of the gate graph's cost search (4.4), with no falls for a walking arc and with them for a
falls arc: the two are one search, so a node arc the cost search does not walk is a bake error
(`mesh_units.check_node_arcs`). A walk from a component that crosses a node also makes the component's own arc past
it, so the router loses no walk. A router's closure over the arcs therefore passes through components only, never
through a node. A walk between two components of one tile that no arcs join leaves the tile, so the router plans it
over the gate graph like a walk between tiles.

### 4.6 Far copy

A route that only crosses a tile reads its gate rows, nodes, edges, incoming list and the records of its ledge nodes
(`Routing/MeshWalk.lua`); the arcs need S1's components, so they serve the end tiles alone. The far copy
(`mesh_sections.far_blob`) is a blob of exactly that, with flags bit 1 set and the full blob's coding:

```
S0 0 | 0 | 0 | ngates | nledges | nincoming | nnodes | nedges | 0 | 0 | 0
S1 empty
S2 the gate rows (4.3), no portals
S3 columns inc_tile .. edge_flag (4.4), then ledge_flags, ledge_at, ledge_far
```

The graph columns are the full blob's bytes, so a route over far copies takes the same edges at the same costs as one
over the full tiles. `nledges` counts the ledge nodes; for each, in node order, `ledge_flags` holds its link row's
flags byte, `ledge_at` its ledge point `x y` (varints, lattice steps from the tile's vertex (0, 0)), which a full tile
derives from S1, and `ledge_far` its `height` and `cost` as the `far` column holds them. A ledge node's ref stays the
record's index, which other tiles' incoming entries name. `MeshTile.GetFar` reads a far copy; its tile id is the full
tile's, so a corridor reads the end tiles in full and every tile between from its far copy.

### 4.7 Finished blob

The encoder writes each blob whole; the pack (`tools/baker/mesh_finish.py`) rewrites it from the blob and its far copy
alone, so tiles already encoded take it without their cost search, and the runtime decodes the same tables from either.
The pack empties S3's graph columns, `inc_tile` .. `edge_flag` (4.4), and sets flags bit 2: their lengths stay in the
column table as 0, and `MeshTile.Graph` reads the columns from the far copy (4.6), which holds the same bytes, through
`MeshTile.GraphSource`. It refuses a far copy whose coding, incoming, node or edge counts or graph columns differ from
the blob's.

S2's gate rows are the far copy's S2, so the pack cuts them, leaving S2 the portals alone, and sets flags bit 4;
`MeshTile.Gates` takes the far copy's decoded rows (`MeshTile.FarGates`). It refuses a far copy whose gate rows are not
the blob's.

It also appends the swept bits to S1 and sets flags bit 3: a bit a vertex for its corner flag, then a bit a vertex for
the shore, each `ceil(nv / 8)` bytes, least significant bit first. They are what `MeshTile.Geometry`'s sweep finds,
computed once by that code (`tools/baker/mesh_corners.lua`), so the runtime reads them in place of the sweep.

After them it appends the terrain runs, sets flags bit 5 and adds their byte length to S0 as a twelfth count. They list
the ground and steep floors that overlap another floor of the tile in plan, over an area, and lie on the client's
terrain: each corner and the centroid within the stored height's bound `E` (2.2) of the raw terrain face under it. The
overlap is found by the runtime's own code (`mesh_corners.lua`); the terrain is the raw tile's terrain faces
(`mesh_finish.Terrain`). Coding: a varint run count, then per run a varint gap from the previous run's end (from
triangle 0 for the first) and a varint length less one. `MeshTile.IsTerrain` reads them, and a floor not listed is not
terrain: `Path.Ground` tells a stop above or below ground level only where a floor off the terrain overlaps one on it,
and those are the listed floors. A decoder cuts the swept bits and the terrain runs off S1 before reading it as 4.1 and
4.2 describe.

## 5. Integer coding

- varint: 7 bits per byte, high bit continues, little endian, any width. zigzag stores a signed `n` as the varint
  `2n` when `n >= 0` and `-2n - 1` otherwise.
- `coding` 0 is plain varints and bytes as above; `coding` 1 is defined by `mesh_sections.encode_s1` for S1 (range
  coded, 4.2) and in S3 range codes the record columns and stores edge costs as runs of increments over their bound
  (4.4), with S0 and S2 as in coding 0. Decoders refuse a coding they do not know.
- Lua: integers only (exact up to 2^53). Reads use `string.byte`, the WoW `bit` library and the native decompressor.
  No `string.unpack`.

## 6. Decode and heap

A decoded tile holds its arrays resident. C2 measured 1,601 KB for a 42,184 triangle tile with 16-bit index
arrays, about 38 bytes per triangle. The measured crop tiles hold 103k and 159k triangles after simplification
(2.1): 3.9 and 6.1 MB at that rate, and about 4.5 to 8 MB once the vertex, adjacency and bucket arrays are wide
enough for indices of 2^16 and more (two more bytes per index, about six indices per triangle). Denser tiles are
unmeasured and larger. This is an estimate from those counts, not a measurement: the decoder's owner measures the
heap per simplified tile and sets the cache size from it.

Decode runs in a coroutine with checkpoints between chunks of work. Native inflation runs in one call. The target
is a worst frame of 3 ms and a Lua heap below 50 MB. The tile cache evicts its least recently used entries. The
compressed terrain strings also occupy Lua heap for the lifetime of the addon.

## 7. Producer notes

`surface_gen.build_tile(raw_dir, map_id, (row, col))` yields a `TileMesh`: verts, tris (CCW), `cls`, `piece`, `poly`, `terrain`,
`adj`, `joins`, `gates`, `falls`, and `stats`. `match_gates(meshes)` fills gate peers; `surface_falls.attach(mesh,
path)` sets `falls` from the falls stage's output.

### 7.1 The raw surface, in order

1. Weld the floor faces onto the lattice (2).
2. `mesh_in.simplify` with the bounds of 2.1. With a bound of 0 it removes exactly the coplanar vertices, so it is
   also the coplanar merge for liquid.
3. Derive adjacency, joins, pieces and gates.

Only floor faces enter the surface. A face steeper than the steep limit is wall wherever it lies, also a riser
joining two floors within one step, by the same slope test as every face: no player stands on it. The walk crosses
such a riser by a join (4.3) where the two floors' open edges lie on one lattice line, else only by a step (4.4).

## 8. Known limitations

### 8.1 A level step on steep ground

A move `d` (in plan) across a steep triangle is walkable only when `n . d > 0`, `n` being the horizontal part of the
triangle's normal, which points downhill (`Mesh.Downhill`): steep ground is walked strictly downhill, and a level step
along its contour (`n . d = 0`) is refused. `Mesh.Descends` in `Routing/Mesh.lua` is the runtime's one definition; the search, its
sight test and `Routing/MeshSight.lua` call it. The bake's gate graph costs come from the same search ported line for
line (`tools/baker/mesh_flood.cpp`, with its own copy of the rule; `tools/mesh_flood_test.py` holds the two equal). The bake's pruning (`tools/baker/mesh_prune.py`) walks steep ground by the same rule:
a steep triangle is reached only strictly below the height it was entered at; the reach arcs (4.5) come from the
search itself. No authoritative public source was found for what the client does with a level step on ground from 50
to 61.6 degrees, so the stricter side is chosen: the mesh never offers a walk the client might refuse.

The search turns into and out of steep ground only at turn points on the edges between them (`shore` in
`Routing/Mesh.lua`), so no search cone walks steep ground: a point on steep ground is always a root, and a cone that
reaches an edge into or out of steep ground, or onto ground of another rate, stops there and roots its turn points.
On edge `k` of the polygon `P` it enters, measured from `P`'s corner `k`, they are:

- each end of the edge where the cone's interval reaches it, keyed by its mesh vertex, so every root there, a turn
  point, a corner or a steep vertex, is one root;
- otherwise that end of the interval, keyed by its edge and its place on a grid 16 times finer than the one below;
- a grid of points `i * gap`, `gap` 30 steps (2 yd) doubled until the edge holds at most 32 gaps, over the interval,
  short of the edge's far end, keyed by its edge and `i`.

No turn point depends on the goal, so a walk to one goal and the bake's searches from one start turn at the same points.

A turn point out of steep ground is rooted only where the straight walk to it from the steep root falls strictly. The
search also roots each steep vertex a root sees, and a mesh corner turned round roots the steep vertices it sees past
its parent. The bake's searches (`tools/baker/mesh_flood.cpp`) turn at the same points. The contract, held by
`tests/mesh_steep_spec.lua` against a reference walker over the same points: every walk keeps the steep rule, the
search finds a walk whenever the sampled-turn model (corners, steep vertices and the grid points as the only turns
into or out of steep ground) has one, and no longer than the model's. The search is exact to that model, not to the
continuous shortest walk: where the shortest walk turns between two grid points and the nearer one keeps the rule,
the length lost there is at most one gap, so a walk is at most one gap per turn longer than the shortest. A walk
straight down a uniform slope turns where it enters and leaves the steep ground and is that much over the straight
line (`tests/mesh_search_spec.lua`).

A consequence of the strict rule is that a steep strip whose downhill direction runs across the way is never crossed,
however narrow. In the crop fixture (rows 52 to 55, columns 31 to 35), a walk from tile 54_33 to 53_33 drops 14 yd in 54_32 and
lands beside a strip of two steep triangles 4 steps (0.27 yd) wide; crossing it needs a level step, so the mesh has no
walk for that pair.

Switch to baked descent edges (the bake walking each such strip and storing the crossing as an edge) when more than 2
percent of the reported walks (`tests/fixtures/mesh_repros.lua`) fail this way, or when any pair from an issue or
any pair with an end in tile 54_33 does.

### 8.2 Water under a low ceiling

The mesh holds a liquid as its surface, a floor the swimming player stands on. Where a ceiling lies over the water lower
than the collision height (2.031 yd), no player fits standing there, so the body rule removes that water and the mesh
holds no surface for it, though the client lets a player swim in the water below. An end under such water has no
liquid over it to swim up to (`MeshTile.Locate`), and attaches to the surface nearest it, which may be other water or
ground some way off. In tile 53_34, a WMO interior's water at 3.05 yd around (-11200.4, -1548.6) lies under the WMO's
own faces 1.72 and 1.91 yd above it, and an end 48.5 yd under that water attaches to a pool 23 yd away in plan. The
client gives no player height, so a live start there has no height either: it takes the floor its height band holds,
or the nearest in the plane.

### 8.3 Ends the prune drops

The client slides a player standing on ground steeper than the steep limit down it. The mesh holds no slide: ground
past the steep limit is not stored, and a region whose only way out is such a face keeps no route out.

The prune drops a triangle that no seed reaches and that reaches no target. An end on such a triangle stands in a
region whose every open edge is one of these, each the stage's outcome for that edge (4.4):

- walled: the build's body test blocks the point past the edge.
- past FALL_SAFE: only a drop of FALL_SAFE or more lies below.
- slide: nothing within reach below, or only ground past the steep limit (no slide is stored).
- above a steep entry: a step or fall the stage writes, off a steep triangle the region enters no higher than the
  ledge, which 8.1's strictly downhill rule never takes.

Of the crop fixture's 613 Step 0 and repro ends, 48 have no triangle on the unpruned surface and 55 more are dropped by
the prune. Every one of the 55 shows at least one cause, and per tile an end counts once in each cause its region's
open edges show:

| tile | dropped | walled | past FALL_SAFE | slide | above a steep entry |
|---|---|---|---|---|---|
| 53_32 | 2 | 1 | 1 | 1 | 0 |
| 53_33 | 2 | 2 | 1 | 1 | 0 |
| 53_34 | 23 | 21 | 14 | 23 | 9 |
| 54_32 | 5 | 3 | 2 | 3 | 0 |
| 54_33 | 1 | 1 | 1 | 1 | 0 |
| 54_34 | 22 | 20 | 10 | 21 | 6 |
| total | 55 | 48 | 29 | 50 | 15 |

None of the untaken steps and falls in these regions starts on a level triangle: a triangle's class follows its
stored corners (4.2), so the mesh holds no level steep triangle, and the two ends a level steep triangle cut off are
kept (54_33 long-35:b, which a walk across the crop routes, and 54_34 seam-x-15:a).

### 8.4 Liquid floor heights

Water and ocean floors have no slope limit: the client stores a liquid's height freely at each vertex (a map liquid's
height grid, a WMO liquid's vertices), so a liquid face's gradient `|g|` has no class-wide value. The weld's vertex
bound `h + |g| r` (2.2) holds on every liquid face for its own `|g|`, but no class-wide height bound follows from it,
so `E` and what follows from it (floor order, the 2.0 yd step test, the attach decision) are not derived on liquid
floors. One bound holds for any gradient: a liquid vertex is within `sqrt(h^2 + r^2)` = 0.254 yd of its own face's
plane measured square to it (Cauchy-Schwarz on `(h + |g| r) / sqrt(1 + g^2)`). On the crop tiles, the 421,095 map
liquid corners are within 0.2714 yd of their own plane vertically (`|g|` up to 1.2235) and the 75,429 WMO liquid
corners within 0.2309 yd (every WMO liquid face there is level), both under the 0.306 yd vertex bound of ground, so
there `E`'s consequences hold by measurement, not by derivation.

## 9. Long-range layer

`Data/MeshCoarse.lua` holds, per map, a layer over the gate graph (4.4) that prices a walk between places too far
apart to search tile by tile. `tools/bake_mesh_coarse.lua` bakes it from a pack. `tools/baker/mesh_coarse.py` indexes
the baked layer into separate zlib streams and can convert an older generated layer without rebaking the terrain.
`Routing/MeshCoarse.lua` searches it for a batch target in a square that does not touch the batch's own square.
A fixed place uses its baked entrance costs. Any other point uses walks searched in its square's tiles.

The baker labels connected entrances across the whole map, including crossings between squares. The header stores those labels. A search inflates only the square and direction it needs and reads its entrance row directly from the
stream. Each used map caches up to 2 MiB of inflated row payloads across both directions, including escaped weights.
Streams above the cache budget are used by the current search without adding them to the cache.
Backward rows store the original directional cost codes and order the source entrances by index.

A square is an ADT: 4 x 4 tiles, keyed `srow * 64 + scol`. Its border nodes are the gate-graph nodes with a way into
another square, or that another square's way lands on. They are grouped by their tile, the square they lead to and
mutual reach, and each group's first node is its entrance: a group spanning a whole seam would send every crossing
through one node, a detour of hundreds of yards on a long seam. A border node's walk from and to its entrance is charged on the
seam crossings, so every way through the layer is a real walk and its cost bounds the exact cost from above, up to the
cost coding below. An inner way from entrance a to entrance b is kept unless a walk through another entrance costs
no more than one code step over it: the codes cannot tell the two apart, and the two ways through it price the walk.

Costs are a swimmer's with falls, the batch search's terms. A hazard profile charges each way by the mean factor on
the straight line between its ends, as the planner charges any walk baked without hazards.

### 9.1 Indexed streams

The map entry holds a header stream and a table keyed by square. The header and each directional square stream
are separate zlib strings. All integers are little-endian. A varint is 7 bits per byte, low first.

The header contains the following fields.

1. The format marker `C3`.
2. `u16` square count, then per square `u16` key and `u16` entrance count.
3. The entrances as three `u16` columns: tile node (the tile's place in its square `(row % 4) * 4 + col % 4`,
   times 4096, plus the node), x and y (units of 8 steps from the square's low corner, plus 64). Each column is
   every entrance's low byte, then every high byte.
4. A one-byte label width, then one component label of that width per entrance. Equal labels identify entrances connected by
   walking edges or crossings when direction is ignored.
5. The crossings: varint count, then three columns, each after its varint length in bytes: the step in entrance from
   (varint), entrance to against from (zigzag varint) and the cost code.
6. The places: varint count, then per place a `u8` key length and the key, its point as two varints (tenths of a yard
   plus 1,000,000), its `u16` square, and per entrance of that square a varint cost to and one from it. Costs are in
   quarter yards plus one, with zero for no walk.
7. Optional fixed-point identities to the end of the header. Each has a `u8` key length, key, `u8` identity length
   and exact unbanded `map:x:y:z` text. The runtime uses a place's precomputed costs only when the point matches its
   baked identity. A legacy layer without identities still supports dynamically placed endpoints.

A square with inner ways has two streams, forward followed by backward. Each starts with the entrance rows'
`u32` edge offsets (indexed from 0), followed by the total edge count. Each edge then stores its target as a
`u16` entrance index within the square (indexed from 0) and a `u8` cost code. The stream ends with one pair of
`u32` values per edge with code 255, storing its edge offset and its exact cost in quarter yards.

A cost code q is the straight line between the two entrances (no shorter than a yard) times `(1 + 1/32)^(q - 1)`,
rounded to the nearest code, so a coded cost is within 1.6% of the baked one. For a crossing, code 255 is followed
by the cost as a varint in quarter yards. A map with no entrances has no entry.

To convert a copy of the previous generated layer and leave the baked terrain and fixed walks in place:

```sh
python3 tools/baker/mesh_coarse.py --legacy path/to/old/MeshCoarse.lua Data/MeshCoarse.lua
```
