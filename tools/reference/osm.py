"""OpenStreetMap roads for the watch's mini map, registered onto what Google Maps shows (reference for NavCore Osm.swift).

Google draws the route and the bigger roads; OpenStreetMap has the small alleys too. The phone downloads OSM roads
around the rider (Overpass), keeps them in an "anchor" frame (metres east/north of a fixed point) and sends them to
the watch once. Every screen frame it fits a similarity (scale, turn, shift) that lays the OSM roads onto Google's
cyan route and grey roads, and sends only that transform (VIEW); the watch moves its stored roads with it. Google
roads that OSM lacks still go as ROADS. A poor fit hides the OSM layer and the watch shows Google's roads only.

Frames: anchor A (x east, y north, metres); screen S (x right, y up, metres, origin at Google's marker, scale from
the banner distance); view V = contract metres (S turned so the route points up, gscreen._frame)."""
from __future__ import annotations

import math
from dataclasses import dataclass, field

import gscreen as g

EARTH_R = 6371008.8
# what the watch draws: drivable roads and alleys; foot/cycle paths and steps left out
HIGHWAYS = ("motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential",
            "living_street", "service", "pedestrian", "track", "road", "motorway_link", "trunk_link",
            "primary_link", "secondary_link", "tertiary_link")
FETCH_RADIUS_M = 1500   # one Overpass download covers this much around the rider
REFETCH_M = 600         # download again once the rider is this far from the last download's centre
BASE_RADIUS_M = 850     # roads sent to the watch: this much around the anchor
REANCHOR_M = 300        # new anchor (and a new base on the watch) once the rider is this far from it
BASE_POINTS = 1400      # watch buffer 1500, separators included
SIMPLIFY_M = 2.0
SAMPLE_M = 6.0          # Google lines are cut into points this far apart for the fit
FIT_GATES = (30.0, 22.0, 16.0, 12.0, 9.0, 7.0, 6.0, 5.0, 5.0, 5.0, 5.0, 5.0)
INLIER_M = 8.0
MIN_INLIERS = 25
MIN_INLIER_SHARE = 0.6
COS_TURN = math.cos(math.radians(30))  # MAX_TURN between a Google line and the OSM segment it is matched to
EXTRA_M = 12.0          # a Google road point this far from every OSM road is a road OSM lacks


def overpass_query(lat: float, lon: float, radius_m: float = FETCH_RADIUS_M) -> str:
    dlat = math.degrees(radius_m / EARTH_R)
    dlon = dlat / max(0.01, math.cos(math.radians(lat)))
    hw = "|".join(HIGHWAYS)
    return (f'[out:json][timeout:20];way["highway"~"^({hw})$"]'
            f"({lat - dlat:.6f},{lon - dlon:.6f},{lat + dlat:.6f},{lon + dlon:.6f});out geom;")


def parse_overpass(js: dict) -> list[list[tuple[float, float]]]:
    """Overpass JSON (out geom) -> polylines of (lat, lon)."""
    out = []
    for el in js.get("elements", []):
        geo = el.get("geometry") or []
        pts = [(p["lat"], p["lon"]) for p in geo if p]
        if el.get("type") == "way" and len(pts) >= 2:
            out.append(pts)
    return out


def enu(lat: float, lon: float, lat0: float, lon0: float) -> tuple[float, float]:
    """Metres east and north of (lat0, lon0); flat-earth, fine within a few km."""
    return (math.radians(lon - lon0) * EARTH_R * math.cos(math.radians(lat0)),
            math.radians(lat - lat0) * EARTH_R)


def _dp(pts: list[tuple[float, float]], tol: float) -> list[tuple[float, float]]:
    if len(pts) < 3:
        return pts
    (x0, y0), (x1, y1) = pts[0], pts[-1]
    dx, dy = x1 - x0, y1 - y0
    n = math.hypot(dx, dy)
    best, bi = -1.0, 0
    for i in range(1, len(pts) - 1):
        x, y = pts[i]
        d = abs(dy * (x - x0) - dx * (y - y0)) / n if n > 0 else math.hypot(x - x0, y - y0)
        if d > best:
            best, bi = d, i
    if best <= tol:
        return [pts[0], pts[-1]]
    return _dp(pts[:bi + 1], tol)[:-1] + _dp(pts[bi:], tol)


def base_lines(ways: list[list[tuple[float, float]]], lat0: float, lon0: float, radius_m: float = BASE_RADIUS_M,
               max_points: int = BASE_POINTS) -> list[list[tuple[int, int]]]:
    """OSM ways -> anchor-frame polylines (whole metres) around (lat0, lon0): cut to radius_m, simplified, nearest
    first, at most max_points points with the separators between lines."""
    pieces = []
    for w in ways:
        cur: list[tuple[float, float]] = []
        for lat, lon in w:
            p = enu(lat, lon, lat0, lon0)
            if p[0] ** 2 + p[1] ** 2 <= radius_m ** 2:
                cur.append(p)
                continue
            if len(cur) >= 2:
                pieces.append(cur)
            cur = []
        if len(cur) >= 2:
            pieces.append(cur)
    lines = []
    for pc in pieces:
        ln = [(round(x), round(y)) for x, y in _dp(pc, SIMPLIFY_M)]
        ln = [p for i, p in enumerate(ln) if i == 0 or p != ln[i - 1]]
        if len(ln) >= 2:
            lines.append(ln)
    lines.sort(key=lambda ln: min(x * x + y * y for x, y in ln))
    out, used = [], 0
    for ln in lines:
        need = len(ln) + (1 if out else 0)
        if used + need > max_points:
            continue
        out.append(ln)
        used += need
    return out


@dataclass
class Sim:
    """S = s * R(theta) * A + (tx, ty); theta counter-clockwise."""
    s: float = 1.0
    theta: float = 0.0
    tx: float = 0.0
    ty: float = 0.0

    def apply(self, x: float, y: float) -> tuple[float, float]:
        c, sn = self.s * math.cos(self.theta), self.s * math.sin(self.theta)
        return c * x - sn * y + self.tx, sn * x + c * y + self.ty


def guess(rider: tuple[float, float], course_deg: float, s: float = 1.0) -> Sim:
    """Google's view is heading-up: the course (clockwise from north) points up the screen, the rider at the marker."""
    t = math.radians(course_deg)
    c, sn = s * math.cos(t), s * math.sin(t)
    return Sim(s, t, -(c * rider[0] - sn * rider[1]), -(sn * rider[0] + c * rider[1]))


def screen_samples(scr: g.Screen, width_px: int, m_per_px: float) -> list[tuple[float, float, float, float]]:
    """Google's grey roads and cyan route in screen metres, one point every SAMPLE_M: (x, y, ux, uy) with the
    line's unit direction there."""
    if not scr.puck:
        return []
    k = m_per_px * g.REF_W / width_px
    px, py = scr.puck
    out = []
    lines = list(scr.roads_px) + ([scr.route_px] if len(scr.route_px) >= 2 else [])
    for ln in lines:
        pts = [((x - px) * k, (py - y) * k) for x, y in ln]
        for j, ((x0, y0), (x1, y1)) in enumerate(zip(pts, pts[1:])):
            L = math.hypot(x1 - x0, y1 - y0)
            if L == 0:
                continue
            ux, uy = (x1 - x0) / L, (y1 - y0) / L
            n = max(1, int(L // SAMPLE_M))
            out += [(x0 + (x1 - x0) * i / n, y0 + (y1 - y0) * i / n, ux, uy) for i in range(0 if j == 0 else 1, n + 1)]
    return out


class Grid:
    """Segments of lines in a bucket grid, for the nearest point on any of them."""

    def __init__(self, lines: list[list[tuple[float, float]]], cell: float = 20.0):
        self.cell = cell
        self.b: dict[tuple[int, int], list[tuple[float, float, float, float]]] = {}
        for ln in lines:
            for (x0, y0), (x1, y1) in zip(ln, ln[1:]):
                seg = (x0, y0, x1, y1)
                for i in range(math.floor(min(x0, x1) / cell), math.floor(max(x0, x1) / cell) + 1):
                    for j in range(math.floor(min(y0, y1) / cell), math.floor(max(y0, y1) / cell) + 1):
                        self.b.setdefault((i, j), []).append(seg)

    def nearest(self, x: float, y: float, gate: float, ux: float = 0.0, uy: float = 0.0) -> tuple[float, float, float] | None:
        """(qx, qy, distance) of the nearest segment point within gate, or None. With a direction (ux, uy), only
        segments within MAX_TURN of it count (a road is not matched to an alley that crosses it)."""
        best = None
        r = math.ceil(gate / self.cell)
        ci, cj = math.floor(x / self.cell), math.floor(y / self.cell)
        for i in range(ci - r, ci + r + 1):
            for j in range(cj - r, cj + r + 1):
                for x0, y0, x1, y1 in self.b.get((i, j), ()):
                    dx, dy = x1 - x0, y1 - y0
                    L = dx * dx + dy * dy
                    if (ux or uy) and L > 0 and abs(dx * ux + dy * uy) < COS_TURN * math.sqrt(L):
                        continue
                    t = 0.0 if L == 0 else max(0.0, min(1.0, ((x - x0) * dx + (y - y0) * dy) / L))
                    qx, qy = x0 + t * dx, y0 + t * dy
                    d = math.hypot(x - qx, y - qy)
                    if d <= gate and (best is None or d < best[2]):
                        best = (qx, qy, d)
        return best


def _umeyama(src: list[tuple[float, float]], dst: list[tuple[float, float]]) -> Sim:
    """Least-squares similarity with dst ~ s R src + t (2-D closed form)."""
    n = len(src)
    mx = sum(p[0] for p in src) / n
    my = sum(p[1] for p in src) / n
    nx = sum(p[0] for p in dst) / n
    ny = sum(p[1] for p in dst) / n
    a = b = var = 0.0
    for (x, y), (u, v) in zip(src, dst):
        x, y, u, v = x - mx, y - my, u - nx, v - ny
        a += x * u + y * v
        b += x * v - y * u
        var += x * x + y * y
    theta = math.atan2(b, a)
    s = math.hypot(a, b) / var if var > 0 else 1.0
    c, sn = s * math.cos(theta), s * math.sin(theta)
    return Sim(s, theta, nx - (c * mx - sn * my), ny - (sn * mx + c * my))


@dataclass
class Fit:
    sim: Sim
    ok: bool
    inliers: int
    share: float
    rms: float


# tried around the guess when the last fit is not to hand: Google's turn lags the GPS course, and the scale read
# from the banner distance can be 10-20 % off
START_TURNS = (0.0, -5.0, 5.0, -10.0, 10.0)
START_SCALES = (1.0, 0.88, 1.13)
MIN_S, MAX_S = 0.5, 2.0  # Google's zoom estimate can be far off when it zooms out for a far turn
GOOD_SHARE = 0.9


def fit_best(samples, grid: Grid, start: Sim, turns=START_TURNS, scales=START_SCALES) -> Fit:
    """fit() from the guess turned and scaled about the rider; the one that lays most of Google on OSM (stops at
    the first that lays GOOD_SHARE of it)."""
    best = None
    for ds in scales:
        for dt in turns:
            f = fit(samples, grid, _turned(start, math.radians(dt), ds))
            if best is None or (f.inliers, -f.rms) > (best.inliers, -best.rms):
                best = f
            if f.ok and f.share >= GOOD_SHARE:
                return best
    return best


def _turned(m: Sim, dt: float, ds: float = 1.0) -> Sim:
    """m, then a turn by dt and a scale by ds about the screen origin (the rider)."""
    c, sn = ds * math.cos(dt), ds * math.sin(dt)
    return Sim(m.s * ds, m.theta + dt, c * m.tx - sn * m.ty, sn * m.tx + c * m.ty)


def fit(samples: list[tuple[float, float, float, float]], grid: Grid, start: Sim) -> Fit:
    """ICP: Google's points (screen metres) against the OSM segments (anchor frame), from start (anchor -> screen)."""
    if len(samples) < MIN_INLIERS:
        return Fit(start, False, 0, 0.0, 0.0)
    # move Google's points into the anchor frame with the inverse, match, then fit anchor -> screen
    cur = start
    for gate in FIT_GATES:
        inv = _inverse(cur)
        src, dst = [], []
        for p in samples:
            a, d = inv.apply(p[0], p[1]), _turn(inv, p[2], p[3])
            q = grid.nearest(a[0], a[1], gate / cur.s, *d)
            if q:
                src.append((q[0], q[1]))
                dst.append((p[0], p[1]))
        if len(src) < MIN_INLIERS:
            return Fit(cur, False, len(src), len(src) / len(samples), 0.0)
        cur = _umeyama(src, dst)
    inv = _inverse(cur)
    ds = []
    for p in samples:
        a, d = inv.apply(p[0], p[1]), _turn(inv, p[2], p[3])
        q = grid.nearest(a[0], a[1], INLIER_M / cur.s, *d)
        if q:
            ds.append(q[2] * cur.s)
    share = len(ds) / len(samples)
    rms = math.sqrt(sum(d * d for d in ds) / len(ds)) if ds else 0.0
    ok = len(ds) >= MIN_INLIERS and share >= MIN_INLIER_SHARE and MIN_S <= cur.s <= MAX_S
    return Fit(cur, ok, len(ds), share, rms)


def _turn(m: Sim, ux: float, uy: float) -> tuple[float, float]:
    c, sn = math.cos(m.theta), math.sin(m.theta)
    return c * ux - sn * uy, sn * ux + c * uy


def _inverse(m: Sim) -> Sim:
    c, sn = math.cos(-m.theta) / m.s, math.sin(-m.theta) / m.s
    return Sim(1 / m.s, -m.theta, -(c * m.tx - sn * m.ty), -(sn * m.tx + c * m.ty))


def view(m: Sim, align_ang: float) -> tuple[int, int, int, int]:
    """Anchor -> view (contract metres) for the watch: (a, b, ux, uy) with
    vx = (a*x - b*y) / 4096 + ux, vy = (b*x + a*y) / 4096 + uy. align_ang = gscreen._frame's turn."""
    th = m.theta + align_ang
    a, b = m.s * math.cos(th), m.s * math.sin(th)
    ca, sa = math.cos(align_ang), math.sin(align_ang)
    ux, uy = ca * m.tx - sa * m.ty, sa * m.tx + ca * m.ty
    clamp = lambda v: max(-32767, min(32767, round(v)))  # noqa: E731
    return clamp(a * 4096), clamp(b * 4096), clamp(ux), clamp(uy)


def extras(scr: g.Screen, width_px: int, m_per_px: float, grid: Grid, m: Sim) -> list[list[tuple[int, int]]]:
    """Google's grey roads where OSM has none (pixel polylines, cut where they run along an OSM road)."""
    if not scr.puck:
        return []
    k = m_per_px * g.REF_W / width_px
    px, py = scr.puck
    inv = _inverse(m)
    out = []
    for ln in scr.roads_px:
        cur: list[tuple[int, int]] = []
        for x, y in _dense(ln, SAMPLE_M / k):
            a = inv.apply((x - px) * k, (py - y) * k)
            if grid.nearest(a[0], a[1], EXTRA_M / m.s) is None:
                cur.append((round(x), round(y)))
                continue
            if len(cur) >= 2:
                out.append(cur)
            cur = []
        if len(cur) >= 2:
            out.append(cur)
    return [_dp(c, 2.0) for c in out]


def _dense(ln, step):
    out = [ln[0]]
    for (x0, y0), (x1, y1) in zip(ln, ln[1:]):
        n = max(1, int(math.hypot(x1 - x0, y1 - y0) // max(1.0, step)))
        out += [(x0 + (x1 - x0) * i / n, y0 + (y1 - y0) * i / n) for i in range(1, n + 1)]
    return out


def align_angle(scr: g.Screen, width_px: int, m_per_px: float) -> float:
    """The turn gscreen._frame gives the picture (0 without a route)."""
    k = m_per_px * g.REF_W / width_px
    px, py = scr.puck
    if not scr.route_px:
        return 0.0
    pts = [((x - px) * k, (py - y) * k) for x, y in scr.route_px]
    ref = next((p for p in pts if math.hypot(*p) >= 40), pts[-1])
    return math.atan2(ref[0], ref[1])


@dataclass
class Layer:
    """The phone's OSM state for one trip."""
    ways: list = field(default_factory=list)            # (lat, lon) polylines of the last download
    fetched_at: tuple[float, float] | None = None
    anchor: tuple[float, float] | None = None          # lat, lon
    anchor_id: int = 0
    base: list = field(default_factory=list)            # anchor-frame lines on the watch
    grid: Grid | None = None
    last: Sim | None = None

    def needs_fetch(self, lat: float, lon: float) -> bool:
        if self.fetched_at is None:
            return True
        x, y = enu(lat, lon, *self.fetched_at)
        return math.hypot(x, y) > REFETCH_M

    def set_ways(self, ways, lat: float, lon: float):
        self.ways, self.fetched_at = ways, (lat, lon)
        self.anchor = None

    def reanchor(self, lat: float, lon: float) -> bool:
        """True when the watch needs a new base."""
        if not self.ways:
            return False
        if self.anchor is not None and math.hypot(*enu(lat, lon, *self.anchor)) <= REANCHOR_M:
            return False
        self.anchor = (lat, lon)
        self.anchor_id = self.anchor_id % 255 + 1
        self.base = base_lines(self.ways, lat, lon)
        self.grid = Grid([[(float(x), float(y)) for x, y in ln] for ln in self.base])
        self.last = None
        return True
