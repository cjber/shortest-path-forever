// Whether every raw contact a step off one edge can meet on a landing rises past a step: the lowest of the landing's
// raw support within the raw reach of the edge's own raw floor (its support within half a lattice step of the edge, as
// `prove` departs) is more than a step above that floor's highest. Each part is clipped to a box around the edge no
// narrower than its distance, and an affine height peaks at a corner of it, so a sloped patch counts only where the
// body meets it. Stored heights round to half a yard, so a raw rise just past a step can store as one; this proof
// is what keeps such a ledge from reading as a step the pass missed. A proved landing on the edge's own tile is kept
// for the `riser` rows.
struct RawRiser {
    RawGeometry &raw;
    int r, c;
    const vector<int> &own;  // the edge's original faces
    Q2 from, to;
    mpq_class step_up;
    int departs = -1;  // unknown until a landing asks, then whether the edge has raw floor
    mpq_class top;
    std::set<int> found;  // proved landings on the edge's own tile

    bool operator()(const Landing &l) {
        if (!proves(l.dr, l.dc, l.provenance)) return false;
        if (!l.dr && !l.dc) found.insert(l.t);
        return true;
    }
    void write(std::string &out, int t, int e) const {
        char line[64];
        for (int landing : found) {
            std::snprintf(line, sizeof line, "riser %d %d %d\n", t, e, landing);
            out += line;
        }
    }

  private:
    bool proves(int dr, int dc, const vector<int> &provenance) {
        const mpq_class off = 1, reach = mpq_class(REACH) * XY_STEPS + off;
        if (departs < 0) {
            departs = 0;
            for (int f : own)
                for (const RawPatch &p : raw.get(r, c, f))
                    for (const Q2 &u : around_edge(p.points, from, to, off)) {
                        const mpq_class z = p.height(u);
                        if (!departs || z > top) top = z;
                        departs = 1;
                    }
        }
        if (!departs) return false;
        bool lands = false;
        mpq_class low;
        for (int f : provenance)
            for (const RawPatch &q : raw.get(r + dr, c + dc, f))
                for (const Q2 &v : around_edge(q.points, from, to, reach)) {
                    const mpq_class z = q.height(v);
                    if (!lands || z < low) low = z;
                    lands = true;
                }
        return lands && low - top > step_up;
    }
};
