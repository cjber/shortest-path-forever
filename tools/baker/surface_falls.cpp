// One tile's steps and falls from its compiled surface and its eight neighbours': tools/baker/surface_falls.py states
// the rule and reads the output. The geometry, the raw faces and the body test are surface_build.cpp's own.
//
//     surface_falls SURFDIR RAWDIR MAP ROW COL OUT     # writes OUT: the radius line, then one step or fall per line
//
// A line: its kind (step or fall), the ledge's triangle in this tile's surface and its edge, the point the body leaves
// the edge from (world X Y Z), the landing tile less this tile (rows, columns), the landing's triangle in that tile's
// surface, the landing (world X Y Z), then that triangle's three corners as stored (x y z steps), that tile's height
// base (1/256 yd) and the ledge as stored (x y steps).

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
// yd, mesh_landing.EPS: a reader derives a fall's height in doubles (Routing/MeshGraph.lua derive), off the exact drop
// by under 1e-9, so a drop is baked only clear of its limits by this much, and every reader judges it as the stage did
static const double DROP_EPS = 1e-6;
static const double CELL = 4.0;         // yd, the side of a cell of the landing index: any size gives the same falls

// A point in plan on the own tile's lattice (steps), exactly
struct Q2 {
    mpq_class x, y;
};

// n / d in lowest terms, as gmp's arithmetic requires of its operands
static mpq_class frac(i64 n, i64 d) {
    mpq_class q(n, d);
    q.canonicalize();
    return q;
}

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
    Tri world;              // its corners in world yards
    int floor;              // its floor (`floors`)
    vector<int> provenance;
    int source;  // its representative original face
};

// Each triangle's floor in s: its smallest triangle among the triangles of its own kind (ground or steep) reached from it
// across shared edges and joins. Steep ground parts floors, as the walk does not climb it, so ground above a slope is a
// floor of its own beside the ground below; and each slope is a floor of its own, as the body slides off it onto the
// ground its own falls reach, so a ledge between two slopes steps onto each.
static vector<int> floors(const Surf &s) {
    vector<int> up(s.tris.size());
    for (int t = 0; t < (int)up.size(); t++) up[t] = t;
    auto root = [&](int t) {
        while (up[t] != t) t = up[t] = up[up[t]];
        return t;
    };
    auto join = [&](int a, int b) {
        if ((s.cls[a] == STEEP) != (s.cls[b] == STEEP)) return;
        a = root(a), b = root(b);
        up[std::max(a, b)] = std::min(a, b);
    };
    for (int t = 0; t < (int)up.size(); t++)
        for (int k = 0; k < 3; k++)
            if (s.adj[t][k] >= 0) join(t, s.adj[t][k]);
    for (auto [a, b] : s.joins) join(a, b);
    for (int t = 0; t < (int)up.size(); t++) up[t] = root(t);
    return up;
}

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

// The point of the segment a b nearest p in plan
static Q2 nearest_on_segment(const Q2 &p, const Q2 &a, const Q2 &b) {
    mpq_class ex = b.x - a.x, ey = b.y - a.y, len2 = ex * ex + ey * ey, k = 0;
    if (len2 > 0) k = ((p.x - a.x) * ex + (p.y - a.y) * ey) / len2;
    if (k < 0) k = 0;
    if (k > 1) k = 1;
    return {a.x + k * ex, a.y + k * ey};
}

// The squared plan distance from p to the segment a b
static mpq_class segment_d2(const Q2 &p, const Q2 &a, const Q2 &b) {
    Q2 q = nearest_on_segment(p, a, b);
    mpq_class dx = q.x - p.x, dy = q.y - p.y;
    return dx * dx + dy * dy;
}

// The nearest points in plan of the segment a b and a convex polygon lying in the closed half plane right of a to b:
// the pair (s on the segment, n on the polygon) at the least distance, its square in d2. Two disjoint convex sets are
// nearest at a corner of one of them, and a polygon that meets the segment does so at a corner or contains a or b, so
// the corners decide the distance exactly. Of equally near points the one nearest m (the edge's midpoint) wins, then
// the first found. The equally near points are one stretch of one side (distance
// to a segment is convex), whose point nearest m is an end of the stretch, offered above, or that side's point nearest
// m, offered below.
static Q2 nearest_to_segment(const vector<Q2> &poly, const Q2 &a, const Q2 &b, const Q2 &m, mpq_class &d2, Q2 &s) {
    bool found = false;
    mpq_class tie;
    Q2 best;
    auto offer = [&](const Q2 &on_seg, const Q2 &n, const mpq_class &d) {
        mpq_class t = (n.x - m.x) * (n.x - m.x) + (n.y - m.y) * (n.y - m.y);
        if (found && (d > d2 || (d == d2 && t >= tie))) return;
        found = true, d2 = d, tie = t, best = n, s = on_seg;
    };
    for (const Q2 *e : {&a, &b}) {
        mpq_class d;
        Q2 n = nearest_in_plan(poly, *e, d);
        offer(*e, n, d);
    }
    mpq_class ex = b.x - a.x, ey = b.y - a.y, len2 = ex * ex + ey * ey;
    for (const Q2 &v : poly) {
        mpq_class k = len2 > 0 ? ((v.x - a.x) * ex + (v.y - a.y) * ey) / len2 : mpq_class(0);
        if (k < 0) k = 0;
        if (k > 1) k = 1;
        Q2 q = {a.x + k * ex, a.y + k * ey};
        offer(q, v, (v.x - q.x) * (v.x - q.x) + (v.y - q.y) * (v.y - q.y));
    }
    for (size_t i = 0, n = poly.size(); i < n; i++) {
        Q2 q = nearest_on_segment(m, poly[i], poly[(i + 1) % n]);
        offer(nearest_on_segment(q, a, b), q, segment_d2(q, a, b));
    }
    return best;
}

// The part of landing l strictly past the line a to b (its right), cut exactly on the lattice: empty when no corner
// lies past it
static vector<Q2> past_line(const L2 &a, const L2 &b, const Landing &l) {
    const L2 corner[3] = {l.la, l.lb, l.lc};
    const i64 out[3] = {-side(a, b, l.la), -side(a, b, l.lb), -side(a, b, l.lc)};
    vector<Q2> past;
    if (out[0] <= 0 && out[1] <= 0 && out[2] <= 0) return past;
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
    return past;
}

// The triangles the walk reaches from t turning about its corner v through the neighbours sharing an edge at v: a
// step onto one of them is a move the walk already makes
static void walked_about(const Surf &s, int t, int v, std::set<int> &out) {
    std::set<int> seen;
    auto at = [&](int w) { return s.tris[w][0] == v ? 0 : s.tris[w][1] == v ? 1 : s.tris[w][2] == v ? 2 : -1; };
    for (int leaving : {0, 1}) {
        int w = t, i = at(t), k = leaving ? i : (i + 2) % 3;
        while (true) {
            int n = s.adj[w][k];
            if (n < 0 || n == t || !seen.insert(n).second) break;
            int j = at(n);
            if (j < 0) break;
            k = s.adj[n][j] == w ? (j + 2) % 3 : j;  // n's other edge at v
            w = n;
        }
    }
    out.insert(seen.begin(), seen.end());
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

#include "surface_falls_clearance.h"

// The best contact of one kind past a ledge that the move can take: the highest (z, 1/Z_BASE_STEPS yd), then the
// nearest in plan to the edge's midpoint (d, squared steps), then the smaller tile and triangle. A contact the move
// cannot take (a fall that hurts, say) leaves the next best.
struct Contact {
    struct Offer {
        const Landing *l;
        Q2 at, from;
        mpq_class z, d;
    };
    vector<Offer> offers;
    const Landing *best = nullptr;
    bool move_ledge = false;
    Q2 at, from;  // the contact, and the point of the ledge's edge nearest it
    mpq_class z, d;
    void offer(const Landing &l, const Q2 &n, const Q2 &s, const mpq_class &nz, const mpq_class &nd) {
        offers.push_back({&l, n, s, nz, nd});
    }
    void rank() {
        std::sort(offers.begin(), offers.end(), [](const Offer &a, const Offer &b) {
            if (int high = cmp(a.z, b.z)) return high > 0;
            if (int near = cmp(a.d, b.d)) return near < 0;
            return std::tie(a.l->dr, a.l->dc, a.l->t) < std::tie(b.l->dr, b.l->dc, b.l->t);
        });
    }
    // takes the best offer `ok` admits, none when it admits none; `ok` may move the contact along the edge
    template <class F> void choose(F ok) {
        rank();
        for (const Offer &o : offers) {
            best = o.l, at = o.at, from = o.from, z = o.z, d = o.d;
            if (ok(*this)) return;
        }
        best = nullptr;
    }
    // the best offer `ok` admits onto each floor, best floor first: the body steps from the edge onto any floor within
    // a step, so a second floor in reach is a move of its own, not a worse choice of the same move
    template <class F> vector<Contact> choose_each(F ok) {
        rank();
        vector<Contact> out;
        std::set<std::tuple<int, int, int>> done;
        for (const Offer &o : offers) {
            const std::tuple<int, int, int> floor{o.l->dr, o.l->dc, o.l->floor};
            if (done.count(floor)) continue;
            Contact k;
            k.best = o.l, k.at = o.at, k.from = o.from, k.z = o.z, k.d = o.d;
            if (!ok(k)) continue;
            done.insert(floor);
            out.push_back(k);
        }
        return out;
    }
};

// The lattice point (stored steps) in the closed counter-clockwise triangle of plan corners a, b, c nearest (px, py),
// ties to the smaller (x, y): mesh_in.lattice_point, squares of growing radius around p until every point outside the
// square is farther than the best found (not merely as far: a tie there may be the smaller)
static L2 lattice_point(const L2 &a, const L2 &b, const L2 &c, const mpq_class &px, const mpq_class &py) {
    auto round = [](const mpq_class &q) {
        mpq_class h = q + mpq_class(1, 2);
        mpz_class f;
        mpz_fdiv_q(f.get_mpz_t(), h.get_num_mpz_t(), h.get_den_mpz_t());
        return (i64)f.get_si();
    };
    i64 cx = round(px), cy = round(py);
    bool found = false;
    mpq_class best;
    L2 at{0, 0};
    for (i64 r = 0; !found || !(best < frac((2 * r - 1) * (2 * r - 1), 4)); r++)
        for (i64 i = cx - r; i <= cx + r; i++)
            for (i64 j = cy - r; j <= cy + r; j += std::llabs(i - cx) < r ? 2 * r : 1) {
                L2 p{i, j};
                if (side(a, b, p) < 0 || side(b, c, p) < 0 || side(c, a, p) < 0) continue;
                mpq_class d = (i - px) * (i - px) + (j - py) * (j - py);
                if (!found || d < best || (d == best && (i < at.x || (i == at.x && j < at.y))))
                    found = true, best = d, at = p;
            }
    return at;
}

#include "surface_falls_stored.h"
#include "surface_falls_gap.h"
#include "surface_falls_contact.h"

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
    const double landing_margin = radius + (double)BORDER_TOLERANCE / XY_STEPS;
    // Heights are compared exactly, in 1/Z_BASE_STEPS yd: a stored height is its tile's base plus Z_UNIT a half yard.
    const i64 Z_UNIT = Z_BASE_STEPS / Z_STEPS;
    const mpq_class step_up = mpq_class(STEP_UP) * Z_BASE_STEPS, fall_safe = FALL_SAFE, drop_eps = DROP_EPS;  // yd
    const mpq_class reach2 = mpq_class(radius) * XY_STEPS * mpq_class(radius) * XY_STEPS;  // radius squared, in steps

    Surf own;
    if (!read_surf(surf_dir, map_id, r, c, own, true)) throw std::runtime_error("no surface for the tile");
    const std::map<std::pair<int, int>, i64> gaps = narrow_gaps(own, Z_UNIT);
    double ox = tile_origin_x(r), oy = tile_origin_x(c);
    Index index;
    for (int dr : {0, -1, 1})
        for (int dc : {0, -1, 1}) {
            Surf other;
            const Surf *s = &own;
            if (dr || dc) {
                if (!read_surf(surf_dir, map_id, r + dr, c + dc, other, true)) continue;
                s = &other;
            }
            const vector<int> floor = floors(*s);
            for (int t = 0; t < (int)s->tris.size(); t++) {
                const ITri &tri = s->tris[t];
                Landing l = {dr, dc, t, {s->verts[tri[0]], s->verts[tri[1]], s->verts[tri[2]]}, s->z_base};
                l.source = s->source[t];
                l.provenance = s->provenance[t];
                l.la = s->lattice(tri[0], -dr, -dc), l.lb = s->lattice(tri[1], -dr, -dc);
                l.lc = s->lattice(tri[2], -dr, -dc);
                for (int k = 0; k < 3; k++) l.h[k] = s->z_base + Z_UNIT * l.stored[k].z;
                P3 a = s->world(tri[0]), b = s->world(tri[1]), c = s->world(tri[2]);
                l.world = {a, b, c};
                l.floor = floor[t];
                l.x0 = std::min({a.x, b.x, c.x}), l.x1 = std::max({a.x, b.x, c.x});
                l.y0 = std::min({a.y, b.y, c.y}), l.y1 = std::max({a.y, b.y, c.y});
                // a ledge is within the tile's border tolerance of it, and lands within the radius of its ledge
                if (l.x1 < ox - landing_margin || l.x0 > ox + TILE + landing_margin ||
                    l.y1 < oy - landing_margin || l.y0 > oy + TILE + landing_margin)
                    continue;
                index.add(l);
            }
        }
    Faces faces;
    vector<int> own_faces;
    bool faces_loaded = false;

    std::map<std::pair<int, int>, Faces> neighbour_faces;
    struct Support {
        Plane plane;
        vector<Poly2> patches;
    };
    std::map<std::tuple<int, int, int>, Support> support;
    auto supported_height = [&](int rr, int cc, int id, const P3 &p) {
        auto [it, fresh] = support.try_emplace({rr, cc, id});
        Support &f = it->second;
        if (fresh) {
            const Faces *raw = &faces;
            if (rr != r || cc != c) {
                auto [tile, missing] = neighbour_faces.try_emplace({rr, cc});
                if (missing) {
                    vector<int> own;
                    load_faces(raw_dir, map_id, rr, cc, tile->second, own);
                }
                raw = &tile->second;
            }
            const int cls = floor_class(raw->tris.at(id), raw->source.at(id), raw->liquid.at(id));
            if (cls != NONE) f.patches = floor_pieces(*raw, id, cls, f.plane);
        }
        for (const Poly2 &patch : f.patches) {
            bool inside = true;
            for (size_t i = 0; i < patch.size() && inside; ++i)
                inside = left_of(patch[i], patch[(i + 1) % patch.size()], p.x, p.y) >= 0;
            if (inside) return f.plane.gx * p.x + f.plane.gy * p.y + f.plane.c;
        }
        return p.z;
    };
    RawGeometry raw{raw_dir, map_id, (ORIGIN - r) * TILE_STEPS, (ORIGIN - c) * TILE_STEPS, {}};
    const mpq_class raw_reach2 = mpq_class(REACH) * XY_STEPS * mpq_class(REACH) * XY_STEPS;
    const mpq_class raw_round2 = frac(1, 2);  // half a lattice step on each axis

    RawHeightBounds raw_height{raw, {}};
    std::map<std::string, i64> stats;
    for (const char *key : {"ledge_edges", "uphill", "no_step", "no_landing", "beyond_safe", "walled", "narrow_gap", "stored_no_drop",
                            "steps", "steps_cross_tile", "falls", "falls_cross_tile"})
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
            double length = std::hypot(b.x - a.x, b.y - a.y);
            // the body leaves over the edge, from any point of it, so it meets the part of a surface strictly past
            // the edge's line (the right of a to b) within the radius of the edge, cut exactly on the lattice so a
            // surface that only touches the line meets nothing. The contact is that part's point nearest the edge;
            // its height is compared with the edge's at its midpoint to tell a step from a fall, and with the edge's
            // at the point the body leaves from to tell whether it climbs the riser.
            // Within a step of the ledge it steps onto the surface; lower, it falls. Of each kind the highest contact
            // the move can take wins, then the nearest the edge's midpoint in plan, then the smaller tile and triangle.
            int ea = own.tris[t][e], eb = own.tris[t][(e + 1) % 3];
            L2 la = own.lattice(ea, 0, 0), lb = own.lattice(eb, 0, 0);
            const Q2 m = {frac(la.x + lb.x, 2), frac(la.y + lb.y, 2)};
            // the body leaves from the part of the edge it reaches: on steep ground it moves only strictly downhill
            // (Mesh.Descends), and along the edge's line that is toward its lower end, so a steep edge is left between
            // m and its lower end (only at m on a level edge); ground is left anywhere along it. A record on ground
            // stores its ledge at the edge's ledge point (mesh_in.ledge_point), which the walk reaches from anywhere
            // on the edge; one on steep ground stores it where the body leaves (stored_ledge of the contact's point of
            // the edge, moved to the lowest point that still meets the landing: `lowest`), since the body reaches that
            // triangle only below the height it entered at, and a ledge stored higher than the point it leaves from
            // would hide a fall the body takes
            const bool steep = own.cls[t] == STEEP;
            Q2 from = q2(la), to = q2(lb);
            if (steep) {
                const int lower = own.verts[ea].z < own.verts[eb].z ? 0 : own.verts[eb].z < own.verts[ea].z ? 1 : -1;
                from = m, to = lower == 0 ? q2(la) : lower == 1 ? q2(lb) : m;
            }
            const mpq_class m_z = frac(2 * own.z_base + Z_UNIT * (own.verts[ea].z + own.verts[eb].z), 2);
            // the edge's height at a point of its line, from its ends' stored heights
            const mpq_class z_a = own.z_base + Z_UNIT * own.verts[ea].z, z_b = own.z_base + Z_UNIT * own.verts[eb].z;
            const Q2 ea_q = q2(la), eb_q = q2(lb);
            const mpq_class run2 = (eb_q.x - ea_q.x) * (eb_q.x - ea_q.x) + (eb_q.y - ea_q.y) * (eb_q.y - ea_q.y);
            auto ledge_height = [&](const Q2 &p) -> mpq_class {
                mpq_class k = ((p.x - ea_q.x) * (eb_q.x - ea_q.x) + (p.y - ea_q.y) * (eb_q.y - ea_q.y)) / run2;
                return z_a + k * (z_b - z_a);
            };
            // a triangle the walk reaches about the edge's ends is no landing: the edge keeps one step, and a step onto
            // ground the walk already takes would stand in place of one onto ground past a gap
            std::set<int> walked;
            walked_about(own, t, ea, walked);
            walked_about(own, t, eb, walked);
            Contact step, fall;
            index.near(mx, my, radius + length / 2, [&](const Landing &l) {
                if (!l.dr && !l.dc && walked.count(l.t)) return;
                const vector<Q2> past = past_line(la, lb, l);
                if (past.empty()) return;
                mpq_class d2;
                Q2 s;
                Q2 n = nearest_to_segment(past, from, to, m, d2, s);
                if (d2 > reach2) return;
                mpq_class z = height_at(l, n);
                // a riser no step climbs: the body climbs it from the point it leaves from (s), which on a steep edge
                // is below the stored midpoint, so the rise is the edge's height there to the contact's, not the
                // stored ledge's
                if (z > ledge_height(s) + step_up) return;
                mpq_class to_m = (n.x - m.x) * (n.x - m.x) + (n.y - m.y) * (n.y - m.y);
                (z >= m_z - step_up ? step : fall).offer(l, n, s, z, to_m);
            });
            if (step.offers.empty()) stats["no_step"]++;
            if (fall.offers.empty()) stats["no_landing"]++;
            if (step.offers.empty() && fall.offers.empty()) continue;
            // a contact's end as the row writes it, world yards
            auto written = [&](const Contact &k, double end[3]) {
                end[0] = ox + mpq_class(k.at.x / XY_STEPS).get_d(), end[1] = oy + mpq_class(k.at.y / XY_STEPS).get_d();
                end[2] = mpq_class(k.z / Z_BASE_STEPS).get_d();
            };
            auto ledge_of = [&](const Contact &k) { return stored_ledge(own, t, (steep || k.move_ledge) ? k.from : m); };
            if (!faces_loaded) {
                // Encoded step chords can run farther past the tile boundary than the floor carving margin.
                // Raw body clearance also queries REACH past the farthest possible landing.
                load_faces(raw_dir, map_id, r, c, faces, own_faces, landing_margin + REACH);
                faces_loaded = true;
            }
            // a ledge at the foot of a wall (the build's own body test blocks the point one lattice step out past the
            // edge where the move leaves it, past the true edge whatever its rounding: at most half a step on each
            // axis) is not left by that move
            const Tri ledge{own.world(own.tris[t][0]), own.world(own.tris[t][1]), own.world(own.tris[t][2])};
            bool any_walled = false;
            std::set<int> refused;  // the tile's own landings a wall keeps the body from at every point that meets them
            // the body stands on the higher of the two floors there: the ledge for a move down, the landing for a step
            // up, which lifts the body onto it, so a face above the step's tread but under the body's height over the
            // ledge (the next tread of a stair) does not wall the step, as it does not wall the step down from it
            auto walled = [&](const Q2 &s, const Landing &l, const mpq_class &z) {
                double sx = ox + mpq_class(s.x / XY_STEPS).get_d(), sy = oy + mpq_class(s.y / XY_STEPS).get_d();
                return body_blocked(faces, z > ledge_height(s) ? l.world : ledge, sx + (b.y - a.y) / length / XY_STEPS,
                                    sy - (b.x - a.x) / length / XY_STEPS);
            };
            // the edge's points the body may leave from on the lattice: its ends and where it crosses a lattice line,
            // by their place along it (0 at `from`, 1 at `to`)
            vector<mpq_class> crossings;
            auto crossing_points = [&]() {
                if (!crossings.empty()) return;
                crossings = {0, 1};
                for (int axis = 0; axis < 2; axis++) {
                    const mpq_class &p = axis ? from.y : from.x, &q = axis ? to.y : to.x;
                    if (p == q) continue;
                    const mpq_class lo = p < q ? p : q, hi = p < q ? q : p;
                    mpz_class i;
                    mpz_fdiv_q(i.get_mpz_t(), lo.get_num_mpz_t(), lo.get_den_mpz_t());
                    for (i += 1; mpq_class(i) < hi; i += 1) crossings.push_back((mpq_class(i) - p) / (q - p));
                }
                std::sort(crossings.begin(), crossings.end());
                crossings.erase(std::unique(crossings.begin(), crossings.end()), crossings.end());
            };
            // whether the move to k's landing can be taken: from k's point of the edge, or, when a wall stands there,
            // from the point of the edge clear of the wall nearest it on the lattice that still meets the landing
            // within the radius at a contact of the same kind (the nearest, since the distance to a convex landing
            // grows away from its nearest point along the edge, no farther point meets it once one fails)
            auto open = [&](Contact &k, bool is_step) {
                if (!walled(k.from, *k.best, k.z)) return true;
                any_walled = true;
                if (!k.best->dr && !k.best->dc) refused.insert(k.best->t);
                if (from.x == to.x && from.y == to.y) return false;
                crossing_points();
                const vector<Q2> past = past_line(la, lb, *k.best);
                const bool by_x = abs(to.x - from.x) > abs(to.y - from.y);
                const mpq_class at_k =
                    by_x ? (k.from.x - from.x) / (to.x - from.x) : (k.from.y - from.y) / (to.y - from.y);
                size_t hi = std::lower_bound(crossings.begin(), crossings.end(), at_k) - crossings.begin();
                long lo = (long)hi - 1;
                if (hi < crossings.size() && crossings[hi] == at_k) hi++;
                bool up_open = true, down_open = true;
                while (up_open || down_open) {
                    // the nearer of the next crossing on each side
                    bool up = up_open && hi < crossings.size();
                    bool down = down_open && lo >= 0;
                    if (!up && !down) break;
                    if (up && down) up = crossings[hi] - at_k <= at_k - crossings[lo];
                    const mpq_class f = up ? crossings[hi++] : crossings[lo--];
                    const Q2 s = {from.x + f * (to.x - from.x), from.y + f * (to.y - from.y)};
                    mpq_class d2;
                    const Q2 n = nearest_in_plan(past, s, d2);
                    if (d2 > reach2) {
                        (up ? up_open : down_open) = false;
                        continue;
                    }
                    const mpq_class z = height_at(*k.best, n);
                    if (z > ledge_height(s) + step_up || (z >= m_z - step_up) != is_step || walled(s, *k.best, z))
                        continue;
                    k.at = n, k.from = s, k.z = z;
                    if (!k.best->dr && !k.best->dc) refused.erase(k.best->t);
                    return true;
                }
                return false;
            };
            // on steep ground, moves k to the lowest point of the edge on the lattice (its lower end or where it
            // crosses a lattice line) that still meets k's landing within the radius at a contact of the same kind,
            // clear of walls, that `fine` admits: a body on the edge at any height slides down to it, so the lowest
            // such point is left by every body that reaches the edge, where a higher one is missed by those that reach
            // the triangle only below it. k stays put when no lower point qualifies.
            auto lowest = [&](Contact &k, bool is_step, auto &&fine) {
                if (!steep || (from.x == to.x && from.y == to.y)) return;
                crossing_points();
                const vector<Q2> past = past_line(la, lb, *k.best);
                const bool by_x = abs(to.x - from.x) > abs(to.y - from.y);
                const mpq_class at_k =
                    by_x ? (k.from.x - from.x) / (to.x - from.x) : (k.from.y - from.y) / (to.y - from.y);
                const Q2 at = k.at, was = k.from;
                const mpq_class was_z = k.z;
                for (size_t i = crossings.size(); i-- > 0 && crossings[i] > at_k;) {
                    const mpq_class &f = crossings[i];
                    const Q2 s = {from.x + f * (to.x - from.x), from.y + f * (to.y - from.y)};
                    mpq_class d2;
                    const Q2 n = nearest_in_plan(past, s, d2);
                    if (d2 > reach2) continue;
                    const mpq_class z = height_at(*k.best, n);
                    if (z > ledge_height(s) + step_up || (z >= m_z - step_up) != is_step || walled(s, *k.best, z))
                        continue;
                    k.at = n, k.from = s, k.z = z;
                    if (fine(k)) return;
                }
                k.at = at, k.from = was, k.z = was_z;
            };
            auto stored_clear = [&](const L2 &q, const Landing &l, const StoredMove &move) {
                const P3 start{ox + double(q.x - XY_BIAS) / XY_STEPS, oy + double(q.y - XY_BIAS) / XY_STEPS,
                               move.ledge_height.get_d()};
                const P3 landing{tile_origin_x(r + l.dr) + double(move.landing.x - XY_BIAS) / XY_STEPS,
                                 tile_origin_x(c + l.dc) + double(move.landing.y - XY_BIAS) / XY_STEPS,
                                 mpq_class(move.ledge_height - move.drop).get_d()};
                const double upper = std::max(start.z, landing.z);
                if (wall_crosses_step(faces, start, landing, upper)) {
                    // Recover the original floor height only where its carved patch supports this endpoint.
                    // A raw lip below that floor cannot cross the body over the step.
                    const double source = supported_height(r, c, own.source[t], start);
                    const double target = supported_height(r + l.dr, c + l.dc, l.source, landing);
                    const double floor = std::max({source, target, upper});
                    return floor != upper && !wall_crosses_step(faces, start, landing, floor);
                }
                return true;
            };
            auto stored_step = [&](const Contact &k) {
                double end[3];
                written(k, end);
                const L2 q = ledge_of(k);
                const Landing &l = *k.best;
                const StoredMove move = stored_move(own, t, q, l, end, r, c);
                if (abs(move.drop) > STEP_UP || mpq_class(move.run2) > reach2) return false;
                if (!stored_clear(q, l, move)) {
                    stats["blocked_encoded_step"]++;
                    any_walled = true;
                    if (!l.dr && !l.dc) refused.insert(l.t);
                    return false;
                }
                if (!l.dr && !l.dc) refused.erase(l.t);
                return true;
            };
            using PatchSlice=std::pair<const RawPatch *,vector<Q2>>;
            vector<PatchSlice> sources;
            bool sourced=false;
            auto collect_source = [&] {
                if (sourced) return;
                sourced=true;
                for (int f : own.provenance[t]) {
                    const Box &box=faces.box[f];
                    const double pad=1.0/XY_STEPS;
                    if (box.x0>std::max(a.x,b.x)+pad || box.x1<std::min(a.x,b.x)-pad ||
                        box.y0>std::max(a.y,b.y)+pad || box.y1<std::min(a.y,b.y)-pad) continue;
                    for (const RawPatch &p : raw.get(r,c,f)) {
                        auto part=around_edge(p.points,from,to,frac(1,2));
                        if (!part.empty()) sources.emplace_back(&p,std::move(part));
                    }
                }
            };
            const auto gap=gaps.find({t,e});
            vector<Contact> converted_fall;
            auto prove = [&](Contact &k) {
                const mpq_class max_departure = ledge_height(k.from);
                const Landing &l=*k.best;
                const Faces &destination=raw.tile(r+l.dr,c+l.dc).faces;
                const Q2 cooked_s=k.from,cooked_n=k.at;
                const auto probe=raw.world(cooked_n);
                const ITri &tri=own.tris[t];
                const L2 sa=own.lattice(tri[0],0,0), sb=own.lattice(tri[1],0,0), sc=own.lattice(tri[2],0,0);
                // Keep the first admissible fall while looking for a step that works with falls disabled.
                Contact fallback;
                std::set<std::tuple<i64,i64,i64,i64>> checked_chords;
                auto chord = [&](const Q2 &sx, const Q2 &nx) {
                    // Convex raw supports give a closed interval on the actual encoded chord.
                    // An admissible nearest-rim pair is a sufficient witness; other branches
                    // may search more chords without changing the allowed rise.
                    const P2 sw=raw.world(sx), nw=raw.world(nx);
                    int witness = 0;
                    for (int source_id : own.provenance[t]) {
                        const Box &sb=faces.box[source_id];
                        if (sw.x<sb.x0 || sw.x>sb.x1 || sw.y<sb.y0 || sw.y>sb.y1) continue;
                        for (const RawPatch &p : raw.get(r,c,source_id)) {
                            const auto a=supports(p.points,sx,nx);
                            if (a.first!=0 || a.second<0) continue;
                            for (int dest_id : l.provenance) {
                                const Box &db=destination.box[dest_id];
                                if (nw.x<db.x0 || nw.x>db.x1 || nw.y<db.y0 || nw.y>db.y1) continue;
                                for (const RawPatch &q : raw.get(r+l.dr,c+l.dc,dest_id)) {
                                    const auto b=supports(q.points,sx,nx);
                                    if (b.second!=1 || b.first>1) continue;
                                    const mpq_class left=std::min(a.second,b.first);
                                    const Q2 u{sx.x+left*(nx.x-sx.x),sx.y+left*(nx.y-sx.y)};
                                    const Q2 v{sx.x+b.first*(nx.x-sx.x),sx.y+b.first*(nx.y-sx.y)};
                                    if (dist2(u,v)>raw_reach2) continue;
                                    const mpq_class end=q.height(v), rise=end-p.height(u);
                                    if (rise>step_up) continue;
                                    if (rise<-step_up && (rise<=-(fall_safe-drop_eps)*Z_BASE_STEPS ||
                                        (gap!=gaps.end() && end<gap->second))) continue;
                                    const Tri &higher=rise>0 ? q.tri : p.tri;
                                    if (raw.blocked_segment(faces,higher,u,v) || raw.blocked_segment(faces,higher,sx,nx))
                                        continue;
                                    if (rise >= -step_up) return 1;
                                    witness = -1;
                                }
                            }
                        }
                    }
                    return witness;
                };
                auto stored_chord = [&](const L2 &ledge, const StoredMove &move) {
                    const Q2 start = q2({ledge.x - XY_BIAS, ledge.y - XY_BIAS});
                    const Q2 landing = q2({move.landing.x - XY_BIAS - l.dr * TILE_STEPS,
                                           move.landing.y - XY_BIAS - l.dc * TILE_STEPS});
                    return chord(start, landing);
                };
                double cooked_end[3];
                written(k, cooked_end);
                const L2 cooked_ledge = ledge_of(k);
                if (const int witness = stored_chord(cooked_ledge, stored_move(own, t, cooked_ledge, l, cooked_end, r, c))) {
                    if (witness > 0) return witness;
                    const auto source = raw_height.support_extrema(r, c, own.provenance[t]);
                    const auto dest = raw_height.support_extrema(r + l.dr, c + l.dc, l.provenance);
                    // Even the highest raw landing is too low for a step from the lowest raw departure.
                    if (dest.second - source.first < -step_up) return witness;
                    fallback = k;
                }
                collect_source();
                auto consider=[&](const RawPatch &p,const RawPatch &q,const Q2 &u,const Q2 &v) {
                    if (dist2(u,v)>raw_reach2 || segment_d2(u,from,to)>raw_round2) return false;
                    const mpq_class direction = cross(q2(la),q2(lb),v)-cross(q2(la),q2(lb),u);
                    if (direction > 0) return false;
                    const mpq_class z=p.height(u), end=q.height(v), rise=end-z;
                    if (rise>step_up || (direction==0 && rise>=0)) return false;
                    const bool is_step=rise>=-step_up;
                    if (!is_step && (rise<=-(fall_safe-drop_eps)*Z_BASE_STEPS ||
                        (gap!=gaps.end() && end<gap->second))) return false;
                    const auto starts=nearby_lattice(u,sa,sb,sc);
                    const auto ends=nearby_lattice(v,l.la,l.lb,l.lc,1);
                    for (const L2 &su : starts) {
                        const Q2 sx=q2(su);
                        for (const L2 &nv : ends) {
                            const Q2 nx=q2(nv);
                            if (dist2(sx,nx)>reach2 || cross(q2(la),q2(lb),nx)>cross(q2(la),q2(lb),sx)) continue;
                            const mpq_class final=height_at(l,nx);
                            if (!checked_chords.emplace(su.x,su.y,nv.x,nv.y).second) continue;
                            Contact replacement=k;
                            replacement.from=sx; replacement.at=nx; replacement.z=final; replacement.move_ledge=true;
                            double end[3];
                            written(replacement, end);
                            const L2 ledge = ledge_of(replacement);
                            const StoredMove move = stored_move(own, t, ledge, l, end, r, c);
                            if (mpq_class(move.run2) > reach2 ||
                                (steep && move.ledge_height * Z_BASE_STEPS > max_departure)) continue;
                            const int witness = stored_chord(ledge, move);
                            if (!witness || (witness > 0 ? abs(move.drop) > STEP_UP : move.drop <= drop_eps ||
                                move.drop >= fall_safe - drop_eps) || !stored_clear(ledge, l, move)) continue;
                            if (witness > 0) {
                                k = replacement;
                                return true;
                            }
                            if (!fallback.best) fallback = replacement;
                        }
                    }
                    return false;
                };
                // First try the already selected cooked point, supported by each original patch covering it.
                for (int f : l.provenance) {
                    const Box &box=destination.box[f];
                    const double pad=1.0/XY_STEPS;
                    if (box.x0>probe.x+pad || box.x1<probe.x-pad || box.y0>probe.y+pad || box.y1<probe.y-pad) continue;
                    for (const RawPatch &q : raw.get(r+l.dr,c+l.dc,f)) {
                        mpq_class d;
                        const Q2 v=nearest_patch(q.points,cooked_n,d);
                        if (d>raw_round2) continue;
                        for (const auto &[p,part] : sources) {
                            const Q2 u=nearest_patch(part,cooked_s,d);
                            if (d<=raw_round2 && consider(*p,q,u,v)) return 1;
                        }
                    }
                }
                // A cooked nearest point can miss an admissible pair on a different patch or nearby position.
                for (int f : l.provenance) {
                    const Box &box=destination.box[f];
                    if (box.x0>std::max(a.x,b.x)+radius || box.x1<std::min(a.x,b.x)-radius ||
                        box.y0>std::max(a.y,b.y)+radius || box.y1<std::min(a.y,b.y)-radius) continue;
                    for (const RawPatch &q : raw.get(r+l.dr,c+l.dc,f)) {
                        const auto target=around_edge(beside_triangle(q.points,l),from,to,mpq_class(radius)*XY_STEPS);
                        if (target.empty()) continue;
                        const auto destination_points=samples(target);
                        for (const auto &[p,part] : sources) {
                            auto points=samples(part);
                            mpq_class d;
                            points.insert(points.begin(),nearest_patch(part,cooked_s,d));
                            for (const Q2 &u : points) {
                                const auto viable=clip_q(target,[&](const Q2 &v) {
                                    return mpq_class(p->height(u)+step_up-q.height(v));
                                });
                                if (viable.empty()) continue;
                                if (consider(*p,q,u,nearest_patch(viable,u,d))) return 1;
                                for (const Q2 &v : destination_points) {
                                    if (consider(*p,q,u,v)) return 1;
                                }
                            }
                            for (const Q2 &v : destination_points) {
                                if (consider(*p,q,nearest_patch(part,v,d),v)) return 1;
                            }
                        }
                    }
                }
                if (!fallback.best) return 0;
                k = fallback;
                return -1;
            };
            auto cooked_step = [&](Contact &k) {
                if (!open(k, true)) return false;
                lowest(k, true, stored_step);
                if (stored_step(k)) return true;
                if (steep) return false;  // lowest already tried every crossing downhill from this contact
                k.move_ledge = true;
                if (stored_step(k)) return true;
                if (from.x == to.x && from.y == to.y) return false;
                // The closest cooked contact can snap out of range. Try the other lattice crossings
                // on this same edge, nearest the qualifying contact first.
                crossing_points();
                const vector<Q2> past = past_line(la, lb, *k.best);
                const bool by_x = abs(to.x - from.x) > abs(to.y - from.y);
                const mpq_class at_k =
                    by_x ? (k.from.x - from.x) / (to.x - from.x) : (k.from.y - from.y) / (to.y - from.y);
                vector<mpq_class> candidates = crossings;
                std::stable_sort(candidates.begin(), candidates.end(), [&](const mpq_class &a, const mpq_class &b) {
                    return abs(a - at_k) < abs(b - at_k);
                });
                for (const auto &f : candidates) {
                    const Q2 s = {from.x + f * (to.x - from.x), from.y + f * (to.y - from.y)};
                    mpq_class d2;
                    const Q2 n = nearest_in_plan(past, s, d2);
                    if (d2 > reach2) continue;
                    const mpq_class z = height_at(*k.best, n);
                    if (z > ledge_height(s) + step_up || z < m_z - step_up || walled(s, *k.best, z)) continue;
                    k.at = n, k.from = s, k.z = z;
                    if (stored_step(k)) return true;
                }
                return false;
            };
            std::set<int> risers;
            const vector<Contact> steps = step.choose_each([&](Contact &k) {
                if (!cooked_step(k)) return false;
                const Landing &l=*k.best;
                double end[3];
                written(k,end);
                const L2 ledge=ledge_of(k);
                const StoredMove move=stored_move(own,t,ledge,l,end,r,c);
                const Q2 sx=q2(L2{ledge.x-XY_BIAS,ledge.y-XY_BIAS});
                const Q2 nx=q2(L2{move.landing.x-XY_BIAS-l.dr*TILE_STEPS,
                                  move.landing.y-XY_BIAS-l.dc*TILE_STEPS});
                const auto source = raw_height.bounds(r,c,own.provenance[t],sx,nx);
                const auto dest = raw_height.bounds(r+l.dr,c+l.dc,l.provenance,sx,nx);
                const mpq_class lower=dest.first-source.second;
                const mpq_class upper=dest.second-source.first;
                if (lower >= -step_up && upper <= step_up) { stats["raw_certain_step"]++; return true; }
                if (lower > step_up) {
                    const auto raw_source = raw_height.support_extrema(r, c, own.provenance[t]);
                    const auto raw_dest = raw_height.support_extrema(r + l.dr, c + l.dc, l.provenance);
                    // One overheight chord cannot rule out a lower contact somewhere else along a slope.
                    if (raw_dest.first - raw_source.second > step_up) {
                        stats["raw_certain_riser"]++;
                        if (!l.dr && !l.dc) risers.insert(l.t);
                        return false;
                    }
                }
                stats["raw_step_checked"]++;
                const int kind = prove(k);
                if (kind < 0) converted_fall.push_back(k);
                if (kind == 0) stats["raw_step_unproved"]++;
                return kind > 0;
            });
            for (const Contact &k : converted_fall)
                fall.offer(*k.best,k.at,k.from,k.z,k.d);
            // why a fall is not baked, nullptr when it is: a fall is judged as the runtime reads it, between its stored
            // ends, so one of FALL_SAFE or more, or within DROP_EPS of it, is not baked, and the stored ends of a
            // contact lower than a step always drop by more than DROP_EPS (a sliver landing may hold no lattice point
            // below the ledge near the contact, and the runtime cannot read such a row as a fall)
            auto refuse = [&](const Contact &k) -> const char * {
                double end[3];
                written(k, end);
                mpq_class drop = stored_move(own, t, ledge_of(k), *k.best, end, r, c).drop;
                if (drop <= drop_eps) return "stored_no_drop";
                if (drop >= fall_safe - drop_eps) return "beyond_safe";
                if (gap != gaps.end() && k.z < gap->second) return "narrow_gap";
                return nullptr;
            };
            fall.choose([&](Contact &k) {
                k.move_ledge = false;
                for (const Contact &p : converted_fall)
                    if (k.best==p.best && dist2(k.at,p.at)==0 && dist2(k.from,p.from)==0) {
                        k.move_ledge = p.move_ledge;
                        return !refuse(k);
                    }
                if (!open(k, false)) return false;
                lowest(k, false, [&](const Contact &q) { return !refuse(q); });
                if (const char *why = refuse(k)) {
                    stats[why]++;
                    return false;
                }
                return true;
            });
            // the near-miss check (mesh_prune.near_misses) reads these: ground a wall bars from the edge is no link
            // the bake lacks
            for (int l : refused) {
                std::snprintf(line, sizeof line, "walled %d %d %d\n", t, e, l);
                out += line;
            }
            for (int landing : risers) {
                std::snprintf(line, sizeof line, "riser %d %d %d\n", t, e, landing);
                out += line;
            }
            if (steps.empty() && !fall.best) {
                if (any_walled) stats["walled"]++;
                continue;
            }
            vector<std::pair<const char *, const Contact *>> chosen;
            for (const Contact &k : steps) chosen.push_back({"step", &k});
            // Retain the highest fall during selection: an intervening floor still
            // blocks a lower drop even when the step already reaches that point.
            auto duplicate_ground_landing = [&](const Contact &k) {
                if (fall.best->dr || fall.best->dc || k.best->dr || k.best->dc ||
                    k.best->floor != fall.best->floor || own.cls[k.best->t] != GROUND ||
                    own.cls[fall.best->t] != GROUND) return false;
                const L2 start = ledge_of(k), fall_start = ledge_of(fall);
                if (start.x != fall_start.x || start.y != fall_start.y) return false;
                double step_end[3], fall_end[3];
                written(k, step_end);
                written(fall, fall_end);
                const auto step_move = stored_move(own, t, start, *k.best, step_end, r, c);
                const auto fall_move = stored_move(own, t, start, *fall.best, fall_end, r, c);
                const L2 p = step_move.landing;
                return p.x == fall_move.landing.x && p.y == fall_move.landing.y && step_move.drop == fall_move.drop &&
                       same_ground_vertex(own, k.best->t, fall.best->t, p);
            };
            if (fall.best && !std::any_of(steps.begin(), steps.end(), duplicate_ground_landing))
                chosen.push_back({"fall", &fall});
            for (auto [kind, c] : chosen) {
                stats[std::string(kind) + "s"]++;
                if (c->best->dr || c->best->dc) stats[std::string(kind) + "s_cross_tile"]++;
                double end[3];
                written(*c, end);
                // Write the contact's departure when a step needs it or the edge is steep.
                const L2 q = ledge_of(*c);
                double sx = mx, sy = my, sz = mz;
                if (steep || c->move_ledge) {
                    sx = ox + mpq_class(c->from.x / XY_STEPS).get_d();
                    sy = oy + mpq_class(c->from.y / XY_STEPS).get_d();
                    // An alternate departure may snap inside the triangle, off the ledge's height profile.
                    if (cross(from, to, c->from) != 0) {
                        const ITri &tri = own.tris[t];
                        const V3 corners[3] = {own.verts[tri[0]], own.verts[tri[1]], own.verts[tri[2]]};
                        sz = plane_yards(corners, own.z_base, q).get_d();
                    } else {
                        sz = mpq_class(ledge_height(c->from) / Z_BASE_STEPS).get_d();
                    }
                }
                std::snprintf(line, sizeof line, "%s %d %d %.17g %.17g %.17g %d %d %d %.17g %.17g %.17g", kind, t, e,
                              sx, sy, sz, c->best->dr, c->best->dc, c->best->t, end[0], end[1], end[2]);
                out += line;
                for (const V3 &k : c->best->stored) {
                    std::snprintf(line, sizeof line, " %lld %lld %lld", (long long)k.x, (long long)k.y, (long long)k.z);
                    out += line;
                }
                std::snprintf(line, sizeof line, " %lld %lld %lld\n", (long long)c->best->z_base, (long long)q.x,
                              (long long)q.y);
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
