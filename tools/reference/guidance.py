"""Provider-agnostic guidance engine (reference implementation, ported to Swift for the iPhone app).

Input: a Route (steps with geometry and text, from any provider: Apple MapKit now, Google-screen reader later)
and GPS fixes. Output: data contract v0 messages for the watch (navcontract.Encoder). The engine owns
everything a provider does not give: progress along the route, distance to the next manoeuvre, manoeuvre
kind from geometry, off-route detection (-> reroute request), wrist alerts and the heading-up mini map.
"""
from __future__ import annotations
from dataclasses import dataclass, field
import math
import re

from navcontract import Alerter, Encoder

R_EARTH = 6371008.8


@dataclass
class Step:
    points: list[tuple[float, float]]  # (lat, lon) of this step's geometry, in travel order
    instruction: str = ""
    road: str = ""


@dataclass
class Route:
    steps: list[Step]
    source: str = "unknown"
    transport: str = "automobile"


@dataclass
class Fix:
    lat: float
    lon: float
    accuracy_m: float = 10.0
    speed_mps: float | None = None
    t: float = 0.0


@dataclass
class Maneuver:
    s: float          # metres from route start where it happens
    kind: str         # navcontract.KINDS key
    road: str
    exit_no: int = 0


SOURCE_IDS = {"unknown": 0, "apple_mapkit": 1, "google_screen": 2, "google_navsdk": 3, "replay": 9}


class Projection:
    """Local equirectangular metres around an origin; fine for city-scale trips."""
    def __init__(self, lat0: float, lon0: float):
        self.lat0, self.lon0 = lat0, lon0
        self.kx = math.cos(math.radians(lat0)) * math.pi / 180 * R_EARTH
        self.ky = math.pi / 180 * R_EARTH

    def xy(self, lat: float, lon: float) -> tuple[float, float]:
        return ((lon - self.lon0) * self.kx, (lat - self.lat0) * self.ky)

    def latlon(self, x: float, y: float) -> tuple[float, float]:
        return (self.lat0 + y / self.ky, self.lon0 + x / self.kx)


def heading(a, b) -> float:
    """Degrees clockwise from north, from point a to b (metres)."""
    return math.degrees(math.atan2(b[0] - a[0], b[1] - a[1])) % 360


def turn_angle(h_in: float, h_out: float) -> float:
    """Signed change of heading in (-180, 180]; positive = to the right."""
    d = (h_out - h_in + 180) % 360 - 180
    return 180.0 if d == -180 else d


def classify(angle: float) -> str:
    a = abs(angle)
    side = "right" if angle > 0 else "left"
    if a < 20:
        return "straight"
    if a < 45:
        return "keep_" + side
    if a < 135:
        return side
    if a < 170:
        return "sharp_" + side
    return "uturn"


_ROUNDABOUT = re.compile(r"roundabout|vòng xuyến|bùng binh|vòng xoay|giao lộ vòng", re.I)
_EXIT = re.compile(r"(\d+)\s*(?:st|nd|rd|th)?\s*exit|lối ra (?:thứ )?(\d+)|(\d+)(?:st|nd|rd|th) exit", re.I)
_ONTO = re.compile(r"\b(?:onto|on to|on|toward|towards|vào|sang|theo|lên|trên)\s+(?:đường\s+)?(.+)$", re.I)
_NOT_ROAD = re.compile(r"^(?:lối ra|the \d|\d|exit|hướng)", re.I)


def road_from(instruction: str) -> str:
    """Street name in a MapKit instruction ("Rẽ phải vào Nguyễn Huệ" -> "Nguyễn Huệ"); "" when there is none."""
    m = _ONTO.search(instruction.strip().rstrip("."))
    road = m.group(1).strip() if m else ""
    return "" if _NOT_ROAD.match(road) else road


def text_kind(instruction: str) -> tuple[str | None, int]:
    if _ROUNDABOUT.search(instruction):
        m = _EXIT.search(instruction)
        n = next((int(g) for g in (m.groups() if m else ()) if g), 0)
        return "roundabout", n
    return None, 0


class Polyline:
    def __init__(self, pts: list[tuple[float, float]]):
        clean = [pts[0]]
        for p in pts[1:]:
            if math.dist(p, clean[-1]) > 0.5:
                clean.append(p)
        self.p = clean
        self.s = [0.0]
        for a, b in zip(clean, clean[1:]):
            self.s.append(self.s[-1] + math.dist(a, b))
        self.length = self.s[-1]

    def at(self, s: float) -> tuple[float, float]:
        s = max(0.0, min(self.length, s))
        i = self._seg(s)
        a, b = self.p[i], self.p[i + 1]
        t = (s - self.s[i]) / max(1e-9, self.s[i + 1] - self.s[i])
        return (a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t)

    def _seg(self, s: float) -> int:
        lo, hi = 0, len(self.p) - 2
        while lo < hi:
            mid = (lo + hi + 1) // 2
            if self.s[mid] <= s:
                lo = mid
            else:
                hi = mid - 1
        return lo

    def heading_at(self, s: float, span: float = 15.0) -> float:
        return heading(self.at(s - span), self.at(s + span)) if self.length > 0 else 0.0

    def project(self, q, s_from: float, s_to: float) -> tuple[float, float]:
        """Nearest point to q on the part [s_from, s_to]: (s, distance)."""
        best = (s_from, float("inf"))
        i0, i1 = self._seg(max(0.0, s_from)), self._seg(min(self.length, s_to))
        for i in range(i0, i1 + 1):
            a, b = self.p[i], self.p[i + 1]
            ab = (b[0] - a[0], b[1] - a[1])
            L2 = ab[0] ** 2 + ab[1] ** 2
            t = 0.0 if L2 == 0 else max(0.0, min(1.0, ((q[0] - a[0]) * ab[0] + (q[1] - a[1]) * ab[1]) / L2))
            c = (a[0] + ab[0] * t, a[1] + ab[1] * t)
            d = math.dist(q, c)
            if d < best[1]:
                best = (self.s[i] + math.sqrt(L2) * t, d)
        return best


def build(route: Route, proj: Projection | None = None):
    """Route -> (projection, polyline, manoeuvres). A manoeuvre sits where each step after the first starts."""
    pts_ll = [p for st in route.steps for p in st.points]
    if len(pts_ll) < 2:
        raise ValueError("route has no geometry")
    proj = proj or Projection(*pts_ll[0])
    line_pts, starts = [], []
    for st in route.steps:
        xy = [proj.xy(*p) for p in st.points]
        if not xy:
            continue
        if line_pts and math.dist(line_pts[-1], xy[0]) < 0.5:
            starts.append((len(line_pts) - 1, st))  # the step starts on the previous step's last point
            xy = xy[1:]
        else:
            starts.append((len(line_pts), st))
        line_pts.extend(xy)
    line = Polyline(line_pts)
    raw_s = [0.0]
    for a, b in zip(line_pts, line_pts[1:]):
        raw_s.append(raw_s[-1] + math.dist(a, b))
    mans = []
    for k, (idx, st) in enumerate(starts):
        if k == 0:
            continue
        s = raw_s[min(idx, len(raw_s) - 1)]
        kind, exit_no = text_kind(st.instruction)
        if kind is None:
            h_in = heading(line.at(s - 20), line.at(s))
            h_out = heading(line.at(s), line.at(s + 20))
            kind = classify(turn_angle(h_in, h_out))
        mans.append(Maneuver(s, kind, st.road or road_from(st.instruction), exit_no))
    mans = [m for m in mans if 1.0 < m.s < line.length - 1.0]
    last_road = mans[-1].road if mans else (route.steps[-1].road or road_from(route.steps[-1].instruction))
    mans.append(Maneuver(line.length, "arrive", last_road))
    return proj, line, mans


class Guidance:
    OFF_ROUTE_M = 35.0
    OFF_ROUTE_FIXES = 3
    ARRIVE_M = 20.0
    MAP_AHEAD_M = 400.0
    MAP_BEHIND_M = 40.0
    MAP_SCALE_M = 300
    MAP_EVERY = 3            # fixes between mini-map refreshes
    STATUS_EVERY = 5
    DEFAULT_SPEED = 8.0      # m/s (~29 km/h) for ETA when GPS gives no speed

    def __init__(self, route: Route, encoder: Encoder | None = None, pre_m: int = 200, now_m: int = 30):
        self.enc = encoder or Encoder()
        self.alerter = Alerter(pre_m, now_m)
        self.needs_reroute = False
        self.state = "enroute"
        self.n = 0
        self.set_route(route)

    def set_route(self, route: Route) -> None:
        self.route = route
        self.proj, self.line, self.mans = build(route)
        self.s = 0.0
        self.off_count = 0
        self.step_index = 0
        self.needs_reroute = False
        self.force_map = True
        if self.state == "rerouting":
            self.state = "enroute"

    def _next(self) -> tuple[int, Maneuver]:
        for i, m in enumerate(self.mans):
            if m.s > self.s + 3:
                return i, m
        return len(self.mans) - 1, self.mans[-1]

    def map_points(self) -> list[tuple[int, int]]:
        h = math.radians(self.line.heading_at(self.s))
        me = self.line.at(self.s)
        start, end = max(0.0, self.s - self.MAP_BEHIND_M), min(self.line.length, self.s + self.MAP_AHEAD_M)
        # route vertices in range plus evenly spaced samples, at most 30 points (one MAP_SEG message)
        ss = sorted({start, end, *[x for x in self.line.s if start < x < end]})
        while len(ss) > 30:
            half = ss[::2]
            if half[-1] != end:
                half.append(end)  # keep the far end of the line
            ss = half
        pts = []
        for s in ss:
            p = self.line.at(s)
            dx, dy = p[0] - me[0], p[1] - me[1]
            pts.append((round(dx * math.cos(h) - dy * math.sin(h)), round(dx * math.sin(h) + dy * math.cos(h))))
        return pts

    def update(self, fix: Fix) -> list[bytes]:
        self.n += 1
        out: list[bytes] = []
        q = self.proj.xy(fix.lat, fix.lon)
        s, d = self.line.project(q, max(0.0, self.s - 30), min(self.line.length, self.s + 300))
        limit = max(self.OFF_ROUTE_M, 2 * fix.accuracy_m)
        if d > limit:
            self.off_count += 1
        else:
            self.off_count = 0
            self.s = max(self.s, s) if s >= self.s - 10 else s  # no backward jitter
        prev_state = self.state
        if self.off_count >= self.OFF_ROUTE_FIXES and self.state != "rerouting":
            self.state, self.needs_reroute = "rerouting", True
            out.append(self.enc.alert("reroute"))
        if self.state != "rerouting":
            idx, m = self._next()
            dist = max(0, round(m.s - self.s))
            if m.kind == "arrive" and dist <= self.ARRIVE_M:
                if self.state != "arrived":
                    self.state = "arrived"
                    out.append(self.enc.maneuver("arrive", 0, m.road, new_step=True))
                    out.append(self.enc.alert("arrive"))
            else:
                new = idx != self.step_index
                self.step_index = idx
                out.append(self.enc.maneuver(m.kind, dist, m.road, m.exit_no, new_step=new))
                if m.kind != "arrive":
                    a = self.alerter.update(idx, dist)
                    if a:
                        out.append(self.enc.alert(a))
                if self.force_map or self.n % self.MAP_EVERY == 0:
                    out.extend(self.enc.map_segments(self.map_points(), self.MAP_SCALE_M))
                    self.force_map = False
        if self.state != prev_state or self.n % self.STATUS_EVERY == 1:
            remain = max(0, round(self.line.length - self.s))
            speed = fix.speed_mps if fix.speed_mps and fix.speed_mps > 1 else self.DEFAULT_SPEED
            out.append(self.enc.status(self.state, round(remain / speed / 60), remain, SOURCE_IDS.get(self.route.source, 0)))
        return out


def route_from_mapkit(obj: dict) -> Route:
    """The JSON the iPhone app writes for an MKRoute: {"transportType", "steps": [{"instructions", "distance",
    "polyline": [[lat, lon], ...]}]}. MapKit's first step is the start (empty text, ~0 m): kept as geometry only."""
    steps = []
    for st in obj["steps"]:
        pts = [(float(a), float(b)) for a, b in st["polyline"]]
        if pts:
            steps.append(Step(pts, st.get("instructions", "") or "", st.get("road", "") or ""))
    if not steps:
        raise ValueError("MapKit route without steps")
    return Route(steps, "apple_mapkit", obj.get("transportType", "automobile"))
