// Scratch-only paired search. Stage's Q2 coordinates are lattice steps from the source tile origin.
template <class F> static vector<Q2> clip_q(const vector<Q2> &poly, F f) {
    vector<Q2> out;
    for (size_t i = 0; i < poly.size(); i++) {
        const Q2 &p = poly[i], &q = poly[(i + 1) % poly.size()];
        mpq_class a = f(p), b = f(q);
        if (a >= 0) out.push_back(p);
        if (a * b < 0) {
            const mpq_class u = a / (a - b);
            out.push_back({p.x + u * (q.x - p.x), p.y + u * (q.y - p.y)});
        }
    }
    return out;
}

static mpq_class dist2(const Q2 &p, const Q2 &q) {
    return (p.x - q.x) * (p.x - q.x) + (p.y - q.y) * (p.y - q.y);
}

static Q2 nearest_patch(const vector<Q2> &poly, const Q2 &p, mpq_class &d) {
    mpq_class area = 0;
    for (size_t i=0;i<poly.size();i++)
        area += cross(poly[0],poly[i],poly[(i+1)%poly.size()]);
    if (area > 0) return nearest_in_plan(poly,p,d);
    Q2 point=poly.front();
    d = dist2(point,p);
    for (size_t i=0;i<poly.size();i++) {
        const Q2 next=nearest_on_segment(p,poly[i],poly[(i+1)%poly.size()]);
        const mpq_class delta=dist2(next,p);
        if (delta<d) point=next,d=delta;
    }
    return point;
}

static bool through_open(const vector<Q2> &poly, const Q2 &p, const Q2 &q) {
    mpq_class low = 0, high = 1;
    for (size_t i = 0; i < poly.size(); i++) {
        const auto &a = poly[i], &b = poly[(i + 1) % poly.size()];
        mpq_class m = cross(a,b,p), n = cross(a,b,q);
        if (m <= 0 && n <= 0) return false;
        if (m > 0 && n > 0) continue;
        const mpq_class cut = m / (m - n);
        if (m <= 0 && cut > low) low = cut;
        if (n <= 0 && cut < high) high = cut;
        if (low >= high) return false;
    }
    return true;
}

// Closed segment interval inside a convex patch, in exact plan rationals.
static std::pair<mpq_class,mpq_class> supports(const vector<Q2> &poly,const Q2 &p,const Q2 &q) {
    mpq_class low=0, high=1;
    for (size_t i=0;i<poly.size();i++) {
        const auto &a=poly[i], &b=poly[(i+1)%poly.size()];
        const mpq_class u=cross(a,b,p),v=cross(a,b,q);
        if (u<0 && v<0) return {1,0};
        if (u>=0 && v>=0) continue;
        const mpq_class cut=u/(u-v);
        if (u<0 && cut>low) low=cut;
        if (v<0 && cut<high) high=cut;
    }
    return {low,high};
}

struct RawPatch {
    vector<Q2> points;
    Tri tri;
    Q2 xy[3];
    mpq_class z[3], det;
    mpq_class height(const Q2 &p) const {
        return (cross(xy[1],xy[2],p) * z[0] + cross(xy[2],xy[0],p) * z[1]
              + cross(xy[0],xy[1],p) * z[2]) / det;
    }
};

struct RawTile {
    Faces faces;
    vector<int> own;
    std::unordered_map<int, vector<RawPatch>> patches;
};

struct RawGeometry {
    const std::string &dir;
    int map;
    i64 gx, gy;
    std::map<std::pair<int,int>, RawTile> tiles;

    Q2 grid(const P2 &p) const {
        return {mpq_class(p.x) * XY_STEPS - gx, mpq_class(p.y) * XY_STEPS - gy};
    }
    P2 world(const Q2 &p) const {
        return {mpq_class((p.x + gx) / XY_STEPS).get_d(), mpq_class((p.y + gy) / XY_STEPS).get_d()};
    }
    RawTile &tile(int r,int c) {
        auto [it, added] = tiles.try_emplace({r,c});
        if (added) load_faces(dir,map,r,c,it->second.faces,it->second.own);
        return it->second;
    }
    vector<RawPatch> &get(int r, int c, int id) {
        RawTile &data = tile(r,c);
        auto [it, added] = data.patches.try_emplace(id);
        if (!added) return it->second;
        const Faces &faces = data.faces;
        const Tri &tri = faces.tris.at(id);
        const int cls = floor_class(tri,faces.source[id],faces.liquid[id]);
        if (cls == NONE) throw std::runtime_error("raw support is not a floor");
        Plane plane;
        RawPatch patch{{},tri,{}, {}, 0};
        for (int i=0;i<3;i++) {
            patch.xy[i] = grid({tri[i].x, tri[i].y});
            patch.z[i] = mpq_class(tri[i].z) * Z_BASE_STEPS;
        }
        patch.det = cross(patch.xy[0],patch.xy[1],patch.xy[2]);
        if (patch.det <= 0) return it->second;
        for (const Poly2 &poly : floor_pieces(faces,id,cls,plane)) {
            for (const P2 &p : poly) patch.points.push_back(grid(p));
            it->second.push_back(patch);
            patch.points.clear();
        }
        return it->second;
    }
    // The model lifts onto the higher floor before an upward step. The blocked
    // footprint polygons determine whether any open part of the segment meets a wall.
    bool blocked_segment(const Faces &faces, const Tri &floor, const Q2 &p, const Q2 &q) const {
        const P2 a = world(p), b = world(q);
        const Box bounds{std::min(a.x,b.x),std::min(a.y,b.y),0,std::max(a.x,b.x),std::max(a.y,b.y),0};
        const Plane pl = plane(floor);
        const double slope = std::hypot(pl.gx,pl.gy) * REACH;
        for (int i : faces.near(bounds, REACH)) {
            const Box &other = faces.box[i];
            if (other.x0 > bounds.x1 + REACH || other.x1 < bounds.x0 - REACH ||
                other.y0 > bounds.y1 + REACH || other.y1 < bounds.y0 - REACH ||
                faces.source[i] == LIQUID || faces.source[i] == WMO_LIQUID)
                continue;
            const Poly3 face = lifted(faces.tris[i], floor);
            const double lo = std::min({face[0].z,face[1].z,face[2].z});
            const double hi = std::max({face[0].z,face[1].z,face[2].z});
            if (hi <= STEP - slope || lo >= HEIGHT + slope) continue;
            const Poly2 hole = ::blocked(face,pl);
            if (hole.size() < 3 || area2(hole) <= 0) continue;
            vector<Q2> poly;
            for (const P2 &v : hole) poly.push_back(grid(v));
            if (through_open(poly,p,q)) return true;
        }
        return false;
    }
};

static vector<Q2> around_edge(vector<Q2> poly, const Q2 &a, const Q2 &b, const mpq_class &width) {
    const mpq_class dx = b.x-a.x, dy = b.y-a.y, bound = width * (abs(dx)+abs(dy));
    auto axis = [&](const Q2 &p) { return mpq_class((p.x-a.x)*dx+(p.y-a.y)*dy); };
    const mpq_class span = axis(b);
    poly = clip_q(poly,[&](const Q2 &p) { return mpq_class(axis(p)+bound); });
    poly = clip_q(poly,[&](const Q2 &p) { return mpq_class(span+bound-axis(p)); });
    poly = clip_q(poly,[&](const Q2 &p) { return mpq_class(bound-cross(a,b,p)); });
    return clip_q(poly,[&](const Q2 &p) { return mpq_class(bound+cross(a,b,p)); });
}

static vector<Q2> beside_triangle(vector<Q2> poly, const Landing &l) {
    const Q2 tri[3] = {q2(l.la),q2(l.lb),q2(l.lc)};
    for (int i=0;i<3;i++) {
        const Q2 &a=tri[i], &b=tri[(i+1)%3];
        const mpq_class round = (abs(b.x-a.x)+abs(b.y-a.y))/2;
        poly=clip_q(poly,[&](const Q2 &p){return mpq_class(cross(a,b,p)+round);});
    }
    return poly;
}

static vector<Q2> samples(const vector<Q2> &poly) {
    vector<Q2> points = poly;
    Q2 center{0,0};
    for (size_t i=0;i<poly.size();i++) {
        const auto &a = poly[i], &b = poly[(i+1)%poly.size()];
        points.push_back({(a.x+b.x)/2,(a.y+b.y)/2});
        center.x += a.x;
        center.y += a.y;
    }
    if (!poly.empty()) points.push_back({center.x / (unsigned long)poly.size(),center.y / (unsigned long)poly.size()});
    return points;
}

// Try the surrounding lattice points and, for a landing, one more rung into the support.
// The final chord must still fit the move's reach and have both endpoints on raw support.
static vector<L2> nearby_lattice(const Q2 &p, const L2 &a, const L2 &b, const L2 &c, int inset = 0) {
    auto floor = [](const mpq_class &f) -> i64 {
        mpz_class n;
        mpz_fdiv_q(n.get_mpz_t(), f.get_num_mpz_t(), f.get_den_mpz_t());
        return n.get_si();
    };
    const i64 x=floor(p.x), y=floor(p.y);
    vector<L2> points;
    for (i64 i=x-inset; i<=x+1+inset; i++)
        for (i64 j=y-inset; j<=y+1+inset; j++) {
            L2 l{i,j};
            if (side(a,b,l)>=0 && side(b,c,l)>=0 && side(c,a,l)>=0 && (inset || dist2(p,q2(l))<=frac(1,2)))
                points.push_back(l);
        }
    std::stable_sort(points.begin(),points.end(),[&](const L2 &u,const L2 &v) {
        return dist2(p,q2(u))<dist2(p,q2(v));
    });
    return points;
}

// Extremes over each affine raw plane and both ends bound the height on the entire stored chord.
struct RawHeightBounds {
    RawGeometry &raw;
    struct RawPlane {
        mpq_class x, y, offset;
    };
    using HeightBounds = std::pair<mpq_class, mpq_class>;
    std::map<std::tuple<int,int,int>, RawPlane> raw_planes;
    HeightBounds support_extrema(int r, int c, const vector<int> &ids) {
        const auto &faces = raw.tile(r, c).faces;
        HeightBounds height;
        bool first = true;
        for (int id : ids)
            for (const P3 &p : faces.tris.at(id)) {
                const mpq_class z = mpq_class(p.z) * Z_BASE_STEPS;
                if (first || z < height.first) height.first = z;
                if (first || z > height.second) height.second = z;
                first = false;
            }
        if (first) throw std::runtime_error("missing raw support faces");
        return height;
    }

    HeightBounds bounds(int rr, int cc, const vector<int> &ids, const Q2 &first, const Q2 &last) {
        HeightBounds out;
        bool initialized=false;
        auto &geometry=raw.tile(rr,cc).faces;
        for (int id : ids) {
            auto [it, added]=raw_planes.try_emplace({rr,cc,id});
            RawPlane &plane=it->second;
            if (added) {
                const Tri &face=geometry.tris.at(id);
                const Q2 a=raw.grid({face[0].x,face[0].y});
                const Q2 b=raw.grid({face[1].x,face[1].y});
                const Q2 c=raw.grid({face[2].x,face[2].y});
                const mpq_class det=cross(a,b,c), z(face[0].z);
                if (det==0) throw std::runtime_error("source support plane is vertical");
                const mpq_class dz1=mpq_class(face[1].z)-z, dz2=mpq_class(face[2].z)-z;
                plane.x=(dz1*(c.y-a.y)-dz2*(b.y-a.y))/det*Z_BASE_STEPS;
                plane.y=((b.x-a.x)*dz2-(c.x-a.x)*dz1)/det*Z_BASE_STEPS;
                plane.offset=z*Z_BASE_STEPS-plane.x*a.x-plane.y*a.y;
            }
            const mpq_class a=plane.x*first.x+plane.y*first.y+plane.offset;
            const mpq_class b=plane.x*last.x+plane.y*last.y+plane.offset;
            const auto lo=std::min(a,b), hi=std::max(a,b);
            if (!initialized || lo<out.first) out.first=lo;
            if (!initialized || hi>out.second) out.second=hi;
            initialized=true;
        }
        if (!initialized) throw std::runtime_error("missing raw support planes");
        return out;
    }

    // Cut a solid wall by the vertical plane of the fall. In this plane the
    // body's axis spans from the descending foot to HEIGHT above it.
    bool wall_intercepts_fall(const vector<Q3> &face, const Q2 &a, const Q2 &b, const StoredMove &move,
                              const mpq_class &low, const mpq_class &high, const Surf &own, int source) {
        const mpq_class dx = b.x - a.x, dy = b.y - a.y, len2 = dx * dx + dy * dy;
        if (len2 == 0) return false;
        Q2 point[3], plan[3];
        mpq_class side[3];
        for (int i = 0; i < 3; i++) {
            const auto &p = face[i];
            plan[i] = {p.x, p.y};
            side[i] = cross(a, b, plan[i]);
            point[i] = {((p.x-a.x)*dx+(p.y-a.y)*dy)/len2, p.z};
        }
        // Following a wall on its plane is distinct from crossing it.
        if (side[0] == 0 && side[1] == 0 && side[2] == 0) return false;
        vector<Q2> cut;
        for (int i = 0; i < 3; i++) {
            const int j = (i + 1) % 3;
            if (side[i] == 0) cut.push_back(point[i]);
            if (sgn(side[i]) * sgn(side[j]) < 0) {
                const mpq_class f = side[i] / (side[i] - side[j]);
                cut.push_back({point[i].x + f * (point[j].x - point[i].x),
                               point[i].y + f * (point[j].y - point[i].y)});
            }
        }
        if (cut.empty()) return false;
        const mpq_class first = (move.ledge_height - high) / move.drop;
        const mpq_class last = (move.ledge_height - low) / move.drop;
        auto above_foot = [&](const Q2 &p) { return mpq_class(p.y - move.ledge_height + p.x * move.drop); };
        cut = clip_q(cut, [&](const Q2 &p) { return mpq_class(p.x - first); });
        cut = clip_q(cut, [&](const Q2 &p) { return mpq_class(last - p.x); });
        cut = clip_q(cut, above_foot);
        cut = clip_q(cut, [&](const Q2 &p) { return mpq_class(mpq_class(HEIGHT) - above_foot(p)); });
        if (cut.empty()) return false;
        Q2 hit{0, 0};
        for (const Q2 &p : cut) hit.x += p.x, hit.y += p.y;
        hit.x /= cut.size(), hit.y /= cut.size();
        if (!(first < hit.x && hit.x < last && above_foot(hit) > 0 && above_foot(hit) < HEIGHT)) return false;

        // A vertical cliff attached to the source rim can lie a fraction of a
        // lattice step beyond its snapped departure. A genuine outward exit
        // across that same raw edge does not enter an independent obstacle.
        const Q2 u = plan[0], v = dist2(u, plan[1]) > 0 ? plan[1] : plan[2];
        if (dist2(u, v) == 0 || cross(u, v, plan[1]) != 0 || cross(u, v, plan[2]) != 0 ||
            hit.x * hit.x * len2 > frac(1, 2)) return true;
        const Faces &supports = raw.tile(own.r, own.c).faces;
        for (int id : own.provenance[source]) {
            const Tri &support = supports.tris[id];
            for (int i = 0; i < 3; i++) {
                const P3 &p = support[i], &q = support[(i+1)%3], &inside = support[(i+2)%3];
                const Q2 s = raw.grid({p.x,p.y}), e = raw.grid({q.x,q.y});
                if (cross(u,v,s) != 0 || cross(u,v,e) != 0 || segment_d2(a,s,e) > frac(1,2) ||
                    sgn(cross(u,v,b)) * sgn(cross(u,v,raw.grid({inside.x,inside.y}))) >= 0) continue;
                const mpq_class sx = e.x - s.x, sy = e.y - s.y, edge2 = sx*sx + sy*sy;
                if (edge2 == 0) continue;
                bool attached = false, rises = false;
                for (const auto &w : face) {
                    const mpq_class along = ((w.x-s.x)*sx + (w.y-s.y)*sy) / edge2;
                    const mpq_class rim = mpq_class(p.z) + along * (mpq_class(q.z) - p.z);
                    attached |= w.z == rim && along >= 0 && along <= 1;
                    rises |= w.z > rim;
                }
                if (attached && !rises) return false;
            }
        }
        return true;
    }

    // The raw bounds exclude endpoint height uncertainty. Travel still follows
    // the encoded chord, and actual endpoint support faces cannot intercept it.
    bool intercepts_fall(const Faces &faces, const Surf &own, int t, const L2 &ledge, const Landing &landing,
                         const StoredMove &move) {
        const Q2 a = q2({ledge.x - XY_BIAS, ledge.y - XY_BIAS});
        const Q2 b = q2({move.landing.x - XY_BIAS - landing.dr * TILE_STEPS,
                         move.landing.y - XY_BIAS - landing.dc * TILE_STEPS});
        const int r = own.r + landing.dr, c = own.c + landing.dc;
        const mpq_class source = bounds(own.r, own.c, own.provenance[t], a, a).first / Z_BASE_STEPS;
        const mpq_class dest = bounds(r, c, landing.provenance, b, b).second / Z_BASE_STEPS;
        const mpq_class end = move.ledge_height - move.drop;
        const mpq_class high = std::min(source, move.ledge_height), low = std::max(dest, end);
        if (high <= low) return false;
        const P2 p = raw.world(a), q = raw.world(b);
        const Box sweep{std::min(p.x, q.x), std::min(p.y, q.y), low.get_d(),
                        std::max(p.x, q.x), std::max(p.y, q.y), high.get_d()};
        const mpq_class radius(RADIUS), reach2 = radius * radius * XY_STEPS * XY_STEPS;
        const Q2 origin{0, 0};
        auto project = [&](const Q3 &v) {
            const mpq_class f = (move.ledge_height - v.z) / move.drop;
            return Q2{v.x - a.x - f * (b.x - a.x), v.y - a.y - f * (b.y - a.y)};
        };
        auto endpoint_support = [](const Tri &face, const Faces &supports, const vector<int> &ids) {
            return std::any_of(ids.begin(), ids.end(), [&](int id) {
                const Tri &candidate = supports.tris[id];
                return p3_eq(face[0], candidate[0]) && p3_eq(face[1], candidate[1]) && p3_eq(face[2], candidate[2]);
            });
        };
        for (int id : faces.near(sweep, RADIUS)) {
            const Box &box = faces.box[id];
            if (box.z1 <= sweep.z0 || box.z0 >= sweep.z1 + HEIGHT ||
                box.x0 > sweep.x1 + RADIUS || box.x1 < sweep.x0 - RADIUS ||
                box.y0 > sweep.y1 + RADIUS || box.y1 < sweep.y0 - RADIUS ||
                faces.source[id] == LIQUID || faces.source[id] == WMO_LIQUID) continue;
            const Tri &face = faces.tris[id];
            const bool wall = floor_class(face, faces.source[id], faces.liquid[id]) == NONE;
            if (wall) {
                // A face outside the axis's plan box cannot cross its center.
                if (box.x0 > sweep.x1 || box.x1 < sweep.x0 || box.y0 > sweep.y1 || box.y1 < sweep.y0) continue;
            } else if (box.z0 >= sweep.z1 || endpoint_support(face, raw.tile(own.r, own.c).faces, own.provenance[t]) ||
                       endpoint_support(face, raw.tile(r, c).faces, landing.provenance)) {
                continue;
            }

            vector<Q3> span;
            for (const P3 &v : face) {
                const Q2 point = raw.grid({v.x, v.y});
                span.push_back({point.x, point.y, mpq_class(v.z)});
            }
            if (wall) {
                if (wall_intercepts_fall(span, a, b, move, low, high, own, t)) return true;
                continue;
            }
            auto clip = [&](const mpq_class &limit, int sign) {
                vector<Q3> inside;
                for (size_t i = 0; i < span.size(); i++) {
                    const auto &u = span[i], &v = span[(i + 1) % span.size()];
                    if (sign * cmp(u.z, limit) >= 0) inside.push_back(u);
                    if ((u.z < limit && v.z > limit) || (u.z > limit && v.z < limit)) {
                        const mpq_class f = (limit - u.z) / (v.z - u.z);
                        inside.push_back({u.x + f * (v.x - u.x), u.y + f * (v.y - u.y), limit});
                    }
                }
                span = std::move(inside);
            };
            clip(low, 1);
            clip(high, -1);
            // Subtract the chord axis at each vertex's own Z. This affine
            // projection preserves convexity, including for a sloped face.
            vector<Q2> footprint;
            for (const auto &v : span) footprint.push_back(project(v));
            bool left = false, right = false;
            for (size_t i = 0; i < footprint.size(); i++) {
                const Q2 &u = footprint[i], &v = footprint[(i + 1) % footprint.size()];
                if (segment_d2(origin, u, v) < reach2) return true;
                const int side = sgn(cross(u, v, origin));
                left |= side > 0;
                right |= side < 0;
            }
            if (left != right) return true;
        }
        return false;
    }
};
