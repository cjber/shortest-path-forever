// One tile's walkable surface from the client's raw triangles: tools/baker/surface_gen.py's build_tile, compiled.
//
// Every step follows surface_gen.py and mesh_in.py operation for operation, so the tile it writes equals the Python
// build's exactly (tools/surface_build_test.py holds the two together). The rules are documented there; this file
// documents only what C++ must do to give Python's numbers:
//
//   * Python's sum() of floats is Neumaier's compensated sum (CPython 3.12 on, bltinmodule.c builtin_sum_impl), so
//     area2 and orient3d's determinant use py_sum.
//   * math.hypot is CPython's own vector_norm (mathmodule.c), not libm's hypot: py_hypot.
//   * round() rounds half to even: std::nearbyint in the default rounding mode.
//   * float(Fraction) is correctly rounded: orient3d's exact fallback is exact rational arithmetic (GMP) rounded once
//     to nearest (MPFR). simplify's Fractions are exact ratios of integers, compared by cross-multiplying in 128 bits.
//   * Build with -ffp-contract=off and no fast-math, so no multiply-add is fused, and with -fno-builtin-sin and
//     -fno-builtin-cos, so the body's corners come from the same libm calls Python makes.
//
//     surface_build RAWDIR MAP ROW COL OUT     # writes OUT (the format surface_build.py reads)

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

// ---------------------------------------------------------------------------------------------------------------
// Constants: surface_gen.py and mesh_in.py

static const double TILE = 1600.0 / 3.0;
static const i64 XY_STEPS = 15, TILE_STEPS = 8000, XY_BIAS = 16, Z_STEPS = 2, Z_BASE_STEPS = 256;
static const i64 BORDER_TOLERANCE = 1;
static const double SEAM_OVERLAP = 2, STEP_UP = 2.0;
static const int GROUND = 0, STEEP = 1, WATER = 2, OCEAN = 3, NONE = -1;
static const int OPEN = -1, WALL = -2;
static const int TERRAIN = 0, LIQUID = 1, WMO = 2, DOODAD = 3, WMO_LIQUID = 4, INTERIOR = 0x80;
static const int LIQUID_WATER = 0x01, LIQUID_OCEAN = 0x02, LIQUID_MAGMA = 0x04, LIQUID_SLIME = 0x08;
static const double TAN_STEEP = 1.8493990;
static const double STEP = 2.0;
static const double RADIUS = 0.388999998569489;
static const double HEIGHT = 2.03128;
static const double BUCKET = 8.0;
static const i64 JOIN_CELL = 16;
static const i64 INDEX_BUCKET = 128;
static double COS_WALK, COS_STEEP, REACH;
static int SIDES;
static vector<std::pair<double, double>> BODY_XY;  // the body polygon's corners, (dx, dy)

static void init_constants() {
    uint32_t bits = 0x3F248DBB;
    float f;
    std::memcpy(&f, &bits, 4);
    COS_WALK = f;
    COS_STEEP = 1 / std::sqrt(1 + TAN_STEEP * TAN_STEEP);
    for (int n = 3;; n++)
        if (RADIUS * (1 / std::cos(M_PI / n) - 1) <= 0.5 / XY_STEPS) {
            SIDES = n;
            break;
        }
    REACH = RADIUS / std::cos(M_PI / SIDES);
    for (int k = 0; k < SIDES; k++)
        BODY_XY.push_back({REACH * std::cos(2 * M_PI * k / SIDES), REACH * std::sin(2 * M_PI * k / SIDES)});
}

// ---------------------------------------------------------------------------------------------------------------
// Python's numerics

// sum() of floats: the first item added to the int 0, then Neumaier's compensated sum of the rest
struct PySum {
    double f = 0.0, c = 0.0;
    bool started = false;
    void add(double x) {
        if (!started) {
            f = 0.0 + x;
            started = true;
            return;
        }
        double t = f + x;
        if (std::fabs(f) >= std::fabs(x))
            c += (f - t) + x;
        else
            c += (x - t) + f;
        f = t;
    }
    double value() const {
        if (!started) return 0.0;
        return (c != 0.0 && std::isfinite(c)) ? f + c : f;
    }
};

// math.hypot(x, y): CPython's vector_norm
static double py_hypot(double x, double y) {
    double v[2] = {std::fabs(x), std::fabs(y)};
    double mx = std::max(v[0], v[1]);
    if (std::isinf(mx)) return mx;
    if (std::isnan(v[0]) || std::isnan(v[1])) return NAN;
    if (mx == 0.0) return mx;
    int max_e;
    std::frexp(mx, &max_e);
    if (max_e < -1023) throw std::runtime_error("hypot of subnormals");
    double scale = std::ldexp(1.0, -max_e);
    double csum = 1.0, frac1 = 0.0, frac2 = 0.0;
    for (int i = 0; i < 2; i++) {
        double xi = v[i] * scale;
        double hi = xi * xi, lo = std::fma(xi, xi, -hi);
        double s = csum + hi, z = s - csum, slo = hi - z;
        csum = s;
        frac1 += lo;
        frac2 += slo;
    }
    double h = std::sqrt(csum - 1.0 + (frac1 + frac2));
    double hi = -h * h, lo = std::fma(-h, h, -hi);
    double s = csum + hi, z = s - csum, slo = hi - z;
    csum = s;
    frac1 += lo;
    frac2 += slo;
    double xx = csum - 1.0 + (frac1 + frac2);
    h += xx / (2.0 * h);
    return h / scale;
}

static inline i64 py_round(double x) { return (i64)std::nearbyint(x); }
static inline i64 floordiv(i64 a, i64 b) {
    i64 q = a / b;
    if ((a % b != 0) && ((a < 0) != (b < 0))) q--;
    return q;
}

// An exact non-negative-denominator fraction of integers, compared exactly
struct Frac {
    i64 n = 0, d = 1;
};
static inline bool frac_lt(const Frac &a, const Frac &b) { return (i128)a.n * b.d < (i128)b.n * a.d; }
static inline bool frac_le(const Frac &a, const Frac &b) { return (i128)a.n * b.d <= (i128)b.n * a.d; }
static inline bool frac_eq(const Frac &a, const Frac &b) { return (i128)a.n * b.d == (i128)b.n * a.d; }

// ---------------------------------------------------------------------------------------------------------------
// Geometry over floats: surface_gen.py's plane and polygon helpers

struct P3 {
    double x, y, z;
};
struct P2 {
    double x, y;
};
typedef std::array<P3, 3> Tri;
typedef vector<P2> Poly2;
typedef vector<P3> Poly3;

static inline bool p2_less(const P2 &a, const P2 &b) { return a.x < b.x || (a.x == b.x && a.y < b.y); }
static inline bool p2_eq(const P2 &a, const P2 &b) { return a.x == b.x && a.y == b.y; }
static inline bool p3_eq(const P3 &a, const P3 &b) { return a.x == b.x && a.y == b.y && a.z == b.z; }
static inline bool p3_less(const P3 &a, const P3 &b) {
    if (a.x != b.x) return a.x < b.x;
    if (a.y != b.y) return a.y < b.y;
    return a.z < b.z;
}

static void normal(const Tri &t, double &nx, double &ny, double &nz) {
    double ux = t[1].x - t[0].x, uy = t[1].y - t[0].y, uz = t[1].z - t[0].z;
    double vx = t[2].x - t[0].x, vy = t[2].y - t[0].y, vz = t[2].z - t[0].z;
    nx = uy * vz - uz * vy;
    ny = uz * vx - ux * vz;
    nz = ux * vy - uy * vx;
}

struct Plane {
    double gx, gy, c;
};
static Plane plane(const Tri &t) {
    double nx, ny, nz;
    normal(t, nx, ny, nz);
    double gx = -nx / nz, gy = -ny / nz;
    return {gx, gy, t[0].z - gx * t[0].x - gy * t[0].y};
}

static int floor_class(const Tri &t, int source, int liquid) {
    if (source == LIQUID || source == WMO_LIQUID) {
        if (liquid & LIQUID_OCEAN) return OCEAN;
        return (liquid & LIQUID_WATER) && !(liquid & (LIQUID_MAGMA | LIQUID_SLIME)) ? WATER : NONE;
    }
    double nx, ny, nz;
    normal(t, nx, ny, nz);
    double length = std::sqrt(nx * nx + ny * ny + nz * nz);
    if (length == 0) return NONE;
    double up = nz / length;
    return up > COS_WALK ? GROUND : up > COS_STEEP ? STEEP : NONE;
}

static inline P2 lerp(const P2 &a, const P2 &b, double t) { return {a.x + t * (b.x - a.x), a.y + t * (b.y - a.y)}; }
static inline P3 lerp(const P3 &a, const P3 &b, double t) {
    return {a.x + t * (b.x - a.x), a.y + t * (b.y - a.y), a.z + t * (b.z - a.z)};
}

// clip: the part of a polygon where the linear function f is at least zero
template <class P, class F>
static vector<P> clip(const vector<P> &poly, F f) {
    vector<P> out;
    size_t n = poly.size();
    for (size_t i = 0; i < n; i++) {
        const P &p = poly[i], &q = poly[(i + 1) % n];
        double fp = f(p), fq = f(q);
        if (fp >= 0) out.push_back(p);
        if ((fp > 0 && 0 > fq) || (fp < 0 && 0 < fq)) {
            double t = fp / (fp - fq);
            out.push_back(lerp(p, q, t));
        }
    }
    return out;
}

template <class P>
static double area2(const vector<P> &poly) {
    PySum s;
    size_t n = poly.size();
    for (size_t i = 0; i < n; i++) {
        const P &a = poly[(i + n - 1) % n], &b = poly[i];
        s.add(a.x * b.y - b.x * a.y);
    }
    return s.value();
}

static inline double left_of(const P2 &a, const P2 &b, double px, double py) {
    return (b.x - a.x) * (py - a.y) - (b.y - a.y) * (px - a.x);
}

// Counter-clockwise convex hull (monotone chain) of points deduplicated as Python's set keeps them (first equal wins)
static Poly2 hull(Poly2 pts) {
    std::stable_sort(pts.begin(), pts.end(), p2_less);
    pts.erase(std::unique(pts.begin(), pts.end(), p2_eq), pts.end());
    if (pts.size() < 3) return pts;
    Poly2 out;
    auto half = [&](auto begin, auto end) {
        Poly2 h;
        for (auto it = begin; it != end; ++it) {
            const P2 &p = *it;
            while (h.size() >= 2 && left_of(h[h.size() - 2], h[h.size() - 1], p.x, p.y) <= 0) h.pop_back();
            h.push_back(p);
        }
        h.pop_back();
        out.insert(out.end(), h.begin(), h.end());
    };
    half(pts.begin(), pts.end());
    half(pts.rbegin(), pts.rend());
    return out;
}

static Poly2 intersect(Poly2 poly, const Poly2 &convex) {
    size_t n = convex.size();
    for (size_t i = 0; i < n; i++) {
        const P2 a = convex[i], b = convex[(i + 1) % n];
        poly = clip(poly, [&](const P2 &p) { return left_of(a, b, p.x, p.y); });
        if (poly.size() < 3) return {};
    }
    return poly;
}

static vector<Poly2> subtract(const Poly2 &start, const Poly2 &hole) {
    if (area2(intersect(start, hole)) <= 0) return {start};
    vector<Poly2> out;
    Poly2 poly = start;
    size_t n = hole.size();
    for (size_t i = 0; i < n; i++) {
        const P2 a = hole[i], b = hole[(i + 1) % n];
        Poly2 outside = clip(poly, [&](const P2 &p) { return -left_of(a, b, p.x, p.y); });
        if (area2(outside) > 0) out.push_back(outside);
        poly = clip(poly, [&](const P2 &p) { return left_of(a, b, p.x, p.y); });
    }
    return out;
}

// ---------------------------------------------------------------------------------------------------------------
// orient3d: Shewchuk's first error bound, else the exact determinant rounded once to nearest

static const double EPSILON = std::ldexp(1.0, -53);
static const double O3D_ERRBOUND = (7 + 56 * EPSILON) * EPSILON;

struct Exact {
    mpq_t v[12], adx, ady, adz, bdx, bdy, bdz, cdx, cdy, cdz, t1, t2, t3, acc;
    mpfr_t r;
    Exact() {
        for (auto &q : v) mpq_init(q);
        for (mpq_t *q : {&adx, &ady, &adz, &bdx, &bdy, &bdz, &cdx, &cdy, &cdz, &t1, &t2, &t3, &acc}) mpq_init(*q);
        mpfr_init2(r, 53);
    }
    double det(const P3 &a, const P3 &b, const P3 &c, const P3 &d) {
        const double in[12] = {a.x, a.y, a.z, b.x, b.y, b.z, c.x, c.y, c.z, d.x, d.y, d.z};
        for (int i = 0; i < 12; i++) mpq_set_d(v[i], in[i]);
        mpq_sub(adx, v[0], v[9]), mpq_sub(ady, v[1], v[10]), mpq_sub(adz, v[2], v[11]);
        mpq_sub(bdx, v[3], v[9]), mpq_sub(bdy, v[4], v[10]), mpq_sub(bdz, v[5], v[11]);
        mpq_sub(cdx, v[6], v[9]), mpq_sub(cdy, v[7], v[10]), mpq_sub(cdz, v[8], v[11]);
        mpq_set_ui(acc, 0, 1);
        // adz * (bdx * cdy - cdx * bdy) + bdz * (cdx * ady - adx * cdy) + cdz * (adx * bdy - bdx * ady)
        auto term = [&](mpq_t z, mpq_t p1, mpq_t p2, mpq_t q1, mpq_t q2) {
            mpq_mul(t1, p1, p2);
            mpq_mul(t2, q1, q2);
            mpq_sub(t3, t1, t2);
            mpq_mul(t3, z, t3);
            mpq_add(acc, acc, t3);
        };
        term(adz, bdx, cdy, cdx, bdy);
        term(bdz, cdx, ady, adx, cdy);
        term(cdz, adx, bdy, bdx, ady);
        mpfr_set_q(r, acc, MPFR_RNDN);
        return mpfr_get_d(r, MPFR_RNDN);
    }
};
static Exact *EXACT;

static double orient3d(const P3 &a, const P3 &b, const P3 &c, const P3 &d) {
    if (p3_eq(d, a) || p3_eq(d, b) || p3_eq(d, c)) return 0.0;
    double adx = a.x - d.x, ady = a.y - d.y, adz = a.z - d.z;
    double bdx = b.x - d.x, bdy = b.y - d.y, bdz = b.z - d.z;
    double cdx = c.x - d.x, cdy = c.y - d.y, cdz = c.z - d.z;
    double zs[3] = {adz, bdz, cdz};
    double ps[3] = {bdx * cdy, cdx * ady, adx * bdy};
    double qs[3] = {cdx * bdy, adx * cdy, bdx * ady};
    PySum value, permanent;
    for (int i = 0; i < 3; i++) value.add(zs[i] * (ps[i] - qs[i]));
    for (int i = 0; i < 3; i++) permanent.add(std::fabs(zs[i]) * (std::fabs(ps[i]) + std::fabs(qs[i])));
    double v = value.value();
    if (std::fabs(v) > O3D_ERRBOUND * permanent.value()) return v;
    return EXACT->det(a, b, c, d);
}

static Poly3 lifted(const Tri &t, const Tri &floor) {
    const P3 &a = floor[0], &b = floor[1], &c = floor[2];
    double area = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
    Poly3 out;
    for (const P3 &p : t) out.push_back({p.x, p.y, -orient3d(a, b, c, p) / area});
    return out;
}

static Poly2 shadow_of(const Poly3 &part) {
    Poly2 pts;
    for (const P3 &p : part) pts.push_back({p.x, p.y});
    return hull(pts);
}
static bool usable(const Poly2 &s) { return s.size() >= 3 && area2(s) > 0; }

static Poly2 covered(const Poly3 &face) {
    Poly3 part = clip(clip(face, [](const P3 &p) { return p.z; }), [](const P3 &p) { return HEIGHT - p.z; });
    Poly2 s = shadow_of(part);
    return usable(s) ? s : Poly2{};
}

static Poly2 blocked(const Poly3 &face, const Plane &floor_plane) {
    double gx = floor_plane.gx, gy = floor_plane.gy;
    P3 body[64];
    int nb = 0;
    for (auto &d : BODY_XY) {
        double rise = gx * d.first + gy * d.second;
        body[nb++] = {d.first, d.second, STEP - rise};
        body[nb++] = {d.first, d.second, HEIGHT - rise};
    }
    P3 above[192], below[192];
    int na = 0, nbl = 0;
    Poly2 section;
    for (const P3 &p : face)
        for (int k = 0; k < nb; k++) {
            P3 s = {p.x - body[k].x, p.y - body[k].y, p.z - body[k].z};
            if (s.z > 0)
                above[na++] = s;
            else if (s.z < 0)
                below[nbl++] = s;
            else
                section.push_back({s.x, s.y});
        }
    if (!na && !nbl) return {};
    for (int i = 0; i < na; i++)
        for (int j = 0; j < nbl; j++) {
            const P3 &a = above[i], &b = below[j];
            double t = a.z / (a.z - b.z);
            section.push_back({a.x + t * (b.x - a.x), a.y + t * (b.y - a.y)});
        }
    Poly2 s = hull(section);
    return usable(s) ? s : Poly2{};
}

static Poly2 under(const Poly3 &face) {
    Poly2 s = shadow_of(clip(face, [](const P3 &p) { return p.z; }));
    return usable(s) ? s : Poly2{};
}

static vector<Poly2> bed(const Poly3 &liquid, const vector<const Poly3 *> &solids) {
    Poly2 shadow = under(liquid);
    if (shadow.empty()) return {};
    Tri lt = {liquid[0], liquid[1], liquid[2]};
    Plane pl = plane(lt);
    vector<Poly2> pieces = {shadow};
    for (const Poly3 *solid : solids) {
        Poly3 between = clip(clip(*solid, [](const P3 &p) { return p.z; }),
                             [&](const P3 &p) { return pl.gx * p.x + pl.gy * p.y + pl.c - p.z; });
        Poly2 shield = shadow_of(between);
        if (shield.size() >= 3 && area2(shield) > 0) {
            vector<Poly2> next;
            for (auto &piece : pieces)
                for (auto &part : subtract(piece, shield)) next.push_back(part);
            pieces.swap(next);
        }
    }
    return pieces;
}

// ---------------------------------------------------------------------------------------------------------------
// The tile's faces

static double tile_origin_x(int r) { return (31 - r) * TILE; }

struct TriKeyHash {
    size_t operator()(const std::pair<Tri, int> &k) const {
        size_t h = (size_t)k.second * 0x9E3779B97F4A7C15ull;
        for (const P3 &p : k.first)
            for (double v : {p.x, p.y, p.z}) {
                double w = v == 0 ? 0.0 : v;  // -0.0 equals 0.0, as in a Python tuple
                uint64_t b;
                std::memcpy(&b, &w, 8);
                h ^= b + 0x9E3779B97F4A7C15ull + (h << 6) + (h >> 2);
            }
        return h;
    }
};
struct TriKeyEq {
    bool operator()(const std::pair<Tri, int> &a, const std::pair<Tri, int> &b) const {
        if (a.second != b.second) return false;
        for (int i = 0; i < 3; i++)
            if (!p3_eq(a.first[i], b.first[i])) return false;
        return true;
    }
};

struct Box {
    double x0, y0, z0, x1, y1, z1;
};

struct Faces {
    vector<Tri> tris;
    vector<int> source, liquid;
    vector<char> interior;
    vector<Box> box;
    std::unordered_map<i64, vector<int>> cells;
    std::unordered_set<std::pair<Tri, int>, TriKeyHash, TriKeyEq> seen;

    static i64 cell_key(i64 i, i64 j) { return (i << 32) ^ (j & 0xffffffff); }

    bool add(const Tri &t, int src, int liq) {
        if (!seen.insert({t, src | (liq << 8)}).second) return false;
        int f = (int)tris.size();
        Box b = {std::min({t[0].x, t[1].x, t[2].x}), std::min({t[0].y, t[1].y, t[2].y}),
                 std::min({t[0].z, t[1].z, t[2].z}), std::max({t[0].x, t[1].x, t[2].x}),
                 std::max({t[0].y, t[1].y, t[2].y}), std::max({t[0].z, t[1].z, t[2].z})};
        tris.push_back(t);
        source.push_back(src & ~INTERIOR);
        interior.push_back((src & INTERIOR) != 0);
        liquid.push_back(liq);
        box.push_back(b);
        for (i64 i = (i64)std::floor(b.x0 / BUCKET); i <= (i64)std::floor(b.x1 / BUCKET); i++)
            for (i64 j = (i64)std::floor(b.y0 / BUCKET); j <= (i64)std::floor(b.y1 / BUCKET); j++)
                cells[cell_key(i, j)].push_back(f);
        return true;
    }

    vector<int> near(const Box &b, double reach) const {
        vector<int> found;
        for (i64 i = (i64)std::floor((b.x0 - reach) / BUCKET); i <= (i64)std::floor((b.x1 + reach) / BUCKET); i++)
            for (i64 j = (i64)std::floor((b.y0 - reach) / BUCKET); j <= (i64)std::floor((b.y1 + reach) / BUCKET);
                 j++) {
                auto it = cells.find(cell_key(i, j));
                if (it != cells.end()) found.insert(found.end(), it->second.begin(), it->second.end());
            }
        std::sort(found.begin(), found.end());
        found.erase(std::unique(found.begin(), found.end()), found.end());
        return found;
    }
};

static bool read_rawtri(const std::string &path, vector<float> &coords, vector<uint8_t> &source,
                        vector<uint8_t> &liquid) {
    std::ifstream in(path, std::ios::binary);
    if (!in) return false;
    std::string packed((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    std::string raw;
    z_stream zs{};
    if (inflateInit(&zs) != Z_OK) throw std::runtime_error("zlib init");
    zs.next_in = (Bytef *)packed.data();
    zs.avail_in = (uInt)packed.size();
    char buf[1 << 16];
    int ret;
    do {
        zs.next_out = (Bytef *)buf;
        zs.avail_out = sizeof buf;
        ret = inflate(&zs, Z_NO_FLUSH);
        if (ret != Z_OK && ret != Z_STREAM_END) throw std::runtime_error("zlib: " + path);
        raw.append(buf, sizeof buf - zs.avail_out);
    } while (ret != Z_STREAM_END);
    inflateEnd(&zs);
    if (raw.compare(0, 4, "RTRI") != 0) throw std::runtime_error("not a rawtri file: " + path);
    uint32_t version, count;
    std::memcpy(&version, raw.data() + 4, 4);
    std::memcpy(&count, raw.data() + 8, 4);
    if (version != 2) throw std::runtime_error("unsupported rawtri version: " + path);
    if (raw.size() != 12 + 38 * (size_t)count) throw std::runtime_error("rawtri length disagrees: " + path);
    coords.resize(9 * (size_t)count);
    std::memcpy(coords.data(), raw.data() + 12, 36 * (size_t)count);
    source.assign(raw.begin() + 12 + 36 * count, raw.begin() + 12 + 37 * count);
    liquid.assign(raw.begin() + 12 + 37 * count, raw.end());
    return true;
}

static std::string tile_path(const std::string &dir, int map_id, int r, int c) {
    char name[64];
    std::snprintf(name, sizeof name, "/%d/%02d_%02d.rawtri", map_id, r, c);
    return dir + name;
}

static void load_faces(const std::string &dir, int map_id, int r, int c, Faces &faces, vector<int> &own) {
    double ox = tile_origin_x(r), oy = tile_origin_x(c);
    double lo_x = ox - REACH, lo_y = oy - REACH, hi_x = ox + TILE + REACH, hi_y = oy + TILE + REACH;
    for (int dr : {0, -1, 1})
        for (int dc : {0, -1, 1}) {
            vector<float> co;
            vector<uint8_t> src, liq;
            if (!read_rawtri(tile_path(dir, map_id, r + dr, c + dc), co, src, liq)) continue;
            bool self = dr == 0 && dc == 0;
            for (size_t f = 0; f < src.size(); f++) {
                const float *v = &co[9 * f];
                if (!self && (std::max({v[0], v[3], v[6]}) < lo_x || std::min({v[0], v[3], v[6]}) > hi_x ||
                              std::max({v[1], v[4], v[7]}) < lo_y || std::min({v[1], v[4], v[7]}) > hi_y))
                    continue;
                Tri t = {P3{v[0], v[1], v[2]}, P3{v[3], v[4], v[5]}, P3{v[6], v[7], v[8]}};
                size_t before = faces.tris.size();
                faces.add(t, src[f], liq[f]);
                if (self && faces.tris.size() > before) own.push_back((int)before);
            }
        }
}

// ---------------------------------------------------------------------------------------------------------------
// floor_pieces

struct Kept {
    int f, cls;
    vector<Poly2> pieces;
    Plane plane;
};

static vector<Poly2> floor_pieces(const Faces &faces, int f, int cls, bool strip, Plane &floor_plane) {
    const Tri &tri = faces.tris[f];
    const Box &box = faces.box[f];
    floor_plane = plane(tri);
    bool liquid = cls == WATER || cls == OCEAN;
    Poly2 first = {{tri[0].x, tri[0].y}, {tri[1].x, tri[1].y}, {tri[2].x, tri[2].y}};
    if (area2(first) < 0) std::reverse(first.begin(), first.end());
    vector<Poly2> pieces = {first};
    struct Near {
        int g;
        Poly3 face;
        double wmin, wmax;
    };
    vector<Near> nearby;
    for (int g : faces.near(box, REACH)) {
        const Box &o = faces.box[g];
        if (g == f || o.x0 > box.x1 + REACH || o.x1 < box.x0 - REACH || o.y0 > box.y1 + REACH ||
            o.y1 < box.y0 - REACH)
            continue;
        Poly3 face = lifted(faces.tris[g], tri);
        double lo = std::min({face[0].z, face[1].z, face[2].z}), hi = std::max({face[0].z, face[1].z, face[2].z});
        nearby.push_back({g, std::move(face), lo, hi});
    }
    bool map_liquid = faces.source[f] == LIQUID;
    double slope = py_hypot(floor_plane.gx, floor_plane.gy) * REACH;
    for (const Near &n : nearby) {
        int g = n.g;
        vector<Poly2> holes;
        int sg = faces.source[g];
        if (sg == LIQUID || sg == WMO_LIQUID) {
            if (!liquid && n.wmax > 0 && !(faces.interior[f] && sg == LIQUID)) {
                vector<const Poly3 *> solids;
                for (const Near &h : nearby)
                    if (faces.source[h.g] == TERRAIN && h.wmax > 0) solids.push_back(&h.face);
                for (auto &p : bed(n.face, solids)) holes.push_back(p);
            } else if (liquid && n.wmin == 0 && n.wmax == 0 && g < f) {
                holes.push_back(shadow_of(n.face));
            }
        } else {
            if (map_liquid && sg == TERRAIN && n.wmax > 0) holes.push_back(under(n.face));
            if (n.wmax > 0 && n.wmin < HEIGHT) holes.push_back(covered(n.face));
            if (!strip && n.wmax > STEP - slope && n.wmin < HEIGHT + slope) holes.push_back(blocked(n.face, floor_plane));
            if (n.wmin == 0 && n.wmax == 0 && g < f &&
                floor_class(faces.tris[g], faces.source[g], faces.liquid[g]) != NONE)
                holes.push_back(shadow_of(n.face));
        }
        for (const Poly2 &hole : holes) {
            if (hole.size() < 3 || area2(hole) <= 0) continue;
            vector<Poly2> next;
            for (auto &piece : pieces)
                for (auto &part : subtract(piece, hole)) next.push_back(std::move(part));
            pieces.swap(next);
            if (pieces.empty()) return {};
        }
    }
    return pieces;
}

// ---------------------------------------------------------------------------------------------------------------
// risers

struct EdgeKey {
    P3 a, b;
    bool operator==(const EdgeKey &o) const { return p3_eq(a, o.a) && p3_eq(b, o.b); }
};
struct EdgeKeyHash {
    size_t operator()(const EdgeKey &k) const {
        size_t h = 0;
        for (double v : {k.a.x, k.a.y, k.a.z, k.b.x, k.b.y, k.b.z}) {
            double w = v == 0 ? 0.0 : v;
            uint64_t b;
            std::memcpy(&b, &w, 8);
            h ^= b + 0x9E3779B97F4A7C15ull + (h << 6) + (h >> 2);
        }
        return h;
    }
};
static std::array<EdgeKey, 3> raw_edges(const Tri &t) {
    std::array<EdgeKey, 3> out;
    for (int i = 0; i < 3; i++) {
        const P3 &p = t[i], &q = t[(i + 1) % 3];
        out[i] = p3_less(q, p) ? EdgeKey{q, p} : EdgeKey{p, q};
    }
    return out;
}

static std::unordered_set<int> risers(const Faces &faces, const vector<int> &own,
                                      const std::unordered_map<int, int> &floor_of) {
    std::unordered_map<EdgeKey, vector<int>, EdgeKeyHash> by_edge;
    for (int f : own)
        for (auto &k : raw_edges(faces.tris[f])) by_edge[k].push_back(f);
    std::set<int> leaning;
    for (int f : own) {
        if (floor_of.count(f) || faces.source[f] == LIQUID || faces.source[f] == WMO_LIQUID) continue;
        double nx, ny, nz;
        normal(faces.tris[f], nx, ny, nz);
        if (nz > 0) leaning.insert(f);
    }
    std::unordered_set<int> out, done;
    for (int start : leaning) {
        if (done.count(start)) continue;
        vector<int> group, todo = {start};
        done.insert(start);
        while (!todo.empty()) {
            int f = todo.back();
            todo.pop_back();
            group.push_back(f);
            for (auto &k : raw_edges(faces.tris[f]))
                for (int g : by_edge[k])
                    if (leaning.count(g) && !done.count(g)) {
                        done.insert(g);
                        todo.push_back(g);
                    }
        }
        double low = INFINITY, high = -INFINITY;
        for (int f : group)
            for (const P3 &p : faces.tris[f]) low = std::min(low, p.z), high = std::max(high, p.z);
        if (high - low > STEP) continue;
        auto treads = [&](double height) {
            std::set<int> s;
            for (int f : group)
                for (auto &k : raw_edges(faces.tris[f]))
                    if (k.a.z == height && k.b.z == height)
                        for (int g : by_edge[k])
                            if (floor_of.count(g)) s.insert(g);
            return s;
        };
        std::set<int> bottom = treads(low), top = treads(high);
        bool any = false;
        for (int b : bottom)
            for (int t : top)
                if (b != t) any = true;
        if (any) out.insert(group.begin(), group.end());
    }
    return out;
}

// ---------------------------------------------------------------------------------------------------------------
// Integer mesh helpers: mesh_in.py

struct V3 {
    i64 x, y, z;
};
typedef std::array<int, 3> ITri;

static inline i64 icross(const V3 &o, const V3 &a, const V3 &b) {
    return (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x);
}
static inline bool icontains(const V3 &p, const V3 &a, const V3 &b, const V3 &c) {
    return icross(a, b, p) >= 0 && icross(b, c, p) >= 0 && icross(c, a, p) >= 0;
}

static bool ear_clip(const vector<V3> &verts, vector<int> ring, vector<ITri> &out) {
    out.clear();
    while (ring.size() > 3) {
        size_t n = ring.size();
        bool cut = false;
        for (size_t i = 0; i < n; i++) {
            int a = ring[(i + n - 1) % n], b = ring[i], c = ring[(i + 1) % n];
            const V3 &pa = verts[a], &pb = verts[b], &pc = verts[c];
            if (icross(pa, pb, pc) <= 0) continue;
            bool inside = false;
            for (int u : ring)
                if (u != a && u != b && u != c && icontains(verts[u], pa, pb, pc)) {
                    inside = true;
                    break;
                }
            if (inside) continue;
            out.push_back({a, b, c});
            ring.erase(ring.begin() + i);
            cut = true;
            break;
        }
        if (!cut) return false;
    }
    if (icross(verts[ring[0]], verts[ring[1]], verts[ring[2]]) > 0) {
        out.push_back({ring[0], ring[1], ring[2]});
        return true;
    }
    return false;
}

// ---------------------------------------------------------------------------------------------------------------
// weld

struct Corner {
    double x, y;
    int v;
};

static bool pixel_span(const Corner &p, const Corner &q, i64 hx, i64 hy, double &s0, double &s1) {
    if (q.x < p.x || (q.x == p.x && q.y < p.y)) {
        double a, b;
        if (!pixel_span(q, p, hx, hy, a, b)) return false;
        s0 = 1 - b;
        s1 = 1 - a;
        return true;
    }
    double t0 = 0.0, t1 = 1.0;
    const double pk[2] = {p.x, p.y}, qk[2] = {q.x, q.y};
    const i64 h[2] = {hx, hy};
    for (int k = 0; k < 2; k++) {
        double d = qk[k] - pk[k];
        if (d == 0) {
            if (py_round(pk[k]) != h[k]) return false;
            continue;
        }
        double a = ((double)h[k] - 0.5 - pk[k]) / d, b = ((double)h[k] + 0.5 - pk[k]) / d;
        if (a > b) std::swap(a, b);
        t0 = std::max(t0, a);
        t1 = std::min(t1, b);
        if (t0 > t1) return false;
    }
    if (t0 == t1)
        for (int k = 0; k < 2; k++)
            if (py_round(pk[k] + t0 * (qk[k] - pk[k])) != h[k]) return false;
    s0 = t0;
    s1 = t1;
    return true;
}

static vector<vector<int>> simple_rings(const vector<int> &ring) {
    vector<vector<int>> out;
    vector<int> stack;
    std::unordered_map<int, size_t> at;
    for (int v : ring) {
        auto it = at.find(v);
        if (it != at.end()) {
            size_t k = it->second;
            out.emplace_back(stack.begin() + k, stack.end());
            for (size_t i = k + 1; i < stack.size(); i++) at.erase(stack[i]);
            stack.resize(k + 1);
        } else {
            at[v] = stack.size();
            stack.push_back(v);
        }
    }
    out.push_back(stack);
    vector<vector<int>> kept;
    for (auto &r : out)
        if (r.size() >= 3) kept.push_back(r);
    return kept;
}

struct KeyHash {
    size_t operator()(const std::tuple<i64, i64, i64> &k) const {
        return std::get<0>(k) * 0x9E3779B97F4A7C15ull ^ std::get<1>(k) * 0xC2B2AE3D27D4EB4Full ^
               std::get<2>(k) * 0x165667B19E3779F9ull;
    }
};

struct Stats {
    vector<std::pair<std::string, double>> items;  // in Python's insertion order
    vector<bool> is_float;
    void add(const std::string &k, double v, bool fl = false) {
        for (size_t i = 0; i < items.size(); i++)
            if (items[i].first == k) {
                items[i].second += v;
                return;
            }
        items.push_back({k, v});
        is_float.push_back(fl);
    }
    void set(const std::string &k, double v, bool fl = false) {
        for (size_t i = 0; i < items.size(); i++)
            if (items[i].first == k) {
                items[i].second = v;
                return;
            }
        items.push_back({k, v});
        is_float.push_back(fl);
    }
};

struct Welded {
    vector<V3> verts;
    vector<ITri> tris;
    vector<int> cls, poly;
};

static void weld(const Faces &faces, const vector<Kept> &kept, double ox, double oy, i64 z_base, Stats &stats,
                 Welded &w) {
    std::unordered_map<std::tuple<i64, i64, i64>, int, KeyHash> index;
    auto steps_x = [&](double x) { return (x - ox) * XY_STEPS + XY_BIAS; };
    auto steps_y = [&](double y) { return (y - oy) * XY_STEPS + XY_BIAS; };
    double zb = (double)z_base / Z_BASE_STEPS;
    auto vertex = [&](double x, double y, double z) {
        std::tuple<i64, i64, i64> key = {py_round(steps_x(x)), py_round(steps_y(y)), py_round((z - zb) * Z_STEPS)};
        auto it = index.find(key);
        if (it != index.end()) return it->second;
        int id = (int)w.verts.size();
        index.emplace(key, id);
        w.verts.push_back({std::get<0>(key), std::get<1>(key), std::get<2>(key)});
        return id;
    };
    size_t n = kept.size();
    // by_vertex and group: the kept faces sharing a raw vertex with each
    std::unordered_map<EdgeKey, int, EdgeKeyHash> vid;  // raw vertex -> id, keyed as a degenerate edge
    vector<vector<int>> by_vertex;
    vector<std::array<int, 3>> face_vertices(n);
    for (size_t i = 0; i < n; i++) {
        const Tri &t = faces.tris[kept[i].f];
        int ids[3], m = 0;
        for (const P3 &p : t) {
            auto r = vid.emplace(EdgeKey{p, p}, (int)by_vertex.size());
            if (r.second) by_vertex.emplace_back();
            int id = r.first->second;
            bool dup = false;
            for (int k = 0; k < m; k++) dup |= ids[k] == id;
            if (!dup) {
                ids[m++] = id;
                by_vertex[id].push_back((int)i);
            }
        }
        for (int k = 0; k < 3; k++) face_vertices[i][k] = k < m ? ids[k] : -1;
    }
    vector<vector<int>> group(n);
    for (size_t i = 0; i < n; i++) {
        vector<int> &g = group[i];
        for (int id : face_vertices[i])
            if (id >= 0) g.insert(g.end(), by_vertex[id].begin(), by_vertex[id].end());
        std::sort(g.begin(), g.end());
        g.erase(std::unique(g.begin(), g.end()), g.end());
    }
    vector<vector<vector<Corner>>> corners(n);
    for (size_t i = 0; i < n; i++) {
        const Plane &pl = kept[i].plane;
        for (const Poly2 &piece : kept[i].pieces) {
            vector<Corner> cs;
            for (const P2 &p : piece)
                cs.push_back({steps_x(p.x), steps_y(p.y), vertex(p.x, p.y, pl.gx * p.x + pl.gy * p.y + pl.c)});
            corners[i].push_back(std::move(cs));
        }
    }
    vector<int> parent(w.verts.size());
    for (size_t v = 0; v < parent.size(); v++) parent[v] = (int)v;
    auto root = [&](int v) {
        while (parent[v] != v) {
            parent[v] = parent[parent[v]];
            v = parent[v];
        }
        return v;
    };
    auto xy_key = [&](int v) { return (w.verts[v].x << 32) ^ (w.verts[v].y & 0xffffffff); };
    for (size_t i = 0; i < n; i++) {
        std::unordered_map<i64, int> cell;
        for (int j : group[i])
            for (auto &piece : corners[j])
                for (const Corner &c : piece) {
                    int first = cell.emplace(xy_key(c.v), c.v).first->second;
                    int a = root(first), b = root(c.v);
                    parent[std::max(a, b)] = std::min(a, b);
                }
    }
    struct Hot {
        i64 x, y;
        int v;
    };
    for (size_t i = 0; i < n; i++) {
        vector<Hot> hot;
        {
            std::unordered_map<i64, size_t> seen;
            for (int j : group[i])
                for (auto &piece : corners[j])
                    for (const Corner &c : piece) {
                        int r = root(c.v);
                        auto it = seen.find(xy_key(c.v));
                        if (it == seen.end()) {
                            seen.emplace(xy_key(c.v), hot.size());
                            hot.push_back({w.verts[c.v].x, w.verts[c.v].y, r});
                        } else
                            hot[it->second].v = r;
                    }
        }
        for (auto &piece : corners[i]) {
            vector<int> ring;
            size_t m = piece.size();
            for (size_t k = 0; k < m; k++) {
                const Corner &p = piece[k], &q = piece[(k + 1) % m];
                double lo_x = std::min(p.x, q.x) - 0.5, hi_x = std::max(p.x, q.x) + 0.5;
                double lo_y = std::min(p.y, q.y) - 0.5, hi_y = std::max(p.y, q.y) + 0.5;
                struct Cross {
                    double t0, t1;
                    int v;
                };
                vector<Cross> crossed;
                for (const Hot &h : hot) {
                    double s0, s1;
                    if (lo_x <= h.x && h.x <= hi_x && lo_y <= h.y && h.y <= hi_y && pixel_span(p, q, h.x, h.y, s0, s1))
                        crossed.push_back({s0, s1, h.v});
                }
                std::sort(crossed.begin(), crossed.end(), [](const Cross &a, const Cross &b) {
                    if (a.t0 != b.t0) return a.t0 < b.t0;
                    if (a.t1 != b.t1) return a.t1 < b.t1;
                    return a.v < b.v;
                });
                for (auto &c : crossed) ring.push_back(c.v);
            }
            vector<int> dedup;
            for (size_t k = 0; k < ring.size(); k++)
                if (ring[k] != ring[(k + ring.size() - 1) % ring.size()]) dedup.push_back(ring[k]);
            for (auto &loop : simple_rings(dedup)) {
                i64 a2 = 0;
                for (size_t k = 0; k < loop.size(); k++) {
                    const V3 &a = w.verts[loop[(k + loop.size() - 1) % loop.size()]], &b = w.verts[loop[k]];
                    a2 += a.x * b.y - b.x * a.y;
                }
                if (a2 <= 0) {
                    stats.add("collapsed", 1);
                    continue;
                }
                vector<ITri> fill;
                if (!ear_clip(w.verts, loop, fill)) {
                    stats.add("unfilled", 1);
                    continue;
                }
                for (auto &t : fill) {
                    w.tris.push_back(t);
                    w.cls.push_back(kept[i].cls);
                    w.poly.push_back(kept[i].f);
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------------------------------------------
// simplify: mesh_in.simplify

static i64 winding(const vector<int> &ring, const vector<V3> &verts, int v) {
    const V3 &p = verts[v];
    i64 n = 0;
    for (size_t i = 0; i < ring.size(); i++) {
        const V3 &a = verts[ring[i]], &b = verts[ring[(i + 1) % ring.size()]];
        if (a.y <= p.y && p.y < b.y && icross(a, b, p) > 0)
            n++;
        else if (b.y <= p.y && p.y < a.y && icross(a, b, p) < 0)
            n--;
    }
    return n;
}

static bool apart(const V3 *p, const V3 *q) {
    const V3 *sides[2][2] = {{p, q}, {q, p}};
    for (auto &so : sides) {
        const V3 *s = so[0], *o = so[1];
        for (int i = 0; i < 3; i++) {
            bool all = true;
            for (int r = 0; r < 3; r++)
                if (icross(s[(i + 2) % 3], s[i], o[r]) > 0) {
                    all = false;
                    break;
                }
            if (all) return true;
        }
    }
    return false;
}

static Frac plane_error_abs(const V3 *t, const V3 &p) {
    const V3 &a = t[0], &b = t[1], &c = t[2];
    i64 d = icross(a, b, c);
    i64 s = (p.x - a.x) * (c.y - a.y) - (p.y - a.y) * (c.x - a.x);
    i64 u = (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x);
    i64 num = (p.z - a.z) * d - s * (b.z - a.z) - u * (c.z - a.z);
    return {num < 0 ? -num : num, d};
}

static bool crossing_error_abs(const V3 &u, const V3 &w, const V3 &a, const V3 &b, Frac &out) {
    i64 den = (w.x - u.x) * (b.y - a.y) - (w.y - u.y) * (b.x - a.x);
    if (den == 0) return false;
    i64 lam = (a.x - u.x) * (b.y - a.y) - (a.y - u.y) * (b.x - a.x);
    i64 mu = (a.x - u.x) * (w.y - u.y) - (a.y - u.y) * (w.x - u.x);
    if (den < 0) den = -den, lam = -lam, mu = -mu;
    if (!(0 < lam && lam < den && 0 < mu && mu < den)) return false;
    i64 num = u.z * den + lam * (w.z - u.z) - a.z * den - mu * (b.z - a.z);
    out = {num < 0 ? -num : num, den};
    return true;
}

struct Classifier {
    const Faces *faces;
    const std::unordered_set<int> *strips;
    int operator()(const V3 &a, const V3 &b, const V3 &c, int p) const {
        if (strips->count(p)) return GROUND;
        Tri t = {P3{(double)a.x / XY_STEPS, (double)a.y / XY_STEPS, (double)a.z / Z_STEPS},
                 P3{(double)b.x / XY_STEPS, (double)b.y / XY_STEPS, (double)b.z / Z_STEPS},
                 P3{(double)c.x / XY_STEPS, (double)c.y / XY_STEPS, (double)c.z / Z_STEPS}};
        return floor_class(t, faces->source[p], faces->liquid[p]);
    }
};

struct PairHash {
    size_t operator()(const std::pair<int, int> &k) const {
        return (size_t)(uint32_t)k.first * 0x9E3779B97F4A7C15ull ^ (size_t)(uint32_t)k.second;
    }
};

static void simplify(Welded &w, const vector<Frac> &bound_in, const Classifier &classify, i64 &removed_out,
                     Frac &worst_out) {
    const vector<V3> &verts = w.verts;
    vector<ITri> tris = w.tris;
    vector<int> cls = w.cls, poly = w.poly;
    vector<Frac> bound = bound_in;
    vector<std::array<V3, 3>> source;
    for (auto &t : tris) source.push_back({verts[t[0]], verts[t[1]], verts[t[2]]});
    vector<vector<int>> cover(tris.size());
    for (size_t t = 0; t < tris.size(); t++) cover[t] = {(int)t};
    vector<char> alive(tris.size(), 1);
    vector<std::set<int>> star(verts.size());
    vector<char> has_star(verts.size(), 0);
    std::unordered_map<std::pair<int, int>, int, PairHash> live;
    for (size_t t = 0; t < tris.size(); t++)
        for (int e = 0; e < 3; e++) {
            star[tris[t][e]].insert((int)t);
            has_star[tris[t][e]] = 1;
            live[{tris[t][e], tris[t][(e + 1) % 3]}]++;
        }
    auto live_of = [&](int a, int b) {
        auto it = live.find({a, b});
        return it == live.end() ? 0 : it->second;
    };
    vector<i64> version(verts.size(), 0);

    auto fan = [&](int v, vector<int> &ts, vector<int> &ring) {
        ts.assign(star[v].begin(), star[v].end());
        if (ts.size() < 3) return false;
        for (int t : ts)
            if (cls[t] != cls[ts[0]] || !frac_eq(bound[t], bound[ts[0]])) return false;
        // nxt: insertion-ordered map of the ring's next vertex
        vector<std::pair<int, int>> nxt;
        std::unordered_map<int, int> pos;
        for (int t : ts) {
            int k = tris[t][0] == v ? 0 : tris[t][1] == v ? 1 : 2;
            int a = tris[t][(k + 1) % 3], b = tris[t][(k + 2) % 3];
            auto it = pos.find(a);
            if (it != pos.end())
                nxt[it->second].second = b;
            else {
                pos.emplace(a, nxt.size());
                nxt.push_back({a, b});
            }
        }
        if (nxt.size() != ts.size()) return false;
        ring.clear();
        int u = nxt[0].first;
        while (true) {
            auto it = pos.find(u);
            if (it == pos.end() || ring.size() >= ts.size()) break;
            ring.push_back(u);
            u = nxt[it->second].second;
        }
        if (ring.size() != ts.size() || u != ring[0] || winding(ring, verts, v) != 1) return false;
        return true;
    };

    struct Plan {
        Frac err;
        vector<int> ts;
        vector<ITri> fill;
        vector<vector<int>> unders;
    };

    auto error = [&](const ITri &tri, const vector<int> &under, const std::set<std::pair<int, int>> &edges,
                     vector<int> &kept_under) {
        V3 pts[3] = {verts[tri[0]], verts[tri[1]], verts[tri[2]]};
        kept_under.clear();
        for (int o : under)
            if (!apart(pts, source[o].data())) kept_under.push_back(o);
        Frac worst{0, 1};
        for (int o : kept_under)
            for (const V3 &p : source[o]) {
                bool corner = false;
                for (const V3 &q : pts) corner |= p.x == q.x && p.y == q.y && p.z == q.z;
                if (corner || !icontains(p, pts[0], pts[1], pts[2])) continue;
                Frac e = plane_error_abs(pts, p);
                if (frac_lt(worst, e)) worst = e;
            }
        for (int i = 0; i < 3; i++) {
            if (edges.count({tri[i], tri[(i + 1) % 3]})) continue;
            const V3 &u = pts[i], &ww = pts[(i + 1) % 3];
            for (int o : kept_under)
                for (int k = 0; k < 3; k++) {
                    Frac gap;
                    if (crossing_error_abs(u, ww, source[o][k], source[o][(k + 1) % 3], gap) && frac_lt(worst, gap))
                        worst = gap;
                }
        }
        return worst;
    };

    auto plan = [&](int v, Plan &best) {
        vector<int> ts, ring;
        if (!has_star[v] || !fan(v, ts, ring)) return false;
        Frac limit = bound[ts[0]];
        int c = cls[ts[0]];
        vector<int> under;
        for (int t : ts) under.insert(under.end(), cover[t].begin(), cover[t].end());
        std::sort(under.begin(), under.end());
        under.erase(std::unique(under.begin(), under.end()), under.end());
        std::set<std::pair<int, int>> sides, opened;
        size_t n = ring.size();
        for (size_t i = 0; i < n; i++) sides.insert({ring[i], ring[(i + 1) % n]});
        for (auto &s : sides)
            if (!live_of(s.second, s.first)) opened.insert(s);
        bool found = false;
        vector<int> rotated(n);
        vector<ITri> fill;
        for (size_t r = 0; r < n; r++) {
            for (size_t i = 0; i < n; i++) rotated[i] = ring[(r + i) % n];
            if (!ear_clip(verts, rotated, fill)) continue;
            bool ok = true;
            for (auto &t : fill)
                if (classify(verts[t[0]], verts[t[1]], verts[t[2]], poly[ts[0]]) != c) {
                    ok = false;
                    break;
                }
            if (!ok) continue;
            for (auto &t : fill) {
                int k = 0;
                for (int e = 0; e < 3; e++) k += opened.count({t[e], t[(e + 1) % 3]});
                if (k > 1) {
                    ok = false;
                    break;
                }
            }
            if (!ok) continue;
            for (auto &t : fill) {
                for (int e = 0; e < 3 && ok; e++) {
                    std::pair<int, int> d = {t[e], t[(e + 1) % 3]};
                    if (sides.count(d)) continue;
                    if (live_of(d.first, d.second) || live_of(d.second, d.first)) ok = false;
                }
                if (!ok) break;
            }
            if (!ok) continue;
            Frac worst{0, 1};
            vector<vector<int>> unders(fill.size());
            bool first = true;
            for (size_t k = 0; k < fill.size(); k++) {
                Frac e = error(fill[k], under, sides, unders[k]);
                if (first || frac_lt(worst, e)) worst = e;
                first = false;
            }
            if (frac_le(worst, limit) && (!found || frac_lt(worst, best.err))) {
                best.err = worst;
                best.ts = ts;
                best.fill = fill;
                best.unders = std::move(unders);
                found = true;
                if (worst.n == 0) break;
            }
        }
        return found;
    };

    struct Entry {
        Frac e;
        int v;
        i64 version;
        size_t plan;
    };
    auto later = [](const Entry &a, const Entry &b) {  // the heap pops the least (error, vertex, version)
        if (!frac_eq(a.e, b.e)) return frac_lt(b.e, a.e);
        if (a.v != b.v) return a.v > b.v;
        return a.version > b.version;
    };
    std::priority_queue<Entry, vector<Entry>, decltype(later)> heap(later);
    vector<Plan> plans;
    for (size_t v = 0; v < verts.size(); v++) {
        if (!has_star[v]) continue;
        Plan p;
        if (plan((int)v, p)) {
            plans.push_back(std::move(p));
            heap.push({plans.back().err, (int)v, 0, plans.size() - 1});
        }
    }
    i64 removed = 0;
    Frac worst{0, 1};
    while (!heap.empty()) {
        Entry top = heap.top();
        heap.pop();
        Plan p = std::move(plans[top.plan]);
        plans[top.plan] = Plan();
        if (top.version != version[top.v]) continue;
        int v = top.v;
        for (int t : p.ts) {
            alive[t] = 0;
            for (int k = 0; k < 3; k++) {
                star[tris[t][k]].erase(t);
                live[{tris[t][k], tris[t][(k + 1) % 3]}]--;
            }
        }
        for (size_t k = 0; k < p.fill.size(); k++) {
            int t = (int)tris.size();
            const ITri &tri = p.fill[k];
            tris.push_back(tri);
            cls.push_back(cls[p.ts[0]]);
            poly.push_back(poly[p.ts[0]]);
            bound.push_back(bound[p.ts[0]]);
            cover.push_back(p.unders[k]);
            alive.push_back(1);
            for (int e = 0; e < 3; e++) {
                star[tri[e]].insert(t);
                has_star[tri[e]] = 1;
                live[{tri[e], tri[(e + 1) % 3]}]++;
            }
        }
        star[v].clear();
        has_star[v] = 0;
        removed++;
        if (frac_lt(worst, top.e)) worst = top.e;
        std::set<int> touched;
        for (auto &t : p.fill) touched.insert(t.begin(), t.end());
        for (int u : touched) {
            version[u]++;
            Plan again;
            if (plan(u, again)) {
                plans.push_back(std::move(again));
                heap.push({plans.back().err, u, version[u], plans.size() - 1});
            }
        }
    }
    vector<int> used_flag(verts.size(), 0);
    vector<size_t> keep;
    for (size_t t = 0; t < tris.size(); t++)
        if (alive[t]) {
            keep.push_back(t);
            for (int v : tris[t]) used_flag[v] = 1;
        }
    vector<int> renum(verts.size(), -1);
    vector<V3> out_verts;
    for (size_t v = 0; v < verts.size(); v++)
        if (used_flag[v]) {
            renum[v] = (int)out_verts.size();
            out_verts.push_back(verts[v]);
        }
    Welded out;
    out.verts = out_verts;
    for (size_t t : keep) {
        out.tris.push_back({renum[tris[t][0]], renum[tris[t][1]], renum[tris[t][2]]});
        out.cls.push_back(cls[t]);
        out.poly.push_back(poly[t]);
    }
    w = std::move(out);
    removed_out = removed;
    worst_out = worst;
}

// ---------------------------------------------------------------------------------------------------------------
// adjacency, joins, pieces, stacking, gates: mesh_in.py and surface_gen.find_joins

static int adjacency(const vector<ITri> &tris, vector<std::array<int, 3>> &adj) {
    std::unordered_map<std::pair<int, int>, vector<int>, PairHash> holders;
    for (size_t t = 0; t < tris.size(); t++)
        for (int e = 0; e < 3; e++) holders[{tris[t][e], tris[t][(e + 1) % 3]}].push_back((int)t);
    adj.assign(tris.size(), {OPEN, OPEN, OPEN});
    int walls = 0;
    for (size_t t = 0; t < tris.size(); t++)
        for (int e = 0; e < 3; e++) {
            auto &mine = holders[{tris[t][e], tris[t][(e + 1) % 3]}];
            auto it = holders.find({tris[t][(e + 1) % 3], tris[t][e]});
            size_t others = it == holders.end() ? 0 : it->second.size();
            if (mine.size() > 1 || others > 1) {
                adj[t][e] = WALL;
                walls++;
            } else if (others)
                adj[t][e] = it->second[0];
        }
    return walls;
}

static int on_line(const vector<V3> &verts, const ITri &tri, int e) {
    const V3 &a = verts[tri[e]], &b = verts[tri[(e + 1) % 3]];
    for (int axis = 0; axis < 2; axis++) {
        int side = axis == 0 ? 0 : 2;
        for (int low = 0; low < 2; low++) {
            i64 line = low == 0 ? XY_BIAS : XY_BIAS + TILE_STEPS;
            i64 av = axis == 0 ? a.x : a.y, bv = axis == 0 ? b.x : b.y;
            if (std::llabs(av - line) <= BORDER_TOLERANCE && std::llabs(bv - line) <= BORDER_TOLERANCE)
                return side + low;
        }
    }
    return -1;
}

struct Join {
    int t, e, u, f;
    i64 x0, y0, x1, y1;
};

static bool overlap(V3 a, V3 b, V3 c, V3 d, i64 out[4]) {
    // the longer edge is the line; on a tie, the one with the greater ends
    i64 lcd = (d.x - c.x) * (d.x - c.x) + (d.y - c.y) * (d.y - c.y);
    i64 lab = (b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y);
    auto vless = [](const V3 &p, const V3 &q) {
        return std::tie(p.x, p.y, p.z) < std::tie(q.x, q.y, q.z);
    };
    auto veq = [](const V3 &p, const V3 &q) { return p.x == q.x && p.y == q.y && p.z == q.z; };
    bool swap = lcd > lab || (lcd == lab && (vless(a, c) || (veq(a, c) && vless(b, d))));
    if (swap) std::swap(a, c), std::swap(b, d);
    double ux = (double)(b.x - a.x), uy = (double)(b.y - a.y);
    double length = py_hypot(ux, uy);
    if (length == 0) return false;
    ux = ux / length;
    uy = uy / length;
    for (const V3 *p : {&c, &d})
        if (std::fabs((double)(p->x - a.x) * uy - (double)(p->y - a.y) * ux) > 1.0) return false;
    if ((double)(d.x - c.x) * ux + (double)(d.y - c.y) * uy >= 0) return false;
    double s0v = (double)(d.x - a.x) * ux + (double)(d.y - a.y) * uy;
    double s1v = (double)(c.x - a.x) * ux + (double)(c.y - a.y) * uy;
    double s0 = s0v > 0.0 ? s0v : 0.0;  // max(0.0, s0v)
    double s1 = s1v < length ? s1v : length;  // min(length, s1v)
    if (s1 - s0 < SEAM_OVERLAP) return false;
    auto at = [&](double s, i64 &x, i64 &y) {
        x = py_round(a.x + ux * s);
        y = py_round(a.y + uy * s);
    };
    auto z_at = [](const V3 &p, const V3 &q, i64 x, i64 y) {
        i64 span = (q.x - p.x) * (q.x - p.x) + (q.y - p.y) * (q.y - p.y);
        double k = (double)((x - p.x) * (q.x - p.x) + (y - p.y) * (q.y - p.y)) / (double)span;
        return p.z + k * (double)(q.z - p.z);
    };
    for (double s : {s0, s1}) {
        i64 x, y;
        at(s, x, y);
        if (std::fabs(z_at(a, b, x, y) - z_at(c, d, x, y)) > STEP_UP * Z_STEPS) return false;
    }
    at(s0, out[0], out[1]);
    at(s1, out[2], out[3]);
    return true;
}

static vector<Join> find_joins(const vector<V3> &verts, const vector<ITri> &tris,
                               const vector<std::array<int, 3>> &adj) {
    vector<std::pair<int, int>> open_edges;
    for (size_t t = 0; t < tris.size(); t++)
        for (int e = 0; e < 3; e++)
            if (adj[t][e] == OPEN && on_line(verts, tris[t], e) < 0) open_edges.push_back({(int)t, e});
    // cells in insertion order, as a Python dict iterates them
    vector<std::pair<i64, i64>> cell_keys;
    vector<vector<int>> cell_lists;
    std::map<std::pair<i64, i64>, size_t> cell_at;
    vector<std::pair<i64, i64>> span;
    for (size_t k = 0; k < open_edges.size(); k++) {
        auto [t, e] = open_edges[k];
        const V3 &a = verts[tris[t][e]], &b = verts[tris[t][(e + 1) % 3]];
        i64 lox = floordiv(std::min(a.x, b.x) - 1, JOIN_CELL), loy = floordiv(std::min(a.y, b.y) - 1, JOIN_CELL);
        i64 hix = floordiv(std::max(a.x, b.x) + 1, JOIN_CELL), hiy = floordiv(std::max(a.y, b.y) + 1, JOIN_CELL);
        span.push_back({lox, loy});
        for (i64 i = lox; i <= hix; i++)
            for (i64 j = loy; j <= hiy; j++) {
                auto r = cell_at.emplace(std::make_pair(i, j), cell_keys.size());
                if (r.second) {
                    cell_keys.push_back({i, j});
                    cell_lists.emplace_back();
                }
                cell_lists[r.first->second].push_back((int)k);
            }
    }
    vector<Join> joins;
    for (size_t ci = 0; ci < cell_keys.size(); ci++) {
        auto &cell = cell_lists[ci];
        for (size_t n = 0; n < cell.size(); n++)
            for (size_t m = n + 1; m < cell.size(); m++) {
                int k = cell[n], q = cell[m];
                if (std::make_pair(std::max(span[k].first, span[q].first), std::max(span[k].second, span[q].second)) !=
                    cell_keys[ci])
                    continue;
                auto [t, e] = open_edges[k];
                auto [u, f] = open_edges[q];
                if (t == u) continue;
                i64 ends[4];
                if (overlap(verts[tris[t][e]], verts[tris[t][(e + 1) % 3]], verts[tris[u][f]],
                            verts[tris[u][(f + 1) % 3]], ends))
                    joins.push_back({t, e, u, f, ends[0], ends[1], ends[2], ends[3]});
            }
    }
    return joins;
}

static vector<int> pieces_of(size_t n, const vector<std::array<int, 3>> &adj, const vector<Join> &joins) {
    vector<int> parent(n);
    for (size_t i = 0; i < n; i++) parent[i] = (int)i;
    auto root = [&](int x) {
        while (parent[x] != x) {
            parent[x] = parent[parent[x]];
            x = parent[x];
        }
        return x;
    };
    for (size_t t = 0; t < n; t++)
        for (int u : adj[t])
            if (u >= 0) {
                int a = root((int)t);
                parent[a] = root(u);
            }
    for (auto &j : joins) {
        int a = root(j.t);
        parent[a] = root(j.u);
    }
    std::unordered_map<int, int> names;
    vector<int> out(n);
    for (size_t t = 0; t < n; t++) out[t] = names.emplace(root((int)t), (int)names.size()).first->second;
    return out;
}

static double plane_z(const V3 &a, const V3 &b, const V3 &c, double x, double y) {
    i64 det = (b.y - a.y) * (c.x - a.x) - (b.x - a.x) * (c.y - a.y);
    double u = ((double)(b.y - a.y) * (x - (double)a.x) - (double)(b.x - a.x) * (y - (double)a.y)) / (double)det;
    double w = ((y - (double)a.y) * (double)(c.x - a.x) - (x - (double)a.x) * (double)(c.y - a.y)) / (double)det;
    return (double)a.z + u * (double)(c.z - a.z) + w * (double)(b.z - a.z);
}

static void stacking(const vector<V3> &verts, const vector<ITri> &tris, vector<int> &layer, vector<i64> &above,
                     vector<char> &has_above) {
    std::unordered_map<i64, vector<int>> cells;
    auto key = [](i64 i, i64 j) { return (i << 32) ^ (j & 0xffffffff); };
    for (size_t t = 0; t < tris.size(); t++) {
        i64 x0 = INT64_MAX, x1 = INT64_MIN, y0 = INT64_MAX, y1 = INT64_MIN;
        for (int v : tris[t]) {
            x0 = std::min(x0, verts[v].x), x1 = std::max(x1, verts[v].x);
            y0 = std::min(y0, verts[v].y), y1 = std::max(y1, verts[v].y);
        }
        for (i64 i = floordiv(x0, INDEX_BUCKET); i <= floordiv(x1, INDEX_BUCKET); i++)
            for (i64 j = floordiv(y0, INDEX_BUCKET); j <= floordiv(y1, INDEX_BUCKET); j++)
                cells[key(i, j)].push_back((int)t);
    }
    layer.assign(tris.size(), 0);
    above.assign(tris.size(), 0);
    has_above.assign(tris.size(), 0);
    for (size_t t = 0; t < tris.size(); t++) {
        const V3 &a = verts[tris[t][0]], &b = verts[tris[t][1]], &c = verts[tris[t][2]];
        double cx = (double)(a.x + b.x + c.x) / 3, cy = (double)(a.y + b.y + c.y) / 3;
        double z = (double)(a.z + b.z + c.z) / 3;
        int under = 0;
        bool has = false;
        double over = 0;
        auto it = cells.find(key(floordiv((i64)cx, INDEX_BUCKET), floordiv((i64)cy, INDEX_BUCKET)));
        if (it != cells.end())
            for (int u : it->second) {
                const V3 &p = verts[tris[u][0]], &q = verts[tris[u][1]], &r = verts[tris[u][2]];
                // contains((cx, cy), p, q, r): cross(p, q, pt) >= 0 and cross(q, r, pt) >= 0 and cross(r, p, pt) >= 0
                auto cr = [&](const V3 &o, const V3 &s) {
                    return (double)(s.x - o.x) * (cy - (double)o.y) - (double)(s.y - o.y) * (cx - (double)o.x);
                };
                if (!(cr(p, q) >= 0 && cr(q, r) >= 0 && cr(r, p) >= 0)) continue;
                if ((size_t)u == t) continue;
                double zu = plane_z(p, q, r, cx, cy);
                if (zu < z - 1)
                    under++;
                else if (zu > z + 1 && (!has || zu < over)) {
                    over = zu;
                    has = true;
                }
            }
        layer[t] = under;
        if (has) {
            above[t] = py_round(over);
            has_above[t] = 1;
        }
    }
}

struct Gate {
    int side;
    i64 lo, hi, z0, z1;
    int floor, piece, cls;
    vector<std::pair<int, int>> edges;
};

struct BorderEdge {
    i64 lo, hi, z0, z1;
    int t, e;
    bool operator<(const BorderEdge &o) const {
        return std::tie(lo, hi, z0, z1, t, e) < std::tie(o.lo, o.hi, o.z0, o.z1, o.t, o.e);
    }
};

static vector<int> floors(const vector<BorderEdge> &edges, const vector<int> &piece) {
    i64 longest = 0;
    for (auto &e : edges) longest = std::max(longest, e.hi - e.lo);
    vector<i64> los;
    for (auto &e : edges) los.push_back(e.lo);
    vector<int> out;
    for (auto &me : edges) {
        std::set<int> under;
        size_t from = std::lower_bound(los.begin(), los.end(), me.lo - longest) - los.begin();
        size_t to = std::lower_bound(los.begin(), los.end(), me.hi) - los.begin();
        for (size_t k = from; k < to; k++) {
            const BorderEdge &o = edges[k];
            i64 left = std::max(me.lo, o.lo), right = std::min(me.hi, o.hi);
            if ((double)(right - left) < SEAM_OVERLAP) continue;
            i128 mine = 2 * (i128)me.z0 * (me.hi - me.lo) + (i128)(left + right - 2 * me.lo) * (me.z1 - me.z0);
            i128 theirs = 2 * (i128)o.z0 * (o.hi - o.lo) + (i128)(left + right - 2 * o.lo) * (o.z1 - o.z0);
            if (theirs * (me.hi - me.lo) < mine * (o.hi - o.lo)) under.insert(piece[o.t]);
        }
        out.push_back((int)under.size());
    }
    return out;
}

static vector<Gate> build_gates(const vector<V3> &verts, const vector<ITri> &tris,
                                const vector<std::array<int, 3>> &adj, const vector<int> &cls,
                                const vector<int> &piece) {
    std::map<int, vector<BorderEdge>> by_side;
    for (size_t t = 0; t < tris.size(); t++)
        for (int e = 0; e < 3; e++) {
            if (adj[t][e] >= 0) continue;
            int side = on_line(verts, tris[t], e);
            if (side < 0) continue;
            const V3 &a = verts[tris[t][e]], &b = verts[tris[t][(e + 1) % 3]];
            int axis = side < 2 ? 1 : 0;
            i64 av = axis ? a.y : a.x, bv = axis ? b.y : b.x;
            const V3 &lo = av <= bv ? a : b, &hi = av <= bv ? b : a;
            i64 lov = axis ? lo.y : lo.x, hiv = axis ? hi.y : hi.x;
            if (hiv - lov >= 1) by_side[side].push_back({lov, hiv, lo.z, hi.z, (int)t, e});
        }
    vector<Gate> gates;
    for (auto &[side, list] : by_side) {
        vector<BorderEdge> edges = list;
        std::sort(edges.begin(), edges.end());
        vector<int> fl = floors(edges, piece);
        std::map<std::tuple<int, int, int>, size_t> runs;
        for (size_t k = 0; k < edges.size(); k++) {
            const BorderEdge &be = edges[k];
            std::tuple<int, int, int> key = {fl[k], piece[be.t], cls[be.t]};
            auto it = runs.find(key);
            if (it != runs.end() && std::llabs(be.lo - gates[it->second].hi) <= BORDER_TOLERANCE + 1) {
                Gate &g = gates[it->second];
                g.hi = be.hi;
                g.z1 = be.z1;
                g.edges.push_back({be.t, be.e});
            } else {
                gates.push_back({side, be.lo, be.hi, be.z0, be.z1, fl[k], piece[be.t], cls[be.t], {{be.t, be.e}}});
                runs[key] = gates.size() - 1;
            }
        }
    }
    std::stable_sort(gates.begin(), gates.end(), [](const Gate &a, const Gate &b) {
        return std::tie(a.side, a.floor, a.lo) < std::tie(b.side, b.floor, b.lo);
    });
    return gates;
}

// ---------------------------------------------------------------------------------------------------------------
// Output: little-endian, read by tools/baker/surface_build.py

struct Out {
    std::string buf;
    void i64v(i64 v) { buf.append((const char *)&v, 8); }
    void f64v(double v) { buf.append((const char *)&v, 8); }
    void i32v(int32_t v) { buf.append((const char *)&v, 4); }
    void str(const std::string &s) {
        i32v((int32_t)s.size());
        buf += s;
    }
};

int main(int argc, char **argv) {
    if (argc != 6) {
        std::fprintf(stderr, "usage: surface_build RAWDIR MAP ROW COL OUT\n");
        return 2;
    }
    init_constants();
    EXACT = new Exact();
    std::string dir = argv[1];
    int map_id = std::atoi(argv[2]), r = std::atoi(argv[3]), c = std::atoi(argv[4]);
    Faces faces;
    vector<int> own;
    load_faces(dir, map_id, r, c, faces, own);

    std::unordered_map<int, int> floor_of;
    vector<int> floor_order;
    for (int f : own) {
        int k = floor_class(faces.tris[f], faces.source[f], faces.liquid[f]);
        if (k != NONE) floor_of[f] = k, floor_order.push_back(f);
    }
    std::unordered_set<int> strips = risers(faces, own, floor_of);
    Stats stats;
    stats.set("faces", (double)own.size());
    stats.set("floors", (double)floor_of.size());
    stats.set("strip_faces", (double)strips.size());
    vector<Kept> kept;
    for (int f : own) {
        auto it = floor_of.find(f);
        bool strip = strips.count(f) > 0;
        if (it == floor_of.end() && !strip) continue;
        int k = it != floor_of.end() ? it->second : GROUND;
        Kept kp;
        kp.f = f;
        kp.cls = k;
        kp.pieces = floor_pieces(faces, f, k, strip, kp.plane);
        kept.push_back(std::move(kp));
    }
    bool any = false;
    double zmin = 0;
    for (auto &k : kept)
        for (auto &piece : k.pieces)
            for (auto &p : piece) {
                double z = k.plane.gx * p.x + k.plane.gy * p.y + k.plane.c;
                if (!any || z < zmin) zmin = z;
                any = true;
            }
    i64 z_base = any ? (i64)std::floor(zmin * Z_BASE_STEPS) : 0;
    double ox = tile_origin_x(r), oy = tile_origin_x(c);
    Welded w;
    weld(faces, kept, ox, oy, z_base, stats, w);
    stats.set("welded_tris", (double)w.tris.size());
    vector<Frac> bound;
    for (int p : w.poly) bound.push_back(faces.source[p] == TERRAIN && !strips.count(p) ? Frac{1, 2} : Frac{0, 1});
    Classifier classify{&faces, &strips};
    i64 removed;
    Frac worst;
    simplify(w, bound, classify, removed, worst);
    stats.set("simplified_away", (double)removed);
    double worst_d;
    {
        mpq_t q;
        mpq_init(q);
        mpq_set_si(q, worst.n, (unsigned long)worst.d);
        mpq_canonicalize(q);
        mpfr_t m;
        mpfr_init2(m, 53);
        mpfr_set_q(m, q, MPFR_RNDN);
        worst_d = mpfr_get_d(m, MPFR_RNDN);
        mpfr_clear(m);
        mpq_clear(q);
    }
    stats.set("simplify_error_yd", worst_d / Z_STEPS, true);

    vector<std::array<int, 3>> adj;
    int walls = adjacency(w.tris, adj);
    vector<Join> joins = find_joins(w.verts, w.tris, adj);
    vector<int> piece = pieces_of(w.tris.size(), adj, joins);
    vector<int> layer;
    vector<i64> above;
    vector<char> has_above;
    stacking(w.verts, w.tris, layer, above, has_above);
    vector<Gate> gates = build_gates(w.verts, w.tris, adj, w.cls, piece);
    i64 open_edges = 0, stacked = 0;
    for (auto &row : adj)
        for (int u : row) open_edges += u == OPEN;
    for (int n : layer) stacked += n != 0;
    std::set<int> distinct(piece.begin(), piece.end());
    stats.set("verts", (double)w.verts.size());
    stats.set("tris", (double)w.tris.size());
    stats.set("open_edges", (double)open_edges);
    stats.set("walls", walls);
    stats.set("joins", (double)joins.size());
    stats.set("gates", (double)gates.size());
    stats.set("pieces", (double)distinct.size());
    stats.set("stacked", (double)stacked);

    Out o;
    o.buf = "SURF";
    o.i32v(1);
    o.i64v(z_base);
    o.i32v((int32_t)stats.items.size());
    for (size_t i = 0; i < stats.items.size(); i++) {
        o.str(stats.items[i].first);
        o.i32v(stats.is_float[i]);
        if (stats.is_float[i])
            o.f64v(stats.items[i].second);
        else
            o.i64v((i64)stats.items[i].second);
    }
    o.i32v((int32_t)w.verts.size());
    for (auto &v : w.verts) o.i32v((int32_t)v.x), o.i32v((int32_t)v.y), o.i32v((int32_t)v.z);
    o.i32v((int32_t)w.tris.size());
    for (size_t t = 0; t < w.tris.size(); t++) {
        for (int v : w.tris[t]) o.i32v(v);
        o.i32v(w.cls[t]);
        o.i32v(w.poly[t]);
        o.i32v(piece[t]);
        o.i32v(layer[t]);
        o.i32v(has_above[t]);
        o.i32v((int32_t)above[t]);
        for (int u : adj[t]) o.i32v(u);
    }
    o.i32v((int32_t)joins.size());
    for (auto &j : joins)
        for (i64 v : {(i64)j.t, (i64)j.e, (i64)j.u, (i64)j.f, j.x0, j.y0, j.x1, j.y1}) o.i32v((int32_t)v);
    o.i32v((int32_t)gates.size());
    for (auto &g : gates) {
        for (i64 v : {(i64)g.side, g.lo, g.hi, g.z0, g.z1, (i64)g.floor, (i64)g.piece, (i64)g.cls,
                      (i64)g.edges.size()})
            o.i32v((int32_t)v);
        for (auto &e : g.edges) o.i32v(e.first), o.i32v(e.second);
    }
    std::string tmp = std::string(argv[5]) + ".tmp";
    {
        std::ofstream f(tmp, std::ios::binary);
        f.write(o.buf.data(), (std::streamsize)o.buf.size());
        if (!f) throw std::runtime_error("cannot write " + tmp);
    }
    if (std::rename(tmp.c_str(), argv[5]) != 0) throw std::runtime_error("cannot rename " + tmp);
    return 0;
}
