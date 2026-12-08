// Raw collision checks for encoded step chords. Include after the falls stage's face index.

// Does a face stand in the body between the step and the collision height at (x, y) on the floor triangle's plane:
// surface_gen.floor_pieces' blocked rule, the point strictly inside a blocked region as the build cuts them out.
static bool body_blocked(const Faces &faces, const Tri &floor, double x, double y) {
    Plane pl = plane(floor);
    double slope = std::hypot(pl.gx, pl.gy) * REACH;
    for (int g : faces.near(Box{x, y, 0, x, y, 0}, REACH)) {
        const Box &o = faces.box[g];
        if (o.x0 > x + REACH || o.x1 < x - REACH || o.y0 > y + REACH || o.y1 < y - REACH) continue;
        if (faces.source[g] == LIQUID || faces.source[g] == WMO_LIQUID) continue;
        Poly3 face = lifted(faces.tris[g], floor);
        double lo = std::min({face[0].z, face[1].z, face[2].z}), hi = std::max({face[0].z, face[1].z, face[2].z});
        if (!(hi > STEP - slope && lo < HEIGHT + slope)) continue;
        Poly2 hole = blocked(face, pl);
        if (hole.empty()) continue;
        bool inside = true;
        for (size_t i = 0; i < hole.size() && inside; i++)
            inside = left_of(hole[i], hole[(i + 1) % hole.size()], x, y) > 0;
        if (inside) return true;
    }
    return false;
}

// A riser at or below the higher stored endpoint can be stepped over. A raw wall above this permitted
// step height cannot intersect the body axis anywhere inside the encoded chord.
// Use the clearance band over the higher floor, where the body is lifted for the step.
static bool wall_crosses_step(const Faces &faces, const P3 &p, const P3 &q, double high) {
    const Box box{std::min(p.x, q.x), std::min(p.y, q.y), std::min(p.z, q.z),
                  std::max(p.x, q.x), std::max(p.y, q.y), high};
    if (p.x == q.x && p.y == q.y) return false;
    const mpq_class x(p.x), y(p.y), dx = mpq_class(q.x) - x, dy = mpq_class(q.y) - y;
    const mpq_class length2 = dx * dx + dy * dy, floor(high), ceiling = floor + mpq_class(HEIGHT);
    // Intersect the wall with the vertical plane containing the chord, then clip the intersection
    // to the open body strip over the chord. Do this in rational coordinates, including coplanarity.
    for (int g : faces.near(box, 0)) {
        const Box &bounds = faces.box[g];
        if (bounds.x0 > box.x1 || bounds.x1 < box.x0 || bounds.y0 > box.y1 || bounds.y1 < box.y0 ||
            bounds.z0 >= ceiling || bounds.z1 <= high || faces.source[g] == LIQUID ||
            faces.source[g] == WMO_LIQUID)
            continue;
        const Tri &tri = faces.tris[g];
        P3 n;
        normal(tri, n.x, n.y, n.z);
        if (std::abs(n.z) >= COS_STEEP * std::hypot(n.x, n.y, n.z)) continue;
        Q2 at[3];
        mpq_class side[3];
        for (int i = 0; i < 3; ++i) {
            const mpq_class tx = mpq_class(tri[i].x) - x, ty = mpq_class(tri[i].y) - y;
            side[i] = dx * ty - dy * tx;
            at[i] = {(dx * tx + dy * ty) / length2, mpq_class(tri[i].z)};
        }
        vector<Q2> span;
        for (int i = 0; i < 3; ++i) {
            const int j = (i + 1) % 3;
            const mpq_class &a = side[i], &b = side[j];
            if (a == 0) span.push_back(at[i]);
            if ((a < 0 && b > 0) || (a > 0 && b < 0)) {
                const mpq_class t = a / (a - b);
                span.push_back({at[i].x + t * (at[j].x - at[i].x), at[i].y + t * (at[j].y - at[i].y)});
            }
        }
        auto clip = [&](auto eval) {
            vector<Q2> next;
            for (size_t i = 0; i < span.size(); ++i) {
                const Q2 &a = span[i], &b = span[(i + 1) % span.size()];
                const mpq_class u = eval(a), v = eval(b);
                if (u >= 0) next.push_back(a);
                if ((u < 0 && v > 0) || (u > 0 && v < 0)) {
                    const mpq_class t = u / (u - v);
                    next.push_back({a.x + t * (b.x - a.x), a.y + t * (b.y - a.y)});
                }
            }
            span = std::move(next);
        };
        clip([](const Q2 &p) { return p.x; });
        clip([](const Q2 &p) { return mpq_class(1 - p.x); });
        clip([&](const Q2 &p) { return mpq_class(p.y - floor); });
        clip([&](const Q2 &p) { return mpq_class(ceiling - p.y); });
        if (span.empty()) continue;
        Q2 middle{0, 0};
        for (const Q2 &point : span) middle.x += point.x, middle.y += point.y;
        middle.x /= span.size(), middle.y /= span.size();
        if (middle.x > 0 && middle.x < 1 && middle.y > floor && middle.y < ceiling) return true;
    }
    return false;
}
