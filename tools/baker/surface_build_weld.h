// surface_build.cpp, part: floor_pieces, the integer mesh helpers and weld. Included once, in order, by surface_build.cpp, which holds the includes.
#pragma once

// ---------------------------------------------------------------------------------------------------------------
// floor_pieces

struct Kept {
    int f, cls;
    vector<Poly2> pieces;
    Plane plane;
};

static vector<Poly2> floor_pieces(const Faces &faces, int f, int cls, Plane &floor_plane) {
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
            if (n.wmax > STEP - slope && n.wmin < HEIGHT + slope) holes.push_back(blocked(n.face, floor_plane));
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

static i64 edge_key(int u, int w) { return ((i64)u << 32) | (uint32_t)w; }

struct Welded {
    vector<V3> verts;
    vector<ITri> tris;
    vector<int> cls, poly;
    // the height (yd) face f's plane has at vertex v's lattice point: (v, f) -> z
    std::map<std::pair<int, int>, double> exact;
};

// surface_gen.stored_class: a steep face's triangle whose stored corners round to one height is level ground as
// stored (4.2)
static int stored_class(int face_cls, const vector<V3> &verts, const ITri &t) {
    const i64 z0 = verts[t[0]].z;
    bool level = verts[t[1]].z == z0 && verts[t[2]].z == z0;
    return face_cls == STEEP && level ? GROUND : face_cls;
}

// surface_gen.cells_near: every lattice cell within one cell of segment p-q, one column at a time
template <class F>
static void cells_near(Corner p, Corner q, F &&visit) {
    if (q.x < p.x) std::swap(p, q);
    double dx = q.x - p.x, dy = q.y - p.y;
    for (i64 cx = (i64)std::floor(p.x - 0.5); cx <= (i64)std::ceil(q.x + 0.5); cx++) {
        double lo = std::max(p.x, (double)(cx - 1)), hi = std::min(q.x, (double)(cx + 1));
        if (lo > hi) continue;
        double y0 = p.y, y1 = q.y;
        if (dx != 0) {
            y0 = p.y + (lo - p.x) / dx * dy;
            y1 = p.y + (hi - p.x) / dx * dy;
        }
        for (i64 cy = (i64)std::floor(std::min(y0, y1)) - 1; cy <= (i64)std::ceil(std::max(y0, y1)) + 1; cy++)
            visit(cx, cy);
    }
}

// surface_gen.weld: snap rounding onto the lattice through every hot cell, each vertex at its own face's height over
// the cell's anchor (its least corner)
static void weld(const vector<Kept> &kept, double ox, double oy, i64 z_base, Stats &stats, Welded &w) {
    std::unordered_map<std::tuple<i64, i64, i64>, int, KeyHash> index;
    auto steps_x = [&](double x) { return (x - ox) * XY_STEPS + XY_BIAS; };
    auto steps_y = [&](double y) { return (y - oy) * XY_STEPS + XY_BIAS; };
    double zb = (double)z_base / Z_BASE_STEPS;
    auto vertex = [&](i64 hx, i64 hy, double z) {
        std::tuple<i64, i64, i64> key = {hx, hy, py_round((z - zb) * Z_STEPS)};
        auto it = index.find(key);
        if (it != index.end()) return it->second;
        int id = (int)w.verts.size();
        index.emplace(key, id);
        w.verts.push_back({hx, hy, std::get<2>(key)});
        return id;
    };
    auto cell_key = [](i64 hx, i64 hy) { return (hx << 32) ^ (hy & 0xffffffff); };
    std::unordered_map<i64, P2> anchor;
    for (const Kept &k : kept)
        for (const Poly2 &piece : k.pieces)
            for (const P2 &p : piece) {
                auto r = anchor.emplace(cell_key(py_round(steps_x(p.x)), py_round(steps_y(p.y))), p);
                P2 &a = r.first->second;
                if (p.x < a.x || (p.x == a.x && p.y < a.y)) a = p;
            }
    // A cell is hot only at the heights a seam can join there: its corners' heights, grown by every edge crossing it
    // within STEP_UP of one (surface_gen.weld)
    auto zkey = [&](const Plane &pl, const P2 &a) {
        return py_round((pl.gx * a.x + pl.gy * a.y + pl.c - zb) * Z_STEPS);
    };
    const i64 REACH_Z = (i64)(STEP_UP * Z_STEPS);
    std::unordered_map<i64, std::set<i64>> hot;
    for (const Kept &k : kept)
        for (const Poly2 &piece : k.pieces)
            for (const P2 &p : piece) {
                i64 hx = py_round(steps_x(p.x)), hy = py_round(steps_y(p.y));
                hot[cell_key(hx, hy)].insert(zkey(k.plane, anchor.at(cell_key(hx, hy))));
            }
    auto joinable = [&](i64 ck, i64 z) {
        auto h = hot.find(ck);
        if (h == hot.end()) return false;
        auto it = h->second.lower_bound(z - REACH_Z);
        return it != h->second.end() && *it <= z + REACH_Z;
    };
    for (bool grew = true; grew;) {
        grew = false;
        for (const Kept &k : kept)
            for (const Poly2 &piece : k.pieces)
                for (size_t n = 0, m = piece.size(); n < m; n++) {
                    Corner p{steps_x(piece[n].x), steps_y(piece[n].y)};
                    Corner q{steps_x(piece[(n + 1) % m].x), steps_y(piece[(n + 1) % m].y)};
                    cells_near(p, q, [&](i64 hx, i64 hy) {
                        double s0, s1;
                        i64 ck = cell_key(hx, hy);
                        auto an = anchor.find(ck);
                        if (an == anchor.end()) return;
                        i64 z = zkey(k.plane, an->second);
                        if (!joinable(ck, z) || hot.at(ck).count(z) || !pixel_span(p, q, hx, hy, s0, s1)) return;
                        hot[ck].insert(z);
                        grew = true;
                    });
                }
    }
    struct Cross {
        double t0, t1;
        i64 hx, hy;
    };
    for (const Kept &k : kept) {
        const Plane &pl = k.plane;
        for (const Poly2 &piece : k.pieces) {
            vector<Corner> corners;
            for (const P2 &p : piece) corners.push_back({steps_x(p.x), steps_y(p.y)});
            vector<int> ring;
            size_t m = corners.size();
            for (size_t n = 0; n < m; n++) {
                const Corner &p = corners[n], &q = corners[(n + 1) % m];
                vector<Cross> crossed;
                std::unordered_set<i64> seen;
                cells_near(p, q, [&](i64 hx, i64 hy) {
                    double s0, s1;
                    auto an = anchor.find(cell_key(hx, hy));
                    if (an != anchor.end() && joinable(cell_key(hx, hy), zkey(pl, an->second)) &&
                        seen.insert(cell_key(hx, hy)).second && pixel_span(p, q, hx, hy, s0, s1))
                        crossed.push_back({s0, s1, hx, hy});
                });
                std::sort(crossed.begin(), crossed.end(), [](const Cross &a, const Cross &b) {
                    return std::tie(a.t0, a.t1, a.hx, a.hy) < std::tie(b.t0, b.t1, b.hx, b.hy);
                });
                for (const Cross &c : crossed) {
                    const P2 &a = anchor.at(cell_key(c.hx, c.hy));
                    ring.push_back(vertex(c.hx, c.hy, pl.gx * a.x + pl.gy * a.y + pl.c));
                    double x = ox + (double)(c.hx - XY_BIAS) / XY_STEPS, y = oy + (double)(c.hy - XY_BIAS) / XY_STEPS;
                    w.exact[{ring.back(), k.f}] = pl.gx * x + pl.gy * y + pl.c;
                }
            }
            vector<int> dedup;
            for (size_t n = 0; n < ring.size(); n++)
                if (ring[n] != ring[(n + ring.size() - 1) % ring.size()]) dedup.push_back(ring[n]);
            for (auto &loop : simple_rings(dedup)) {
                i64 a2 = 0;
                for (size_t n = 0; n < loop.size(); n++) {
                    const V3 &a = w.verts[loop[(n + loop.size() - 1) % loop.size()]], &b = w.verts[loop[n]];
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
                    w.cls.push_back(stored_class(k.cls, w.verts, t));
                    w.poly.push_back(k.f);
                }
            }
        }
    }
}

// The tile's floor faces welded onto the lattice: surface_gen.build_surface up to and including its weld, the
// builder's first stage (surface_build.cpp) and what tools/surface_weld_test.py measures (surface_weld.cpp).
static void weld_tile(const std::string &dir, int map_id, int r, int c, Faces &faces, Stats &stats, Welded &w,
                      i64 &z_base) {
    vector<int> own;
    load_faces(dir, map_id, r, c, faces, own);

    std::unordered_map<int, int> floor_of;
    for (int f : own) {
        int k = floor_class(faces.tris[f], faces.source[f], faces.liquid[f]);
        if (k != NONE) floor_of[f] = k;
    }
    stats.set("faces", (double)own.size());
    stats.set("floors", (double)floor_of.size());
    vector<Kept> kept;
    for (int f : own) {
        auto it = floor_of.find(f);
        if (it == floor_of.end()) continue;
        Kept kp;
        kp.f = f;
        kp.cls = it->second;
        kp.pieces = floor_pieces(faces, f, kp.cls, kp.plane);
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
    z_base = any ? (i64)std::floor(zmin * Z_BASE_STEPS) : 0;
    double ox = tile_origin_x(r), oy = tile_origin_x(c);
    weld(kept, ox, oy, z_base, stats, w);
    stats.set("welded_tris", (double)w.tris.size());
}
