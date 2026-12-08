struct Q3 {
    mpq_class x, y, z;
};

// The point of triangle (a, b, c) nearest p in space, exactly: mesh_in.nearest_3d, operation for operation
static Q3 nearest_3d(const Q3 &p, const Q3 &a, const Q3 &b, const Q3 &c) {
    auto sub = [](const Q3 &u, const Q3 &v) { return Q3{u.x - v.x, u.y - v.y, u.z - v.z}; };
    auto dot = [](const Q3 &u, const Q3 &v) { return mpq_class(u.x * v.x + u.y * v.y + u.z * v.z); };
    auto at = [](const Q3 &o, const Q3 &u, const mpq_class &k) {
        return Q3{o.x + k * u.x, o.y + k * u.y, o.z + k * u.z};
    };
    Q3 ab = sub(b, a), ac = sub(c, a), ap = sub(p, a), bp = sub(p, b), cp = sub(p, c);
    mpq_class d1 = dot(ab, ap), d2 = dot(ac, ap), d3 = dot(ab, bp), d4 = dot(ac, bp);
    mpq_class d5 = dot(ab, cp), d6 = dot(ac, cp);
    if (d1 <= 0 && d2 <= 0) return a;
    if (d3 >= 0 && d4 <= d3) return b;
    if (d6 >= 0 && d5 <= d6) return c;
    mpq_class vc = d1 * d4 - d3 * d2, vb = d5 * d2 - d1 * d6, va = d3 * d6 - d5 * d4;
    if (vc <= 0 && d1 >= 0 && d3 <= 0) return at(a, ab, d1 / (d1 - d3));
    if (vb <= 0 && d2 >= 0 && d6 <= 0) return at(a, ac, d2 / (d2 - d6));
    if (va <= 0 && d4 - d3 >= 0 && d5 - d6 >= 0) return at(b, sub(c, b), (d4 - d3) / ((d4 - d3) + (d5 - d6)));
    mpq_class total = va + vb + vc;
    return at(at(a, ab, vb / total), ac, vc / total);
}

// The height in yards at stored (x, y) steps of the plane of a triangle with these stored corners on a tile of this
// height base: mesh_in.plane_z
static mpq_class plane_yards(const V3 s[3], i64 z_base, const L2 &p) {
    mpq_class det = (s[1].y - s[0].y) * (s[2].x - s[0].x) - (s[1].x - s[0].x) * (s[2].y - s[0].y);
    mpq_class u = mpq_class((s[1].y - s[0].y) * (p.x - s[0].x) - (s[1].x - s[0].x) * (p.y - s[0].y)) / det;
    mpq_class w = mpq_class((p.y - s[0].y) * (s[2].x - s[0].x) - (p.x - s[0].x) * (s[2].y - s[0].y)) / det;
    mpq_class z = s[0].z + u * (s[2].z - s[0].z) + w * (s[1].z - s[0].z);
    return frac(z_base, Z_BASE_STEPS) + z / Z_STEPS;
}

// Where a record leaving own triangle t from point p of its edge (steps from the tile's origin, Surf::lattice) stores
// its ledge: the triangle's stored lattice point nearest p, ties to the smaller (x, y)
static L2 stored_ledge(const Surf &own, int t, const Q2 &p) {
    const V3 s[3] = {own.verts[own.tris[t][0]], own.verts[own.tris[t][1]], own.verts[own.tris[t][2]]};
    return lattice_point({s[0].x, s[0].y}, {s[1].x, s[1].y}, {s[2].x, s[2].y}, p.x + XY_BIAS, p.y + XY_BIAS);
}

struct StoredMove {
    mpq_class drop;
    i64 run2;
    L2 landing;
    mpq_class ledge_height;
};

// Drop in yards and squared run in lattice steps between the stored ledge and landing. Match
// surface_falls.landing's snap of the written end before checking what MeshGraph.lua will decode.
static StoredMove stored_move(const Surf &own, int t, const L2 &ledge, const Landing &l, const double end[3], int r,
                              int c) {
    const V3 s[3] = {own.verts[own.tris[t][0]], own.verts[own.tris[t][1]], own.verts[own.tris[t][2]]};
    double ex = (end[0] - tile_origin_x(r + l.dr)) * XY_STEPS + XY_BIAS;
    double ey = (end[1] - tile_origin_x(c + l.dc)) * XY_STEPS + XY_BIAS;
    Q3 corner[3];
    for (int k = 0; k < 3; k++)
        corner[k] = {l.stored[k].x, l.stored[k].y,
                     (frac(l.z_base, Z_BASE_STEPS) + frac(l.stored[k].z, Z_STEPS)) * XY_STEPS};
    Q3 n = nearest_3d({ex, ey, mpq_class(end[2]) * XY_STEPS}, corner[0], corner[1], corner[2]);
    L2 landing = lattice_point({l.stored[0].x, l.stored[0].y}, {l.stored[1].x, l.stored[1].y},
                               {l.stored[2].x, l.stored[2].y}, n.x, n.y);
    const i64 dx = landing.x - ledge.x - l.dr * TILE_STEPS;
    const i64 dy = landing.y - ledge.y - l.dc * TILE_STEPS;
    const mpq_class start = plane_yards(s, own.z_base, ledge);
    return {start - plane_yards(l.stored, l.z_base, landing), dx * dx + dy * dy, landing, start};
}

// Both moves reach the same vertex using only incident ground faces. A connected
// floor can also contain joins, or walk round a corner, so its ID alone is insufficient.
static bool same_ground_vertex(const Surf &surf, int first, int last, const L2 &point) {
    int v = -1;
    for (int vertex : surf.tris[first]) {
        const V3 &corner = surf.verts[vertex];
        if (corner.x == point.x && corner.y == point.y) v = vertex;
    }
    if (v < 0) return false;
    vector<int> fan{first};
    for (size_t i = 0; i < fan.size(); i++) {
        if (fan[i] == last) return true;
        for (int next : surf.adj[fan[i]]) {
            if (next < 0 || surf.cls[next] != GROUND) continue;
            const auto &tri = surf.tris[next];
            if (std::find(tri.begin(), tri.end(), v) != tri.end() &&
                std::find(fan.begin(), fan.end(), next) == fan.end())
                fan.push_back(next);
        }
    }
    return false;
}

// The body cannot drop through a closed gap in a surface that it cannot fit into: wherever its axis stands over such a
// gap the gap's rim lies strictly within the body's radius in plan, so the body's base rests on the rim and stops no
// lower than the rim's lowest point. A gap is a hole of the tile's surface (an inner ring of its open and wall edges,
// on no tile border, winding over itself nowhere in plan) every point of which is strictly within RADIUS of the ring,
// decided exactly. A fall off such a ring that lands lower than the ring's lowest corner is not baked; a step across it
// is.
