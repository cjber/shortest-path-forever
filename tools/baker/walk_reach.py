"""Directed reachability across raw walking polygons, before choosing grid surfaces."""

import math
from array import array
from collections import deque

from .geometry import centroid, clip_convex, clip_segment, height, plane


class WalkReach:
    """Collapse reciprocal ordinary portals. Keep each remaining directed portal's steep height limits."""

    def __init__(self):
        self.parent = array("i")
        self.steep = bytearray()
        self.border_slopes = {}
        self.source = array("i")
        self.target = array("i")
        self.exit_low = array("d")
        self.entry_high = array("d")
        self.drop = bytearray()

    def ordinary_group(self, node):
        """The reciprocal walking group containing this polygon. A steep face stands alone."""
        parent = self.parent
        while parent[node] >= 0:
            above = parent[node]
            if parent[above] >= 0:
                parent[node] = parent[above]
            node = above
        return node

    def _union(self, a, b):
        a, b = self.ordinary_group(a), self.ordinary_group(b)
        if a == b:
            return
        if self.parent[a] > self.parent[b]:
            a, b = b, a
        self.parent[a] += self.parent[b]
        self.parent[b] = a

    def _portal(self, a, b, ends, slopes):
        self.source.append(a)
        self.target.append(b)
        self.exit_low.append(min(height(slopes[a], *p) for p in ends) if self.steep[a] else -math.inf)
        self.entry_high.append(max(height(slopes[b], *p) for p in ends) if self.steep[b] else math.inf)
        self.drop.append(0)

    def _add_links(self, links, loc, slopes):
        # Only reciprocal ordinary portals can be traversed at every height in both directions.
        pairs = {(i, j) for i, j, _, _ in links}
        for i, j, p, q in links:
            a, b = loc[i], loc[j]
            if not self.steep[a] and not self.steep[b] and (j, i) in pairs:
                if a < b:
                    self._union(a, b)
            else:
                self._portal(a, b, (p, q), slopes)

    def add_tile(self, polys, links, loc, edges):
        """Append one read_tile result. loc maps raw IDs to consecutive map-wide polygon IDs in polys order."""
        self.parent.extend(array("i", [-1]) * len(polys))
        slopes = {}
        for i, pts, _water, steep in polys:
            self.steep.append(steep)
            if steep:
                center = tuple(sum(v[k] for v in pts) / len(pts) for k in range(3))
                zs = [p[2] for p in pts]
                slopes[loc[i]] = {"plane": plane(pts, center), "zs": (min(zs), max(zs))}
        self._add_links(links, loc, slopes)
        for _, i, *_ in edges:
            node = loc[i]
            if self.steep[node]:
                self.border_slopes[node] = slopes[node]

    def add_border(self, a, b, ends):
        """Add the two directions of match_borders' clipped overlap, using the plane on each side."""
        if not self.steep[a] and not self.steep[b]:
            self._union(a, b)
        else:
            self._portal(a, b, ends, self.border_slopes)
            self._portal(b, a, ends, self.border_slopes)

    def add_drop(self, ledge_id, ledge_z, landing_id, landing_z):
        """Add a one-way connection with exact departure and arrival heights, including a teleport."""
        self.source.append(ledge_id)
        self.target.append(landing_id)
        self.exit_low.append(ledge_z if self.steep[ledge_id] else -math.inf)
        self.entry_high.append(landing_z if self.steep[landing_id] else math.inf)
        self.drop.append(1)

    def height_limits(self, seeds, reverse=False):
        """Highest reachable Z per polygon, or lowest Z with a return walk in reverse.

        Reverse search negates heights and exchanges portal ends so the same ceiling
        propagation applies. An ordinary polygon can be traversed at any height.
        """
        source, target = (self.target, self.source) if reverse else (self.source, self.target)
        low, high = (self.entry_high, self.exit_low) if reverse else (self.exit_low, self.entry_high)
        sign = -1 if reverse else 1

        # Build adjacency after all cross-tile unions. Only packed arrays survive between tiles or searches.
        count = len(self.parent)
        roots = array("i", (self.ordinary_group(i) for i in range(count)))
        head = array("i", [-1]) * count
        next_edge = array("i")
        for edge, node in enumerate(source):
            root = roots[node]
            next_edge.append(head[root])
            head[root] = edge

        best = array("d", [-math.inf]) * count
        queued = bytearray(count)
        todo = deque()

        def arrive(node, top):
            if top > best[node]:
                best[node] = top
                if not queued[node]:
                    todo.append(node)
                    queued[node] = 1

        for node, z in seeds:
            arrive(roots[node], sign * z if self.steep[node] else math.inf)
        while todo:
            node = todo.popleft()
            queued[node] = 0
            ceiling = best[node]
            edge = head[node]
            while edge >= 0:
                if sign * low[edge] <= ceiling + 0.01:
                    dest = roots[target[edge]]
                    # A walk on steep faces carries its ceiling. An off-mesh arrival starts at its own height.
                    top = sign * high[edge]
                    if self.steep[dest] and not self.drop[edge]:
                        top = min(ceiling, top)
                    arrive(dest, top)
                edge = next_edge[edge]
        return array("d", (sign * best[root] for root in roots))


class CellWalk(WalkReach):
    """Standing heights on an emitted ordinary surface and the local walks to and from it."""

    def __init__(self, polys, portals, pairs, box, margin):
        super().__init__()
        x0, x1, y0, y1 = box
        bounds = (x0 - margin, x1 + margin, y0 - margin, y1 + margin)
        links = []
        self.loc = {}
        self.polys = []
        for pair in pairs:
            for edge in (pair, pair[::-1]):
                if edge not in portals:
                    continue
                ends = clip_segment(*portals[edge], box=bounds)
                if ends is None:
                    continue
                links.append((*edge, *ends))
                for pid in edge:
                    if pid not in self.loc:
                        self.loc[pid] = len(self.polys)
                        self.polys.append(polys[pid])
        self.parent.extend(array("i", [-1]) * len(self.polys))
        self.steep.extend(p["steep"] for p in self.polys)
        self._add_links(links, self.loc, self.polys)
        self.box = box
        self.surfaces = {}

    def represents(self, winner, candidate, z, spacing):
        """Can the player stand at this level on the winner's piece and walk both ways to the candidate?"""
        if winner not in self.loc or candidate not in self.loc:
            return False
        a, b = self.loc[winner], self.loc[candidate]
        water = self.polys[a]["water"]
        if self.steep[a] or water != self.polys[b]["water"]:
            return False
        group = self.ordinary_group(a)
        key = group, water
        if key not in self.surfaces:
            spans = []
            for node, poly in enumerate(self.polys):
                if poly["water"] != water or self.ordinary_group(node) != group:
                    continue
                footprint = clip_convex(poly["pts"], self.box)
                if centroid(footprint) is not None:
                    heights = [height(poly, *point) for point in footprint]
                    spans.append((min(heights), max(heights)))
            # Ordinary ground can reach every height on its polygon, independent of the seed height.
            seeds = [(a, 0)]
            self.surfaces[key] = spans, self.height_limits(seeds, reverse=True), self.height_limits(seeds)
        spans, low, high = self.surfaces[key]
        return low[b] - 0.01 <= z <= high[b] + 0.01 and any(lo - spacing < z < hi + spacing for lo, hi in spans)
