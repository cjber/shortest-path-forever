// Exercises the patched ledge-drop helper (TileBuilder.cpp SPF-DROP block) on solid and compact heightfields.
#include "TerrainBuilder.h"
#include <Recast.h>
#include <algorithm>
#include <cfloat>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <deque>
#include <memory>
#include <vector>
using MMAP::MeshData;
using MMAP::WmoLiquidRange;
namespace {
#include "drops.inc"
}
static int fails = 0;

// A compact heightfield of open spans: each walkable span is a floor plus the player's clearance above it, as
// rcBuildCompactHeightfield makes them. Only the original solid field retains a wall without walkable area.
struct Field
{
  std::vector<rcCompactCell> cells;
  std::vector<rcCompactSpan> spans;
  std::vector<unsigned char> areas;
  rcCompactHeightfield chf;
  rcContext context;
  rcHeightfield solid;

  Field(int width, int height) {
    std::memset(&chf, 0, sizeof chf);
    cells.assign(width * height, rcCompactCell{});
    chf.width = width;
    chf.height = height;
    chf.walkableClimb = 4;
    chf.walkableHeight = 3;
    chf.cs = 0.53333336f;
    chf.ch = 0.5f;
    chf.bmin[0] = chf.bmin[1] = chf.bmin[2] = 0;
    chf.bmax[0] = width * chf.cs;
    chf.bmax[1] = 200;
    chf.bmax[2] = height * chf.cs;
    chf.cells = cells.data();
    rcCreateHeightfield(&context, solid, width, height, chf.bmin, chf.bmax, chf.cs, chf.ch);
  }

  // the vectors own the storage; the field must not free them through Recast's destructor
  ~Field() {
    chf.cells = nullptr;
    chf.spans = nullptr;
    chf.areas = nullptr;
  }

  void add(int x, int z, float bottom, float top, unsigned char area) {
    rcCompactSpan span{};
    span.y = (unsigned short)std::lround(bottom / chf.ch);
    span.h = (unsigned char)std::min(0xffL, std::lround((top - bottom) / chf.ch)); // compaction clamps as well
    for (int dir = 0; dir < 4; ++dir)
      rcSetCon(span, dir, RC_NOT_CONNECTED);
    rcCompactCell &cell = cells[x + z * chf.width];
    cell.index = cell.count ? cell.index : (unsigned int)spans.size();
    cell.count += 1;
    rcAddSpan(&context, solid, x, z, span.y - 1, span.y, area, 0);
    spans.push_back(span);
    areas.push_back(area);
  }

  // An exposed floor has no solid ceiling. Compaction caps its vertical clearance at 255 voxels.
  void surface(int x, int z, float height, unsigned char area = NAV_AREA_GROUND) {
    add(x, z, height, height + 255 * chf.ch, area);
  }

  // a floor whose free space rises to `ceiling`, the underside of the next solid up (a roof, or a liquid's voxels)
  void floor(int x, int z, float height, float ceiling, unsigned char area = NAV_AREA_GROUND) {
    add(x, z, height, ceiling, area);
  }

  void wall(int x, int z, float bottom, float top) {
    rcAddSpan(&context, solid, x, z, std::lround(bottom / chf.ch), std::lround(top / chf.ch), RC_NULL_AREA, 0);
  }

  // join the floors of two neighbouring columns when their surfaces are within the climb, as compaction does
  void link(int x, int z, int dx, int dz) {
    int nx = x + dx, nz = z + dz;
    if (nx < 0 || nz < 0 || nx >= chf.width || nz >= chf.height)
      return;
    rcCompactCell const &a = cells[x + z * chf.width], &b = cells[nx + nz * chf.width];
    int dir = dx > 0 ? 1 : dx < 0 ? 0 : dz > 0 ? 3 : 2;
    int other = dx > 0 ? 0 : dx < 0 ? 1 : dz > 0 ? 2 : 3;
    for (int i = a.index; i < a.index + a.count; ++i) {
      if (areas[i] == RC_NULL_AREA)
        continue;
      float const floorA = chf.bmin[1] + spans[i].y * chf.ch;
      for (int j = b.index; j < b.index + b.count; ++j) {
        if (areas[j] == RC_NULL_AREA)
          continue;
        float const floorB = chf.bmin[1] + spans[j].y * chf.ch;
        if (std::fabs(floorA - floorB) > chf.walkableClimb * chf.ch)
          continue;
        rcSetCon(spans[i], dir, 0); // a neighbour exists; the builder only asks whether one does
        rcSetCon(spans[j], other, 0);
      }
    }
  }

  void linkAll() {
    for (int z = 0; z < chf.height; ++z)
      for (int x = 0; x < chf.width; ++x) {
        link(x, z, 1, 0);
        link(x, z, 0, 1);
      }
  }

  void markBeds(MeshData const& mesh = {}) {
    rcCompactHeightfield view{};
    view = chf;
    view.cells = cells.data();
    view.spans = spans.data();
    view.areas = areas.data();
    if (!MarkGroundUnderLiquid(context, view, solid, mesh))
      ++fails;
    view.cells = nullptr;
    view.spans = nullptr;
    view.areas = nullptr;
  }

  std::vector<LedgeDrop> drops(float tileMaxX = 1e30f, float tileMaxZ = 1e30f) {
    // the helper reads the field through its pointers; clear them before the view is destroyed
    rcCompactHeightfield view{};
    view = chf;
    view.cells = cells.data();
    view.spans = spans.data();
    view.areas = areas.data();
    view.spanCount = (int)spans.size();
    float const min[3] = { chf.bmin[0], chf.bmin[1], chf.bmin[2] };
    float const max[3] = { tileMaxX, chf.bmax[1], tileMaxZ };
    std::vector<LedgeDrop> found = CollectLedgeDrops(solid, view, min, max);
    view.cells = nullptr;
    view.spans = nullptr;
    view.areas = nullptr;
    return found;
  }
};

// A plateau at 20 yards over a landing `gap` columns out, with an optional wall in between.
static std::unique_ptr<Field> ledge(float fall, bool wall, int gap = 3) {
  auto f = std::make_unique<Field>(16, 6);
  for (int z = 0; z < 6; ++z)
    for (int x = 0; x < 6; ++x)
      f->surface(x, z, 20);
  if (wall)
    for (int z = 0; z < 6; ++z)
      f->wall(7, z, 0, 30);
  for (int z = 0; z < 6; ++z)
    for (int x = 5 + gap; x < 16; ++x)
      f->surface(x, z, 20 - fall);
  f->linkAll();
  return f;
}

static void expect(char const *name, bool got, bool want) {
  printf("%-56s %s (got %d want %d)\n", name, got == want ? "PASS" : "FAIL", got,
         want);
  fails += got != want;
}

int main() {
  // Build the compact spans from solid voxels as the producer does. A ceiling with no
  // walkable area must still stop a fall, including one whose underside meets the launch height.
  for (unsigned short roof : {0, 39, 40, 41, 43}) {
    rcContext context;
    rcHeightfield solid;
    float const lo[3] = {0, 0, 0}, hi[3] = {2, 100, 1};
    if (!rcCreateHeightfield(&context, solid, 2, 1, lo, hi, 1, 0.5f))
      return 1;
    rcAddSpan(&context, solid, 0, 0, 39, 40, NAV_AREA_GROUND, 0);
    rcAddSpan(&context, solid, 1, 0, 19, 20, NAV_AREA_GROUND, 0);
    if (roof)
      rcAddSpan(&context, solid, 1, 0, roof, roof+1, RC_NULL_AREA, 0);
    rcCompactHeightfield compact;
    if (!rcBuildCompactHeightfield(&context, 3, 2, solid, compact))
      return 1;
    auto witnessed = CollectLedgeDrops(solid, compact, lo, hi);
    expect("landing tested against the original solid ceiling", !witnessed.empty(), roof == 0 || roof >= 43);
  }
  // The player moves at launch height until the landing column. A wall still occupies
  // its solid voxels after compaction omits it; an eroded shelf keeps only free air above it.
  for (unsigned char obstacle : {0, 1, 2}) {
    rcContext context;
    rcHeightfield solid;
    float const lo[3] = {0, 0, 0}, hi[3] = {3, 100, 1};
    if (!rcCreateHeightfield(&context, solid, 3, 1, lo, hi, 1, 0.5f))
      return 1;
    rcAddSpan(&context, solid, 0, 0, 39, 40, NAV_AREA_GROUND, 0);
    rcAddSpan(&context, solid, 2, 0, 19, 20, NAV_AREA_GROUND, 0);
    if (obstacle == 1)
      rcAddSpan(&context, solid, 1, 0, 38, 42, RC_NULL_AREA, 0);
    if (obstacle == 2)
      rcAddSpan(&context, solid, 1, 0, 24, 25, NAV_AREA_GROUND, 0);
    rcCompactHeightfield compact;
    if (!rcBuildCompactHeightfield(&context, 3, 4, solid, compact))
      return 1;
    if (obstacle == 2)
      compact.areas[compact.cells[1].index] = RC_NULL_AREA;
    auto witnessed = CollectLedgeDrops(solid, compact, lo, hi);
    expect(obstacle == 1 ? "horizontal departure intersects original wall" :
           obstacle == 2 ? "horizontal departure clears an eroded shelf below" :
                           "horizontal departure clears open space",
           !witnessed.empty(), obstacle != 1);
  }
  auto clear = ledge(10, false);
  std::vector<LedgeDrop> drops = clear->drops();
  expect("a clear ledge yields a drop", !drops.empty(), true);
  bool spaced = drops.size() <= 3;
  for (std::size_t a = 0; a < drops.size(); ++a)
    for (std::size_t b = a + 1; b < drops.size(); ++b)
      spaced = spaced && (std::fabs(drops[a].from[0] - drops[b].from[0]) > 1.0f ||
                          std::fabs(drops[a].from[2] - drops[b].from[2]) > 1.0f);
  expect("one connection per ledge run, not per voxel", spaced, true);
  if (!drops.empty()) {
    expect("the drop starts on the ledge's surface", std::fabs(drops[0].from[1] - 20) < 0.01f,
           true);
    expect("the drop lands on the lower surface",
           std::fabs(drops[0].to[1] - 10) < 0.01f, true);
    expect("the drop falls downhill", drops[0].to[1] < drops[0].from[1], true);
  }

  // a roof over a floor, each above its own landing: the roof's drop must not hide the floor's ledge beneath it
  Field stacked(16, 6);
  for (int z = 0; z < 6; ++z) {
    for (int x = 0; x < 6; ++x) {
      stacked.floor(x, z, 8, 18.5f);
      stacked.surface(x, z, 20);
    }
    for (int x = 8; x < 16; ++x) {
      stacked.floor(x, z, 0, 11.5f);
      stacked.surface(x, z, 12);
    }
  }
  stacked.linkAll();
  bool roofDrop = false, floorDrop = false;
  for (LedgeDrop const &drop : stacked.drops()) {
    roofDrop = roofDrop || std::fabs(drop.from[1] - 20) < 0.01f;
    floorDrop = floorDrop || std::fabs(drop.from[1] - 8) < 0.01f;
  }
  expect("a roof's ledge drops", roofDrop, true);
  expect("the floor's ledge under it drops too", floorDrop, true);

  expect("a wall between ledge and landing yields none", ledge(10, true)->drops().empty(),
         true);
  expect("a fall over 14.57 yards yields none", ledge(16, false)->drops().empty(), true);
  // four columns out is 2.13 yards: 2.5 yards down is a 50 degree face the player walks, 3.5 is a drop
  expect("a face gentler than 50 degrees is walked, not dropped",
         ledge(2.5f, false, 4)->drops().empty(), true);
  expect("a face steeper than 50 degrees is a drop",
         ledge(3.5f, false, 4)->drops().empty(), false);

  // a landing just across the tile boundary: Detour keeps the connection by its start tile, and the heightfield's
  // border cells still hold the landing
  auto crossing = ledge(10, false);
  bool found = false;
  for (LedgeDrop const &drop : crossing->drops(8 * crossing->chf.cs, 1e30f))
    found = found || (drop.from[0] < 8 * crossing->chf.cs && drop.to[0] > 8 * crossing->chf.cs);
  expect("a landing in the neighbouring tile is kept", found, true);
  // no landing at all: the same ledge but the field ends before where a landing would be
  Field edge(8, 6);
  for (int z = 0; z < 6; ++z)
    for (int x = 0; x < 6; ++x)
      edge.surface(x, z, 20);
  edge.linkAll();
  expect("a landing beyond the heightfield border yields none", edge.drops().empty(), true);

  // no ledge at all: a single walkable floor joined across every column
  Field flat(16, 6);
  for (int z = 0; z < 6; ++z)
    for (int x = 0; x < 16; ++x)
      flat.surface(x, z, 20);
  flat.linkAll();
  expect("joined ground yields none", flat.drops().empty(), true);

  // steep ground walks down by itself, so it is never the start of a drop
  Field steep(16, 6);
  for (int z = 0; z < 6; ++z)
    for (int x = 0; x < 6; ++x)
      steep.surface(x, z, 20, NAV_AREA_GROUND_STEEP);
  for (int z = 0; z < 6; ++z)
    for (int x = 8; x < 16; ++x)
      steep.surface(x, z, 10);
  steep.linkAll();
  expect("a steep face is no ledge", steep.drops().empty(), true);

  // a canal: its bed lies under the water surface, a quay stands above it in the same column; the liquid's voxels
  // are the solid just under its surface
  Field canal(2, 1);
  canal.floor(0, 0, 5, 14.5f);
  canal.floor(0, 0, 15, 19, NAV_AREA_WATER);
  canal.surface(0, 0, 20);
  canal.floor(1, 0, 6, 14.5f, NAV_AREA_GROUND_STEEP);
  canal.surface(1, 0, 15, NAV_AREA_WATER);
  canal.markBeds();
  expect("ground under water is a bed", canal.areas[0] == NAV_AREA_UNDER_LIQUID, true);
  expect("the water surface stays water", canal.areas[1] == NAV_AREA_WATER, true);
  expect("ground above the water stays ground", canal.areas[2] == NAV_AREA_GROUND, true);
  expect("steep ground under water is a bed", canal.areas[3] == NAV_AREA_UNDER_LIQUID, true);

  // Identical sheet heights need their own source extents. The first quad is ADT water. The WMO's local
  // X axis runs along Recast X after the quarter turn, and its lower Z bound excludes the deep terrain.
  Field sources(5, 1);
  sources.floor(0, 0, 5, 14.5f);
  sources.surface(0, 0, 15, NAV_AREA_WATER);
  for (int x = 1; x < 5; ++x) {
    sources.floor(x, 0, x == 2 ? 5 : 10, 14.5f);
    sources.surface(x, 0, 15, NAV_AREA_WATER);
  }
  MeshData mesh;
  auto quad = [&](int first, int end) {
    float a = first * sources.chf.cs, b = end * sources.chf.cs, width = sources.chf.cs;
    int base = int(mesh.liquidVerts.size() / 3);
    // 14.75 is in the voxel whose surface is 15, as in an actual rasterized tile.
    mesh.liquidVerts.insert(mesh.liquidVerts.end(), {a,14.75f,0, b,14.75f,0, b,14.75f,width, a,14.75f,width});
    mesh.liquidTris.insert(mesh.liquidTris.end(), {base,base+1,base+2, base,base+2,base+3});
    mesh.liquidType.insert(mesh.liquidType.end(), 2, NAV_AREA_WATER);
  };
  quad(0, 1);
  quad(1, 4);
  quad(4, 5);
  auto rotation = G3D::Matrix3::fromAxisAngle(G3D::Vector3(0,0,1), 1.57079633f);
  G3D::Vector3 origin(0,0,0);
  mesh.wmoLiquids.push_back({2, 2, G3D::AABox({0,-1,8}, {1.5f,0,20}), origin, rotation, 1});
  // This group's bounds also contain floor 2, but its active triangles cover only floor 4.
  mesh.wmoLiquids.push_back({4, 2, G3D::AABox({0,-1,0}, {3,0,20}), origin, rotation, 1});
  sources.markBeds(mesh);
  expect("ADT bed in a mixed tile", sources.areas[0] == NAV_AREA_UNDER_LIQUID, true);
  expect("bed inside the placed liquid group", sources.areas[2] == NAV_AREA_UNDER_LIQUID, true);
  expect("floor below its owner stays dry despite overlapping group bounds", sources.areas[4] == NAV_AREA_GROUND, true);
  expect("floor outside the group's rotated XY bounds stays dry", sources.areas[6] == NAV_AREA_GROUND, true);
  expect("second group's bed stays submerged", sources.areas[8] == NAV_AREA_UNDER_LIQUID, true);

  // Undercity (heights raised 100 yards, the field starts at 0): a city floor under a roof, the ruins' ground on the roof, and the ruins' water above both
  Field city(3, 1);
  city.floor(0, 0, 40, 60);
  city.floor(0, 0, 140, 147.5f);
  city.surface(0, 0, 148, NAV_AREA_WATER);
  city.floor(1, 0, 40, 60);
  city.floor(1, 0, 120, 132.5f, NAV_AREA_GROUND_STEEP); // the roof is steep, so not walkable ground on top
  city.surface(1, 0, 133, NAV_AREA_WATER);
  // a sealed floor whose roof is not walkable: the next walkable span up is the water, but a roof lies between
  city.floor(2, 0, 40, 60);
  city.surface(2, 0, 133, NAV_AREA_WATER);
  city.markBeds();
  expect("a floor under a roof under water stays ground", city.areas[0] == NAV_AREA_GROUND, true);
  expect("the ground the water reaches is a bed", city.areas[1] == NAV_AREA_UNDER_LIQUID, true);
  expect("a floor under a roofed column stays ground", city.areas[3] == NAV_AREA_GROUND, true);
  expect("steep ground the water reaches is a bed", city.areas[4] == NAV_AREA_UNDER_LIQUID, true);
  expect("a floor with an unwalkable roof under water stays ground", city.areas[6] == NAV_AREA_GROUND, true);

  // the sea floor under deep water: more free space than a span can record still reaches the surface
  Field sea(1, 1);
  sea.floor(0, 0, 10, 159);
  sea.surface(0, 0, 160, NAV_AREA_WATER);
  sea.markBeds();
  expect("a floor under deep water is a bed", sea.areas[0] == NAV_AREA_UNDER_LIQUID, true);

  // a ledge over a pool lands in the water, never on the bed below it
  Field pool(16, 6);
  for (int z = 0; z < 6; ++z) {
    for (int x = 0; x < 6; ++x)
      pool.surface(x, z, 20);
    for (int x = 6; x < 16; ++x) {
      pool.surface(x, z, 8);
      pool.surface(x, z, 14, NAV_AREA_WATER);
    }
  }
  pool.linkAll();
  pool.markBeds();
  std::vector<LedgeDrop> const into = pool.drops();
  expect("a ledge over a pool drops", !into.empty(), true);
  if (!into.empty())
    expect("the drop lands on the water surface", std::fabs(into[0].to[1] - 14) < 0.01f, true);

  printf("%s\n", fails ? "FAILED" : "ALL PASS");
  return fails != 0;
}
