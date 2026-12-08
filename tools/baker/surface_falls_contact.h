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
};
