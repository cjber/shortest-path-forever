// surface_build.cpp, part: constants, Python's numerics, plane and polygon geometry, orient3d, the tile's faces. Included once, in order, by surface_build.cpp, which holds the includes.
#pragma once

// ---------------------------------------------------------------------------------------------------------------
// Constants: surface_gen.py and mesh_in.py

// The tile grid, as tools/baker/grid.py defines it: an ADT tile of 1600/3 yards cut into SUBDIV x SUBDIV tiles, GRID
// of them along a continent edge, the tile (ORIGIN, ORIGIN) having its minimum corner at world (0, 0) from below.
static const int SUBDIV = 4, GRID = 64 * SUBDIV, ORIGIN = GRID / 2 - 1;
static const double TILE = 1600.0 / 3.0 / SUBDIV;
static const i64 XY_STEPS = 15, TILE_STEPS = 8000 / SUBDIV, XY_BIAS = 16, Z_STEPS = 2, Z_BASE_STEPS = 256;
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
static double COS_WALK, COS_STEEP, REACH;
static int SIDES;
static vector<std::pair<double, double>> BODY_XY;  // the body polygon's corners, (dx, dy)

// An exact non-negative-denominator fraction of integers, compared exactly
struct Frac {
    i64 n = 0, d = 1;
};

// surface_gen.simplify_bound: the largest multiple of 1/Z_BASE_STEPS yd under the ceiling (yd) less h and the
// gradient's rise over r = sqrt(2) / 30, compared exactly on squares; in z steps
static Frac simplify_bound(const mpq_t gradient2, const mpq_t ceiling) {
    mpq_t rest, rise2, left, t;
    mpq_inits(rest, rise2, left, t, NULL);
    mpq_set(rest, ceiling);
    mpq_set_si(t, 1, 2 * Z_STEPS);
    mpq_sub(rest, rest, t);
    mpq_set_si(t, 2, (2 * XY_STEPS) * (2 * XY_STEPS));
    mpq_mul(rise2, gradient2, t);
    i64 n = 0;
    for (;; n++) {
        mpq_set_si(t, n + 1, Z_BASE_STEPS);
        mpq_sub(left, rest, t);
        if (mpq_sgn(left) <= 0) break;
        mpq_mul(t, left, left);
        if (mpq_cmp(t, rise2) <= 0) break;
    }
    mpq_clears(rest, rise2, left, t, NULL);
    return Frac{n * Z_STEPS, Z_BASE_STEPS};
}
// nav-format 2.1; liquid floors carry no slope limit, so they keep the coplanar merge only
static Frac BOUND_GROUND;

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
    // surface_gen.SIMPLIFY_BOUND: ground's ceiling is HEIGHT / 2; every other class keeps the coplanar merge only
    mpq_t g2, c2, half_height;
    mpq_inits(g2, c2, half_height, NULL);
    mpq_set_d(half_height, HEIGHT / 2);
    mpq_set_d(c2, COS_WALK);
    mpq_mul(c2, c2, c2);
    mpq_set_ui(g2, 1, 1);
    mpq_sub(g2, g2, c2);
    mpq_div(g2, g2, c2);  // (1 - cos^2) / cos^2, tan^2 of the walk limit
    BOUND_GROUND = simplify_bound(g2, half_height);
    mpq_clears(g2, c2, half_height, NULL);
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
static inline bool p3_eq(const P3 &a, const P3 &b) { return a.x == b.x && a.y == b.y && a.z == b.z; }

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

static inline bool same(const P2 &a, const P2 &b) { return a.x == b.x && a.y == b.y; }
static inline bool same(const P3 &a, const P3 &b) { return a.x == b.x && a.y == b.y && a.z == b.z; }

// clip: the part of a polygon where the linear function f is at least zero, with no vertex repeated (surface_gen.clip)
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
    if (out.size() < 2) return out;
    vector<P> kept;
    for (size_t i = 0; i < out.size(); i++)
        if (!same(out[i], out[(i + out.size() - 1) % out.size()])) kept.push_back(out[i]);
    return kept;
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
    pts.erase(std::unique(pts.begin(), pts.end(), [](const P2 &a, const P2 &b) { return same(a, b); }), pts.end());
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

static double tile_origin_x(int r) { return (ORIGIN - r) * TILE; }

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
    // raw_extract.VERSION: a tile of this grid; version 2 is a whole ADT tile, which raw_extract split cuts.
    if (version == 2) throw std::runtime_error("rawtri version 2 is a whole ADT tile, run raw_extract split: " + path);
    if (version != 3) throw std::runtime_error("unsupported rawtri version: " + path);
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

static void load_faces(const std::string &dir, int map_id, int r, int c, Faces &faces, vector<int> &own,
                       double pad = REACH) {
    double ox = tile_origin_x(r), oy = tile_origin_x(c);
    double lo_x = ox - pad, lo_y = oy - pad, hi_x = ox + TILE + pad, hi_y = oy + TILE + pad;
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
