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

#include "surface_build_geometry.h"
#include "surface_build_weld.h"
#include "surface_build_mesh.h"
#include "surface_build_provenance.h"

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
    Stats stats;
    Welded w;
    i64 z_base;
    weld_tile(dir, map_id, r, c, faces, stats, w, z_base);
    vector<char> moved;
    round_seams_apart(w, z_base, moved);
    lower_base(w, z_base);
    stats.set("rounded_apart", (double)std::count(moved.begin(), moved.end(), 1));
    // surface_gen.class_again: a triangle with a vertex rounded apart is classed again on its stored corners
    for (size_t t = 0; t < w.tris.size(); t++)
        if (moved[w.tris[t][0]] || moved[w.tris[t][1]] || moved[w.tris[t][2]]) {
            int p = w.poly[t];
            w.cls[t] = stored_class(floor_class(faces.tris[p], faces.source[p], faces.liquid[p]), w.verts, w.tris[t]);
        }
    vector<Frac> bound;
    for (size_t t = 0; t < w.poly.size(); t++)
        bound.push_back(w.cls[t] == GROUND ? BOUND_GROUND : Frac{0, 1});
    Classifier classify{&faces};
    // gate and join vertices keep their place on the outline: gates line up across tile sides, joins across pieces,
    // and a vertex rounded apart keeps a seam apart. A join's two ends at one point are twins, which simplify removes
    // together
    vector<char> frozen(w.verts.size(), 0);
    vector<std::pair<int, int>> twins;
    {
        vector<std::array<int, 3>> adj;
        adjacency(w.tris, adj);
        for (size_t t = 0; t < w.tris.size(); t++)
            for (int e = 0; e < 3; e++)
                if (adj[t][e] == OPEN && on_line(w.verts, w.tris[t], e) >= 0)
                    frozen[w.tris[t][e]] = frozen[w.tris[t][(e + 1) % 3]] = 1;
        vector<char> gate = frozen;
        for (const Join &j : find_joins(w.verts, w.tris, adj)) {
            int a = w.tris[j.t][j.e], b = w.tris[j.t][(j.e + 1) % 3];
            int c = w.tris[j.u][j.f], d = w.tris[j.u][(j.f + 1) % 3];
            for (auto [p, q] : {std::make_pair(a, d), std::make_pair(b, c)})
                if (p != q && w.verts[p].x == w.verts[q].x && w.verts[p].y == w.verts[q].y && !gate[p] && !gate[q])
                    twins.push_back({p, q});
            for (int v : {a, b, c, d}) frozen[v] = 1;
        }
    }
    for (size_t v = 0; v < moved.size(); v++) frozen[v] |= moved[v];
    i64 removed, outline, paired;
    Frac worst;
    vector<vector<int>> provenance;
    simplify(w, bound, frozen, twins, classify, removed, outline, paired, worst, provenance);
    stats.set("simplified_away", (double)removed);
    stats.set("outline_simplified_away", (double)outline);
    stats.set("joins_simplified_away", (double)paired);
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
    vector<Gate> gates = build_gates(w.verts, w.tris, adj, w.cls, piece);
    i64 open_edges = 0;
    for (auto &row : adj)
        for (int u : row) open_edges += u == OPEN;
    std::set<int> distinct(piece.begin(), piece.end());
    stats.set("verts", (double)w.verts.size());
    stats.set("tris", (double)w.tris.size());
    stats.set("open_edges", (double)open_edges);
    stats.set("walls", walls);
    stats.set("joins", (double)joins.size());
    stats.set("gates", (double)gates.size());
    stats.set("pieces", (double)distinct.size());

    Out o;
    o.buf = "SURF";
    o.i32v(SURFACE_VERSION);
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
        for (int u : adj[t]) o.i32v(u);
    }
    const std::string faces_for_triangles = encode_provenance(provenance);
    o.i32v((int32_t)faces_for_triangles.size());
    o.buf += faces_for_triangles;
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
