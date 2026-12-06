// rule-ignore: file-size-no-growth - one unit kept line for line with Routing/Mesh.lua
// One tile's gate graph costs and reach for tools/baker/mesh_gen.py, from Mesh.Costs (Routing/Mesh.lua) ported line for
// line, so every cost is the double the runtime's search computes, and the corridor the router plans, the walk it
// searches and the reach it prunes by agree.
//     mesh_flood IN OUT THREADS
// IN is the tile as tools/baker/mesh_flood.lua writes it. OUT gets "edge KEY FROM TO G" for walks with no falls,
// "fall KEY FROM TO G" for walks that may take the tile's falls, G the cost in lattice steps to 17 significant
// digits, and "unbound KEY GATE" for a gate row the decoder binds to no border edge; then "units KEY N U..." with each
// of the N triangles' unit (-1 on steep ground) and "reach KEY FROM TO FALLS" for each first contact (below); then,
// on a tile with liquid ground, "swim KEY FROM TO G" and "swimfall KEY FROM TO G", the same walks costed by a swimmer
// (Mesh.Costs under opts.rate: each liquid polygon's steps at the tile's swim rate, the others' at 1). THREADS
// searches run at once.
//
// Costs: walks start at gates and the landings of other tiles' records in the tile, and end at gates and the ledges of
// the tile's records into other tiles, the nodes the corridor (Routing/MeshCorridor.lua) enters and leaves by. Every walk
// is costed to every target in the tile: one with no falls still leaves its piece at a corner it shares with another
// (an end on a corner starts in every polygon round it, as the reach search's does) or by a step.
//
// Reach: a unit is the flat (not steep) polygons joined by shared edges, a region of the tile's triangles, which a walk
// crosses every way. The same search runs from each unit as a whole, a root at every corner of its polygons at no
// cost, and from each gate and landing, and stops where it first touches another unit (a cone or a point pushed into
// one of its polygons) or sees a gate or a ledge: those contacts, "u<unit>" or "n<node>", are the reach lines, FALLS 1
// for one only the walk with falls makes. tools/baker/mesh_units.py turns them into the stored components and arcs.
//
// The search is confined to the tile, so its weights are lengths, it never runs in reverse, and a polygon edge leads
// only to the polygon across it, its joins and its portals. Expansion order and tie-breaking are Lua's: the same binary
// heap, pushed in the same order. Build with -ffp-contract=off and no fast math, so each expression rounds as LuaJIT
// rounds it.
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

namespace {

const double INF = std::numeric_limits<double>::infinity();
const double STEPS = 15;  // MeshTile.STEPS, lattice steps a yard
const double DOM = 1e-7;  // Mesh.lua DOM
const double SHORE_GAP = 2 * STEPS, SHORE_MOST = 32;
const int SHARED = 0, JOIN = 1, PORTAL = 4;  // MeshEdges modes

// The tile ---------------------------------------------------------------------------------------------------------

struct Tile {
    long key = 0;
    bool falls = false;                   // the search takes the records (MeshTile.FallFrom builds only then)
    std::vector<double> vx, vy;
    double swim = 1;                      // a liquid polygon's rate under the swim metric (MeshTile.SWIM)
    std::vector<uint8_t> vflag;           // 1 corner (a walk may bend there), 2 steep ground, 4 shore (a rated walk
                                          // may bend there too)
    std::vector<int> pFirst, pM;          // polygon P has pM[P] corners, numbered on from pFirst[P]
    std::vector<int> rFirst;              // from ring[rFirst[P]]: P's corners' vertices twice round
    std::vector<int> ring{0};             // after one unused slot, so a view from a corner before 0 is in range
    std::vector<double> ringX{0}, ringY{0};
    std::vector<uint8_t> steep;           // polygon is steep ground (one triangle)
    std::vector<double> snx, sny;         // its downhill direction (Mesh.Downhill)
    std::vector<uint8_t> water;           // polygon is liquid ground (its first triangle's class), swum
    std::vector<int> bFirst, bCount;      // per polygon corner: the entries beyond that corner's edge (MeshEdges.Beyond)
    std::vector<int> bQ, bJ;              // far polygon and its edge
    std::vector<uint8_t> bMode;           // SHARED, JOIN or PORTAL
    std::vector<int> bP, bNL, bNR, bFL, bFR;  // a portal entry's row and the row's ends at each side (MeshEdges)
    struct End {
        double x, y;
        int v;
    };
    std::vector<End> portal;              // portal row p's ends 1 to 4 at 4 * p + 1 .. 4 * p + 4 (MeshTile.Portal)
    std::vector<int> rStart, rFinish;     // records landing in the tile: polygon of the ledge and the landing
    std::vector<uint8_t> rStep, rAllowed;
    std::vector<double> rQx, rQy, rLx, rLy, rCost;
    std::vector<int> fromFirst, fromList; // records leaving each polygon, CSR in record order (MeshTile.FallFrom)
    std::vector<long> unbound;
    std::vector<int> triPoly;             // each triangle's polygon
    std::vector<int> vpFirst, vpList;     // the polygons with vertex v among their corners: vpList[vpFirst[v] ..]
    std::vector<int> unit;                // each polygon's unit, -1 on steep ground
    int nunits = 0;
    struct Node {
        int n, kind, poly;
        double x, y;
    };
    std::vector<Node> nodes;  // bound nodes, ascending n
};

struct Reader {
    std::vector<char> text;
    char *at;

    explicit Reader(const char *path) {
        FILE *f = std::fopen(path, "rb");
        if (!f) {
            std::perror(path);
            std::exit(1);
        }
        std::fseek(f, 0, SEEK_END);
        long size = std::ftell(f);
        std::fseek(f, 0, SEEK_SET);
        text.resize(size + 1);
        if (std::fread(text.data(), 1, size, f) != static_cast<size_t>(size)) {
            std::perror(path);
            std::exit(1);
        }
        text[size] = 0;
        std::fclose(f);
        at = text.data();
    }

    double num() {
        char *end;
        double v = std::strtod(at, &end);
        if (end == at) {
            std::fprintf(stderr, "mesh_flood: input ends early\n");
            std::exit(1);
        }
        at = end;
        return v;
    }

    long integer() { return static_cast<long>(num()); }
};

Tile readTile(const char *path) {
    Reader in(path);
    while (*in.at == ' ' || *in.at == '\n') {
        in.at++;
    }
    if (std::strncmp(in.at, "SPFFLOOD", 8) != 0) {
        std::fprintf(stderr, "mesh_flood: %s is not a tools/baker/mesh_flood.lua tile\n", path);
        std::exit(1);
    }
    in.at += 8;
    if (in.integer() != 3) {
        std::fprintf(stderr, "mesh_flood: %s has an unknown version\n", path);
        std::exit(1);
    }
    Tile t;
    t.key = in.integer();
    t.falls = in.integer() != 0;
    t.swim = in.num();
    int nv = in.integer(), np = in.integer(), nt = in.integer(), nportals = in.integer();
    int nrec = in.integer(), nnodes = in.integer(), nunbound = in.integer();
    for (int i = 0; i < nunbound; i++) {
        t.unbound.push_back(in.integer());
    }
    t.vx.resize(nv);
    t.vy.resize(nv);
    t.vflag.resize(nv);
    for (int v = 0; v < nv; v++) {
        t.vx[v] = in.num();
        t.vy[v] = in.num();
        t.vflag[v] = static_cast<uint8_t>(in.integer());
    }
    t.triPoly.resize(nt);
    for (int u = 0; u < nt; u++) {
        t.triPoly[u] = static_cast<int>(in.integer());
    }
    t.portal.resize(4 * nportals + 1);
    for (int i = 1; i <= 4 * nportals; i++) {
        t.portal[i].x = in.num();
        t.portal[i].y = in.num();
        t.portal[i].v = static_cast<int>(in.integer());
    }
    t.pFirst.resize(np);
    t.pM.resize(np);
    t.steep.resize(np);
    t.snx.resize(np);
    t.sny.resize(np);
    t.water.resize(np);
    for (int P = 0; P < np; P++) {
        int m = in.integer();
        t.pFirst[P] = static_cast<int>(t.bCount.size());
        t.pM[P] = m;
        t.rFirst.push_back(static_cast<int>(t.ring.size()));
        for (int k = 0; k < m; k++) {
            t.ring.push_back(static_cast<int>(in.integer()));
        }
        for (int k = 0; k < m; k++) {
            t.ring.push_back(t.ring[t.rFirst[P] + k]);
        }
        t.steep[P] = static_cast<uint8_t>(in.integer());
        if (t.steep[P]) {
            t.snx[P] = in.num();
            t.sny[P] = in.num();
        }
        t.water[P] = static_cast<uint8_t>(in.integer());
        for (int e = 0; e < m; e++) {
            int count = in.integer();
            t.bFirst.push_back(static_cast<int>(t.bQ.size()));
            t.bCount.push_back(count);
            for (int i = 0; i < count; i++) {
                int mode = in.integer();
                t.bMode.push_back(static_cast<uint8_t>(mode));
                t.bQ.push_back(in.integer());
                t.bJ.push_back(in.integer());
                int p = -1, nl = 0, nr = 0, fl = 0, fr = 0;
                if (mode == PORTAL) {
                    p = in.integer();
                    nl = in.integer();
                    nr = in.integer();
                    fl = in.integer();
                    fr = in.integer();
                }
                t.bP.push_back(p);
                t.bNL.push_back(nl);
                t.bNR.push_back(nr);
                t.bFL.push_back(fl);
                t.bFR.push_back(fr);
            }
        }
    }
    std::vector<int> f(nrec);
    for (int r = 0; r < nrec; r++) {
        f[r] = in.integer();
        t.rStart.push_back(in.integer());
        t.rFinish.push_back(in.integer());
        t.rStep.push_back(static_cast<uint8_t>(in.integer()));
        t.rAllowed.push_back(static_cast<uint8_t>(in.integer()));
        t.rQx.push_back(in.num());
        t.rQy.push_back(in.num());
        t.rLx.push_back(in.num());
        t.rLy.push_back(in.num());
        t.rCost.push_back(in.num());
    }
    // records by ledge polygon, each list in record order
    t.fromFirst.assign(np + 1, 0);
    for (int r = 0; r < nrec; r++) {
        t.fromFirst[t.rStart[r] + 1]++;
    }
    for (int P = 0; P < np; P++) {
        t.fromFirst[P + 1] += t.fromFirst[P];
    }
    t.fromList.resize(nrec);
    std::vector<int> fill(t.fromFirst.begin(), t.fromFirst.end() - 1);
    for (int r = 0; r < nrec; r++) {
        t.fromList[fill[t.rStart[r]]++] = r;
    }
    for (size_t i = 1; i < t.ring.size(); i++) {
        t.ringX.push_back(t.vx[t.ring[i]]);
        t.ringY.push_back(t.vy[t.ring[i]]);
    }
    t.vpFirst.assign(t.vx.size() + 1, 0);
    for (int P = 0; P < np; P++) {
        for (int k = 0; k < t.pM[P]; k++) {
            t.vpFirst[t.ring[t.rFirst[P] + k] + 1]++;
        }
    }
    for (size_t v = 0; v < t.vx.size(); v++) {
        t.vpFirst[v + 1] += t.vpFirst[v];
    }
    t.vpList.resize(t.vpFirst.back());
    std::vector<int> vfill(t.vpFirst.begin(), t.vpFirst.end() - 1);
    for (int P = 0; P < np; P++) {
        for (int k = 0; k < t.pM[P]; k++) {
            t.vpList[vfill[t.ring[t.rFirst[P] + k]]++] = P;
        }
    }
    for (int i = 0; i < nnodes; i++) {
        Tile::Node node{};
        node.n = in.integer();
        node.kind = in.integer();
        if (node.kind < 0) {
            continue;
        }
        node.poly = in.integer();
        node.x = in.num();
        node.y = in.num();
        t.nodes.push_back(node);
    }
    // units: the flat polygons joined by shared edges, numbered in polygon order
    std::vector<int> parent(np);
    for (int P = 0; P < np; P++) {
        parent[P] = P;
    }
    auto root = [&](int x) {
        while (parent[x] != x) {
            parent[x] = parent[parent[x]];
            x = parent[x];
        }
        return x;
    };
    for (int P = 0; P < np; P++) {
        if (t.steep[P]) {
            continue;
        }
        for (int e = 0; e < t.pM[P]; e++) {
            int at = t.bFirst[t.pFirst[P] + e], count = t.bCount[t.pFirst[P] + e];
            for (int b = at; b < at + count; b++) {
                if (t.bMode[b] == SHARED && !t.steep[t.bQ[b]]) {
                    parent[root(P)] = root(t.bQ[b]);
                }
            }
        }
    }
    t.unit.assign(np, -1);
    std::vector<int> name(np, -1);
    for (int P = 0; P < np; P++) {
        if (!t.steep[P]) {
            int r = root(P);
            if (name[r] < 0) {
                name[r] = t.nunits++;
            }
            t.unit[P] = name[r];
        }
    }
    return t;
}

// The search (Routing/Mesh.lua) -----------------------------------------------------------------------------------

const int CONE = 0, POINT = 1, GOAL = 2;
const int LV = 1, RV = 2;

double cross(double ox, double oy, double ax, double ay, double bx, double by) {
    return (ax - ox) * (by - oy) - (ay - oy) * (bx - ox);
}

double side(double ox, double oy, double dx, double dy, double bx, double by) {
    return dx * (by - oy) - dy * (bx - ox);
}

double dist(double ax, double ay, double bx, double by) {
    double dx = ax - bx, dy = ay - by;
    return std::sqrt(dx * dx + dy * dy);
}

// How much dearer root b (foot sb, height hb) reaches edge position s than root a (sa, ha), its cost D less than a's.
double margin(double s, double sa, double ha, double sb, double hb, double D) {
    double x = s - sa, y = s - sb;
    return std::sqrt(y * y + hb * hb) - std::sqrt(x * x + ha * ha) - D;
}

// Root-and-polygon pairs pushed as POINT nodes: an open-addressed set of root * np + P.
struct Seen {
    std::vector<uint64_t> slots;
    size_t used = 0;

    void clear() {
        slots.assign(1 << 16, 0);
        used = 0;
    }

    static uint64_t mix(uint64_t k) {
        k ^= k >> 33;
        k *= 0xff51afd7ed558ccdULL;
        k ^= k >> 33;
        return k;
    }

    // Adds k; false when it was there. Keys are stored plus one, so 0 marks an empty slot.
    bool add(uint64_t k) {
        if ((used + 1) * 2 > slots.size()) {
            std::vector<uint64_t> old;
            old.swap(slots);
            slots.assign(old.size() * 2, 0);
            used = 0;
            for (uint64_t o : old) {
                if (o) {
                    put(o);
                }
            }
        }
        return put(k + 1);
    }

    bool put(uint64_t stored) {
        size_t mask = slots.size() - 1, i = mix(stored) & mask;
        while (slots[i]) {
            if (slots[i] == stored) {
                return false;
            }
            i = (i + 1) & mask;
        }
        slots[i] = stored;
        used++;
        return true;
    }
};

struct Target {
    double x, y;
    int poly;
    double g;  // NaN until reached
    bool reached = false;
    int node = -1;  // the S3 node, for a reach contact
};

// An edge's record for dominance (Mesh.lua edgeOf): its first corner, unit direction and length, and the expanded
// cones' (lo, hi, root), n of them.
struct Edge {
    bool made = false;
    double cx = 0, cy = 0, ux = 0, uy = 0, length = 0;
    int n = 0;
    std::vector<double> cones;
};

struct Search {
    const Tile &T;
    bool falls = false;
    bool aim = false;  // A* toward the one target
    // rated (Mesh.lua opts.rate): each polygon's steps cost its rate (`rateOf`), here the rate of the polygon the node
    // expanding now walks in; unrated every rate is 1
    bool rated = false;
    double here = 1;

    double rateOf(int P) const { return rated && T.water[P] ? T.swim : 1; }

    // Whether a walk may bend at vertex v: a corner, or rated also a shore vertex (Mesh.lua bends).
    bool bends(int v) const { return (T.vflag[v] & 1) || (rated && (T.vflag[v] & 4)); }
    double hx = 0, hy = 0;

    // nodes, each on the heap with its keys: f, then its root's g
    struct Entry {
        double f, g;
        int id;
    };
    std::vector<int> nRoot, nPoly, nEdge, nKind, nFlag, nSeen;
    std::vector<double> nLdx, nLdy, nRdx, nRdy, nLo, nHi;
    std::vector<Entry> heap{Entry{}};  // heap[0] unused: Lua's 1-based heap
    std::vector<int> freeIds;
    // roots
    std::vector<double> rX, rY, rG;
    std::vector<int> rParent, rTurn, rGap;
    std::vector<uint8_t> rDead;
    std::vector<double> best;  // by key: vertex v, then 2 per record, then the start, then turn points (`shore`)
    size_t fixedKeys;
    std::unordered_map<uint64_t, int> shoreKeys;
    std::unordered_map<int, std::vector<int>> rootsAt;
    Seen seen;
    // dominance
    std::vector<Edge> edges;  // by polygon corner (pFirst[P] + k)
    std::vector<int> madeEdges;
    std::vector<double> won;
    double cuts[4];
    // targets
    std::vector<Target> target;
    std::vector<std::vector<int>> tAt;  // by polygon: the targets it holds
    std::vector<int> touched;
    // reach: the contacts of a search from unit `source` (-1 from a node), which stops at every other unit
    bool reachMode = false;
    int source = -1;
    bool skippedFall = false;
    std::vector<uint8_t> unitHit, nodeHit;

    // polygon P's corners from k + 1 round, as `load` sets them: qv[1 .. m + 1] and their coordinates
    const int *qv = nullptr;
    const double *qx = nullptr, *qy = nullptr;

    explicit Search(const Tile &tile) : T(tile) {
        best.assign(T.vx.size() + 2 * T.rStart.size() + 1, INF);
        fixedKeys = best.size();
        edges.resize(T.bCount.size());
        tAt.resize(T.pM.size());
        unitHit.assign(T.nunits, 0);
        seen.clear();
    }

    int startKey() const { return static_cast<int>(T.vx.size() + 2 * T.rStart.size()); }

    // The key of a turn point on edge k of P off its corners (`shore`): g<i> a grid point (cls 0), f<i> a point of the
    // finer grid (1).
    int shoreKey(int P, int k, int cls, long i) {
        // Keyed by the edge's polygon corner (pFirst[P] + k), unique per edge however many corners P has.
        uint64_t key = (static_cast<uint64_t>(T.pFirst[P] + k) << 29) | (static_cast<uint64_t>(cls) << 28) |
                       (static_cast<uint64_t>(i + (1L << 27)) & ((1ULL << 28) - 1));
        auto found = shoreKeys.find(key);
        if (found != shoreKeys.end()) {
            return found->second;
        }
        int at = static_cast<int>(best.size());
        best.push_back(INF);
        shoreKeys.emplace(key, at);
        return at;
    }

    static bool less(const Entry &a, const Entry &b) {
        if (a.f != b.f) {
            return a.f < b.f;
        }
        return a.g > b.g;
    }

    void heapPush(Entry e) {
        size_t n = heap.size();
        heap.push_back(e);
        while (n > 1) {
            size_t p = n / 2;
            if (less(heap[p], e)) {
                break;
            }
            heap[n] = heap[p];
            heap[p] = e;
            n = p;
        }
    }

    Entry heapPop() {
        size_t n = heap.size() - 1;
        Entry top = heap[1], last = heap[n];
        heap.pop_back();
        n = n - 1;
        if (n > 0) {
            size_t i = 1;
            while (true) {
                size_t c = i * 2;
                if (c > n) {
                    break;
                }
                if (c < n && less(heap[c + 1], heap[c])) {
                    c = c + 1;
                }
                if (less(last, heap[c])) {
                    break;
                }
                heap[i] = heap[c];
                i = c;
            }
            heap[i] = last;
        }
        return top;
    }

    // Rounding bound as Routing/Mesh.lua's dominates explains: two turn points a few ulps apart recompute each other
    // with drifting costs, which the exact test never prunes.
    static constexpr double ROUND = 0x1p-40;
    bool dominates(int a, double x, double y, double g) const {
        return rG[a] + here * dist(rX[a], rY[a], x, y) <= g + ROUND * (g + here * (std::fabs(x) + std::fabs(y)));
    }

    // A new root, unless a root with the same key can reach its exact place no dearer.
    int newRoot(double x, double y, double g, int parent, int key, int turn) {
        auto &same = rootsAt[key];
        for (int a : same) {
            if (!rDead[a] && dominates(a, x, y, g)) {
                return -1;
            }
        }
        rX.push_back(x);
        rY.push_back(y);
        rG.push_back(g);
        rParent.push_back(parent);
        rTurn.push_back(turn);
        rGap.push_back(-1);
        rDead.push_back(0);
        int r = static_cast<int>(rX.size()) - 1;
        same.push_back(r);
        best[key] = std::min(best[key], g);
        for (int a : same) {
            if (a != r && !rDead[a] && dominates(r, rX[a], rY[a], rG[a])) {
                rDead[a] = 1;
            }
        }
        return r;
    }

    double bound(int r, double lx, double ly, double rx, double ry) const {
        if (!aim) {
            return 0;
        }
        double gx = hx, gy = hy;
        double ox = rX[r], oy = rY[r];
        if (cross(rx, ry, lx, ly, gx, gy) * cross(rx, ry, lx, ly, ox, oy) > 0) {
            double ex = lx - rx, ey = ly - ry;
            double k = 2 * ((gx - rx) * ex + (gy - ry) * ey) / (ex * ex + ey * ey);
            double nx = rx + k * ex - (gx - rx), ny = ry + k * ey - (gy - ry);
            gx = nx;
            gy = ny;
        }
        if (cross(ox, oy, rx, ry, gx, gy) < 0) {
            return dist(ox, oy, rx, ry) + dist(rx, ry, gx, gy);
        } else if (cross(ox, oy, lx, ly, gx, gy) > 0) {
            return dist(ox, oy, lx, ly) + dist(lx, ly, gx, gy);
        }
        return dist(ox, oy, gx, gy);
    }

    int pushNode(int kind, int r, int P, int k, int flag, double f) {
        int id;
        if (!freeIds.empty()) {
            id = freeIds.back();
            freeIds.pop_back();
        } else {
            id = static_cast<int>(nRoot.size());
            nRoot.push_back(0);
            nPoly.push_back(0);
            nEdge.push_back(0);
            nKind.push_back(0);
            nFlag.push_back(0);
            nSeen.push_back(0);
            nLdx.push_back(0);
            nLdy.push_back(0);
            nRdx.push_back(0);
            nRdy.push_back(0);
            nLo.push_back(0);
            nHi.push_back(0);
        }
        nRoot[id] = r;
        nPoly[id] = P;
        nEdge[id] = k;
        nKind[id] = kind;
        nFlag[id] = flag;
        heapPush(Entry{f, rG[r], id});
        return id;
    }

    double cornerX(int P, int k) const { return T.ringX[T.rFirst[P] + k]; }
    double cornerY(int P, int k) const { return T.ringY[T.rFirst[P] + k]; }

    Edge &edgeOf(int P, int k) {
        Edge &e = edges[T.pFirst[P] + k];
        if (!e.made) {
            int m = T.pM[P];
            double cx = cornerX(P, k), cy = cornerY(P, k);
            double dx = cornerX(P, (k + 1) % m), dy = cornerY(P, (k + 1) % m);
            double length = dist(cx, cy, dx, dy);
            e.made = true;
            e.cx = cx;
            e.cy = cy;
            e.ux = (dx - cx) / length;
            e.uy = (dy - cy) / length;
            e.length = length;
            e.n = 0;
            e.cones.clear();
            madeEdges.push_back(T.pFirst[P] + k);
        }
        return e;
    }

    // The positions in [u0, u1] where root a (cost gA) reaches the edge no dearer than root b (cost gB), into `won`.
    void winning(double sa, double ha, double gA, double sb, double hb, double gB, double u0, double u1) {
        double D = gA - gB;
        double m1 = 2 * (sa - sb);
        double m0 = sb * sb - sa * sa + hb * hb - ha * ha - D * D;
        double qa = m1 * m1 - 4 * D * D, qb = 2 * m1 * m0 + 8 * D * D * sa,
               qc = m0 * m0 - 4 * D * D * (sa * sa + ha * ha);
        int n = 1;
        cuts[0] = u0;
        bool has1 = false, has2 = false;
        double r1 = 0, r2 = 0;
        if (std::fabs(qa) > 1e-12) {
            double disc = qb * qb - 4 * qa * qc;
            if (disc >= 0) {
                disc = std::sqrt(disc);
                r1 = (-qb - disc) / (2 * qa);
                r2 = (-qb + disc) / (2 * qa);
                has1 = has2 = true;
                if (r1 > r2) {
                    std::swap(r1, r2);
                }
            }
        } else if (std::fabs(qb) > 1e-12) {
            r1 = -qc / qb;
            has1 = true;
        }
        if (has1 && r1 > u0 && r1 < u1) {
            cuts[n++] = r1;
        }
        if (has2 && r2 > u0 && r2 < u1) {
            cuts[n++] = r2;
        }
        cuts[n] = u1;
        for (int i = 0; i < n; i++) {
            double p = cuts[i], q = cuts[i + 1];
            if (margin(p, sa, ha, sb, hb, D) >= -DOM && margin(q, sa, ha, sb, hb, D) >= -DOM &&
                margin((p + q) / 2, sa, ha, sb, hb, D) >= -DOM) {
                won.push_back(p);
                won.push_back(q);
            }
        }
    }

    // Whether every point of the interval [s0, s1] of edge e is won by the cones expanded there, root r's rivals,
    // all walking at `here` to it.
    bool beaten(const Edge &e, int r, double s0, double s1) {
        if (e.n == 0) {
            return false;
        }
        double cx = e.cx, cy = e.cy, ux = e.ux, uy = e.uy;
        double bx = rX[r], by = rY[r], gB = rG[r] / here;
        double sb = (bx - cx) * ux + (by - cy) * uy;
        double hb = std::fabs((bx - cx) * uy - (by - cy) * ux);
        won.clear();
        for (int i = 0; i < 3 * e.n; i += 3) {
            double lo = e.cones[i], hi = e.cones[i + 1];
            if (hi >= s0 && lo <= s1) {
                int a = static_cast<int>(e.cones[i + 2]);
                double ax = rX[a], ay = rY[a], gA = rG[a] / here;
                if (gA - gB <= dist(ax, ay, bx, by) + DOM) {
                    double sa = (ax - cx) * ux + (ay - cy) * uy;
                    double ha = std::fabs((ax - cx) * uy - (ay - cy) * ux);
                    winning(sa, ha, gA, sb, hb, gB, std::max(lo, s0), std::min(hi, s1));
                }
            }
        }
        // swept from s0, the won parts leave no gap
        double at = s0;
        while (at < s1 - DOM) {
            double far = at;
            for (size_t i = 0; i < won.size(); i += 2) {
                if (won[i] <= at + DOM && won[i + 1] > far) {
                    far = won[i + 1];
                }
            }
            if (far <= at) {
                return false;
            }
            at = far;
        }
        return true;
    }

    // A reach search stops at a flat polygon: a contact with its unit, unless it is the source's.
    bool stops(int P) {
        if (!reachMode || T.steep[P]) {
            return false;
        }
        int u = T.unit[P];
        if (u != source) {
            unitHit[u] = 1;
        }
        return true;
    }

    // A cone into P, unless rivals win all of it; into or out of steep ground (hasF: fx, fy the downhill way of the
    // steep ground r walks) or into ground of another rate the walk turns on the edge instead (`shore`).
    void pushCone(int r, double lx, double ly, double rx, double ry, int P, int k, int flag, double ldx, double ldy,
                  double rdx, double rdy, bool hasF, double fx, double fy) {
        if (lx == rx && ly == ry) {
            return;
        }
        if (stops(P)) {
            return;
        }
        if (hasF || T.steep[P] || (rated && rateOf(P) != here)) {
            shore(r, lx, ly, rx, ry, P, k, hasF, fx, fy);
            return;
        }
        Edge &e = edgeOf(P, k);
        double ox = e.cx, oy = e.cy, dx = e.ux, dy = e.uy;
        double s0 = (lx - ox) * dx + (ly - oy) * dy, s1 = (rx - ox) * dx + (ry - oy) * dy;
        if (s0 > s1) {
            std::swap(s0, s1);
        }
        if (beaten(e, r, s0, s1)) {
            return;
        }
        int id = pushNode(CONE, r, P, k, flag, rG[r] + bound(r, lx, ly, rx, ry));
        nLdx[id] = ldx;
        nLdy[id] = ldy;
        nRdx[id] = rdx;
        nRdy[id] = rdy;
        nLo[id] = s0;
        nHi[id] = s1;
        nSeen[id] = e.n;
    }

    bool see(int r, int P) { return seen.add(static_cast<uint64_t>(r) * T.pM.size() + P); }

    void pushPoint(int r, int P) {
        if (stops(P) || !see(r, P)) {
            return;
        }
        double h = aim ? dist(rX[r], rY[r], hx, hy) : 0;
        pushNode(POINT, r, P, 0, 0, rG[r] + h);
    }

    // Far edge b (an index into the tile's beyond lists) from its corner c to its other end d.
    void farEdge(int b, double &cx, double &cy, double &dx, double &dy) const {
        int Q = T.bQ[b], j = T.bJ[b];
        cx = cornerX(Q, j);
        cy = cornerY(Q, j);
        dx = cornerX(Q, j + 1);
        dy = cornerY(Q, j + 1);
    }

    // Where on join b (0 at its corner, 1 at the other end) the point (x, y) of this edge projects.
    double along(int b, double x, double y) const {
        double cx, cy, dx, dy;
        farEdge(b, cx, cy, dx, dy);
        double ex = dx - cx, ey = dy - cy;
        return ((x - cx) * ex + (y - cy) * ey) / (ex * ex + ey * ey);
    }

    // Successors of root r across edge e of polygon P through the interval (L, R); hasL, hasR: the rays given.
    void pass(int r, int P, int e, double lx, double ly, double rx, double ry, int flag, bool hasL, double ldx,
              double ldy, bool hasR, double rdx, double rdy) {
        double ox = rX[r], oy = rY[r];
        if (!hasL) {
            ldx = lx - ox;
            ldy = ly - oy;
        }
        if (!hasR) {
            rdx = rx - ox;
            rdy = ry - oy;
        }
        bool hasF = T.steep[P];
        double nx = 0, ny = 0;
        if (hasF) {
            nx = T.snx[P];
            ny = T.sny[P];
            double sl = nx * (lx - ox) + ny * (ly - oy), sr = nx * (rx - ox) + ny * (ry - oy);
            bool keepL = sl > 0, keepR = sr > 0;
            if (!keepL && !keepR) {
                return;
            } else if (!keepL) {
                double k = sl / (sl - sr);
                double nlx = lx + k * (rx - lx), nly = ly + k * (ry - ly);
                lx = nlx;
                ly = nly;
                flag = flag - flag % 2;
                ldx = lx - ox;
                ldy = ly - oy;
            } else if (!keepR) {
                double k = sl / (sl - sr);
                double nrx = lx + k * (rx - lx), nry = ly + k * (ry - ly);
                rx = nrx;
                ry = nry;
                flag = flag % 2;
                rdx = rx - ox;
                rdy = ry - oy;
            }
        }
        int at = T.bFirst[T.pFirst[P] + e], count = T.bCount[T.pFirst[P] + e];
        for (int b = at; b < at + count; b++) {
            if (T.bMode[b] == SHARED) {
                pushCone(r, lx, ly, rx, ry, T.bQ[b], T.bJ[b], flag, ldx, ldy, rdx, rdy, hasF, nx, ny);
            } else if (T.bMode[b] == PORTAL) {
                crossPortal(r, b, P, true, ldx, ldy, rdx, rdy, hasF, nx, ny);
            } else {
                // the interval as a stretch of the join, cut to the join's ends
                double sl = along(b, lx, ly), sr = along(b, rx, ry);
                int f = 0;
                bool cutL = sl <= 0, cutR = sr >= 1;
                if (cutL) {
                    sl = 0;
                    f = LV;
                }
                if (cutR) {
                    sr = 1;
                    f = f + RV;
                }
                if (sr > sl) {
                    double cx, cy, dx, dy;
                    farEdge(b, cx, cy, dx, dy);
                    double ex = dx - cx, ey = dy - cy;
                    double ax = cx + sl * ex, ay = cy + sl * ey, bx = cx + sr * ex, by = cy + sr * ey;
                    pushCone(r, ax, ay, bx, by, T.bQ[b], T.bJ[b], f, ax - ox, ay - oy, bx - ox, by - oy, hasF, nx, ny);
                }
            }
        }
    }

    // A root on edge e of P sees all of each polygon beyond it that it touches; a corner turned round only those
    // not wholly on its parent's side, unless it was reached across a gap (rGap).
    void rotate(int r, int P, int e) {
        double ox = rX[r], oy = rY[r];
        int turn = rTurn[r];
        double px = 0, py = 0;
        if (turn) {
            px = rX[rParent[r]];
            py = rY[rParent[r]];
        }
        int at = T.bFirst[T.pFirst[P] + e], count = T.bCount[T.pFirst[P] + e];
        for (int b = at; b < at + count; b++) {
            if (T.bMode[b] == PORTAL) {
                crossPortal(r, b, P, false, 0, 0, 0, 0, false, 0, 0);
                continue;
            }
            bool touches = true;
            if (T.bMode[b] == JOIN) {
                double s = along(b, ox, oy);
                touches = s >= 0 && s <= 1;
            }
            if (touches) {
                int Q = T.bQ[b];
                bool shade = !turn || rGap[r] >= 0;
                if (!shade) {
                    for (int k = 0; k < T.pM[Q]; k++) {
                        if (turn * cross(px, py, ox, oy, cornerX(Q, k), cornerY(Q, k)) > 0) {
                            shade = true;
                            break;
                        }
                    }
                }
                if (shade) {
                    pushPoint(r, Q);
                }
            }
        }
    }

    bool sees(int r, int P, double x, double y, bool rays, double ldx, double ldy, double rdx, double rdy) const {
        double ox = rX[r], oy = rY[r];
        if (rays && (side(ox, oy, rdx, rdy, x, y) < 0 || side(ox, oy, ldx, ldy, x, y) > 0)) {
            return false;
        }
        if (T.steep[P]) {
            return T.snx[P] * (x - ox) + T.sny[P] * (y - oy) > 0;
        }
        return true;
    }

    // A root at (x, y) reached straight from root r, as newRoot.
    int reached(int r, double x, double y, int key, int turn) {
        return newRoot(x, y, rG[r] + here * dist(rX[r], rY[r], x, y), r, key, turn);
    }

    // Root r's walk meets edge k of polygon P on the interval (L, R), into or out of steep ground (hasF): it goes on
    // from the edge's turn points there, out of steep ground only those strictly downhill (Mesh.lua shore).
    void shore(int r, double lx, double ly, double rx, double ry, int P, int k, bool hasF, double fx, double fy) {
        Edge &e = edgeOf(P, k);
        double cx = e.cx, cy = e.cy, ux = e.ux, uy = e.uy, length = e.length;
        double s0 = (lx - cx) * ux + (ly - cy) * uy, s1 = (rx - cx) * ux + (ry - cy) * uy;
        if (s0 > s1) {
            std::swap(s0, s1);
        }
        double gap = SHORE_GAP;
        while (length / gap > SHORE_MOST) {
            gap = gap * 2;
        }
        int m = T.pM[P];
        double ox = rX[r], oy = rY[r];
        auto at = [&](double x, double y, int key) {
            // out of steep ground the interval's end on the level line through r is a level step: no turn there
            if (hasF && !(fx * (x - ox) + fy * (y - oy) > 0)) {
                return;
            }
            int b = reached(r, x, y, key, 0);
            if (b >= 0) {
                pushPoint(b, P);
            }
        };
        // a corner is keyed by its mesh vertex, the key every root there shares
        auto corner = [&](int i) {
            int v = T.ring[T.rFirst[P] + i % m];
            at(T.vx[v], T.vy[v], v);
        };
        double fine = SHORE_GAP / 16;
        auto near = [&](double s) {
            at(cx + s * ux, cy + s * uy, shoreKey(P, k, 1, static_cast<long>(std::floor(s / fine + 0.5))));
        };
        if (s0 <= DOM) {
            corner(k);
        } else {
            near(s0);
        }
        if (s1 >= length - DOM) {
            corner(k + 1);
        } else {
            near(s1);
        }
        double first = std::max(1.0, std::ceil(s0 / gap)), last = std::floor(s1 / gap);
        for (double i = first; i <= last; i++) {
            if (i * gap < length - DOM) {
                at(cx + i * gap * ux, cy + i * gap * uy, shoreKey(P, k, 0, static_cast<long>(i)));
            }
        }
    }

    void link(int r, int rec) {
        int key = static_cast<int>(T.vx.size()) + 2 * rec;
        int near = reached(r, T.rQx[rec], T.rQy[rec], key, 0);
        if (near >= 0) {
            int down = newRoot(T.rLx[rec], T.rLy[rec], rG[near] + T.rCost[rec], near, key + 1, 0);
            if (down >= 0) {
                pushPoint(down, T.rFinish[rec]);
            }
        }
    }

    // Targets, and the step and fall ledges, in polygon P that root r sees.
    void reach(int r, int P, bool rays, double ldx, double ldy, double rdx, double rdy) {
        for (int i : tAt[P]) {
            const Target &p = target[i];
            if (!p.reached && sees(r, P, p.x, p.y, rays, ldx, ldy, rdx, rdy)) {
                if (reachMode) {
                    nodeHit[i] = 1;
                } else {
                    pushNode(GOAL, r, P, i, 0, rG[r] + here * dist(rX[r], rY[r], p.x, p.y));
                }
            }
        }
        if (!T.falls) {
            return;
        }
        for (int at = T.fromFirst[P]; at < T.fromFirst[P + 1]; at++) {
            int rec = T.fromList[at];
            if ((T.rStep[rec] || (falls && T.rAllowed[rec])) &&
                sees(r, P, T.rQx[rec], T.rQy[rec], rays, ldx, ldy, rdx, rdy)) {
                link(r, rec);
            } else if (!falls && !T.rStep[rec] && T.rAllowed[rec]) {
                skippedFall = true;
            }
        }
    }

    // k from -1 to m - 1, so index 1 is ring slot k + 1 and index m + 1 stays inside the doubled ring
    int load(int P, int k) {
        int at = T.rFirst[P] + k;
        qv = T.ring.data() + at;
        qx = T.ringX.data() + at;
        qy = T.ringY.data() + at;
        return T.pM[P];
    }

    // A steep vertex of P that r sees roots with a full expansion into every polygon round it (Mesh.lua rootSlope).
    void rootSlope(int r, int P, int a) {
        int v = qv[a];
        double vx = qx[a], vy = qy[a];
        if (!(T.vflag[v] & 2) || (vx == rX[r] && vy == rY[r]) || !sees(r, P, vx, vy, false, 0, 0, 0, 0)) {
            return;
        }
        int b = reached(r, vx, vy, v, 0);
        if (b >= 0) {
            for (int Q : polysAt(vx, vy, P)) {
                pushPoint(b, Q);
            }
        }
    }

    static void hit(double ox, double oy, double dx, double dy, double ux, double uy, double wx, double wy,
                    double &x, double &y) {
        double cu = side(ox, oy, dx, dy, ux, uy), cw = side(ox, oy, dx, dy, wx, wy);
        if (cu >= 0) {
            x = ux;
            y = uy;
        } else if (cw <= 0) {
            x = wx;
            y = wy;
        } else {
            double s = cu / (cu - cw);
            x = ux + s * (wx - ux);
            y = uy + s * (wy - uy);
        }
    }

    // A root at end i of portal row p reached from root r and turned round to side `turn`, seeing polygon Q
    // (Mesh.lua portalRoot); `far`: on the far edge, so it keeps the row.
    void portalRoot(int r, int p, int i, int Q, int turn, bool far) {
        const Tile::End &q = T.portal[4 * p + i];
        int b = reached(r, q.x, q.y, q.v, turn);
        if (b >= 0) {
            rGap[b] = far ? p : -1;
            pushPoint(b, Q);
        }
    }

    // Root r's successors across portal entry b from edge e of P, in the cone of rays along L and R when `given`
    // (Mesh.lua crossPortal).
    void crossPortal(int r, int b, int P, bool given, double ldx, double ldy, double rdx, double rdy, bool hasF,
                     double fx, double fy) {
        double ox = rX[r], oy = rY[r];
        int Q = T.bQ[b], p = T.bP[b];
        double cx, cy, dx, dy;
        farEdge(b, cx, cy, dx, dy);
        // the walk enters the far polygon through its edge only from outside that edge's line
        if (cross(cx, cy, dx, dy, ox, oy) >= 0) {
            return;
        }
        if (rGap[r] == p && !T.steep[Q]) {
            return;
        }
        const Tile::End &fl = T.portal[4 * p + T.bFL[b]], &fr = T.portal[4 * p + T.bFR[b]];
        int lb = 0, rb = 0;  // the row end bounding each side, 0 where a ray does
        bool hasL = given, hasR = given;
        if (given) {
            const Tile::End &nl = T.portal[4 * p + T.bNL[b]], &nr = T.portal[4 * p + T.bNR[b]];
            if (side(ox, oy, ldx, ldy, nl.x, nl.y) <= 0) {
                lb = T.bNL[b];
                ldx = nl.x - ox;
                ldy = nl.y - oy;
            }
            if (side(ox, oy, rdx, rdy, nr.x, nr.y) >= 0) {
                rb = T.bNR[b];
                rdx = nr.x - ox;
                rdy = nr.y - oy;
            }
        }
        if (!hasL || side(ox, oy, ldx, ldy, fl.x, fl.y) <= 0) {
            lb = T.bFL[b];
            ldx = fl.x - ox;
            ldy = fl.y - oy;
        }
        if (!hasR || side(ox, oy, rdx, rdy, fr.x, fr.y) >= 0) {
            rb = T.bFR[b];
            rdx = fr.x - ox;
            rdy = fr.y - oy;
        }
        int turn = given ? 0 : rTurn[r];
        if (turn) {
            double ux = turn * (ox - rX[rParent[r]]), uy = turn * (oy - rY[rParent[r]]);
            if (side(ox, oy, ux, uy, ox + rdx, oy + rdy) < 0) {
                if (side(ox, oy, ux, uy, ox + ldx, oy + ldy) < 0) {
                    return;
                }
                rb = 0;
                rdx = ux;
                rdy = uy;
            } else if (side(ox, oy, ux, uy, ox + ldx, oy + ldy) < 0) {
                lb = 0;
                ldx = -ux;
                ldy = -uy;
            }
        }
        if (side(ox, oy, rdx, rdy, ox + ldx, oy + ldy) <= 0) {
            return;
        }
        double ax = fl.x, ay = fl.y, bx = fr.x, by = fr.y;
        int f = 0;
        if (lb != T.bFL[b]) {
            hit(ox, oy, ldx, ldy, dx, dy, cx, cy, ax, ay);
        } else {
            f = LV;
        }
        if (rb != T.bFR[b]) {
            hit(ox, oy, rdx, rdy, dx, dy, cx, cy, bx, by);
        } else {
            f = f + RV;
        }
        pushCone(r, ax, ay, bx, by, Q, T.bJ[b], f, ldx, ldy, rdx, rdy, hasF, fx, fy);
        auto down = [&](int i) {
            const Tile::End &q = T.portal[4 * p + i];
            return !hasF || fx * (q.x - ox) + fy * (q.y - oy) > 0;
        };
        if (lb && down(lb)) {
            portalRoot(r, p, lb, lb == T.bNL[b] ? P : Q, 1, lb != T.bNL[b]);
        }
        if (rb && down(rb)) {
            portalRoot(r, p, rb, rb == T.bNR[b] ? P : Q, -1, rb != T.bNR[b]);
        }
    }

    // A point root's successors in P: every edge facing away from it, a turned root's cut to its side of the line
    // from its parent through it, and round each edge it stands on (`rotate`).
    void expandPoint(int id) {
        int r = nRoot[id], P = nPoly[id];
        double ox = rX[r], oy = rY[r];
        int turn = rTurn[r];
        double px = 0, py = 0;
        if (turn) {
            px = rX[rParent[r]];
            py = rY[rParent[r]];
        }
        reach(r, P, false, 0, 0, 0, 0);
        int m = load(P, -1);
        for (int a = 1; a <= m; a++) {
            rootSlope(r, P, a);
        }
        for (int e = 0; e < m; e++) {
            int n = (e + 1) % m + 1;
            double ax = qx[e + 1], ay = qy[e + 1], bx = qx[n], by = qy[n];
            if (cross(ax, ay, bx, by, ox, oy) > 0) {
                // the interval runs from L = b to R = a; a cut end is no corner
                double sl = 0, sr = 0;
                int f = LV + RV;
                if (turn) {
                    sl = turn * cross(px, py, ox, oy, bx, by);
                    sr = turn * cross(px, py, ox, oy, ax, ay);
                }
                if (sl < 0 && sr >= 0) {
                    double k = sl / (sl - sr);
                    double nbx = bx + k * (ax - bx), nby = by + k * (ay - by);
                    bx = nbx;
                    by = nby;
                    f = RV;
                } else if (sr < 0 && sl >= 0) {
                    double k = sl / (sl - sr);
                    double nax = bx + k * (ax - bx), nay = by + k * (ay - by);
                    ax = nax;
                    ay = nay;
                    f = LV;
                }
                if (sl >= 0 || sr >= 0) {
                    pass(r, P, e, bx, by, ax, ay, f, false, 0, 0, false, 0, 0);
                }
            } else {
                rotate(r, P, e);
            }
        }
    }

    void expandCone(int id) {
        int r = nRoot[id], P = nPoly[id], k = nEdge[id], flag = nFlag[id];
        double ldx = nLdx[id], ldy = nLdy[id], rdx = nRdx[id], rdy = nRdy[id];
        double ox = rX[r], oy = rY[r];
        reach(r, P, true, ldx, ldy, rdx, rdy);
        int m = load(P, k);
        bool rv = flag >= RV, lv = flag % 2 == 1;
        int i = 2;
        while (i < m && side(ox, oy, rdx, rdy, qx[i], qy[i]) <= 0) {
            i = i + 1;
        }
        int j = m - 1;
        while (j > 1 && side(ox, oy, ldx, ldy, qx[j], qy[j]) >= 0) {
            j = j - 1;
        }
        double px, py, sx, sy;
        int pf, sf;
        if ((i == 2 && rv) || (i > 2 && side(ox, oy, rdx, rdy, qx[i - 1], qy[i - 1]) == 0)) {
            px = qx[i - 1];
            py = qy[i - 1];
            pf = RV;
        } else {
            hit(ox, oy, rdx, rdy, qx[i - 1], qy[i - 1], qx[i], qy[i], px, py);
            pf = 0;
        }
        if ((j == m - 1 && lv) || (j < m - 1 && side(ox, oy, ldx, ldy, qx[j + 1], qy[j + 1]) == 0)) {
            sx = qx[j + 1];
            sy = qy[j + 1];
            sf = LV;
        } else {
            hit(ox, oy, ldx, ldy, qx[j], qy[j], qx[j + 1], qy[j + 1], sx, sy);
            sf = 0;
        }
        for (int a = (pf == RV ? i - 1 : i); a <= (sf == LV ? j + 1 : j); a++) {
            rootSlope(r, P, a);
        }
        for (int a = i - 1; a <= j; a++) {
            double ax = qx[a], ay = qy[a], adx = 0, ady = 0;
            int af = RV;
            bool hasA = false;
            if (a == i - 1) {
                ax = px;
                ay = py;
                af = pf;
                adx = rdx;
                ady = rdy;
                hasA = true;
            }
            double bx = qx[a + 1], by = qy[a + 1], bdx = 0, bdy = 0;
            int bf = LV;
            bool hasB = false;
            if (a == j) {
                bx = sx;
                by = sy;
                bf = sf;
                bdx = ldx;
                bdy = ldy;
                hasB = true;
            }
            pass(r, P, (k + a) % m, bx, by, ax, ay, af + bf, hasB, bdx, bdy, hasA, adx, ady);
        }
        // what a mesh corner at an end of the interval sees round it, out of the root's sight, and the steep vertices
        // there (`rootSlope`)
        if (rv && i > 2 && bends(qv[1])) {
            double bx = qx[1], by = qy[1];
            int b = reached(r, bx, by, qv[1], -1);
            if (b >= 0) {
                see(b, P);
                for (int a = 2; a <= i - 1; a++) {
                    rootSlope(b, P, a);
                }
                reach(b, P, false, 0, 0, 0, 0);
                rotate(b, P, (k + 1) % m);
                for (int a = 2; a <= i - 2; a++) {
                    pass(b, P, (k + a) % m, qx[a + 1], qy[a + 1], qx[a], qy[a], LV + RV, false, 0, 0, false, 0, 0);
                }
                if (pf == 0) {
                    pass(b, P, (k + i - 1) % m, px, py, qx[i - 1], qy[i - 1], RV, true, rdx, rdy, false, 0, 0);
                }
            }
        }
        if (lv && j < m - 1 && bends(qv[m])) {
            double ax = qx[m], ay = qy[m];
            int a = reached(r, ax, ay, qv[m], 1);
            if (a >= 0) {
                see(a, P);
                for (int c = j + 1; c <= m - 1; c++) {
                    rootSlope(a, P, c);
                }
                reach(a, P, false, 0, 0, 0, 0);
                rotate(a, P, (k + m - 1) % m);
                if (sf == 0) {
                    pass(a, P, (k + j) % m, qx[j + 1], qy[j + 1], sx, sy, LV, false, 0, 0, true, ldx, ldy);
                }
                for (int c = j + 1; c <= m - 2; c++) {
                    pass(a, P, (k + c) % m, qx[c + 1], qy[c + 1], qx[c], qy[c], LV + RV, false, 0, 0, false, 0, 0);
                }
            }
        }
    }

    void setTargets(const std::vector<Target> &targets) {
        target = targets;
        for (size_t i = 0; i < target.size(); i++) {
            for (int q : polysAt(target[i].x, target[i].y, target[i].poly)) {
                if (tAt[q].empty()) {
                    touched.push_back(q);
                }
                tAt[q].push_back(static_cast<int>(i));
            }
        }
    }

    // Mesh.lua polysAt: the polygons holding point (x, y) of polygon P, P and, where the point stands on one of P's
    // corners, every polygon round that corner. A cone meets a polygon at a corner only in a point, so an end on a
    // corner is reached, or leaves, through any of them.
    std::vector<int> polysAt(double x, double y, int P) const {
        std::vector<int> list{P};
        for (int k = 0; k < T.pM[P]; k++) {
            int v = T.ring[T.rFirst[P] + k];
            if (T.vx[v] == x && T.vy[v] == y) {
                for (int at = T.vpFirst[v]; at < T.vpFirst[v + 1]; at++) {
                    int Q = T.vpList[at];
                    if (std::find(list.begin(), list.end(), Q) == list.end()) {
                        list.push_back(Q);
                    }
                }
                break;
            }
        }
        return list;
    }

    // A start at (x, y) in polygon P at no cost, into every polygon holding it.
    void pushStart(double x, double y, int P) {
        int r = newRoot(x, y, 0, -1, startKey(), 0);
        for (int Q : polysAt(x, y, P)) {
            pushPoint(r, Q);
        }
    }

    // The open list until it runs dry, or until every target is reached when costing.
    void loop() {
        size_t found = 0;
        while (heap.size() > 1) {
            Entry top = heapPop();
            int id = top.id, root = nRoot[id];
            if (nKind[id] == GOAL) {
                Target &p = target[nEdge[id]];
                if (!p.reached) {
                    p.reached = true;
                    p.g = top.f;
                    found = found + 1;
                    if (found == target.size()) {
                        break;
                    }
                }
            } else if (!rDead[root]) {
                int P = nPoly[id];
                here = rateOf(P);
                if (nKind[id] == POINT) {
                    expandPoint(id);
                } else {
                    Edge &e = edgeOf(P, nEdge[id]);
                    // cones expanded on its edge since it was pushed may win all of it
                    if (e.n == nSeen[id] || !beaten(e, root, nLo[id], nHi[id])) {
                        e.cones.push_back(nLo[id]);
                        e.cones.push_back(nHi[id]);
                        e.cones.push_back(root);
                        e.n = e.n + 1;
                        expandCone(id);
                    }
                }
            }
            freeIds.push_back(id);
        }
    }

    // Mesh.Costs: from a start at (x, y) in polygon P to every target, each reached target's .g its cost; rated, the
    // swimmer's.
    void run(double x, double y, int P, std::vector<Target> &targets, bool withFalls, bool withRate) {
        falls = withFalls;
        rated = withRate;
        setTargets(targets);
        aim = target.size() == 1;
        if (aim) {
            hx = target[0].x;
            hy = target[0].y;
        }
        pushStart(x, y, P);
        loop();
        targets = target;
        rated = false;
        here = 1;
        reset();
    }

    // The reach search from unit u (a root at no cost at every corner of its polygons) or, with u = -1, from (x, y)
    // in polygon P: the units and targets it touches first.
    void contacts(int u, double x, double y, int P, const std::vector<Target> &targets, bool withFalls) {
        falls = withFalls;
        reachMode = true;
        source = u;
        setTargets(targets);
        aim = false;
        nodeHit.assign(target.size(), 0);
        std::fill(unitHit.begin(), unitHit.end(), 0);
        if (u < 0) {
            pushStart(x, y, P);
        } else {
            for (size_t Q = 0; Q < T.pM.size(); Q++) {
                if (T.unit[Q] != u) {
                    continue;
                }
                for (int k = 0; k < T.pM[Q]; k++) {
                    int v = T.ring[T.rFirst[Q] + k];
                    int r = best[v] == 0 ? -1 : newRoot(T.vx[v], T.vy[v], 0, -1, v, 0);
                    if (r < 0) {
                        r = rootAt[v];
                    } else {
                        rootAt[v] = r;
                    }
                    if (see(r, static_cast<int>(Q))) {
                        pushNode(POINT, r, static_cast<int>(Q), 0, 0, 0);
                    }
                }
            }
        }
        loop();
        reachMode = false;
        reset();
    }
    std::unordered_map<int, int> rootAt;  // a unit source's root at each corner

    void reset() {
        heap.assign(1, Entry{});
        freeIds.clear();
        nRoot.clear();
        nPoly.clear();
        nEdge.clear();
        nKind.clear();
        nFlag.clear();
        nSeen.clear();
        nLdx.clear();
        nLdy.clear();
        nRdx.clear();
        nRdy.clear();
        nLo.clear();
        nHi.clear();
        rX.clear();
        rY.clear();
        rG.clear();
        rParent.clear();
        rTurn.clear();
        rGap.clear();
        rDead.clear();
        best.resize(fixedKeys);
        std::fill(best.begin(), best.end(), INF);
        shoreKeys.clear();
        rootsAt.clear();
        rootAt.clear();
        for (int at : madeEdges) {
            edges[at].made = false;
            edges[at].cones.clear();
        }
        madeEdges.clear();
        seen.clear();
        for (int q : touched) {
            tAt[q].clear();
        }
        touched.clear();
    }
};

// One search: the costs from node `from` to every other node of `list` (kind "edge" or "fall", "swim" or "swimfall"
// rated), or the reach from a unit (unit >= 0) or a node (kind "reach").
struct Job {
    const char *kind;
    const std::vector<int> *list;
    bool falls;
    bool rated;
    int from;
    int unit;
};

std::string costs(const Job &job, const Tile &tile, Search &search) {
    std::string text;
    const Tile::Node &a = tile.nodes[job.from];
    std::vector<Target> targets;
    std::vector<int> ns;
    for (int to : *job.list) {
        const Tile::Node &b = tile.nodes[to];
        if (to != job.from && b.kind != 3) {
            targets.push_back({b.x, b.y, b.poly, 0, false, b.n});
            ns.push_back(b.n);
        }
    }
    if (targets.empty()) {
        return text;
    }
    search.run(a.x, a.y, a.poly, targets, job.falls, job.rated);
    char line[128];
    for (size_t i = 0; i < targets.size(); i++) {
        if (targets[i].reached) {
            std::snprintf(line, sizeof line, "%s %ld %d %d %.17g\n", job.kind, tile.key, a.n, ns[i], targets[i].g);
            text += line;
        }
    }
    return text;
}

// The reach lines of one source: its contacts with no falls, then those only the walk with falls makes. A walk with
// falls is run only when the walk without them saw a fall's ledge it could not take.
std::string reach(const Job &job, const Tile &tile, Search &search, bool anyFall) {
    std::vector<Target> targets;
    int from = -1;
    double x = 0, y = 0;
    int P = 0;
    if (job.unit < 0) {
        const Tile::Node &a = tile.nodes[job.from];
        from = job.from;
        x = a.x;
        y = a.y;
        P = a.poly;
    }
    for (size_t i = 0; i < tile.nodes.size(); i++) {
        const Tile::Node &b = tile.nodes[i];
        if (static_cast<int>(i) != from && b.kind != 3) {
            targets.push_back({b.x, b.y, b.poly, 0, false, b.n});
        }
    }
    char name[32];
    if (job.unit >= 0) {
        std::snprintf(name, sizeof name, "u%d", job.unit);
    } else {
        std::snprintf(name, sizeof name, "n%d", tile.nodes[job.from].n);
    }
    std::vector<uint8_t> units, nodes;
    std::string text;
    char line[128];
    for (int pass = 0; pass < 2; pass++) {
        search.skippedFall = false;
        search.contacts(job.unit, x, y, P, targets, pass == 1);
        for (int u = 0; u < tile.nunits; u++) {
            if (search.unitHit[u] && (pass == 0 || !units[u])) {
                std::snprintf(line, sizeof line, "reach %ld %s u%d %d\n", tile.key, name, u, pass);
                text += line;
            }
        }
        for (size_t i = 0; i < targets.size(); i++) {
            if (search.nodeHit[i] && (pass == 0 || !nodes[i])) {
                std::snprintf(line, sizeof line, "reach %ld %s n%d %d\n", tile.key, name, targets[i].node, pass);
                text += line;
            }
        }
        if (pass == 0) {
            if (!anyFall || !search.skippedFall) {
                break;
            }
            units = search.unitHit;
            nodes = search.nodeHit;
        }
    }
    return text;
}

}  // namespace

int main(int argc, char **argv) {
    if (argc != 4) {
        std::fprintf(stderr, "usage: mesh_flood IN OUT THREADS\n");
        return 2;
    }
    int threads = std::atoi(argv[3]);
    Tile tile = readTile(argv[1]);
    FILE *out = std::fopen(argv[2], "w");
    if (!out) {
        std::perror(argv[2]);
        return 1;
    }
    for (long g : tile.unbound) {
        std::fprintf(out, "unbound %ld %ld\n", tile.key, g);
    }
    std::vector<int> all;
    for (size_t i = 0; i < tile.nodes.size(); i++) {
        all.push_back(static_cast<int>(i));
    }
    std::vector<Job> jobs;
    auto add = [&](const char *kind, const std::vector<int> &list, bool falls, bool rated) {
        for (int from : list) {
            if (tile.nodes[from].kind != 1) {  // a ledge of the tile's own record is left, never started from
                jobs.push_back({kind, &list, falls, rated, from, -1});
            }
        }
    };
    add("edge", all, false, false);
    // with no fall in the tile, a walk that may take falls is the walk with none
    bool fall = false;
    for (size_t r = 0; r < tile.rStart.size(); r++) {
        fall = fall || !tile.rStep[r];
    }
    if (fall) {
        add("fall", all, true, false);
    }
    for (int u = 0; u < tile.nunits; u++) {
        jobs.push_back({"reach", &all, false, false, -1, u});
    }
    add("reach", all, false, false);
    // a swimmer's walks differ only where some polygon is liquid
    if (std::find(tile.water.begin(), tile.water.end(), 1) != tile.water.end()) {
        add("swim", all, false, true);
        if (fall) {
            add("swimfall", all, true, true);
        }
    }
    // each search is independent of the others (run resets its state), so threads share them out and the lines are
    // written in job order: the output is the one a single search object gives
    std::vector<std::string> text(jobs.size());
    std::atomic<size_t> next{0};
    auto work = [&]() {
        Search search(tile);
        for (size_t j = next++; j < jobs.size(); j = next++) {
            if (std::strcmp(jobs[j].kind, "reach") == 0) {
                text[j] = reach(jobs[j], tile, search, fall);
            } else {
                text[j] = costs(jobs[j], tile, search);
            }
        }
    };
    std::vector<std::thread> pool;
    for (int t = 0; t < threads; t++) {
        pool.emplace_back(work);
    }
    for (auto &t : pool) {
        t.join();
    }
    std::string units = "units " + std::to_string(tile.key) + " " + std::to_string(tile.triPoly.size());
    for (int P : tile.triPoly) {
        units += " " + std::to_string(tile.unit[P]);
    }
    std::fprintf(out, "%s\n", units.c_str());
    for (const auto &t : text) {
        std::fputs(t.c_str(), out);
    }
    std::fclose(out);
    return 0;
}
