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
    if (!read_surf(surf_dir, map_id, r, c, own)) throw std::runtime_error("no surface for the tile");
    Faces faces;
    vector<int> own_faces;
    load_faces(raw_dir, map_id, r, c, faces, own_faces);

    // The lattice frame: world x is the tile's origin plus (lattice - XY_BIAS) / XY_STEPS, the origin (31 - row)
    // * 8000 steps from the world's
    auto frame_x = [&](double w, int rc) { return Q::of(w) * Q(XY_STEPS) - Q((31 - rc) * TILE_STEPS) + Q(XY_BIAS); };
    Q z_base = Q::frac(own.z_base, Z_BASE_STEPS);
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
    for (const char *key : {"steps", "cross_tile", "no_facing", "height", "width", "walled", "portals",
                            "two_way"})
        stats[key] = 0;
    // the steps' portals, one per ledge: ledge triangle and edge, landing triangle and edge, walkable back
    vector<std::array<int, 5>> found;
    for (int row = 0; std::getline(in, line); row++) {
        std::istringstream s(line);
        std::string kind;
        int t, dr, dc, u;
        double mx, my, mz, lx, ly, lz;
        s >> kind >> t >> mx >> my >> mz >> dr >> dc >> u >> lx >> ly >> lz;
        if (kind != "step") continue;
        stats["steps"]++;
        if (dr || dc) {
            stats["cross_tile"]++;
            continue;
        }
        // the ledge: the edge of t whose midpoint the falls stage wrote, in the same doubles
        int e = -1;
        for (int k = 0; k < 3; k++) {
            P3 a = own.world(own.tris[t][k]), b = own.world(own.tris[t][(k + 1) % 3]);
            if ((a.x + b.x) / 2 == mx && (a.y + b.y) / 2 == my && (a.z + b.z) / 2 == mz) e = k;
        }
        if (e < 0) throw std::runtime_error("row " + std::to_string(row) + ": no edge of its triangle at its ledge");
        int va = own.tris[t][e], vb = own.tris[t][(e + 1) % 3];
        L2 a = lat(va), b = lat(vb);
        // landing edges that face the ledge (each on the other's outward side), nearest the row's landing first
        double px = (lx - tile_origin_x(r)) * XY_STEPS, py = (ly - tile_origin_x(c)) * XY_STEPS;
        vector<std::pair<double, int>> facing;
        for (int f = 0; f < 3; f++) {
            if (own.adj[u][f] != OPEN || own.joined.count({u, f}) || on_line(own.verts, own.tris[u], f) >= 0)
                continue;
            L2 p = lat(own.tris[u][f]), q = lat(own.tris[u][(f + 1) % 3]);
            if (side(a, b, p) > 0 || side(a, b, q) > 0 || side(p, q, a) > 0 || side(p, q, b) > 0) continue;
            // the quad a, b, p, q turns one way at each corner (its turns are these four signs) and has area
            if (side(a, b, p) == 0 && side(a, b, q) == 0) continue;
            double ex = q.x - p.x, ey = q.y - p.y, len2 = ex * ex + ey * ey;
            double k = std::max(0.0, std::min(1.0, ((px - p.x) * ex + (py - p.y) * ey) / len2));
            facing.push_back({std::hypot(p.x + k * ex - px, p.y + k * ey - py), f});
        }
        if (facing.empty()) {
            stats["no_facing"]++;
            continue;
        }
        std::sort(facing.begin(), facing.end());
        const char *refused = nullptr;
        for (auto [d, f] : facing) {
            int vc = own.tris[u][f], vd = own.tris[u][(f + 1) % 3];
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
                        (own.cls[u] == GROUND || (own.cls[u] == STEEP && !uphill_only(own, u, f)));
            // the swept body: every crossing's body lies in the hull of the bodies standing at the four ends
            Hull hull;
            for (int v : {va, vb, vc, vd}) stand(v, hull);
            double x0 = INFINITY, y0 = INFINITY, x1 = -INFINITY, y1 = -INFINITY;
            for (int v : {va, vb, vc, vd}) {
                P3 w = own.world(v);
                x0 = std::min(x0, w.x), y0 = std::min(y0, w.y), x1 = std::max(x1, w.x), y1 = std::max(y1, w.y);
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
            found.push_back({t, e, u, f, back ? 1 : 0});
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
