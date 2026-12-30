// Local walking distances for the terrain baker. Build with C++17.
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <limits>
#include <queue>
#include <stdexcept>
#include <unordered_map>
#include <vector>

#include <cstdint>
using namespace std;
template <class T> T readval() {
    T x;
    if (fread(&x, sizeof x, 1, stdin) != 1)
        throw runtime_error("short mesh input");
    return x;
}
struct Point {
    double x, y;
    Point operator-(Point b) const { return {x - b.x, y - b.y}; }
    Point operator+(Point b) const { return {x + b.x, y + b.y}; }
    Point operator*(double t) const { return {x * t, y * t}; }
    double dot(Point b) const { return x * b.x + y * b.y; }
    double cross(Point b) const { return x * b.y - y * b.x; }
    double norm() const { return sqrt(dot(*this)); }
};
// Same movement limits as the rasterizer, supplied by the caller.
double playerStep, climb;
constexpr double eps = 1e-8;
constexpr double openSky = numeric_limits<double>::infinity();
struct Face;
struct Gate {
    Point a, b;
    Face *to;
    int last = -1;
    double highest[5];
};
struct Face {
    bool steep;
    double zmin, zmax, z;
    Point centre, grad;
    vector<Point> pts;
    vector<Gate> gates;
    double height(Point p) const { return clamp(z + (p - centre).dot(grad), zmin, zmax); }
    // As in nav_reference, only ordinary ground resets a run of steep faces.
    double enter(Point p, double ceiling) const { return steep ? min(height(p), ceiling) : openSky; }
    bool legal(double ceiling, Point end) const { return height(end) <= ceiling + 0.01 + eps; }
    int checked = -1;
    double progress, limit;
    void load(int size) {
        steep = readval<uint8_t>();
        vector<double> h(size);
        double nz = 0;
        zmin = 1e12;
        zmax = -1e12;
        z = 0;
        centre = {};
        grad = {};
        for (int j = 0; j < size; ++j) {
            Point p{readval<float>(), readval<float>()};
            h[j] = readval<float>();
            z += h[j];
            zmin = min(zmin, h[j]);
            zmax = max(zmax, h[j]);
            centre = centre + p;
            pts.push_back(p);
        }
        centre = centre * (1. / size);
        z /= size;
        for (int j = 0; j < size; ++j) {
            int k = (j + 1) % size;
            auto a = pts[j], b = pts[k];
            nz += (a.x - b.x) * (a.y + b.y);
            grad.x -= (a.y - b.y) * (h[j] + h[k]);
            grad.y -= (h[j] - h[k]) * (a.x + b.x);
        }
        grad = abs(nz) < 1e-9 ? Point{} : grad * (1 / nz);
    }
    Point nearest(Point p) const {
        bool pos = false, neg = false;
        Point result{};
        double best = 1e30;
        Point a = pts.back();
        for (auto b : pts) {
            auto v = b - a, r = p - a;
            double c = v.cross(r);
            pos |= c > 1e-9;
            neg |= c < -1e-9;
            double d = v.dot(v);
            auto q = a + v * (d ? clamp(r.dot(v) / d, 0., 1.) : 0.);
            if ((q - p).dot(q - p) < best) {
                best = (q - p).dot(q - p);
                result = q;
            }
            a = b;
        }
        return pos != neg ? p : result;
    }
};
struct Site {
    Face *f = nullptr;
    Point p;
    Point centre;
    Point stand;
    double ceiling = openSky;
};
struct Box {
    Point low, high;
    bool clip(Point &a, Point &b) const {
        double l = 0, r = 1;
        auto v = b - a;
        auto test = [&](double x, double d, double lo, double hi) {
            if (!d)
                return x >= lo && x <= hi;
            double u = (lo - x) / d, w = (hi - x) / d;
            l = max(l, min(u, w));
            r = min(r, max(u, w));
            return l <= r;
        };
        if (!test(a.x, v.x, low.x, high.x) || !test(a.y, v.y, low.y, high.y))
            return false;
        b = a + v * r;
        a = a + v * l;
        return true;
    }
};
// A straight leg must meet the shared portals in order. Checking only
// adjacency would let a doorway on the far side of a room clear a wall.
int serial = 0;
bool straight(Site a, Site b) {
    auto d = b.p - a.p;
    double n = d.dot(d);
    ++serial;
    auto visit = [&](auto &&self, Face *u, double t, double ceiling) -> bool {
        // A shortcut must leave the next leg at least its original allowance.
        if (u == b.f && ceiling >= b.ceiling && u->legal(ceiling, b.p))
            return true;
        if (n < 1e-18 || (u->checked == serial && u->progress <= t + eps && u->limit >= ceiling))
            return false;
        u->checked = serial;
        u->progress = t;
        u->limit = ceiling;
        for (auto &g : u->gates) {
            auto p = g.a - a.p, v = g.b - g.a;
            double cross = d.cross(v), at;
            if (abs(cross) < 1e-9) {
                if (abs(p.cross(d)) > eps)
                    continue;
                double l = p.dot(d) / n, r = (g.b - a.p).dot(d) / n;
                at = max(t, min(l, r));
                if (at > max(l, r) + eps)
                    continue;
            } else {
                double s = p.cross(d) / cross;
                if (s < -eps || s > 1 + eps)
                    continue;
                at = p.cross(v) / cross;
                if (at < t - eps)
                    continue;
            }
            if (at > 1 + eps)
                continue;
            auto q = a.p + d * at;
            if (u->legal(ceiling, q) && abs(u->height(q) - g.to->height(q)) <= playerStep + eps &&
                self(self, g.to, at, g.to->enter(q, ceiling)))
                return true;
        }
        return false;
    };
    return visit(visit, a.f, 0., a.ceiling);
}
struct Arrival {
    double priority, spent;
    Site site;
    int parent;
    double *highest = nullptr;
    bool operator<(const Arrival &b) const { return priority > b.priority; }
};
// Search the clipped portals of the two cells' bounding box, including
// the sides of a diagonal. A descending face is directed. Arrivals at
// different points on a gate can therefore have different legal exits.
// Pull the chain only across legs that pass the same visibility test.
double walk(Site a, Site b, double radius, vector<Point> &bends) {
    if (!a.f || !b.f)
        return -2;
    a.ceiling = a.f->enter(a.p, openSky);
    b.ceiling = -openSky; // No further leg after the destination.
    if (straight(a, b))
        return 0;
    Box box{{min(a.centre.x, b.centre.x) - radius, min(a.centre.y, b.centre.y) - radius},
            {max(a.centre.x, b.centre.x) + radius, max(a.centre.y, b.centre.y) + radius}};
    int query = ++serial;
    priority_queue<Arrival> q;
    vector<Arrival> seen;
    q.push({0, 0, a, -1});
    double best = 1e30;
    int target = -1;
    while (!q.empty()) {
        auto h = q.top();
        q.pop();
        if (h.priority >= best)
            break;
        // The heuristic is identical for all arrivals at a given portal sample,
        // so they pop in cost order. A later one helps only with a higher ceiling.
        if (h.highest) {
            if (*h.highest >= h.site.ceiling)
                continue;
            *h.highest = h.site.ceiling;
        }
        auto u = h.site.f;
        auto at = h.site.p;
        int idx = seen.size();
        seen.push_back(h);
        if (u == b.f && u->legal(h.site.ceiling, b.p)) {
            best = h.spent + (at - b.p).norm();
            target = idx;
            continue;
        }
        for (auto &edge : u->gates) {
            auto v = edge.to;
            auto l = edge.a, r = edge.b;
            if (!box.clip(l, r))
                continue;
            if (edge.last != query) {
                edge.last = query;
                fill_n(edge.highest, 5, -openSky);
            }
            for (int i = 0; i <= 4; i++) {
                auto p = l + (r - l) * (i / 4.);
                double cost = h.spent + (p - at).norm();
                double ceiling = v->enter(p, h.site.ceiling);
                if (ceiling <= edge.highest[i] || !u->legal(h.site.ceiling, p) ||
                    abs(u->height(p) - v->height(p)) > playerStep + eps)
                    continue;
                q.push({cost + (p - b.p).norm(), cost, {v, p, {}, {}, ceiling}, idx, &edge.highest[i]});
            }
        }
    }
    if (target < 0)
        return -1;
    vector<Site> route{b};
    for (; target >= 0; target = seen[target].parent)
        route.push_back(seen[target].site);
    double result = 0;
    for (int i = int(route.size()) - 1; i > 0;) {
        int j = 0;
        while (j < i - 1 && !straight(route[i], route[j]))
            ++j;
        result += (route[i].p - route[j].p).norm();
        if (j)
            bends.push_back(route[j].p);
        i = j;
    }
    return result;
}
// A bend inside the strip can still be the only way through a doorway.
Point doorway(Site a, Site b, Point bend, double cs) {
    Point mid = (a.centre + b.centre) * .5;
    auto grid = [&](double delta) { return int(floor(3.5 * (1 + delta / cs))); };
    int x = grid(bend.x - mid.x), y = grid(bend.y - mid.y);
    double best = openSky;
    Point turn{};
    a.ceiling = a.f->enter(a.p, openSky);
    b.ceiling = -openSky;
    for (int i = max(0, x); i <= min(7, x + 1); ++i) {
        for (int j = max(0, y); j <= min(7, y + 1); ++j) {
            Point p = mid + Point{(i / 3.5 - 1) * cs, (j / 3.5 - 1) * cs};
            for (auto anchor : {a, b}) {
                Point off = p - anchor.centre;
                if (max(abs(off.x), abs(off.y)) > cs * 63 / 128 || anchor.f->steep ||
                    (anchor.f->nearest(p) - p).norm() > eps)
                    continue;
                Site via{anchor.f, p, {}, {}};
                double span = (a.p - p).norm() + (b.p - p).norm();
                if (span < best && straight(a, via) && straight(via, b)) {
                    turn = p - a.centre;
                    best = span;
                }
            }
        }
    }
    return turn;
}
// One window per process. The Python side supplies the matched tile borders
// and the ordered pairs of standing points. All native coordinates are floats.
int main() {
    playerStep = readval<double>();
    climb = readval<double>();
    double cs = readval<double>(), margin = readval<double>();
    auto cell = [&](double x) { return (int)floor(x / cs); };
    auto key = [](int x, int y) { return x * 10000 + y; };
    unordered_map<int, vector<Face *>> cells;
    unordered_map<unsigned, Face> faces;
    unsigned bytes = readval<unsigned>();
    while (bytes) {
        unsigned id = readval<unsigned>();
        int n = readval<uint8_t>();
        auto &f = faces[id];
        f.load(n);
        bytes -= 6 + 12 * n;
        int x0 = 10000, y0 = 10000, x1 = -10000, y1 = -10000;
        for (auto p : f.pts) {
            x0 = min(x0, cell(p.x));
            y0 = min(y0, cell(p.y));
            x1 = max(x1, cell(p.x));
            y1 = max(y1, cell(p.y));
        }
        for (int x = x0; x <= x1; x++)
            for (int y = y0; y <= y1; y++)
                cells[key(x, y)].push_back(&f);
    }
    for (int i = readval<unsigned>(); i; i--) {
        unsigned u = readval<unsigned>(), v = readval<unsigned>();
        Point a{readval<float>(), readval<float>()}, b{readval<float>(), readval<float>()};
        faces.at(u).gates.push_back({a, b, &faces.at(v)});
    }
    vector<Site> sites;
    for (int i = readval<unsigned>(); i; i--) {
        Point p{readval<double>(), readval<double>()};
        double z = readval<double>();
        int x = cell(p.x), y = cell(p.y);
        Site s{};
        s.stand = p;
        s.centre = {(x + .5) * cs, (y + .5) * cs};
        double best = 1e30;
        for (auto f : cells[key(x, y)]) {
            auto q = f->nearest(p);
            double gap = (q - p).norm(), dz = abs(f->height(q) - z);
            // A cell may straddle a ledge. Never substitute the storey above
            // or below. Prefer support directly under the standing point.
            if (dz > climb || abs(q.x - s.centre.x) > cs / 2 + eps || abs(q.y - s.centre.y) > cs / 2 + eps)
                continue;
            double score = gap == 0 ? dz - climb - 1 : gap * gap + dz * dz;
            if (score < best) {
                s.f = f;
                s.p = q;
                best = score;
            }
        }
        sites.push_back(s);
    }
    for (int i = readval<unsigned>(); i; i--) {
        int u = readval<unsigned>(), v = readval<unsigned>();
        auto a = sites.at(u), b = sites.at(v);
        vector<Point> bends;
        double d = walk(a, b, cs / 2 + margin, bends);
        // Preserve the turn furthest outside the cell-wide strip swept
        // by the drawn segment. Express its offset from the source cell.
        Point delta = b.stand - a.stand, turn{};
        double width = cs / 2;
        for (auto bend : bends) {
            auto from = bend - a.stand;
            double t = delta.dot(delta) ? clamp(from.dot(delta) / delta.dot(delta), 0., 1.) : 0.;
            double widthHere = (from - delta * t).norm();
            if (widthHere > width) {
                turn = bend - a.centre;
                width = widthHere;
            }
        }
        if (!turn.x && !turn.y && bends.size() == 1 && (a.p - a.stand).norm() == 0 && (b.p - b.stand).norm() == 0)
            turn = doorway(a, b, bends.front(), cs);
        float row[] = {float(d), float((a.p - b.p).norm()), float(turn.x), float(turn.y),
                       float((a.p - a.stand).norm() + (b.p - b.stand).norm())};
        fwrite(row, sizeof(row), 1, stdout);
    }
}
