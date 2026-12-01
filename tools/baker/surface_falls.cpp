// One tile's steps and falls from its compiled surface and its eight neighbours': tools/baker/surface_falls.py states
// the rule and reads the output. The geometry, the raw faces and the body test are surface_build.cpp's own.
//
//     surface_falls SURFDIR RAWDIR MAP ROW COL OUT     # writes OUT: the radius line, then one step or fall per line
//
// A line: its kind (step or fall), the ledge's triangle in this tile's surface, the ledge (world X Y Z), the
// landing tile less this tile (rows, columns), the landing's triangle in that tile's surface, the landing (world
// X Y Z), then that triangle's three corners as stored (x y z steps) and that tile's height base (1/256 yd).

#include <gmp.h>
#include <gmpxx.h>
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
#include "surface_build_read.h"

static const double FALL_SAFE = 14.57;  // yd, mesh_in.FALL_SAFE: Player::HandleFall ignores a fall below this
static const double CELL = 4.0;         // yd, the side of a cell of the landing index: any size gives the same falls

// A point in plan on the own tile's lattice (steps), exactly
struct Q2 {
    mpq_class x, y;
};

static Q2 q2(const L2 &p) { return {mpq_class(p.x), mpq_class(p.y)}; }

// Twice the signed area of a, b, p: positive when p lies left of a to b
static mpq_class cross(const Q2 &a, const Q2 &b, const Q2 &p) {
    return (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x);
}

// A triangle a fall may land on, its corners on the own tile's lattice with their heights in 1/Z_BASE_STEPS yd
struct Landing {
    int dr, dc, t;
    V3 stored[3];  // its corners as its own tile stores them
    i64 z_base;    // its tile's height base
    double x0, y0, x1, y1;  // its box in plan, world yards
    L2 la, lb, lc;          // its corners on the lattice
    i64 h[3];               // its corners' heights
};

// The point of a counter-clockwise convex polygon nearest m in plan, and its squared distance from m
static Q2 nearest_in_plan(const vector<Q2> &poly, const Q2 &m, mpq_class &d2) {
    size_t n = poly.size();
    bool inside = true;
    for (size_t i = 0; i < n && inside; i++) inside = cross(poly[i], poly[(i + 1) % n], m) >= 0;
    d2 = 0;
    if (inside) return m;
    Q2 best;
    for (size_t i = 0; i < n; i++) {
        const Q2 &u = poly[i], &v = poly[(i + 1) % n];
        mpq_class ex = v.x - u.x, ey = v.y - u.y, len2 = ex * ex + ey * ey, k = 0;
        if (len2 > 0) k = ((m.x - u.x) * ex + (m.y - u.y) * ey) / len2;
        if (k < 0) k = 0;
        if (k > 1) k = 1;
        Q2 q = {u.x + k * ex, u.y + k * ey};
        mpq_class d = (q.x - m.x) * (q.x - m.x) + (q.y - m.y) * (q.y - m.y);
        if (i == 0 || d < d2) d2 = d, best = q;
    }
    return best;
}

// The landing's height at n on its plane, in 1/Z_BASE_STEPS yd
static mpq_class height_at(const Landing &l, const Q2 &n) {
    Q2 a = q2(l.la), b = q2(l.lb), c = q2(l.lc);
    return (l.h[0] * cross(b, c, n) + l.h[1] * cross(c, a, n) + l.h[2] * cross(a, b, n)) / cross(a, b, c);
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

// The best contact of one kind past a ledge: the highest (z, 1/Z_BASE_STEPS yd), then the nearest in plan (d, squared
// steps), then the smaller tile and triangle
struct Contact {
    const Landing *best = nullptr;
    Q2 at;
    mpq_class z, d;
    void offer(const Landing &l, const Q2 &n, const mpq_class &nz, const mpq_class &nd) {
        if (best) {
            int high = cmp(nz, z), near = cmp(d, nd);
            if (high < 0 || (high == 0 && (near < 0 || (near == 0 && std::tie(best->dr, best->dc, best->t) <=
                                                                          std::tie(l.dr, l.dc, l.t)))))
                return;
        }
        best = &l, at = n, z = nz, d = nd;
    }
};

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
    // Heights are compared exactly, in 1/Z_BASE_STEPS yd: a stored height is its tile's base plus Z_UNIT a half yard.
    const i64 Z_UNIT = Z_BASE_STEPS / Z_STEPS;
    const mpq_class step_up = mpq_class(STEP_UP) * Z_BASE_STEPS, fall_safe = mpq_class(FALL_SAFE) * Z_BASE_STEPS;
    const mpq_class reach2 = mpq_class(radius) * XY_STEPS * mpq_class(radius) * XY_STEPS;  // radius squared, in steps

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
                Landing l = {dr, dc, t, {s->verts[tri[0]], s->verts[tri[1]], s->verts[tri[2]]}, s->z_base};
                l.la = s->lattice(tri[0], -dr, -dc), l.lb = s->lattice(tri[1], -dr, -dc);
                l.lc = s->lattice(tri[2], -dr, -dc);
                for (int k = 0; k < 3; k++) l.h[k] = s->z_base + Z_UNIT * l.stored[k].z;
                P3 a = s->world(tri[0]), b = s->world(tri[1]), c = s->world(tri[2]);
                l.x0 = std::min({a.x, b.x, c.x}), l.x1 = std::max({a.x, b.x, c.x});
                l.y0 = std::min({a.y, b.y, c.y}), l.y1 = std::max({a.y, b.y, c.y});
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
    for (const char *key : {"ledge_edges", "uphill", "no_step", "no_landing", "beyond_safe", "walled", "steps",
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
            int ea = own.tris[t][e], eb = own.tris[t][(e + 1) % 3];
            L2 la = own.lattice(ea, 0, 0), lb = own.lattice(eb, 0, 0);
            const Q2 m = {mpq_class(la.x + lb.x, 2), mpq_class(la.y + lb.y, 2)};
            const mpq_class m_z(2 * own.z_base + Z_UNIT * (own.verts[ea].z + own.verts[eb].z), 2);
            Contact step, fall;
            index.near(mx, my, radius, [&](const Landing &l) {
                const L2 corner[3] = {l.la, l.lb, l.lc};
                const i64 out[3] = {-side(la, lb, l.la), -side(la, lb, l.lb), -side(la, lb, l.lc)};
                if (out[0] <= 0 && out[1] <= 0 && out[2] <= 0) return;
                vector<Q2> past;
                for (int k = 0; k < 3; k++) {
                    int j = (k + 1) % 3;
                    Q2 p = q2(corner[k]), q = q2(corner[j]);
                    if (out[k] >= 0) past.push_back(p);
                    if ((out[k] > 0 && out[j] < 0) || (out[k] < 0 && out[j] > 0)) {
                        mpq_class f(out[k], out[k] - out[j]);
                        f.canonicalize();
                        past.push_back({p.x + f * (q.x - p.x), p.y + f * (q.y - p.y)});
                    }
                }
                mpq_class d2;
                Q2 n = nearest_in_plan(past, m, d2);
                if (d2 > reach2) return;
                mpq_class z = height_at(l, n);
                if (z > m_z + step_up) return;  // a riser no step climbs
                (z >= m_z - step_up ? step : fall).offer(l, n, z, d2);
            });
            if (!step.best) stats["no_step"]++;
            if (!fall.best) stats["no_landing"]++;
            if (fall.best && m_z - fall.z >= fall_safe) {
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
                              mz, c->best->dr, c->best->dc, c->best->t, ox + mpq_class(c->at.x / XY_STEPS).get_d(),
                              oy + mpq_class(c->at.y / XY_STEPS).get_d(), mpq_class(c->z / Z_BASE_STEPS).get_d());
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
