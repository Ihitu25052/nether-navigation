"""The next turn's crossing on the road graph, from what Google's banner says (contract v0.4 JUNCTION).

Google's banner gives the kind of turn and the metres to it exactly; the downloaded roads (OSM or Apple, in metres
east/north of an anchor) give the geometry. From the rider's GPS position and course this walks the road the rider
is on, straight on at every crossing, for about the banner's metres, and takes the crossing nearest that distance
with a branch on the banner's side. The result places the turn on the real roads: the watch draws the crossing
(junction view) and the route up to it, which the screen reader loses right in front of Google's marker.

Swift twin: ios/NavCore/Sources/NavCore/Junction.swift (golden: make_junction_golden.py). Same order of work and
the same rounding (floor(x + 0.5)) so both give the same crossing.
"""
from __future__ import annotations

import math
from dataclasses import dataclass, field

KEY_RES = 0.5       # metres: vertices this close are one node (OSM ways share node coordinates exactly)
SNAP_M = 25.0       # the rider is on a road at most this far away (GPS error)
HEAD_TOL = 50.0     # degrees between the course and the road the rider is put on
STRAIGHT_MAX = 50.0  # going straight on: the branch turning least, if it turns less than this
ARM_M = 12.0        # branch directions are taken this far out from the crossing (short first edges are noisy)
EXIT_M = 80.0       # the exit road drawn after the crossing
# kind -> (ideal angle, lowest, highest), degrees clockwise from straight ahead
KINDS = {"left": (-90, -150, -30), "right": (90, 30, 150), "sharp_left": (-135, -175, -95),
         "sharp_right": (135, 95, 175), "keep_left": (-25, -60, -3), "keep_right": (25, 3, 60),
         # v0.7 kinds named by Google's banner
         "slight_left": (-25, -60, -3), "slight_right": (25, 3, 60), "ramp_left": (-25, -60, -3),
         "ramp_right": (25, 3, 60)}

P = tuple[float, float]
Key = tuple[int, int]


def rnd(v: float) -> int:
    return int(math.floor(v + 0.5))


def _key(p: P) -> Key:
    return rnd(p[0] / KEY_RES), rnd(p[1] / KEY_RES)


def _unit(dx: float, dy: float) -> P:
    n = math.hypot(dx, dy)
    return (dx / n, dy / n) if n > 0 else (0.0, 0.0)


def cw_angle(u: P, v: P) -> float:
    """Degrees from u to v, clockwise positive (x east, y north), in (-180, 180]."""
    return -math.degrees(math.atan2(u[0] * v[1] - u[1] * v[0], u[0] * v[0] + u[1] * v[1]))


class Graph:
    """Nodes (rounded positions) and their neighbours, from polylines in metres."""

    def __init__(self, lines: list[list[P]]):
        self.pos: dict[Key, P] = {}
        self.adj: dict[Key, set[Key]] = {}
        for ln in lines:
            prev = None
            for p in ln:
                k = _key(p)
                if k not in self.pos:
                    self.pos[k] = (float(p[0]), float(p[1]))
                    self.adj[k] = set()
                if prev is not None and prev != k:
                    self.adj[prev].add(k)
                    self.adj[k].add(prev)
                prev = k
        self.keys = sorted(self.adj)
        self.nbrs = {k: sorted(self.adj[k]) for k in self.keys}

    def straight_on(self, cur: Key, prev: Key) -> Key | None:
        """The neighbour of cur turning least from prev -> cur, if it turns less than STRAIGHT_MAX."""
        a, b = self.pos[prev], self.pos[cur]
        u = _unit(b[0] - a[0], b[1] - a[1])
        best, best_t = None, STRAIGHT_MAX
        for n in self.nbrs[cur]:
            if n == prev:
                continue
            c = self.pos[n]
            t = abs(cw_angle(u, _unit(c[0] - b[0], c[1] - b[1])))
            if t < best_t:
                best, best_t = n, t
        return best

    def walk(self, cur: Key, prev: Key, length: float) -> list[P]:
        """Points from prev through cur and on, straight on at crossings, until length metres from prev."""
        pts = [self.pos[prev], self.pos[cur]]
        done = math.dist(pts[0], pts[1])
        while done < length:
            n = self.straight_on(cur, prev)
            if n is None:
                break
            done += math.dist(self.pos[cur], self.pos[n])
            prev, cur = cur, n
            pts.append(self.pos[cur])
        return pts


def _point_at(pts: list[P], m: float) -> P:
    """The point m metres along a polyline (its end if shorter)."""
    done = 0.0
    for a, b in zip(pts, pts[1:]):
        d = math.dist(a, b)
        if done + d >= m and d > 0:
            t = (m - done) / d
            return a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t
        done += d
    return pts[-1]


@dataclass
class Junction:
    node: P
    dist: float                      # metres along the road from the rider (projected) to the crossing
    angles: list[int]                # branches, degrees clockwise from straight ahead, ascending
    exit: int                        # index of the branch to take
    path: list[P] = field(default_factory=list)       # rider (on the road) -> crossing
    exit_line: list[P] = field(default_factory=list)  # crossing -> EXIT_M along the exit


def snap(g: Graph, rider: P, course_deg: float):
    """(point on the road, the node ahead, the node behind) for the rider, or None."""
    h = (math.sin(math.radians(course_deg)), math.cos(math.radians(course_deg)))
    cos_tol = math.cos(math.radians(HEAD_TOL))
    best, best_s = None, math.inf
    for k in g.keys:
        for n in g.nbrs[k]:
            if not k < n:
                continue
            a, b = g.pos[k], g.pos[n]
            dx, dy = b[0] - a[0], b[1] - a[1]
            L2 = dx * dx + dy * dy
            if L2 == 0:
                continue
            t = max(0.0, min(1.0, ((rider[0] - a[0]) * dx + (rider[1] - a[1]) * dy) / L2))
            q = (a[0] + dx * t, a[1] + dy * t)
            d = math.dist(q, rider)
            if d > SNAP_M:
                continue
            L = math.sqrt(L2)
            c = (dx * h[0] + dy * h[1]) / L
            if abs(c) < cos_tol:
                continue
            s = d + 20 * (1 - abs(c))
            if s < best_s:
                best_s = s
                best = (q, n, k) if c >= 0 else (q, k, n)
    return best


def find(g: Graph, rider: P, course_deg: float, kind: str, dist_m: float, on_street=None) -> Junction | None:
    """The crossing of Google's next turn (kind, dist_m) on the graph, or None (no road under the rider, no turn
    kind this handles, no crossing with a branch that way near dist_m).

    on_street(exit_line) -> metres or None: how far the exit runs from the street Google's banner names (None: not
    that street; roadnames.on_street). The branch that way closest to that street, at any crossing near dist_m, wins
    over the nearer crossing (dense crossings: the name decides, the metres only narrow); without one, the branch
    nearest the turn's angle at the crossing nearest dist_m, as before."""
    if kind not in KINDS or dist_m is None or dist_m < 0:
        return None
    s = snap(g, rider, course_deg)
    if s is None:
        return None
    q, cur, prev = s
    tol = max(20.0, 0.2 * dist_m)
    path = [q, g.pos[cur]]
    travelled = math.dist(q, g.pos[cur])
    found = []  # (travelled, node, node before, index in path)
    for _ in range(4000):
        if len(g.nbrs[cur]) >= 3:
            found.append((travelled, cur, prev, len(path) - 1))
        if travelled > dist_m + tol:
            break
        n = g.straight_on(cur, prev)
        if n is None:
            break
        travelled += math.dist(g.pos[cur], g.pos[n])
        prev, cur = cur, n
        path.append(g.pos[cur])
    ideal, lo, hi = KINDS[kind]
    fallback = None
    named = None   # (metres off the named street, junction)
    for t, node, before, idx in sorted(found, key=lambda f: (abs(f[0] - dist_m), f[0])):
        if abs(t - dist_m) > tol:
            break
        here = g.pos[node]
        back = _point_at(path[idx::-1], ARM_M)
        u = _unit(here[0] - back[0], here[1] - back[1])
        arms = []
        for n in g.nbrs[node]:
            if n == before:
                continue
            arm = g.walk(n, node, ARM_M)
            end = _point_at(arm, ARM_M)
            arms.append((rnd(cw_angle(u, _unit(end[0] - here[0], end[1] - here[1]))), n))
        arms.sort()
        order = sorted((abs(a - ideal), i) for i, (a, _) in enumerate(arms) if lo <= a <= hi)
        if not order:
            continue
        if on_street is None:
            best = order[0][1]
            exit_line = g.walk(arms[best][1], node, EXIT_M)
            return Junction(here, t, [a for a, _ in arms], best, path[:idx + 1], exit_line)
        for _, i in order:
            exit_line = g.walk(arms[i][1], node, EXIT_M)
            j = Junction(here, t, [a for a, _ in arms], i, path[:idx + 1], exit_line)
            off = on_street(exit_line)
            if off is not None and (named is None or off < named[0]):
                named = (off, j)
            if fallback is None and i == order[0][1]:
                fallback = j
    return named[1] if named is not None else fallback
