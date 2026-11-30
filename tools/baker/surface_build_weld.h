// surface_build.cpp, part: floor_pieces, risers, the integer mesh helpers and weld. Included once, in order, by surface_build.cpp, which holds the includes.
#pragma once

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
