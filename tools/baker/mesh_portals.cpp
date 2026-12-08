// One tile's step portals from its compiled surface, its steps (tools/baker/surface_falls.cpp) and the raw faces:
// tools/baker/mesh_portals.py states the rule and reads the output.
//
//     mesh_portals SURFDIR RAWDIR FALLS MAP ROW COL OUT    # writes OUT: one portal per line, statistics to stdout
//
// A line: the ledge's triangle and edge, the landing's triangle and edge, then the flags (bit 0: walkable both ways).
// Every test is exact: the lattice and heights in integers, the body and the raw faces in rationals.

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
#include <sstream>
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

// An exact rational
struct Q {
    mpq_t v;
    Q() { mpq_init(v); }
    Q(long n) {
        mpq_init(v);
        mpq_set_si(v, n, 1);
    }
    Q(const Q &o) {
        mpq_init(v);
        mpq_set(v, o.v);
    }
    Q &operator=(const Q &o) {
        mpq_set(v, o.v);
        return *this;
    }
    ~Q() { mpq_clear(v); }
    static Q of(double d) {
        Q q;
        mpq_set_d(q.v, d);
        return q;
    }
    static Q frac(long n, unsigned long d) {
        Q q;
        mpq_set_si(q.v, n, d);
        mpq_canonicalize(q.v);
        return q;
    }
};
static Q operator+(const Q &a, const Q &b) {
    Q r;
    mpq_add(r.v, a.v, b.v);
    return r;
}
static Q operator-(const Q &a, const Q &b) {
    Q r;
    mpq_sub(r.v, a.v, b.v);
    return r;
}
static Q operator*(const Q &a, const Q &b) {
    Q r;
    mpq_mul(r.v, a.v, b.v);
    return r;
}
static Q operator/(const Q &a, const Q &b) {
    Q r;
    mpq_div(r.v, a.v, b.v);
    return r;
}
static int sgn(const Q &a) { return mpq_sgn(a.v); }
static bool operator<=(const Q &a, const Q &b) { return mpq_cmp(a.v, b.v) <= 0; }

// A point in the tile's lattice frame: x, y in lattice steps as the surface stores them, z in yards
struct Q3 {
    Q x, y, z;
};

// Does a plane through the face, or square to an axis, leave every hull point strictly on one side and the face on
// the other: a sufficient, exact proof the two are apart
static bool parted(const vector<Q3> &pts, const Q3 face[3]) {
    Q ux = face[1].x - face[0].x, uy = face[1].y - face[0].y, uz = face[1].z - face[0].z;
    Q wx = face[2].x - face[0].x, wy = face[2].y - face[0].y, wz = face[2].z - face[0].z;
    Q nx = uy * wz - uz * wy, ny = uz * wx - ux * wz, nz = ux * wy - uy * wx;
    if (sgn(nx) || sgn(ny) || sgn(nz)) {
        int below = 0, above = 0;
        for (const Q3 &p : pts) {
            int s = sgn(nx * (p.x - face[0].x) + ny * (p.y - face[0].y) + nz * (p.z - face[0].z));
            below += s < 0, above += s > 0;
        }
        if (below == (int)pts.size() || above == (int)pts.size()) return true;
    }
    for (Q Q3::*axis : {&Q3::x, &Q3::y, &Q3::z}) {
        Q lo = face[0].*axis, hi = lo;
        for (int k = 1; k < 3; k++) {
            if (face[k].*axis <= lo) lo = face[k].*axis;
            if (hi <= face[k].*axis) hi = face[k].*axis;
        }
        bool over = true, under = true;
        for (const Q3 &p : pts) over = over && !(p.*axis <= hi), under = under && !(lo <= p.*axis);
        if (over || under) return true;
    }
    return false;
}

// Phase one of the simplex with Bland's rule, exact over Q or a proposal over double. Columns: the structural ones
// given, then one artificial per row, then the right side (1, 1, 0, 0, 0); the last row holds the reduced costs of
// minimising the artificials' sum.
static int sgn(double a) { return (a > 0) - (a < 0); }
static bool less(const Q &a, const Q &b) { return mpq_cmp(a.v, b.v) < 0; }
static bool less(double a, double b) { return a < b; }
static bool same(const Q &a, const Q &b) { return mpq_equal(a.v, b.v); }
static bool same(double a, double b) { return a == b; }
typedef std::array<Q, 5> QCol;
typedef std::array<double, 5> DCol;
template <class N> struct Phase {
    static const int m = 5;
    int n, width;
    vector<vector<N>> T;
    vector<int> basis;
    explicit Phase(const vector<std::array<N, 5>> &A)
        : n((int)A.size()), width(n + m + 1), T(m + 1, vector<N>(width)), basis(m) {
        for (int j = 0; j < n; j++)
            for (int i = 0; i < m; i++) T[i][j] = A[j][i];
        T[0][width - 1] = N(1), T[1][width - 1] = N(1);
        for (int i = 0; i < m; i++) T[i][n + i] = N(1), basis[i] = n + i;
        for (int j = 0; j < width; j++) {
            if (j >= n && j < n + m) continue;
            N sum = N(0);
            for (int i = 0; i < m; i++) sum = sum - T[i][j];
            T[m][j] = sum;
        }
    }
    // Pivot until no reduced cost is negative (true) or no row bounds the entering column (false: only rounding
    // reaches it, the exact objective is bounded below by zero)
    bool run() {
        for (;;) {
            int enter = -1;
            for (int j = 0; j < n + m && enter < 0; j++)
                if (sgn(T[m][j]) < 0) enter = j;
            if (enter < 0) return true;
            int leave = -1;
            N best = N(0);
            for (int i = 0; i < m; i++) {
                if (sgn(T[i][enter]) <= 0) continue;
                N ratio = T[i][width - 1] / T[i][enter];
                if (leave < 0 || less(ratio, best) || (same(ratio, best) && basis[i] < basis[leave]))
                    leave = i, best = ratio;
            }
            if (leave < 0) return false;
            N pivot = T[leave][enter];
            for (int j = 0; j < width; j++) T[leave][j] = T[leave][j] / pivot;
            for (int i = 0; i <= m; i++) {
                if (i == leave || sgn(T[i][enter]) == 0) continue;
                N k = T[i][enter];
                for (int j = 0; j < width; j++) T[i][j] = T[i][j] - k * T[leave][j];
            }
            basis[leave] = enter;
        }
    }
};

// The body's hull: its points, and each as a column (1, 0, x, y, z) of the meeting system, exact and in double
struct Hull {
    vector<Q3> pts;
    vector<QCol> q;
    vector<DCol> d;
    void add(const Q3 &p) {
        pts.push_back(p);
        q.push_back({Q(1), Q(0), p.x, p.y, p.z});
        d.push_back({1, 0, mpq_get_d(p.x.v), mpq_get_d(p.y.v), mpq_get_d(p.z.v)});
    }
};

// Do the closed triangle `face` and the hull meet: convex weights on the hull's points and on the face's corners
// whose two points agree. Rows: the hull's weights sum to 1, the face's sum to 1, and x, y and z agree. Every answer
// is proved exactly: a parting plane (above, or the dual of a double simplex that ends with a positive sum), a
// meeting point (the basis a double simplex ends on, solved exactly), else the exact simplex.
static bool meets(const Hull &hull, const Q3 face[3]) {
    if (parted(hull.pts, face)) return false;
    vector<QCol> A = hull.q;
    vector<DCol> D = hull.d;
    for (int k = 0; k < 3; k++) {
        A.push_back({Q(0), Q(1), Q(0) - face[k].x, Q(0) - face[k].y, Q(0) - face[k].z});
        D.push_back({0, 1, -mpq_get_d(face[k].x.v), -mpq_get_d(face[k].y.v), -mpq_get_d(face[k].z.v)});
    }
    const int m = Phase<double>::m, n = (int)A.size();
    Phase<double> guess(D);
    if (guess.run()) {
        if (guess.T[m][guess.width - 1] < 0) {
            // positive sum: the duals y = 1 - (an artificial's reduced cost) give a normal (y2, y3, y4) every hull
            // point lies below and every face corner above; checked exactly, strictly
            Q nx = Q::of(1 - guess.T[m][n + 2]), ny = Q::of(1 - guess.T[m][n + 3]), nz = Q::of(1 - guess.T[m][n + 4]);
            auto along = [&](const Q &x, const Q &y, const Q &z) { return nx * x + ny * y + nz * z; };
            Q top = along(hull.pts[0].x, hull.pts[0].y, hull.pts[0].z);
            for (const Q3 &p : hull.pts) {
                Q v = along(p.x, p.y, p.z);
                if (less(top, v)) top = v;
            }
            bool apart = true;
            for (int k = 0; k < 3; k++) apart = apart && less(top, along(face[k].x, face[k].y, face[k].z));
            if (apart) return false;
        } else {
            // zero sum: solve the final basis exactly; nonnegative weights with every basic artificial at zero meet
            std::array<std::array<Q, m + 1>, m> M;
            for (int c = 0; c < m; c++) {
                int j = guess.basis[c];
                for (int i = 0; i < m; i++) M[i][c] = j < n ? A[j][i] : Q(j - n == i ? 1 : 0);
            }
            M[0][m] = Q(1), M[1][m] = Q(1);
            bool solved = true;
            for (int c = 0; c < m && solved; c++) {
                int p = c;
                while (p < m && sgn(M[p][c]) == 0) p++;
                if (p == m) {
                    solved = false;
                    break;
                }
                std::swap(M[p], M[c]);
                Q pivot = M[c][c];
                for (int j = c; j <= m; j++) M[c][j] = M[c][j] / pivot;
                for (int i = 0; i < m; i++) {
                    if (i == c || sgn(M[i][c]) == 0) continue;
                    Q k = M[i][c];
                    for (int j = c; j <= m; j++) M[i][j] = M[i][j] - k * M[c][j];
                }
            }
            for (int c = 0; c < m && solved; c++)
                solved = sgn(M[c][m]) >= 0 && (guess.basis[c] < n || sgn(M[c][m]) == 0);
            if (solved) return true;
        }
    }
    Phase<Q> exact(A);
    if (!exact.run()) throw std::runtime_error("phase one is bounded below by zero");
    return sgn(exact.T[m][exact.width - 1]) == 0;
}

// Squared plan distance from lattice point p to the segment a to b, exact
static Q dist2(const L2 &p, const L2 &a, const L2 &b) {
    i64 ex = b.x - a.x, ey = b.y - a.y, px = p.x - a.x, py = p.y - a.y;
    i64 len2 = ex * ex + ey * ey, dot = px * ex + py * ey;
    if (dot <= 0) return Q(px * px + py * py);
    if (dot >= len2) {
        i64 qx = p.x - b.x, qy = p.y - b.y;
        return Q(qx * qx + qy * qy);
    }
    i64 cross = px * ey - py * ex;  // distance^2 = cross^2 / len2
    return Q(cross) * Q(cross) / Q(len2);
}

// The point of triangle (a, b, c) nearest p in space, exactly: the corner, edge or face region p projects into, found
// from the barycentric signs (mesh_in.nearest_3d, operation for operation)
static Q3 nearest(const Q3 &p, const Q3 &a, const Q3 &b, const Q3 &c) {
    auto sub = [](const Q3 &u, const Q3 &v) { return Q3{u.x - v.x, u.y - v.y, u.z - v.z}; };
    auto dot = [](const Q3 &u, const Q3 &v) { return u.x * v.x + u.y * v.y + u.z * v.z; };
    auto at = [](const Q3 &o, const Q3 &u, const Q &k) { return Q3{o.x + k * u.x, o.y + k * u.y, o.z + k * u.z}; };
    Q3 ab = sub(b, a), ac = sub(c, a), ap = sub(p, a), bp = sub(p, b), cp = sub(p, c);
    Q d1 = dot(ab, ap), d2 = dot(ac, ap), d3 = dot(ab, bp), d4 = dot(ac, bp), d5 = dot(ab, cp), d6 = dot(ac, cp);
    if (sgn(d1) <= 0 && sgn(d2) <= 0) return a;
    if (sgn(d3) >= 0 && d4 <= d3) return b;
    if (sgn(d6) >= 0 && d5 <= d6) return c;
    Q vc = d1 * d4 - d3 * d2, vb = d5 * d2 - d1 * d6, va = d3 * d6 - d5 * d4;
    if (sgn(vc) <= 0 && sgn(d1) >= 0 && sgn(d3) <= 0) return at(a, ab, d1 / (d1 - d3));
    if (sgn(vb) <= 0 && sgn(d2) >= 0 && sgn(d6) <= 0) return at(a, ac, d2 / (d2 - d6));
    if (sgn(va) <= 0 && sgn(d4 - d3) >= 0 && sgn(d5 - d6) >= 0)
        return at(b, sub(c, b), (d4 - d3) / ((d4 - d3) + (d5 - d6)));
    Q total = va + vb + vc;
    return at(at(a, ab, vb / total), ac, vc / total);
}

// The lattice point in the closed counter-clockwise triangle of plan corners a, b, c nearest (px, py), ties to the
// smaller (x, y) (mesh_in.lattice_point): squares of growing radius around p, until every point outside the square is
// farther than the best found (not merely as far: a tie there may be the smaller), since p is within half a step of
// the square's centre
static L2 lattice_point(const L2 &a, const L2 &b, const L2 &c, const Q &px, const Q &py) {
    auto round = [](const Q &q) {
        Q h = q + Q::frac(1, 2);
        mpz_t f;
        mpz_init(f);
        mpz_fdiv_q(f, mpq_numref(h.v), mpq_denref(h.v));
        i64 n = mpz_get_si(f);
        mpz_clear(f);
        return n;
    };
    i64 cx = round(px), cy = round(py);
    bool found = false;
    Q best;
    L2 at{0, 0};
    for (i64 r = 0; !found || !less(best, Q::frac((2 * r - 1) * (2 * r - 1), 4)); r++)
        for (i64 i = cx - r; i <= cx + r; i++)
            for (i64 j = cy - r; j <= cy + r; j += std::llabs(i - cx) < r ? 2 * r : 1) {
                L2 p{i, j};
                if (side(a, b, p) < 0 || side(b, c, p) < 0 || side(c, a, p) < 0) continue;
                Q d = (Q(i) - px) * (Q(i) - px) + (Q(j) - py) * (Q(j) - py);
                if (!found || less(d, best) || (!less(best, d) && (i < at.x || (i == at.x && j < at.y))))
                    found = true, best = d, at = p;
            }
    return at;
}

int main(int argc, char **argv) {
    if (argc != 8) {
        std::fprintf(stderr, "usage: mesh_portals SURFDIR RAWDIR FALLS MAP ROW COL OUT\n");
        return 2;
    }
    init_constants();
    EXACT = new Exact();
    std::string surf_dir = argv[1], raw_dir = argv[2];
    int map_id = std::atoi(argv[4]), r = std::atoi(argv[5]), c = std::atoi(argv[6]);
    Surf own;
    if (!read_surf(surf_dir, map_id, r, c, own, true)) throw std::runtime_error("no surface for the tile");
    Faces faces;
    vector<int> own_faces;
    load_faces(raw_dir, map_id, r, c, faces, own_faces);

    // The lattice frame: world x is the tile's origin plus (lattice - XY_BIAS) / XY_STEPS, the origin (ORIGIN - row)
    // * TILE_STEPS steps from the world's
    auto frame_x = [&](double w, int rc) { return Q::of(w) * Q(XY_STEPS) - Q((ORIGIN - rc) * TILE_STEPS) + Q(XY_BIAS); };
    Q z_base = Q::frac(own.z_base, Z_BASE_STEPS);
    // A portal admits a continuum of crossings, so the witnessed step's endpoints cannot certify it.
    // The extreme of every original support plane over an edge is at one of its two encoded ends.
    auto rim_height = [&](int triangle, int v0, int v1) {
        std::pair<Q, Q> bounds;
        bool first = true;
        for (int id : own.provenance[triangle]) {
            const Tri &face = faces.tris.at(id);
            const Q ax = frame_x(face[0].x, r), ay = frame_x(face[0].y, c);
            const Q bx = frame_x(face[1].x, r) - ax, by = frame_x(face[1].y, c) - ay;
            const Q cx = frame_x(face[2].x, r) - ax, cy = frame_x(face[2].y, c) - ay;
            const Q det = bx * cy - by * cx;
            if (!sgn(det)) throw std::runtime_error("vertical portal support plane");
            const Q az = Q::of(face[0].z), bz = Q::of(face[1].z) - az, cz = Q::of(face[2].z) - az;
            for (int v : {v0, v1}) {
                const V3 &p = own.verts[v];
                const Q x = Q(p.x) - ax, y = Q(p.y) - ay;
                const Q z = az + (bz * (x * cy - y * cx) + cz * (bx * y - by * x)) / det;
                if (first || z <= bounds.first) bounds.first = z;
                if (first || bounds.second <= z) bounds.second = z;
                first = false;
            }
        }
        if (first) throw std::runtime_error("missing portal support planes");
        return bounds;
    };
    auto height = [&](int v) { return z_base + Q::frac(own.verts[v].z, Z_STEPS); };
    auto lat = [&](int v) { return own.lattice(v, 0, 0); };
    vector<std::pair<Q, Q>> body;  // the body polygon's corners in lattice steps
    for (auto &d : BODY_XY) body.push_back({Q::of(d.first) * Q(XY_STEPS), Q::of(d.second) * Q(XY_STEPS)});
    Q step = Q::of(STEP), top = Q::of(HEIGHT);

    // The body standing at corner v: its polygon from STEP to HEIGHT over the corner's height. The build's blocked
    // rule (surface_build_geometry.h) tilts the body by the floor's slope in the frame lifted off the floor, which
    // is this level prism in the tile's own frame.
    auto stand = [&](int v, Hull &out) {
        Q x(own.verts[v].x), y(own.verts[v].y), h = height(v);
        for (auto &[dx, dy] : body) {
            out.add({x + dx, y + dy, h + step});
            out.add({x + dx, y + dy, h + top});
        }
    };

    std::ifstream in(argv[3]);
    std::string line;
    if (!std::getline(in, line) || line.rfind("radius ", 0) != 0) throw std::runtime_error("not a falls file");
    double radius = std::strtod(line.c_str() + 7, nullptr);
    Q reach2 = Q::of(radius) * Q(XY_STEPS) * Q::of(radius) * Q(XY_STEPS);

    std::map<std::string, i64> stats;
    for (const char *key : {"steps", "cross_tile", "ledge_not_open", "ledge_taken", "no_facing", "height", "width",
                            "walled", "raw_height", "portals", "two_way", "star"})
        stats[key] = 0;
    // the steps' portals, one per ledge: ledge triangle and edge, landing triangle and edge, walkable back. An edge
    // steps onto each floor in reach (surface_falls), and the stored format holds one portal a ledge
    // (mesh_sections.encode_portals), so the edge's first step in the falls file to pass takes it and its other steps
    // stay records.
    vector<std::array<int, 5>> found;
    std::set<std::pair<int, int>> taken;
    for (int row = 0; std::getline(in, line); row++) {
        std::istringstream s(line);
        std::string kind;
        int t, e, dr, dc, u;
        double mx, my, mz, lx, ly, lz;
        s >> kind >> t >> e >> mx >> my >> mz >> dr >> dc >> u >> lx >> ly >> lz;
        if (kind != "step") continue;
        stats["steps"]++;
        if (dr || dc) {
            stats["cross_tile"]++;
            continue;
        }
        if (e < 0 || e > 2) throw std::runtime_error("row " + std::to_string(row) + ": no edge " + std::to_string(e));
        // a portal's ledge is an open edge like its landing: a joined ledge already crosses by its join, and the
        // stored format numbers ledges among the open edges only (mesh_sections.open_edges)
        if (own.adj[t][e] != OPEN || own.joined.count({t, e}) || on_line(own.verts, own.tris[t], e) >= 0) {
            stats["ledge_not_open"]++;
            continue;
        }
        if (taken.count({t, e})) {
            stats["ledge_taken"]++;
            continue;
        }
        int va = own.tris[t][e], vb = own.tris[t][(e + 1) % 3];
        L2 a = lat(va), b = lat(vb);
        // the landing as the step stores it (surface_falls.landing): u's lattice point nearest, in plan, u's point
        // nearest the row's landing in space, from the same doubles
        double ex = (lx - tile_origin_x(r)) * XY_STEPS + XY_BIAS, ey = (ly - tile_origin_x(c)) * XY_STEPS + XY_BIAS;
        Q3 corner[3];
        for (int k = 0; k < 3; k++) {
            const V3 &v = own.verts[own.tris[u][k]];
            corner[k] = {Q(v.x), Q(v.y), (Q::frac(own.z_base, Z_BASE_STEPS) + Q::frac(v.z, Z_STEPS)) * Q(XY_STEPS)};
        }
        Q3 near = nearest({Q::of(ex), Q::of(ey), Q::of(lz) * Q(XY_STEPS)}, corner[0], corner[1], corner[2]);
        L2 stored = lattice_point({own.verts[own.tris[u][0]].x, own.verts[own.tris[u][0]].y},
                                  {own.verts[own.tris[u][1]].x, own.verts[own.tris[u][1]].y},
                                  {own.verts[own.tris[u][2]].x, own.verts[own.tris[u][2]].y}, near.x, near.y);
        L2 land{stored.x - XY_BIAS, stored.y - XY_BIAS};
        // the landing's star: the triangles reached from u across edges through the landing, so the surface around it
        // by its own adjacency, never a floor that only touches it. A landing triangle other than u is ground, where
        // the walk from the crossing on to the landing is free, and the landing leads on into u at no length.
        vector<int> star{u};
        for (size_t i = 0; i < star.size(); i++) {
            int w = star[i];
            for (int k = 0; k < 3; k++) {
                int n = own.adj[w][k];
                if (n < 0 || std::find(star.begin(), star.end(), n) != star.end()) continue;
                L2 p = lat(own.tris[w][k]), q = lat(own.tris[w][(k + 1) % 3]);
                if (side(p, q, land) == 0 && std::min(p.x, q.x) <= land.x && land.x <= std::max(p.x, q.x) &&
                    std::min(p.y, q.y) <= land.y && land.y <= std::max(p.y, q.y))
                    star.push_back(n);
            }
        }
        // landing edges that face the ledge (each on the other's outward side), nearest the row's landing first
        double px = (lx - tile_origin_x(r)) * XY_STEPS, py = (ly - tile_origin_x(c)) * XY_STEPS;
        vector<std::tuple<double, int, int>> facing;
        for (int w : star) {
            if (w != u && own.cls[w] != GROUND) continue;
            for (int f = 0; f < 3; f++) {
                if (own.adj[w][f] != OPEN || own.joined.count({w, f}) || on_line(own.verts, own.tris[w], f) >= 0)
                    continue;
                L2 p = lat(own.tris[w][f]), q = lat(own.tris[w][(f + 1) % 3]);
                if (side(a, b, p) > 0 || side(a, b, q) > 0 || side(p, q, a) > 0 || side(p, q, b) > 0) continue;
                // the quad a, b, p, q turns one way at each corner (its turns are these four signs) and has area
                if (side(a, b, p) == 0 && side(a, b, q) == 0) continue;
                double dx = q.x - p.x, dy = q.y - p.y, len2 = dx * dx + dy * dy;
                double k = std::max(0.0, std::min(1.0, ((px - p.x) * dx + (py - p.y) * dy) / len2));
                facing.push_back({std::hypot(p.x + k * dx - px, p.y + k * dy - py), w, f});
            }
        }
        if (facing.empty()) {
            stats["no_facing"]++;
            continue;
        }
        std::sort(facing.begin(), facing.end());
        const char *refused = nullptr;
        for (auto [d, w, f] : facing) {
            int vc = own.tris[w][f], vd = own.tris[w][(f + 1) % 3];
            L2 p = lat(vc), q = lat(vd);
            // a crossing's rise is a ledge height less a landing height, each linear along its edge: extreme at the
            // four pairs of ends
            bool level = true;
            for (int x : {va, vb})
                for (int y : {vc, vd}) level = level && std::llabs(own.verts[x].z - own.verts[y].z) <= STEP_UP * Z_STEPS;
            if (!level) {
                refused = "height";
                continue;
            }
            // every ledge point within the falls radius of the landing (distance to a segment is convex in the
            // point, so the ends decide); both ways for a portal walked back
            if (!(dist2(a, p, q) <= reach2 && dist2(b, p, q) <= reach2)) {
                refused = "width";
                continue;
            }
            bool back = dist2(p, a, b) <= reach2 && dist2(q, a, b) <= reach2 &&
                        (own.cls[w] == GROUND || (own.cls[w] == STEEP && !uphill_only(own, w, f)));
            const auto source = rim_height(t, va, vb), landing = rim_height(w, vc, vd);
            const Q rise = Q::of(STEP_UP);
            if (!(landing.second - source.first <= rise && source.second - landing.first <= rise)) {
                refused = "raw_height";
                continue;
            }
            // the swept body: every crossing's body lies in the hull of the bodies standing at the four ends
            Hull hull;
            for (int v : {va, vb, vc, vd}) stand(v, hull);
            double x0 = INFINITY, y0 = INFINITY, x1 = -INFINITY, y1 = -INFINITY;
            for (int v : {va, vb, vc, vd}) {
                P3 o = own.world(v);
                x0 = std::min(x0, o.x), y0 = std::min(y0, o.y), x1 = std::max(x1, o.x), y1 = std::max(y1, o.y);
            }
            double zlo = INFINITY, zhi = -INFINITY;
            for (const Q3 &h : hull.pts) {
                double z = mpq_get_d(h.z.v);
                zlo = std::min(zlo, z), zhi = std::max(zhi, z);
            }
            bool walled = false;
            const double pad = 0.01;  // yd: the box test only skips faces, the simplex decides
            for (int g : faces.near(Box{x0, y0, zlo, x1, y1, zhi}, REACH + pad)) {
                const Box &o = faces.box[g];
                if (o.x0 > x1 + REACH + pad || o.x1 < x0 - REACH - pad || o.y0 > y1 + REACH + pad ||
                    o.y1 < y0 - REACH - pad || o.z0 > zhi + pad || o.z1 < zlo - pad)
                    continue;
                if (faces.source[g] == LIQUID || faces.source[g] == WMO_LIQUID) continue;
                Q3 face[3];
                for (int k = 0; k < 3; k++)
                    face[k] = {frame_x(faces.tris[g][k].x, r), frame_x(faces.tris[g][k].y, c),
                               Q::of(faces.tris[g][k].z)};
                if (meets(hull, face)) {
                    walled = true;
                    break;
                }
            }
            if (walled) {
                refused = "walled";
                continue;
            }
            found.push_back({t, e, w, f, back ? 1 : 0});
            taken.insert({t, e});
            if (w != u) stats["star"]++;
            refused = nullptr;
            break;
        }
        if (refused) stats[refused]++;
    }
    // A pair of edges is stored once: a step walked from each of the two edges is one row, the one whose ledge has
    // the lower key, walkable both ways since each way passed as a step.
    std::map<std::array<int, 4>, size_t> at;
    for (size_t i = 0; i < found.size(); i++) at[{found[i][0], found[i][1], found[i][2], found[i][3]}] = i;
    std::string out;
    char buf[128];
    for (auto [t, e, u, f, back] : found) {
        auto mirror = at.find({u, f, t, e});
        if (mirror != at.end()) {
            if (u * 3 + f < t * 3 + e) continue;
            back = 1;
        }
        stats["portals"]++;
        if (back) stats["two_way"]++;
        std::snprintf(buf, sizeof buf, "%d %d %d %d %d\n", t, e, u, f, back);
        out += buf;
    }
    std::string tmp = std::string(argv[7]) + ".tmp";
    {
        std::ofstream f(tmp, std::ios::binary);
        f.write(out.data(), (std::streamsize)out.size());
        if (!f) throw std::runtime_error("cannot write " + tmp);
    }
    if (std::rename(tmp.c_str(), argv[7]) != 0) throw std::runtime_error("cannot rename " + tmp);
    for (auto &[k, v] : stats) std::printf("%s %lld\n", k.c_str(), (long long)v);
    return 0;
}
