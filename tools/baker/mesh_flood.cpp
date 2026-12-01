// The gate graph costs of one tile for tools/baker/mesh_gen.py: Mesh.Costs (Routing/Mesh.lua) between the tile's S3
// nodes, ported line for line so every cost is the double the runtime's search computes, and the corridor the router
// plans and the walk it searches price a stretch alike.
//     mesh_flood IN OUT THREADS
// IN is the tile as tools/baker/mesh_flood.lua writes it. OUT gets "edge KEY FROM TO G" for walks with no falls,
// "fall KEY FROM TO G" for walks that may take the tile's falls, G the cost in lattice steps to 17 significant
// digits, and "unbound KEY GATE" for a gate row the decoder binds to no border edge. THREADS searches run at once.
//
// Walks start at gates and the landings of other tiles' records in the tile, and end at gates and the ledges of the
// tile's records into other tiles, the nodes the corridor (Routing/MeshCorridor.lua) enters and leaves by. A walk with
// no falls stays in its piece; one with falls may leave it, so it is costed to every target in the tile.
//
// The search is confined to the tile, so its weights are lengths, it never runs in reverse, and a polygon edge leads
// only to the polygon across it or to its joins. Expansion order and
// tie-breaking are Lua's: the same binary heap, pushed in the same order. Build with -ffp-contract=off and no fast
// math, so each expression rounds as LuaJIT rounds it.
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <map>
#include <string>
#include <thread>
#include <vector>

namespace {

const double INF = std::numeric_limits<double>::infinity();
const double STEPS = 15;  // MeshTile.STEPS, lattice steps a yard

// The tile ---------------------------------------------------------------------------------------------------------

struct Tile {
    long key = 0;
    bool falls = false;                   // the search takes the records (MeshTile.FallFrom builds only then)
    std::vector<double> vx, vy;
    std::vector<uint8_t> vflag;           // 1 corner (a walk may bend there), 2 steep ground
    std::vector<int> pFirst, pM;          // polygon P has pM[P] corners, numbered on from pFirst[P]
    std::vector<int> rFirst;              // from ring[rFirst[P]]: P's corners' vertices twice round
    std::vector<int> ring{0};             // after one unused slot, so a view from a corner before 0 is in range
    std::vector<double> ringX{0}, ringY{0};
    std::vector<uint8_t> steep;           // polygon is steep ground (one triangle)
    std::vector<double> snx, sny;         // its downhill direction (Mesh.Downhill)
    std::vector<int> bFirst, bCount;      // per polygon corner: the polygon edges beyond that corner's edge
    std::vector<int> bQ, bJ;              // far polygon and its edge
    std::vector<uint8_t> bJoin;           // 0 the same edge reversed (SHARED), 1 a join
    std::vector<int> rStart, rFinish;     // records landing in the tile: polygon of the ledge and the landing
    std::vector<uint8_t> rStep, rAllowed;
    std::vector<double> rQx, rQy, rLx, rLy, rCost;
    std::vector<int> fromFirst, fromList; // records leaving each polygon, CSR in record order (MeshTile.FallFrom)
    std::vector<long> unbound;
    struct Node {
        int n, kind, piece, poly;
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
    if (in.integer() != 1) {
        std::fprintf(stderr, "mesh_flood: %s has an unknown version\n", path);
        std::exit(1);
    }
    Tile t;
    t.key = in.integer();
    t.falls = in.integer() != 0;
    int nv = in.integer(), np = in.integer(), nrec = in.integer(), nnodes = in.integer(), nunbound = in.integer();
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
    t.pFirst.resize(np);
    t.pM.resize(np);
    t.steep.resize(np);
    t.snx.resize(np);
    t.sny.resize(np);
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
        for (int e = 0; e < m; e++) {
            int count = in.integer();
            t.bFirst.push_back(static_cast<int>(t.bQ.size()));
            t.bCount.push_back(count);
            for (int i = 0; i < count; i++) {
                t.bQ.push_back(in.integer());
                t.bJ.push_back(in.integer());
                t.bJoin.push_back(static_cast<uint8_t>(in.integer()));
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
    for (int i = 0; i < nnodes; i++) {
        Tile::Node node{};
        node.n = in.integer();
        node.kind = in.integer();
        if (node.kind < 0) {
            continue;
        }
        node.piece = in.integer();
        node.poly = in.integer();
        node.x = in.num();
        node.y = in.num();
        t.nodes.push_back(node);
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
};

struct Search {
    const Tile &T;
    bool falls = false;
    bool aim = false;  // A* toward the one target
    double hx = 0, hy = 0;

    // nodes, each on the heap with its keys: f, then its root's g
    struct Entry {
        double f, g;
        int id;
    };
    std::vector<int> nRoot, nPoly, nEdge, nKind, nFlag;
    std::vector<double> nLdx, nLdy, nRdx, nRdy;
    std::vector<Entry> heap{Entry{}};  // heap[0] unused: Lua's 1-based heap
    std::vector<int> freeIds;
    // roots
    std::vector<double> rX, rY, rG;
    std::vector<int> rParent, rKey, rTurn;
    std::vector<double> best;  // by key: vertex v, then 2 per record, then the start
    Seen seen;
    // targets
    std::vector<Target> target;
    std::vector<int> tHead, tNext, tTail, touched;

    // polygon P's corners from k + 1 round, as `load` sets them: qv[1 .. m + 1] and their coordinates
    const int *qv = nullptr;
    const double *qx = nullptr, *qy = nullptr;

    explicit Search(const Tile &tile) : T(tile) {
        best.assign(T.vx.size() + 2 * T.rStart.size() + 1, INF);
        tHead.assign(T.pM.size(), -1);
        tTail.assign(T.pM.size(), -1);
        seen.clear();
    }

    int startKey() const { return static_cast<int>(T.vx.size() + 2 * T.rStart.size()); }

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

    // A new root, unless one with the same key already has a cost no higher; -1 then.
    int newRoot(double x, double y, double g, int parent, int key, int turn) {
        if (best[key] <= g) {
            return -1;
        }
        best[key] = g;
        rX.push_back(x);
        rY.push_back(y);
        rG.push_back(g);
        rParent.push_back(parent);
        rKey.push_back(key);
        rTurn.push_back(turn);
        return static_cast<int>(rX.size()) - 1;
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
            nLdx.push_back(0);
            nLdy.push_back(0);
            nRdx.push_back(0);
            nRdy.push_back(0);
        }
        nRoot[id] = r;
        nPoly[id] = P;
        nEdge[id] = k;
        nKind[id] = kind;
        nFlag[id] = flag;
        heapPush(Entry{f, rG[r], id});
        return id;
    }

    void pushCone(int r, double lx, double ly, double rx, double ry, int P, int k, int flag, double ldx, double ldy,
                  double rdx, double rdy) {
        if (lx == rx && ly == ry) {
            return;
        }
        int id = pushNode(CONE, r, P, k, flag, rG[r] + bound(r, lx, ly, rx, ry));
        nLdx[id] = ldx;
        nLdy[id] = ldy;
        nRdx[id] = rdx;
        nRdy[id] = rdy;
    }

    bool see(int r, int P) { return seen.add(static_cast<uint64_t>(r) * T.pM.size() + P); }

    void pushPoint(int r, int P) {
        if (!see(r, P)) {
            return;
        }
        double h = aim ? dist(rX[r], rY[r], hx, hy) : 0;
        pushNode(POINT, r, P, 0, 0, rG[r] + h);
    }

    double cornerX(int P, int k) const { return T.ringX[T.rFirst[P] + k]; }
    double cornerY(int P, int k) const { return T.ringY[T.rFirst[P] + k]; }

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
        if (T.steep[P]) {
            double nx = T.snx[P], ny = T.sny[P];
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
            if (!T.bJoin[b]) {
                pushCone(r, lx, ly, rx, ry, T.bQ[b], T.bJ[b], flag, ldx, ldy, rdx, rdy);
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
                    pushCone(r, ax, ay, bx, by, T.bQ[b], T.bJ[b], f, ax - ox, ay - oy, bx - ox, by - oy);
                }
            }
        }
    }

    // A root on edge e of P sees all of each polygon beyond it that it touches; a corner turned round only those
    // not wholly on its parent's side.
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
            bool touches = true;
            if (T.bJoin[b]) {
                double s = along(b, ox, oy);
                touches = s >= 0 && s <= 1;
            }
            if (touches) {
                int Q = T.bQ[b];
                bool shade = !turn;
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

    void link(int r, int rec) {
        int key = static_cast<int>(T.vx.size()) + 2 * rec;
        double qx = T.rQx[rec], qy = T.rQy[rec];
        int near = newRoot(qx, qy, rG[r] + dist(rX[r], rY[r], qx, qy), r, key, 0);
        if (near >= 0) {
            int down = newRoot(T.rLx[rec], T.rLy[rec], rG[near] + T.rCost[rec], near, key + 1, 0);
            if (down >= 0) {
                pushPoint(down, T.rFinish[rec]);
            }
        }
    }

    // Targets, and the step and fall ledges, in polygon P that root r sees.
    void reach(int r, int P, bool rays, double ldx, double ldy, double rdx, double rdy) {
        for (int i = tHead[P]; i >= 0; i = tNext[i]) {
            const Target &p = target[i];
            if (!p.reached && sees(r, P, p.x, p.y, rays, ldx, ldy, rdx, rdy)) {
                pushNode(GOAL, r, P, i, 0, rG[r] + dist(rX[r], rY[r], p.x, p.y));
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

    void rootSlope(int r, int P, int a, bool entry) {
        int v = qv[a];
        double vx = qx[a], vy = qy[a];
        if (!(T.vflag[v] & 2) || (vx == rX[r] && vy == rY[r]) || (!entry && !sees(r, P, vx, vy, false, 0, 0, 0, 0))) {
            return;
        }
        int b = newRoot(vx, vy, rG[r] + dist(rX[r], rY[r], vx, vy), r, v, 0);
        if (b >= 0) {
            pushPoint(b, P);
        }
    }

    void expandPoint(int id) {
        int r = nRoot[id], P = nPoly[id];
        double ox = rX[r], oy = rY[r];
        reach(r, P, false, 0, 0, 0, 0);
        int m = load(P, -1);
        for (int a = 1; a <= m; a++) {
            rootSlope(r, P, a, false);
        }
        for (int e = 0; e < m; e++) {
            int n = (e + 1) % m + 1;
            double ax = qx[e + 1], ay = qy[e + 1], bx = qx[n], by = qy[n];
            if (cross(ax, ay, bx, by, ox, oy) > 0) {
                pass(r, P, e, bx, by, ax, ay, LV + RV, false, 0, 0, false, 0, 0);
            } else {
                rotate(r, P, e);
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
            rootSlope(r, P, a, a == 1 || a == m);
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
        // what a mesh corner at an end of the interval sees round it, out of the root's sight
        if (rv && i > 2 && (T.vflag[qv[1]] & 1)) {
            double bx = qx[1], by = qy[1];
            int b = newRoot(bx, by, rG[r] + dist(ox, oy, bx, by), r, qv[1], -1);
            if (b >= 0) {
                see(b, P);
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
        if (lv && j < m - 1 && (T.vflag[qv[m]] & 1)) {
            double ax = qx[m], ay = qy[m];
            int a = newRoot(ax, ay, rG[r] + dist(ox, oy, ax, ay), r, qv[m], 1);
            if (a >= 0) {
                see(a, P);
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

    // Mesh.Costs: from a start at (x, y) in polygon P to every target, each reached target's .g its cost.
    void run(double x, double y, int P, std::vector<Target> &targets, bool withFalls) {
        falls = withFalls;
        target = targets;
        tNext.assign(target.size(), -1);
        for (size_t i = 0; i < target.size(); i++) {
            int q = target[i].poly;
            if (tHead[q] < 0) {
                tHead[q] = static_cast<int>(i);
                touched.push_back(q);
            } else {
                tNext[tTail[q]] = static_cast<int>(i);
            }
            tTail[q] = static_cast<int>(i);
        }
        aim = target.size() == 1;
        if (aim) {
            hx = target[0].x;
            hy = target[0].y;
        }
        size_t found = 0;
        pushPoint(newRoot(x, y, 0, -1, startKey(), 0), P);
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
            } else if (rG[root] <= best[rKey[root]]) {
                if (nKind[id] == CONE) {
                    expandCone(id);
                } else {
                    expandPoint(id);
                }
            }
            freeIds.push_back(id);
        }
        targets = target;
        reset();
    }

    void reset() {
        heap.assign(1, Entry{});
        freeIds.clear();
        nRoot.clear();
        nPoly.clear();
        nEdge.clear();
        nKind.clear();
        nFlag.clear();
        nLdx.clear();
        nLdy.clear();
        nRdx.clear();
        nRdy.clear();
        rX.clear();
        rY.clear();
        rG.clear();
        rParent.clear();
        rKey.clear();
        rTurn.clear();
        std::fill(best.begin(), best.end(), INF);
        seen.clear();
        for (int q : touched) {
            tHead[q] = -1;
            tTail[q] = -1;
        }
        touched.clear();
    }
};

// From each source node of `list` to every target node of `list` but itself.
// one search: the costs from node `from` to every other node of `list`, as lines in target order
struct Job {
    const char *kind;
    const std::vector<int> *list;
    bool falls;
    int from;
};

std::string costs(const Job &job, const Tile &tile, Search &search) {
    std::string text;
    const Tile::Node &a = tile.nodes[job.from];
    std::vector<Target> targets;
    std::vector<int> ns;
    for (int to : *job.list) {
        const Tile::Node &b = tile.nodes[to];
        if (to != job.from && b.kind != 3) {
            targets.push_back({b.x, b.y, b.poly, 0, false});
            ns.push_back(b.n);
        }
    }
    if (targets.empty()) {
        return text;
    }
    search.run(a.x, a.y, a.poly, targets, job.falls);
    char line[128];
    for (size_t i = 0; i < targets.size(); i++) {
        if (targets[i].reached) {
            std::snprintf(line, sizeof line, "%s %ld %d %d %.17g\n", job.kind, tile.key, a.n, ns[i], targets[i].g);
            text += line;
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
    std::map<int, std::vector<int>> byPiece;
    std::vector<int> all;
    for (size_t i = 0; i < tile.nodes.size(); i++) {
        all.push_back(static_cast<int>(i));
        byPiece[tile.nodes[i].piece].push_back(static_cast<int>(i));
    }
    std::vector<Job> jobs;
    auto add = [&](const char *kind, const std::vector<int> &list, bool falls) {
        for (int from : list) {
            if (tile.nodes[from].kind != 1) {  // a ledge of the tile's own record is left, never started from
                jobs.push_back({kind, &list, falls, from});
            }
        }
    };
    for (const auto &piece : byPiece) {
        add("edge", piece.second, false);
    }
    // with no fall in the tile, a walk that may take falls is the walk with none
    bool fall = false;
    for (size_t r = 0; r < tile.rStart.size(); r++) {
        fall = fall || !tile.rStep[r];
    }
    if (fall) {
        add("fall", all, true);
    }
    // each search is independent of the others (run resets its state), so threads share them out and the lines are
    // written in job order: the output is the one a single search object gives
    std::vector<std::string> text(jobs.size());
    std::atomic<size_t> next{0};
    auto work = [&]() {
        Search search(tile);
        for (size_t j = next++; j < jobs.size(); j = next++) {
            text[j] = costs(jobs[j], tile, search);
        }
    };
    std::vector<std::thread> pool;
    for (int t = 0; t < threads; t++) {
        pool.emplace_back(work);
    }
    for (auto &t : pool) {
        t.join();
    }
    for (const auto &t : text) {
        std::fputs(t.c_str(), out);
    }
    std::fclose(out);
    return 0;
}
