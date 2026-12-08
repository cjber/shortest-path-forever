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

// A riser at or below the higher stored endpoint can be stepped over. A raw wall above this permitted
// step height cannot intersect the body axis anywhere inside the encoded chord.
static bool wall_crosses_step(const Faces &faces, const P3 &p, const P3 &q, double high) {
    const Box box{std::min(p.x, q.x), std::min(p.y, q.y), std::min(p.z, q.z),
                  std::max(p.x, q.x), std::max(p.y, q.y), high};
    if (p.x == q.x && p.y == q.y) return false;
    const mpq_class x(p.x), y(p.y), z(p.z), dx = mpq_class(q.x) - x, dy = mpq_class(q.y) - y, dz = mpq_class(q.z) - z;
    const mpq_class length2 = dx * dx + dy * dy, upper(high), head(HEIGHT);
    // Intersect the wall with the vertical plane containing the chord, then clip the intersection
    // to the open body strip over the chord. Do this in rational coordinates, including coplanarity.
    for (int g : faces.near(box, 0)) {
        const Box &bounds = faces.box[g];
        if (bounds.x0 > box.x1 || bounds.x1 < box.x0 || bounds.y0 > box.y1 || bounds.y1 < box.y0 ||
            bounds.z0 >= std::max(p.z, q.z) + HEIGHT || bounds.z1 <= high || faces.source[g] == LIQUID ||
            faces.source[g] == WMO_LIQUID)
            continue;
        const Tri &tri = faces.tris[g];
        P3 n;
        normal(tri, n.x, n.y, n.z);
        if (std::abs(n.z) >= COS_STEEP * std::hypot(n.x, n.y, n.z)) continue;
        Q2 at[3];
        mpq_class side[3];
        for (int i = 0; i < 3; ++i) {
            const mpq_class tx = mpq_class(tri[i].x) - x, ty = mpq_class(tri[i].y) - y;
            side[i] = dx * ty - dy * tx;
            at[i] = {(dx * tx + dy * ty) / length2, mpq_class(tri[i].z)};
        }
        vector<Q2> span;
        for (int i = 0; i < 3; ++i) {
            const int j = (i + 1) % 3;
            const mpq_class &a = side[i], &b = side[j];
            if (a == 0) span.push_back(at[i]);
            if ((a < 0 && b > 0) || (a > 0 && b < 0)) {
                const mpq_class t = a / (a - b);
                span.push_back({at[i].x + t * (at[j].x - at[i].x), at[i].y + t * (at[j].y - at[i].y)});
            }
        }
        auto clip = [&](auto eval) {
            vector<Q2> next;
            for (size_t i = 0; i < span.size(); ++i) {
                const Q2 &a = span[i], &b = span[(i + 1) % span.size()];
                const mpq_class u = eval(a), v = eval(b);
                if (u >= 0) next.push_back(a);
                if ((u < 0 && v > 0) || (u > 0 && v < 0)) {
                    const mpq_class t = u / (u - v);
                    next.push_back({a.x + t * (b.x - a.x), a.y + t * (b.y - a.y)});
                }
            }
            span = std::move(next);
        };
        clip([](const Q2 &p) { return p.x; });
        clip([](const Q2 &p) { return mpq_class(1 - p.x); });
        clip([&](const Q2 &p) { return mpq_class(p.y - upper); });
        clip([&](const Q2 &p) { return mpq_class(z + p.x * dz + head - p.y); });
        if (span.empty()) continue;
        Q2 middle{0, 0};
        for (const Q2 &point : span) middle.x += point.x, middle.y += point.y;
        middle.x /= span.size(), middle.y /= span.size();
        if (middle.x > 0 && middle.x < 1 && middle.y > upper && middle.y < z + middle.x * dz + head) return true;
    }
    return false;
}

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

struct Q3 {
    mpq_class x, y, z;
};

// The point of triangle (a, b, c) nearest p in space, exactly: mesh_in.nearest_3d, operation for operation
static Q3 nearest_3d(const Q3 &p, const Q3 &a, const Q3 &b, const Q3 &c) {
    auto sub = [](const Q3 &u, const Q3 &v) { return Q3{u.x - v.x, u.y - v.y, u.z - v.z}; };
    auto dot = [](const Q3 &u, const Q3 &v) { return mpq_class(u.x * v.x + u.y * v.y + u.z * v.z); };
    auto at = [](const Q3 &o, const Q3 &u, const mpq_class &k) {
        return Q3{o.x + k * u.x, o.y + k * u.y, o.z + k * u.z};
    };
    Q3 ab = sub(b, a), ac = sub(c, a), ap = sub(p, a), bp = sub(p, b), cp = sub(p, c);
    mpq_class d1 = dot(ab, ap), d2 = dot(ac, ap), d3 = dot(ab, bp), d4 = dot(ac, bp);
    mpq_class d5 = dot(ab, cp), d6 = dot(ac, cp);
    if (d1 <= 0 && d2 <= 0) return a;
    if (d3 >= 0 && d4 <= d3) return b;
    if (d6 >= 0 && d5 <= d6) return c;
    mpq_class vc = d1 * d4 - d3 * d2, vb = d5 * d2 - d1 * d6, va = d3 * d6 - d5 * d4;
    if (vc <= 0 && d1 >= 0 && d3 <= 0) return at(a, ab, d1 / (d1 - d3));
    if (vb <= 0 && d2 >= 0 && d6 <= 0) return at(a, ac, d2 / (d2 - d6));
    if (va <= 0 && d4 - d3 >= 0 && d5 - d6 >= 0) return at(b, sub(c, b), (d4 - d3) / ((d4 - d3) + (d5 - d6)));
    mpq_class total = va + vb + vc;
    return at(at(a, ab, vb / total), ac, vc / total);
}

// The height in yards at stored (x, y) steps of the plane of a triangle with these stored corners on a tile of this
// height base: mesh_in.plane_z
static mpq_class plane_yards(const V3 s[3], i64 z_base, const L2 &p) {
    mpq_class det = (s[1].y - s[0].y) * (s[2].x - s[0].x) - (s[1].x - s[0].x) * (s[2].y - s[0].y);
    mpq_class u = mpq_class((s[1].y - s[0].y) * (p.x - s[0].x) - (s[1].x - s[0].x) * (p.y - s[0].y)) / det;
    mpq_class w = mpq_class((p.y - s[0].y) * (s[2].x - s[0].x) - (p.x - s[0].x) * (s[2].y - s[0].y)) / det;
    mpq_class z = s[0].z + u * (s[2].z - s[0].z) + w * (s[1].z - s[0].z);
    return frac(z_base, Z_BASE_STEPS) + z / Z_STEPS;
}

// Where a record leaving own triangle t from point p of its edge (steps from the tile's origin, Surf::lattice) stores
// its ledge: the triangle's stored lattice point nearest p, ties to the smaller (x, y)
static L2 stored_ledge(const Surf &own, int t, const Q2 &p) {
    const V3 s[3] = {own.verts[own.tris[t][0]], own.verts[own.tris[t][1]], own.verts[own.tris[t][2]]};
    return lattice_point({s[0].x, s[0].y}, {s[1].x, s[1].y}, {s[2].x, s[2].y}, p.x + XY_BIAS, p.y + XY_BIAS);
}

struct StoredMove {
    mpq_class drop;
    i64 run2;
    L2 landing;
    mpq_class ledge_height;
};

// Drop in yards and squared run in lattice steps between the stored ledge and landing. Match
// surface_falls.landing's snap of the written end before checking what MeshGraph.lua will decode.
static StoredMove stored_move(const Surf &own, int t, const L2 &ledge, const Landing &l, const double end[3], int r,
                              int c) {
    const V3 s[3] = {own.verts[own.tris[t][0]], own.verts[own.tris[t][1]], own.verts[own.tris[t][2]]};
    double ex = (end[0] - tile_origin_x(r + l.dr)) * XY_STEPS + XY_BIAS;
    double ey = (end[1] - tile_origin_x(c + l.dc)) * XY_STEPS + XY_BIAS;
    Q3 corner[3];
    for (int k = 0; k < 3; k++)
        corner[k] = {l.stored[k].x, l.stored[k].y,
                     (frac(l.z_base, Z_BASE_STEPS) + frac(l.stored[k].z, Z_STEPS)) * XY_STEPS};
    Q3 n = nearest_3d({ex, ey, mpq_class(end[2]) * XY_STEPS}, corner[0], corner[1], corner[2]);
    L2 landing = lattice_point({l.stored[0].x, l.stored[0].y}, {l.stored[1].x, l.stored[1].y},
                               {l.stored[2].x, l.stored[2].y}, n.x, n.y);
    const i64 dx = landing.x - ledge.x - l.dr * TILE_STEPS;
    const i64 dy = landing.y - ledge.y - l.dc * TILE_STEPS;
    const mpq_class start = plane_yards(s, own.z_base, ledge);
    return {start - plane_yards(l.stored, l.z_base, landing), dx * dx + dy * dy, landing, start};
}

// The body cannot drop through a closed gap in a surface that it cannot fit into: wherever its axis stands over such a
// gap the gap's rim lies strictly within the body's radius in plan, so the body's base rests on the rim and stops no
// lower than the rim's lowest point. A gap is a hole of the tile's surface (an inner ring of its open and wall edges,
// on no tile border, winding over itself nowhere in plan) every point of which is strictly within RADIUS of the ring,
// decided exactly. A fall off such a ring that lands lower than the ring's lowest corner is not baked; a step across it
// is.

// Is p strictly inside the gap (even-odd, which one_gap makes the gap; a point on the ring is within any radius of it)
static bool inside_ring(const vector<Q2> &ring, const Q2 &p) {
    bool in = false;
    for (size_t i = 0, n = ring.size(); i < n; i++) {
        const Q2 &a = ring[i], &b = ring[(i + 1) % n];
        if ((a.y > p.y) != (b.y > p.y) && p.x < a.x + (p.y - a.y) * (b.x - a.x) / (b.y - a.y)) in = !in;
    }
    return in;
}

// Is every point of the gap strictly within RADIUS of its ring: branch and bound over squares, the distance
// to the ring being 1-Lipschitz and a square of half side h lying within h sqrt 2 < 3h / 2 of its centre
static bool narrow(const vector<Q2> &ring) {
    const mpq_class radius = mpq_class(RADIUS) * XY_STEPS, radius2 = radius * radius;  // lattice steps
    mpq_class x0 = ring[0].x, x1 = x0, y0 = ring[0].y, y1 = y0;
    for (const Q2 &p : ring) {
        if (p.x < x0) x0 = p.x;
        if (p.x > x1) x1 = p.x;
        if (p.y < y0) y0 = p.y;
        if (p.y > y1) y1 = p.y;
    }
    mpq_class half = (x1 - x0 > y1 - y0 ? mpq_class(x1 - x0) : mpq_class(y1 - y0)) / 2;
    struct Square {
        Q2 c;
        mpq_class h;
    };
    vector<Square> todo = {{{(x0 + x1) / 2, (y0 + y1) / 2}, half}};
    // a square this small left undecided is a tie at the radius itself: the gap then counts as passable
    const mpq_class smallest = mpq_class(1, 1 << 20);
    while (!todo.empty()) {
        Square q = todo.back();
        todo.pop_back();
        mpq_class d2 = segment_d2(q.c, ring.back(), ring[0]);
        for (size_t i = 0; i + 1 < ring.size(); i++) {
            mpq_class d = segment_d2(q.c, ring[i], ring[i + 1]);
            if (d < d2) d2 = d;
        }
        bool in = inside_ring(ring, q.c);
        if (in && d2 >= radius2) return false;  // the body's axis fits here, clear of the rim
        mpq_class spread = 3 * q.h / 2, closer = radius - spread;
        if (closer > 0 && d2 < closer * closer) continue;  // every point of the square is within the radius
        if (!in && d2 > spread * spread) continue;         // the square lies wholly outside the polygon
        if (q.h < smallest) return false;
        mpq_class k = q.h / 2;
        for (int sx : {-1, 1})
            for (int sy : {-1, 1}) todo.push_back({{q.c.x + sx * k, q.c.y + sy * k}, k});
    }
    return true;
}

// Do the segments a b and c d cross at a point inside both
static bool segments_cross(const L2 &a, const L2 &b, const L2 &c, const L2 &d) {
    auto sign = [](i64 v) { return (v > 0) - (v < 0); };
    return sign(side(a, b, c)) * sign(side(a, b, d)) < 0 && sign(side(c, d, a)) * sign(side(c, d, b)) < 0;
}

// Does the clockwise ring bound one gap: every plan point winds 0 or -1 times about it. A ring may touch itself where
// two levels meet along a vertical step (the same plan point at two heights, or one plan segment walked down and back);
// it bounds one gap as long as no part of it winds over another. Exact: with no crossing inside edges, the edges over
// each vertical slab between consecutive corner x keep one order, and the winding steps by each edge's direction.
static bool one_gap(const vector<L2> &ring) {
    size_t n = ring.size();
    for (size_t i = 0; i < n; i++)
        for (size_t j = i + 2; j < n; j++)
            if (segments_cross(ring[i], ring[(i + 1) % n], ring[j], ring[(j + 1) % n])) return false;
    vector<i64> xs;
    for (const L2 &p : ring) xs.push_back(p.x);
    std::sort(xs.begin(), xs.end());
    xs.erase(std::unique(xs.begin(), xs.end()), xs.end());
    struct Cut {
        i128 y;  // the edge's height at the slab's middle, times twice its run
        i64 run;
        int dir;
    };
    auto below = [](const Cut &u, const Cut &v) { return u.y * v.run < v.y * u.run; };
    for (size_t k = 0; k + 1 < xs.size(); k++) {
        i64 mid2 = xs[k] + xs[k + 1];
        vector<Cut> cuts;
        for (size_t i = 0; i < n; i++) {
            L2 p = ring[i], q = ring[(i + 1) % n];
            int dir = p.x < q.x ? 1 : -1;
            if (q.x < p.x) std::swap(p, q);
            if (p.x > xs[k] || q.x < xs[k + 1]) continue;
            i64 run = q.x - p.x;
            cuts.push_back({(i128)2 * p.y * run + (i128)(q.y - p.y) * (mid2 - 2 * p.x), run, dir});
        }
        std::sort(cuts.begin(), cuts.end(), below);
        int w = 0;
        for (size_t i = 0; i < cuts.size();) {
            size_t j = i;
            while (j < cuts.size() && !below(cuts[i], cuts[j])) w += cuts[j++].dir;
            if (w != 0 && w != -1) return false;
            i = j;
        }
    }
    return true;
}

// Every edge (triangle, edge) on a narrow gap's ring, to the ring's lowest corner height (1/Z_BASE_STEPS yd). A ring
// leaves each edge round its head through the triangles sharing that corner, so a corner where several rings meet
// (two levels touching at one point) sends each ring on along its own surface.
static std::map<std::pair<int, int>, i64> narrow_gaps(const Surf &s, i64 z_unit) {
    // the boundary edge after te round its head: across the triangles that share that corner, to the next open or wall
    // edge (the surface's adjacency is symmetric and its corners shared, so every ring closes)
    auto next_edge = [&](std::pair<int, int> te) {
        int t = te.first, k = (te.second + 1) % 3, b = s.tris[t][k];
        while (s.adj[t][k] >= 0) {
            int u = s.adj[t][k], f = 0;
            while (f < 3 && !(s.tris[u][(f + 1) % 3] == b && s.tris[u][f] == s.tris[t][(k + 1) % 3])) f++;
            if (f == 3) throw std::runtime_error("adjacency is not symmetric");
            t = u, k = (f + 1) % 3;
        }
        return std::pair<int, int>{t, k};
    };
    auto head = [&](std::pair<int, int> te) { return s.tris[te.first][(te.second + 1) % 3]; };
    auto tail = [&](std::pair<int, int> te) { return s.tris[te.first][te.second]; };
    auto at = [&](int v) { return L2{s.verts[v].x, s.verts[v].y}; };
    std::set<std::pair<int, int>> used;
    std::map<std::pair<int, int>, i64> gaps;
    for (int t0 = 0; t0 < (int)s.tris.size(); t0++)
        for (int e0 = 0; e0 < 3; e0++) {
            std::pair<int, int> start = {t0, e0};
            if (s.adj[t0][e0] >= 0 || used.count(start)) continue;
            vector<std::pair<int, int>> loop;
            for (auto te = start; !used.count(te); te = next_edge(te)) {
                used.insert(te);
                loop.push_back(te);
            }
            vector<L2> ring;
            i128 area2 = 0;
            bool border = false;
            for (auto te : loop) {
                ring.push_back(at(tail(te)));
                border |= on_line(s.verts, s.tris[te.first], te.second) >= 0;
            }
            for (size_t i = 0, n = ring.size(); i < n; i++)
                area2 += (i128)ring[i].x * ring[(i + 1) % n].y - (i128)ring[(i + 1) % n].x * ring[i].y;
            if (border || area2 >= 0) continue;  // the tile's outline, or one crossing its border
            vector<Q2> poly;
            for (auto it = ring.rbegin(); it != ring.rend(); ++it) poly.push_back(q2(*it));
            if (!narrow(poly) || !one_gap(ring)) continue;  // a ring that winds over itself bounds no single gap
            i64 low = INT64_MAX;
            for (auto te : loop) low = std::min(low, s.z_base + z_unit * s.verts[tail(te)].z);
            for (auto te : loop) gaps[te] = low;
        }
    return gaps;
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
    // Heights are compared exactly, in 1/Z_BASE_STEPS yd: a stored height is its tile's base plus Z_UNIT a half yard.
    const i64 Z_UNIT = Z_BASE_STEPS / Z_STEPS;
    const mpq_class step_up = mpq_class(STEP_UP) * Z_BASE_STEPS, fall_safe = FALL_SAFE, drop_eps = DROP_EPS;  // yd
    const mpq_class reach2 = mpq_class(radius) * XY_STEPS * mpq_class(radius) * XY_STEPS;  // radius squared, in steps

    Surf own;
    if (!read_surf(surf_dir, map_id, r, c, own)) throw std::runtime_error("no surface for the tile");
    const std::map<std::pair<int, int>, i64> gaps = narrow_gaps(own, Z_UNIT);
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
            const vector<int> floor = floors(*s);
            for (int t = 0; t < (int)s->tris.size(); t++) {
                const ITri &tri = s->tris[t];
                Landing l = {dr, dc, t, {s->verts[tri[0]], s->verts[tri[1]], s->verts[tri[2]]}, s->z_base};
                l.source = s->source[t];
                l.la = s->lattice(tri[0], -dr, -dc), l.lb = s->lattice(tri[1], -dr, -dc);
                l.lc = s->lattice(tri[2], -dr, -dc);
                for (int k = 0; k < 3; k++) l.h[k] = s->z_base + Z_UNIT * l.stored[k].z;
                P3 a = s->world(tri[0]), b = s->world(tri[1]), c = s->world(tri[2]);
                l.world = {a, b, c};
                l.floor = floor[t];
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
                load_faces(raw_dir, map_id, r, c, faces, own_faces);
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
            auto stored_step = [&](const Contact &k) {
                double end[3];
                written(k, end);
                const L2 q = ledge_of(k);
                const Landing &l = *k.best;
                const StoredMove move = stored_move(own, t, q, l, end, r, c);
                if (abs(move.drop) > STEP_UP || mpq_class(move.run2) > reach2) return false;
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
                    if (floor == upper || wall_crosses_step(faces, start, landing, floor)) {
                        stats["blocked_encoded_step"]++;
                        any_walled = true;
                        if (!l.dr && !l.dc) refused.insert(l.t);
                        return false;
                    }
                }
                if (!l.dr && !l.dc) refused.erase(l.t);
                return true;
            };
            const vector<Contact> steps = step.choose_each([&](Contact &k) {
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
            });
            auto gap = gaps.find({t, e});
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
            if (steps.empty() && !fall.best) {
                if (any_walled) stats["walled"]++;
                continue;
            }
            vector<std::pair<const char *, const Contact *>> chosen;
            for (const Contact &k : steps) chosen.push_back({"step", &k});
            if (fall.best) chosen.push_back({"fall", &fall});
            for (auto [kind, c] : chosen) {
                stats[std::string(kind) + "s"]++;
                if (c->best->dr || c->best->dc) stats[std::string(kind) + "s_cross_tile"]++;
                double end[3];
                written(*c, end);
                // Write the contact's departure when a step needs it or the edge is steep.
                double sx = mx, sy = my, sz = mz;
                if (steep || c->move_ledge) {
                    sx = ox + mpq_class(c->from.x / XY_STEPS).get_d();
                    sy = oy + mpq_class(c->from.y / XY_STEPS).get_d();
                    sz = mpq_class(ledge_height(c->from) / Z_BASE_STEPS).get_d();
                }
                std::snprintf(line, sizeof line, "%s %d %d %.17g %.17g %.17g %d %d %d %.17g %.17g %.17g", kind, t, e,
                              sx, sy, sz, c->best->dr, c->best->dc, c->best->t, end[0], end[1], end[2]);
                out += line;
                for (const V3 &k : c->best->stored) {
                    std::snprintf(line, sizeof line, " %lld %lld %lld", (long long)k.x, (long long)k.y, (long long)k.z);
                    out += line;
                }
                const L2 q = ledge_of(*c);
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
