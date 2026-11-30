// One tile's floor faces welded onto the lattice, before simplification (weld_tile, the builder's first stage), for
// tools/surface_weld_test.py to hold against the raw faces.
//
//     surface_weld RAWDIR MAP ROW COL OUT     # writes OUT: z_base, the vertices, then each triangle's corners and face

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

int main(int argc, char **argv) {
    if (argc != 6) {
        std::fprintf(stderr, "usage: surface_weld RAWDIR MAP ROW COL OUT\n");
        return 2;
    }
    init_constants();
    EXACT = new Exact();
    Faces faces;
    std::unordered_set<int> strips;
    Stats stats;
    Welded w;
    i64 z_base;
    weld_tile(argv[1], std::atoi(argv[2]), std::atoi(argv[3]), std::atoi(argv[4]), faces, strips, stats, w, z_base);
    std::string buf;
    auto put = [&](int32_t v) { buf.append((const char *)&v, 4); };
    buf.append((const char *)&z_base, 8);
    put((int32_t)w.verts.size());
    for (auto &v : w.verts) put((int32_t)v.x), put((int32_t)v.y), put((int32_t)v.z);
    put((int32_t)w.tris.size());
    for (size_t t = 0; t < w.tris.size(); t++) {
        for (int v : w.tris[t]) put(v);
        put(w.poly[t]);
    }
    std::ofstream f(argv[5], std::ios::binary);
    f.write(buf.data(), (std::streamsize)buf.size());
    return f ? 0 : 1;
}
