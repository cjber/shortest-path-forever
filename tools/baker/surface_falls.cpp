// One tile's steps and falls from its compiled surface and its eight neighbours': tools/baker/surface_falls.py states
// the rule and reads the output. The geometry, the raw faces and the body test are surface_build.cpp's own.
//
//     surface_falls SURFDIR RAWDIR MAP ROW COL OUT     # writes OUT: the radius line, then one step or fall per line
//
// A line: its kind (step or fall), the ledge's triangle in this tile's surface, the ledge (world X Y Z), the
// landing tile less this tile (rows, columns), the landing's triangle in that tile's surface, the landing (world
// X Y Z), then that triangle's three corners as stored (x y z steps) and that tile's height base (1/256 yd).

#include <gmp.h>
#include <mpfr.h>
#include <zlib.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <map>
#include <queue>
#include <set>
#include <stdexcept>
#include <string>
#include <tuple>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

using std::vector;
typedef int64_t i64;
typedef __int128 i128;

#include "surface_build_geometry.h"
#include "surface_build_weld.h"
#include "surface_build_mesh.h"

static const double FALL_SAFE = 14.57;  // yd, mesh_in.FALL_SAFE: Player::HandleFall ignores a fall below this
static const double CELL = 4.0;         // yd, the side of a cell of the landing index: any size gives the same falls

// A plan point in lattice steps from the tile's own origin, so every point of the tile and its neighbours is exact
struct L2 {
    i64 x, y;
};

// Which side of the line a to b point p lies on, exactly: positive on the left
static i64 side(const L2 &a, const L2 &b, const L2 &p) { return (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x); }

// A compiled surface (tools/baker/surface_build.py read_surface), the parts the falls need
struct Surf {
    int r, c;
    i64 z_base;
    vector<V3> verts;
    vector<ITri> tris;
    vector<int> cls;
    vector<std::array<int, 3>> adj;
    std::set<std::pair<int, int>> joined;  // (triangle, edge) of every join's two edges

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

static bool read_surf(const std::string &dir, int map_id, int r, int c, Surf &s) {
    char name[64];
    std::snprintf(name, sizeof name, "/%d/%02d_%02d.surf", map_id, r, c);
    std::ifstream in(dir + name, std::ios::binary);
    if (!in) return false;
    std::string data((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    size_t at = 0;
    auto i32 = [&]() {
        int32_t v;
        std::memcpy(&v, data.data() + at, 4);
        at += 4;
        return v;
    };
    if (data.compare(0, 4, "SURF") != 0) throw std::runtime_error(dir + name + " is not a surface build");
    at = 4;
    if (i32() != 1) throw std::runtime_error(dir + name + " is not surface build version 1");
    std::memcpy(&s.z_base, data.data() + at, 8);
    at += 8;
    for (int n = i32(); n > 0; n--) at += i32() + 12;  // statistics: a key, its float flag and its 8 byte value
    s.r = r, s.c = c;
    s.verts.resize(i32());
    for (auto &v : s.verts) v.x = i32(), v.y = i32(), v.z = i32();
    int ntris = i32();
    s.tris.resize(ntris), s.cls.resize(ntris), s.adj.resize(ntris);
    for (int t = 0; t < ntris; t++) {
        for (int k = 0; k < 3; k++) s.tris[t][k] = i32();
        s.cls[t] = i32();
        at += 5 * 4;  // poly, piece, layer, has_above, above
        for (int k = 0; k < 3; k++) s.adj[t][k] = i32();
    }
    for (int n = i32(); n > 0; n--) {
        int t = i32(), e = i32(), u = i32(), f = i32();
        at += 4 * 4;  // the overlap's ends
        s.joined.insert({t, e}), s.joined.insert({u, f});
    }
    return true;  // the gates follow; the falls do not use them
}

// A triangle a fall may land on, in world yards
struct Landing {
    P3 a, b, c;
    int dr, dc, t;
    V3 stored[3];  // its corners as its own tile stores them
    i64 z_base;    // its tile's height base
    double x0, y0, x1, y1;  // its box in plan
    L2 la, lb, lc;          // its corners on the lattice
};

// The point of a counter-clockwise convex polygon nearest (x, y) in plan, and whether (x, y) lies in it
static P2 nearest_in_plan(const Poly3 &poly, double x, double y, bool &inside) {
    size_t n = poly.size();
    inside = true;
    for (size_t i = 0; i < n && inside; i++)
        inside = left_of({poly[i].x, poly[i].y}, {poly[(i + 1) % n].x, poly[(i + 1) % n].y}, x, y) >= 0;
    if (inside) return {x, y};
    P2 best = {poly[0].x, poly[0].y};
    double best_d = INFINITY;
    for (size_t i = 0; i < n; i++) {
        P2 u = {poly[i].x, poly[i].y}, v = {poly[(i + 1) % n].x, poly[(i + 1) % n].y};
        double ex = v.x - u.x, ey = v.y - u.y, len2 = ex * ex + ey * ey;
        double k = len2 > 0 ? std::max(0.0, std::min(1.0, ((x - u.x) * ex + (y - u.y) * ey) / len2)) : 0.0;
        P2 q = {u.x + k * ex, u.y + k * ey};
        double d = std::hypot(q.x - x, q.y - y);
        if (d < best_d) best_d = d, best = q;
    }
    return best;
}

static double height_at(const Landing &l, double x, double y) {
    Plane pl = plane(Tri{l.a, l.b, l.c});
    return pl.gx * x + pl.gy * y + pl.c;
}

struct Index {
    vector<Landing> all;
    std::unordered_map<i64, vector<int>> cells;
    vector<int> stamp;  // the query that last visited each triangle
    int query = 0;
    static i64 key(i64 i, i64 j) { return (i << 32) ^ (j & 0xffffffff); }
    void add(const Landing &l) {
        int k = (int)all.size();
        all.push_back(l);
        stamp.push_back(0);
        for (i64 i = (i64)std::floor(l.x0 / CELL); i <= (i64)std::floor(l.x1 / CELL); i++)
            for (i64 j = (i64)std::floor(l.y0 / CELL); j <= (i64)std::floor(l.y1 / CELL); j++)
                cells[key(i, j)].push_back(k);
    }
    // every triangle whose box in plan comes within reach of (x, y), once each
    template <class F>
    void near(double x, double y, double reach, F visit) {
        query++;
        for (i64 i = (i64)std::floor((x - reach) / CELL); i <= (i64)std::floor((x + reach) / CELL); i++)
            for (i64 j = (i64)std::floor((y - reach) / CELL); j <= (i64)std::floor((y + reach) / CELL); j++) {
                auto it = cells.find(key(i, j));
                if (it == cells.end()) continue;
                for (int k : it->second) {
                    const Landing &l = all[k];
                    if (stamp[k] == query || l.x0 > x + reach || l.x1 < x - reach || l.y0 > y + reach ||
                        l.y1 < y - reach)
                        continue;
                    stamp[k] = query;
                    visit(l);
                }
            }
    }
};

// Does a face stand in the body between the step and the collision height at (x, y) on the floor triangle's plane:
// surface_gen.floor_pieces' blocked rule, the point strictly inside a blocked region as the build cuts them out.
static bool body_blocked(const Faces &faces, const Tri &floor, double x, double y) {
    Plane pl = plane(floor);
    double slope = std::hypot(pl.gx, pl.gy) * REACH;
    for (int g : faces.near(Box{x, y, 0, x, y, 0}, REACH)) {
        const Box &o = faces.box[g];
        if (o.x0 > x + REACH || o.x1 < x - REACH || o.y0 > y + REACH || o.y1 < y - REACH) continue;
        if (faces.source[g] == LIQUID || faces.source[g] == WMO_LIQUID) continue;
        Poly3 face = lifted(faces.tris[g], floor);
        double lo = std::min({face[0].z, face[1].z, face[2].z}), hi = std::max({face[0].z, face[1].z, face[2].z});
        if (!(hi > STEP - slope && lo < HEIGHT + slope)) continue;
        Poly2 hole = blocked(face, pl);
        if (hole.empty()) continue;
        bool inside = true;
        for (size_t i = 0; i < hole.size() && inside; i++)
            inside = left_of(hole[i], hole[(i + 1) % hole.size()], x, y) > 0;
        if (inside) return true;
    }
    return false;
}

// The best contact of one kind past a ledge: the highest, then the nearest in plan (d, squared), then the smaller tile
// and triangle
struct Contact {
    const Landing *best = nullptr;
    P2 at = {0, 0};
    double z = -INFINITY, d = INFINITY;
    void offer(const Landing &l, P2 n, double nz, double nd) {
        if (best && std::tie(nz, d, best->dr, best->dc, best->t) <= std::tie(z, nd, l.dr, l.dc, l.t)) return;
        best = &l, at = n, z = nz, d = nd;
    }
};

// Does a walk on triangle t reach triangle u through the fan round a corner they share: across edges that hold the
// corner, in this tile's own adjacency. A step onto such a triangle adds no move.
static bool in_fan(const Surf &s, int t, int u) {
    for (int v : s.tris[t]) {
        if (s.tris[u][0] != v && s.tris[u][1] != v && s.tris[u][2] != v) continue;
        vector<int> todo = {t};
        std::set<int> seen = {t};
        while (!todo.empty()) {
            int w = todo.back();
            todo.pop_back();
            if (w == u) return true;
            for (int e = 0; e < 3; e++) {
                int n = s.adj[w][e];
                if (n < 0 || (s.tris[w][e] != v && s.tris[w][(e + 1) % 3] != v) || !seen.insert(n).second) continue;
                todo.push_back(n);
            }
        }
    }
    return false;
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

int main(int argc, char **argv) {
    if (argc != 7) {
        std::fprintf(stderr, "usage: surface_falls SURFDIR RAWDIR MAP ROW COL OUT\n");
        return 2;
    }
    init_constants();
    EXACT = new Exact();
    std::string surf_dir = argv[1], raw_dir = argv[2];
    int map_id = std::atoi(argv[3]), r = std::atoi(argv[4]), c = std::atoi(argv[5]);
    // How far in plan a falling body lands from the ledge: a wall under the ledge pushes the body off it by at most
    // the body polygon's corner radius (the build cuts a floor that far from a wall), and the two surfaces' ends are
    // each rounded onto the lattice by up to half a step on both axes.
    const double radius = REACH + std::sqrt(2.0) / XY_STEPS;

    Surf own;
    if (!read_surf(surf_dir, map_id, r, c, own)) throw std::runtime_error("no surface for the tile");
    double ox = tile_origin_x(r), oy = tile_origin_x(c);
    Index index;
    for (int dr : {0, -1, 1})
        for (int dc : {0, -1, 1}) {
            Surf other;
            const Surf *s = &own;
            if (dr || dc) {
                if (!read_surf(surf_dir, map_id, r + dr, c + dc, other)) continue;
                s = &other;
            }
            for (int t = 0; t < (int)s->tris.size(); t++) {
                const ITri &tri = s->tris[t];
                Landing l = {s->world(tri[0]), s->world(tri[1]), s->world(tri[2]), dr, dc, t,
                             {s->verts[tri[0]], s->verts[tri[1]], s->verts[tri[2]]}, s->z_base};
                l.la = s->lattice(tri[0], -dr, -dc), l.lb = s->lattice(tri[1], -dr, -dc);
                l.lc = s->lattice(tri[2], -dr, -dc);
                l.x0 = std::min({l.a.x, l.b.x, l.c.x}), l.x1 = std::max({l.a.x, l.b.x, l.c.x});
                l.y0 = std::min({l.a.y, l.b.y, l.c.y}), l.y1 = std::max({l.a.y, l.b.y, l.c.y});
                // a ledge is within the tile's border tolerance of it, and lands within the radius of its ledge
                double margin = radius + (double)BORDER_TOLERANCE / XY_STEPS;
                if (l.x1 < ox - margin || l.x0 > ox + TILE + margin || l.y1 < oy - margin ||
                    l.y0 > oy + TILE + margin)
                    continue;
                index.add(l);
            }
        }
    Faces faces;
    vector<int> own_faces;
    bool faces_loaded = false;

    std::map<std::string, i64> stats;
    for (const char *key : {"ledge_edges", "uphill", "no_step", "step_in_fan", "no_landing", "beyond_safe", "walled", "steps",
                            "steps_cross_tile", "falls", "falls_cross_tile"})
        stats[key] = 0;
    std::string out;
    char line[512];
    std::snprintf(line, sizeof line, "radius %.17g\n", radius);
    out += line;
    for (int t = 0; t < (int)own.tris.size(); t++) {
        if (own.cls[t] != GROUND && own.cls[t] != STEEP) continue;  // a liquid surface is swum off, not stepped off
        for (int e = 0; e < 3; e++) {
            if (own.adj[t][e] != OPEN || own.joined.count({t, e}) || on_line(own.verts, own.tris[t], e) >= 0)
                continue;
            stats["ledge_edges"]++;
            if (own.cls[t] == STEEP && uphill_only(own, t, e)) {
                stats["uphill"]++;
                continue;
            }
            P3 a = own.world(own.tris[t][e]), b = own.world(own.tris[t][(e + 1) % 3]);
            double mx = (a.x + b.x) / 2, my = (a.y + b.y) / 2, mz = (a.z + b.z) / 2;
            // one lattice step out, past the true edge whatever its rounding (at most half a step on each axis)
            double length = std::hypot(b.x - a.x, b.y - a.y);
            double qx = mx + (b.y - a.y) / length / XY_STEPS, qy = my - (b.x - a.x) / length / XY_STEPS;
            // the body leaves over the edge, so it meets the part of a surface strictly past the edge's line (the
            // right of a to b), cut exactly on the lattice so a surface that only touches the line meets nothing.
            // Within a step of the ledge it steps onto the surface; lower, it falls. Of each kind the highest contact
            // wins, then the nearest in plan, then the smaller tile and triangle.
            L2 la = own.lattice(own.tris[t][e], 0, 0), lb = own.lattice(own.tris[t][(e + 1) % 3], 0, 0);
            Contact step, fall;
            index.near(mx, my, radius, [&](const Landing &l) {
                const P3 corner[3] = {l.a, l.b, l.c};
                const i64 out[3] = {-side(la, lb, l.la), -side(la, lb, l.lb), -side(la, lb, l.lc)};
                if (out[0] <= 0 && out[1] <= 0 && out[2] <= 0) return;
                Poly3 past;
                for (int k = 0; k < 3; k++) {
                    int j = (k + 1) % 3;
                    if (out[k] >= 0) past.push_back(corner[k]);
                    if ((out[k] > 0 && out[j] < 0) || (out[k] < 0 && out[j] > 0))
                        past.push_back(lerp(corner[k], corner[j], (double)out[k] / (double)(out[k] - out[j])));
                }
                bool inside;
                P2 n = nearest_in_plan(past, mx, my, inside);
                if (std::hypot(n.x - mx, n.y - my) > radius) return;
                double z = height_at(l, n.x, n.y);
                if (z > mz + STEP_UP) return;  // a riser no step climbs
                (z >= mz - STEP_UP ? step : fall).offer(l, n, z, (n.x - mx) * (n.x - mx) + (n.y - my) * (n.y - my));
            });
            if (step.best && !step.best->dr && !step.best->dc && in_fan(own, t, step.best->t)) {
                stats["step_in_fan"]++;
                step.best = nullptr;
            } else if (!step.best)
                stats["no_step"]++;
            if (!fall.best) stats["no_landing"]++;
            if (fall.best && mz - fall.z >= FALL_SAFE) {
                stats["beyond_safe"]++;
                fall.best = nullptr;
            }
            if (!step.best && !fall.best) continue;
            if (!faces_loaded) {
                load_faces(raw_dir, map_id, r, c, faces, own_faces);
                faces_loaded = true;
            }
            // a ledge at the foot of a wall (the build's own body test blocks the point past the edge) is left by
            // neither move
            if (body_blocked(faces, Tri{own.world(own.tris[t][0]), own.world(own.tris[t][1]), own.world(own.tris[t][2])},
                             qx, qy)) {
                stats["walled"]++;
                continue;
            }
            for (auto [kind, c] : {std::pair{"step", &step}, std::pair{"fall", &fall}}) {
                if (!c->best) continue;
                stats[std::string(kind) + "s"]++;
                if (c->best->dr || c->best->dc) stats[std::string(kind) + "s_cross_tile"]++;
                std::snprintf(line, sizeof line, "%s %d %.17g %.17g %.17g %d %d %d %.17g %.17g %.17g", kind, t, mx, my,
                              mz, c->best->dr, c->best->dc, c->best->t, c->at.x, c->at.y, c->z);
                out += line;
                for (const V3 &k : c->best->stored) {
                    std::snprintf(line, sizeof line, " %lld %lld %lld", (long long)k.x, (long long)k.y, (long long)k.z);
                    out += line;
                }
                std::snprintf(line, sizeof line, " %lld\n", (long long)c->best->z_base);
                out += line;
            }
        }
    }
    std::string tmp = std::string(argv[6]) + ".tmp";
    {
        std::ofstream f(tmp, std::ios::binary);
        f.write(out.data(), (std::streamsize)out.size());
        if (!f) throw std::runtime_error("cannot write " + tmp);
    }
    if (std::rename(tmp.c_str(), argv[6]) != 0) throw std::runtime_error("cannot rename " + tmp);
    for (auto &[k, v] : stats) std::printf("%s %lld\n", k.c_str(), (long long)v);
    return 0;
}
