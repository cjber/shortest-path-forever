// surface_build.cpp, part: simplify, adjacency, joins, pieces and gates. Included once, in order, by surface_build.cpp, which holds the includes.
#pragma once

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
    int operator()(const V3 &a, const V3 &b, const V3 &c, int p) const {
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

// mesh_in.OUTLINE_IN: how far, in sixteenths of a lattice step, an outline chord may cut the run it replaces.
static const i64 OUTLINE_IN = 72;

// mesh_in.segments_meet: whether closed segments p-q and a-b share a point
static bool segments_meet(const V3 &p, const V3 &q, const V3 &a, const V3 &b) {
    i64 d[4] = {icross(a, b, p), icross(a, b, q), icross(p, q, a), icross(p, q, b)};
    auto sgn = [](i64 x) { return (x > 0) - (x < 0); };
    if (sgn(d[0]) * sgn(d[1]) < 0 && sgn(d[2]) * sgn(d[3]) < 0) return true;
    const V3 *o[4][3] = {{&p, &a, &b}, {&q, &a, &b}, {&a, &p, &q}, {&b, &p, &q}};
    for (int k = 0; k < 4; k++) {
        const V3 &x = *o[k][0], &s = *o[k][1], &t = *o[k][2];
        if (d[k] == 0 && std::min(s.x, t.x) <= x.x && x.x <= std::max(s.x, t.x) && std::min(s.y, t.y) <= x.y &&
            x.y <= std::max(s.y, t.y))
            return true;
    }
    return false;
}

// mesh_in.simple_ring: a simple polygon in (x, y): distinct points, no side doubling back along the one before it, no
// two other sides touching
static bool simple_ring(const vector<V3> &verts, const vector<int> &ring) {
    size_t n = ring.size();
    std::set<std::pair<i64, i64>> seen;
    for (int u : ring)
        if (!seen.insert({verts[u].x, verts[u].y}).second) return false;
    for (size_t i = 0; i < n; i++) {
        const V3 &p = verts[ring[(i + n - 1) % n]], &q = verts[ring[i]], &r = verts[ring[(i + 1) % n]];
        if (icross(p, q, r) == 0 && (q.x - p.x) * (r.x - q.x) + (q.y - p.y) * (r.y - q.y) < 0) return false;
        for (size_t j = i + 2; j < n; j++) {
            if (i == 0 && j == n - 1) continue;
            if (segments_meet(verts[ring[i]], verts[ring[(i + 1) % n]], verts[ring[j]], verts[ring[(j + 1) % n]]))
                return false;
        }
    }
    return true;
}

static void simplify(Welded &w, const vector<Frac> &bound_in, const vector<char> &frozen,
                     const vector<std::pair<int, int>> &twins, const Classifier &classify, i64 &removed_out,
                     i64 &outline_out, i64 &paired_out, Frac &worst_out,
                     vector<vector<int>> &provenance) {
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
    // twin[v]: the vertex at v's point across a join, or negative when v has none or more than one
    vector<int> twin(verts.size(), -1);
    for (auto &pq : twins)
        for (auto [x, y] : {pq, std::make_pair(pq.second, pq.first)}) twin[x] = twin[x] == -1 || twin[x] == y ? y : -2;

    auto fan = [&](int v, vector<int> &ts, vector<int> &ring) {
        ts.assign(star[v].begin(), star[v].end());
        if (ts.size() < 3) return false;
        for (int t : ts)
            if (cls[t] != cls[ts[0]] || !frac_eq(bound[t], bound[ts[0]]))
                return false;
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

    // v's star as open chains x0 -> ... -> xk, one per place v is on the outline, each with its triangles (sorted);
    // chains of one triangle or of mixed class or bound left out; none when the star is not such chains
    auto open_fans = [&](int v, vector<vector<int>> &tss, vector<vector<int>> &chains) {
        tss.clear();
        chains.clear();
        vector<int> ts(star[v].begin(), star[v].end());
        std::unordered_map<int, std::pair<int, int>> nxt;  // a -> (b, triangle)
        std::unordered_set<int> ends;
        for (int t : ts) {
            int k = tris[t][0] == v ? 0 : tris[t][1] == v ? 1 : 2;
            int a = tris[t][(k + 1) % 3], b = tris[t][(k + 2) % 3];
            if (!nxt.emplace(a, std::make_pair(b, t)).second) return;
            ends.insert(b);
        }
        if (ends.size() != nxt.size()) return;
        size_t total = 0;
        vector<vector<int>> all_ts, all_chains;
        for (int t : ts) {
            int k = tris[t][0] == v ? 0 : tris[t][1] == v ? 1 : 2;
            vector<int> chain = {tris[t][(k + 1) % 3]}, held;
            if (ends.count(chain[0])) continue;
            for (auto it = nxt.find(chain.back()); it != nxt.end(); it = nxt.find(chain.back())) {
                held.push_back(it->second.second);
                chain.push_back(it->second.first);
            }
            std::sort(held.begin(), held.end());
            total += held.size();
            all_ts.push_back(std::move(held));
            all_chains.push_back(std::move(chain));
        }
        if (total != ts.size()) return;  // a closed fan as well
        for (size_t i = 0; i < all_ts.size(); i++) {
            const vector<int> &h = all_ts[i];
            bool one = h.size() > 1;
            for (int t : h) one = one && cls[t] == cls[h[0]] && frac_eq(bound[t], bound[h[0]]);
            if (one) tss.push_back(h), chains.push_back(all_chains[i]);
        }
    };

    // the outline vertices each open edge stands for: those removed between its ends
    std::unordered_map<i64, vector<int>> skipped;
    // Ordinary chords only cut the welded footprint. Both sides of a paired seam may move together.
    auto near_seg = [&](const V3 &p, const V3 &a, const V3 &b, bool paired) {
        i64 lx = b.x - a.x, ly = b.y - a.y, len2 = lx * lx + ly * ly;
        i64 along = (p.x - a.x) * lx + (p.y - a.y) * ly;
        i128 c = icross(a, b, p);
        if (c > 0 && !paired) return false;
        if (along <= 0 || along >= len2) {
            const V3 &q = along <= 0 ? a : b;
            i64 dx = p.x - q.x, dy = p.y - q.y;
            return (i128)256 * (dx * dx + dy * dy) <= OUTLINE_IN * OUTLINE_IN;
        }
        return (i128)256 * c * c <= (i128)OUTLINE_IN * OUTLINE_IN * len2;
    };
    auto within_cut = [&](int a, int v, int b, bool paired) {
        const V3 &pa = verts[a], &pb = verts[b];
        if (!near_seg(verts[v], pa, pb, paired)) return false;
        for (i64 k : {edge_key(a, v), edge_key(v, b)}) {
            auto it = skipped.find(k);
            if (it != skipped.end())
                for (int u : it->second)
                    if (!near_seg(verts[u], pa, pb, paired)) return false;
        }
        return true;
    };

    struct Plan {
        Frac err;
        vector<int> ts;
        vector<ITri> fill;
        vector<vector<int>> unders;
        int chord_a = -1, chord_b = -1;  // an outline removal's new open edge
        // a paired removal's other side: twin w of v at version wv, its star, fill and chord
        int w = -1;
        i64 wv = 0;
        vector<int> ts_w;
        vector<ITri> fill_w;
        vector<vector<int>> unders_w;
        int chord_wa = -1, chord_wb = -1;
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

    // best, or the refill of ring over star triangles ts when it has less error; (ca, cb) is the outline chord of an
    // outline vertex, whose refill takes the class of its star, or (-1, -1)
    auto plan_ring = [&](const vector<int> &ts, const vector<int> &ring, int ca, int cb, Plan &best, bool &found) {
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
        // the edges that keep their heights: every ring side but an outline removal's new chord
        std::set<std::pair<int, int>> kept = sides;
        if (ca >= 0) kept.erase({ca, cb});
        vector<int> rotated(n);
        vector<ITri> fill;
        for (size_t r = 0; r < n; r++) {
            for (size_t i = 0; i < n; i++) rotated[i] = ring[(r + i) % n];
            if (!ear_clip(verts, rotated, fill)) continue;
            bool ok = true;
            if (ca < 0)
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
                Frac e = error(fill[k], under, kept, unders[k]);
                if (first || frac_lt(worst, e)) worst = e;
                first = false;
            }
            if (frac_le(worst, limit) && (!found || frac_lt(worst, best.err))) {
                best.err = worst;
                best.ts = ts;
                best.fill = fill;
                best.unders = std::move(unders);
                best.chord_a = ca, best.chord_b = cb;
                found = true;
                if (worst.n == 0) break;
            }
        }
    };

    auto plan_side = [&](int v, Plan &best, bool paired) {
        vector<int> ts, ring;
        if (!has_star[v]) return false;
        bool found = false;
        if (fan(v, ts, ring)) {
            plan_ring(ts, ring, -1, -1, best, found);
            return found;
        }
        if (frozen[v] && !paired) return false;
        vector<vector<int>> tss, chains;
        open_fans(v, tss, chains);
        for (size_t i = 0; i < chains.size(); i++) {
            int ca = chains[i].back(), cb = chains[i][0];
            if (within_cut(ca, v, cb, paired) && !live_of(ca, cb) && !live_of(cb, ca) && simple_ring(verts, chains[i]))
                plan_ring(tss[i], chains[i], ca, cb, best, found);
        }
        return found;
    };

    // A join vertex v goes with its twin w: v's chord a -> b and w's chord twin(b) -> twin(a) are one stretch of the
    // seam on its two sides, so the pair stays a join. Each side cuts the other's gain, so the outline tolerance is
    // OUTLINE_IN on both sides of the chord.
    auto plan = [&](int v, Plan &best) {
        if (plan_side(v, best, false)) return true;
        int w = twin[v];
        if (!frozen[v] || w < 0 || twin[w] != v) return false;
        Plan a, b;
        if (!plan_side(v, a, true) || a.chord_a < 0 || twin[a.chord_a] < 0 || twin[a.chord_b] < 0) return false;
        if (!plan_side(w, b, true) || b.chord_a != twin[a.chord_b] || b.chord_b != twin[a.chord_a]) return false;
        best = std::move(a);
        if (frac_lt(best.err, b.err)) best.err = b.err;
        best.w = w, best.wv = version[w];
        best.ts_w = std::move(b.ts), best.fill_w = std::move(b.fill), best.unders_w = std::move(b.unders);
        best.chord_wa = b.chord_a, best.chord_wb = b.chord_b;
        return true;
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
    i64 removed = 0, outline = 0, paired = 0;
    Frac worst{0, 1};
    while (!heap.empty()) {
        Entry top = heap.top();
        heap.pop();
        Plan p = std::move(plans[top.plan]);
        plans[top.plan] = Plan();
        if (top.version != version[top.v]) continue;
        if (p.w >= 0 && (p.wv != version[p.w] || !has_star[p.w])) continue;
        auto apply = [&](int v, const vector<int> &ts, const vector<ITri> &fill, vector<vector<int>> &unders, int ca,
                         int cb) {
            for (int t : ts) {
                alive[t] = 0;
                for (int k = 0; k < 3; k++) {
                    star[tris[t][k]].erase(t);
                    live[{tris[t][k], tris[t][(k + 1) % 3]}]--;
                }
            }
            for (size_t k = 0; k < fill.size(); k++) {
                int t = (int)tris.size();
                const ITri &tri = fill[k];
                tris.push_back(tri);
                cls.push_back(cls[ts[0]]);
                poly.push_back(poly[ts[0]]);
                bound.push_back(bound[ts[0]]);
                cover.push_back(std::move(unders[k]));
                alive.push_back(1);
                for (int e = 0; e < 3; e++) {
                    star[tri[e]].insert(t);
                    has_star[tri[e]] = 1;
                    live[{tri[e], tri[(e + 1) % 3]}]++;
                }
            }
            has_star[v] = !star[v].empty();  // else v stays on the outline where it pinches
            version[v]++;  // a plan of v's twin made v go too
            removed++;
            if (ca >= 0) {
                outline++;
                vector<int> run;
                for (i64 k : {edge_key(ca, v), edge_key(v, cb)}) {
                    auto it = skipped.find(k);
                    if (it != skipped.end()) {
                        run.insert(run.end(), it->second.begin(), it->second.end());
                        skipped.erase(it);
                    }
                    if (k == edge_key(ca, v)) run.push_back(v);
                }
                skipped[edge_key(ca, cb)] = std::move(run);
            }
        };
        apply(top.v, p.ts, p.fill, p.unders, p.chord_a, p.chord_b);
        if (p.w >= 0) {
            apply(p.w, p.ts_w, p.fill_w, p.unders_w, p.chord_wa, p.chord_wb);
            paired++;
        }
        if (frac_lt(worst, top.e)) worst = top.e;
        std::set<int> touched;
        for (auto *fill : {&p.fill, &p.fill_w})
            for (auto &t : *fill) touched.insert(t.begin(), t.end());
        for (int u : {top.v, p.w})
            if (u >= 0 && has_star[u]) touched.insert(u);
        // a paired plan reads its twin's star too
        for (int u : std::set<int>(touched))
            if (twin[u] >= 0) touched.insert(twin[u]);
        for (int u : touched) version[u]++;
        for (int u : touched) {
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
        std::set<int> faces;
        for (int original : cover[t]) faces.insert(w.poly[original]);
        provenance.emplace_back(faces.begin(), faces.end());
    }
    w = std::move(out);
    removed_out = removed;
    outline_out = outline;
    paired_out = paired;
    worst_out = worst;
}

// ---------------------------------------------------------------------------------------------------------------
// adjacency, joins, pieces, gates: mesh_in.py and surface_gen.find_joins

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

// surface_gen.seam: the shared stretch of open edges a->b and c->d on one lattice line, running opposite ways, within
// the step up in height at both ends; out holds its ends in the order a->b runs
static bool seam(const V3 &a, const V3 &b, const V3 &c, const V3 &d, i64 out[4]) {
    i64 ux = b.x - a.x, uy = b.y - a.y;
    for (const V3 *p : {&c, &d})
        if (ux * (p->y - a.y) - uy * (p->x - a.x) != 0) return false;
    bool mx = std::llabs(ux) >= std::llabs(uy);  // the axis the line runs further along
    auto at = [&](const V3 &p) { return mx ? p.x : p.y; };
    if ((at(b) - at(a)) * (at(d) - at(c)) >= 0) return false;
    i64 lo = std::max(std::min(at(a), at(b)), std::min(at(c), at(d)));
    i64 hi = std::min(std::max(at(a), at(b)), std::max(at(c), at(d)));
    if (lo >= hi) return false;
    const V3 *ends[2];
    for (int k = 0; k < 2; k++) {
        i64 s = k == 0 ? lo : hi;
        for (const V3 *p : {&a, &b, &c, &d})
            if (at(*p) == s) {
                ends[k] = p;
                break;
            }
        // edge p->q's height at s is h / l, l its run along the axis; the two heights compare cross-multiplied
        auto height = [&](const V3 &p, const V3 &q, i64 &l) {
            l = at(q) - at(p);
            return p.z * l + (s - at(p)) * (q.z - p.z);
        };
        i64 l1, l2;
        i64 h1 = height(a, b, l1), h2 = height(c, d, l2);
        if ((double)std::llabs(h1 * l2 - h2 * l1) > STEP_UP * Z_STEPS * (double)std::llabs(l1 * l2)) return false;
    }
    if (at(b) < at(a)) std::swap(ends[0], ends[1]);
    out[0] = ends[0]->x, out[1] = ends[0]->y, out[2] = ends[1]->x, out[3] = ends[1]->y;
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
        i64 lox = floordiv(std::min(a.x, b.x), JOIN_CELL), loy = floordiv(std::min(a.y, b.y), JOIN_CELL);
        i64 hix = floordiv(std::max(a.x, b.x), JOIN_CELL), hiy = floordiv(std::max(a.y, b.y), JOIN_CELL);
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
                i64 ends[4];
                if (seam(verts[tris[t][e]], verts[tris[t][(e + 1) % 3]], verts[tris[u][f]],
                            verts[tris[u][(f + 1) % 3]], ends))
                    joins.push_back({t, e, u, f, ends[0], ends[1], ends[2], ends[3]});
            }
    }
    return joins;
}

// surface_gen.round_seams_apart: a seam whose stored heights pass the step up but whose faces' heights at an end do
// not, each face's plane at the end's lattice point, gets the vertices there rounded apart: the higher edge's up and
// the lower edge's down, so the stored step at that end exceeds the step up as the faces' does and no reader of the
// stored heights finds the seam. Repeats until a pass changes no height. Marks the vertices it moved in moved
static void round_seams_apart(Welded &w, i64 z_base, vector<char> &moved) {
    double zb = (double)z_base / Z_BASE_STEPS;
    moved.assign(w.verts.size(), 0);
    for (bool changed = true; changed;) {
        changed = false;
        vector<std::array<int, 3>> adj;
        adjacency(w.tris, adj);
        for (const Join &j : find_joins(w.verts, w.tris, adj)) {
            int a = w.tris[j.t][j.e], b = w.tris[j.t][(j.e + 1) % 3];
            int c = w.tris[j.u][j.f], d = w.tris[j.u][(j.f + 1) % 3];
            bool mx = std::llabs(w.verts[b].x - w.verts[a].x) >= std::llabs(w.verts[b].y - w.verts[a].y);
            auto at = [&](int v) { return mx ? w.verts[v].x : w.verts[v].y; };
            for (i64 s : {mx ? j.x0 : j.y0, mx ? j.x1 : j.y1}) {
                // edge p->q's height at s on face f, and the vertices it comes from
                auto height = [&](int p, int q, int f, vector<int> &from) {
                    double zp = w.exact.at({p, f}), zq = w.exact.at({q, f});
                    if (at(p) == s) {
                        from = {p};
                        return zp;
                    }
                    if (at(q) == s) {
                        from = {q};
                        return zq;
                    }
                    from = {p, q};
                    return zp + (double)(s - at(p)) * (zq - zp) / (double)(at(q) - at(p));
                };
                vector<int> one, two;
                int fa = w.poly[j.t], fc = w.poly[j.u];
                double h1 = height(a, b, fa, one), h2 = height(c, d, fc, two);
                if (std::fabs(h1 - h2) <= STEP_UP) continue;
                for (auto [from, f, up] : {std::make_tuple(&one, fa, h1 > h2), std::make_tuple(&two, fc, h2 > h1)})
                    for (int v : *from) {
                        double z = (w.exact.at({v, f}) - zb) * Z_STEPS;
                        i64 r = up ? std::max(w.verts[v].z, (i64)std::ceil(z))
                                   : std::min(w.verts[v].z, (i64)std::floor(z));
                        if (w.verts[v].z != r) w.verts[v].z = r, moved[v] = 1, changed = true;
                    }
            }
        }
    }
}

// surface_gen.Lattice.lower_base: the height base moves down to the lowest stored height when one lies below it,
// keeping every vertex's world height, since the format stores heights from 0 up. A vertex rounded down from its
// face's plane at a lattice point beyond the faces' corners (round_seams_apart) can sit below the corners' base
static void lower_base(Welded &w, i64 &z_base) {
    i64 low = 0;
    for (const V3 &v : w.verts) low = std::min(low, v.z);
    if (low == 0) return;
    z_base += low * (Z_BASE_STEPS / Z_STEPS);
    for (V3 &v : w.verts) v.z -= low;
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
            // mesh_in.faces_out: an edge near the line that faces into the tile is a sliver's inner rim, no gate's
            i64 along = bv - av;
            bool out = side == 0 || side == 3 ? along < 0 : along > 0;
            if (hiv - lov >= 1 && out) by_side[side].push_back({lov, hiv, lo.z, hi.z, (int)t, e});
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
