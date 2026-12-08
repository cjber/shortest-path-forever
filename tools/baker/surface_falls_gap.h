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
