// A compiled surface as the stages after the build read it (tools/baker/surface_build.py read_surface): the falls
// stage (surface_falls.cpp) and the portal stage (mesh_portals.cpp). Include after surface_build_geometry.h,
// surface_build_weld.h and surface_build_mesh.h.

#include "surface_build_provenance.h"

// A plan point in lattice steps from the tile's own origin, so every point of the tile and its neighbours is exact
struct L2 {
    i64 x, y;
};

// Which side of the line a to b point p lies on, exactly: positive on the left
static i64 side(const L2 &a, const L2 &b, const L2 &p) { return (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x); }

// A compiled surface (tools/baker/surface_build.py read_surface), the parts the later stages need
struct Surf {
    int r, c;
    i64 z_base;
    vector<V3> verts;
    vector<ITri> tris;
    vector<int> cls, source;
    vector<vector<int>> provenance;
    vector<std::array<int, 3>> adj;
    std::set<std::pair<int, int>> joined;  // (triangle, edge) of every join's two edges
    vector<std::pair<int, int>> joins;      // the two triangles of every join

    P3 world(int v) const {
        const V3 &p = verts[v];
        return {tile_origin_x(r) + (double)(p.x - XY_BIAS) / XY_STEPS,
                tile_origin_x(c) + (double)(p.y - XY_BIAS) / XY_STEPS,
                (double)z_base / Z_BASE_STEPS + (double)p.z / Z_STEPS};
    }
    // a corner in lattice steps from the origin of the tile dr rows and dc columns from this one (a row down is
    // TILE_STEPS lower in x, as tile_origin_x falls by TILE)
    L2 lattice(int v, int dr, int dc) const {
        return {verts[v].x - XY_BIAS + dr * TILE_STEPS, verts[v].y - XY_BIAS + dc * TILE_STEPS};
    }
};

static bool read_surf(const std::string &dir, int map_id, int r, int c, Surf &s, bool with_provenance = false) {
    char name[64];
    std::snprintf(name, sizeof name, "/%d/%02d_%02d.surf", map_id, r, c);
    std::ifstream in(dir + name, std::ios::binary);
    if (!in) return false;
    std::string data((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    size_t at = 0;
    auto i32 = [&]() {
        if (at > data.size() || data.size() - at < 4) throw std::runtime_error(dir + name + " is truncated");
        int32_t v;
        std::memcpy(&v, data.data() + at, 4);
        at += 4;
        return v;
    };
    if (data.compare(0, 4, "SURF") != 0) throw std::runtime_error(dir + name + " is not a surface build");
    at = 4;
    if (i32() != SURFACE_VERSION) throw std::runtime_error(dir + name + " needs a current surface build");
    std::memcpy(&s.z_base, data.data() + at, 8);
    at += 8;
    for (int n = i32(); n > 0; n--) at += i32() + 12;  // statistics: a key, its float flag and its 8 byte value
    s.r = r, s.c = c;
    s.verts.resize(i32());
    for (auto &v : s.verts) v.x = i32(), v.y = i32(), v.z = i32();
    int ntris = i32();
    s.tris.resize(ntris), s.cls.resize(ntris), s.adj.resize(ntris), s.source.resize(ntris);
    for (int t = 0; t < ntris; t++) {
        for (int k = 0; k < 3; k++) s.tris[t][k] = i32();
        s.cls[t] = i32();
        s.source[t] = i32();
        at += 4;  // piece
        for (int k = 0; k < 3; k++) s.adj[t][k] = i32();
    }
    int provenance_bytes = i32();
    if (provenance_bytes < 0 || at + provenance_bytes > data.size())
        throw std::runtime_error(dir + name + " has truncated provenance");
    if (with_provenance) s.provenance = decode_provenance(data, at, at + provenance_bytes, ntris);
    at += provenance_bytes;
    for (int n = i32(); n > 0; n--) {
        int t = i32(), e = i32(), u = i32(), f = i32();
        at += 4 * 4;  // the overlap's ends
        s.joined.insert({t, e}), s.joined.insert({u, f});
        s.joins.push_back({t, u});
    }
    return true;  // the gates follow; the falls do not use them
}

// Is the only way off steep triangle t over its edge e uphill: the edge's outward normal points exactly against the
// plane's downhill direction (Mesh.Downhill, in stored steps). Any other edge is left by some move with a positive
// part outward and a positive part downhill, which Mesh.Descends allows.
static bool uphill_only(const Surf &s, int t, int e) {
    const V3 &a = s.verts[s.tris[t][0]], &b = s.verts[s.tris[t][1]], &c = s.verts[s.tris[t][2]];
    i128 nx = (i128)(b.y - a.y) * (c.z - a.z) - (i128)(b.z - a.z) * (c.y - a.y);
    i128 ny = (i128)(b.z - a.z) * (c.x - a.x) - (i128)(b.x - a.x) * (c.z - a.z);
    const V3 &u = s.verts[s.tris[t][e]], &v = s.verts[s.tris[t][(e + 1) % 3]];
    i128 ox = v.y - u.y, oy = -(i128)(v.x - u.x);  // right of u to v: outward on a counter-clockwise triangle
    return ox * ny - oy * nx == 0 && ox * nx + oy * ny < 0;
}
