"""Vector map 1.0: the watch draws the roads itself (reference for NavCore Vector.swift, contract v0.5).

The phone keeps a trip frame (metres east/north of the first position, the "origin") and cuts the downloaded
OpenStreetMap roads into 1024 m square tiles. Each tile goes to the watch once, into a slot the phone picks (the
watch says how many slots it has and what each holds: TILES_HELD). After that the phone sends only where the rider
is and which way they ride (POSE, about once a second) and the route ahead (ROUTE). The watch moves the rider on by
speed between poses and draws the stored roads around them, heading-up. Google (or Apple) still gives the turn,
the metres and the street name; only the map's geometry comes from here.

Tile records (packed, little endian): cls u8 (0 major, 1 street, 2 alley), n u8, x0 i16, y0 i16 (metres from the
tile's south-west corner), then n - 1 steps dx i8, dy i8 (metres). A line crossing a tile's edge is cut exactly
at it, so neighbouring tiles join. Same order of work and rounding (floor(v + 0.5)) as the Swift twin.
"""
from __future__ import annotations

import math

import osm

TILE_M = 1024
TILE_BYTES = 8192          # one watch slot
REC_MAX = 115              # 128 - 4 header - 9 tile header
REC_POINTS = (REC_MAX - 6) // 2 + 1   # 55
SIMPLIFY_M = 1.0         # 1 m: the watch zooms in to 60 m across 200 px (4 px a metre)
KEEP_M = 5000.0            # downloaded roads farther than this from the newest download are forgotten
LEAD_M = 300.0             # tiles are chosen around the point this far ahead of a moving rider
ROUTE_MAX = 108            # watch buffer: 4 messages of 27 points
ROUTE_PER_MSG = 27         # (128 - 4 header - 13 route header) / 4
ROUTE_AHEAD_M = 900.0      # route drawn at most this far ahead
DEFAULT_SLOTS = 4
PENDING_S = 15.0           # a tile with no TILES_HELD after it is sent again after this long

MAJOR = ("motorway", "trunk", "primary", "secondary", "motorway_link", "trunk_link", "primary_link", "secondary_link")
STREET = ("tertiary", "tertiary_link", "unclassified", "residential", "living_street", "road")


def rnd(v: float) -> int:
    return int(math.floor(v + 0.5))


def classify(highway: str | None) -> int:
    if highway in MAJOR:
        return 0
    if highway in STREET:
        return 1
    return 2


def parse_overpass_classed(js: dict) -> list[tuple[int, list[tuple[float, float]]]]:
    out = []
    for el in js.get("elements", []):
        pts = [(p["lat"], p["lon"]) for p in (el.get("geometry") or []) if p]
        if el.get("type") == "way" and len(pts) >= 2:
            out.append((classify((el.get("tags") or {}).get("highway")), pts))
    return out


TRACED_MIN_M = 40.0        # roads traced from a map picture (Apple fallback): shorter pieces are tracer spurs
TRACED_TOL_M = 6.0         # and their zigzag (20 m tracing cells) is straightened this much


def clean_traced(ways: list[list[tuple[float, float]]], min_m: float = TRACED_MIN_M,
                 tol_m: float = TRACED_TOL_M) -> list[list[tuple[float, float]]]:
    """Roads traced from a map picture: short stubs dropped, zigzags straightened (points kept are original ones)."""
    out = []
    for w in ways:
        if len(w) < 2:
            continue
        xy = [osm.enu(a, b, w[0][0], w[0][1]) for a, b in w]
        if sum(math.hypot(x1 - x0, y1 - y0) for (x0, y0), (x1, y1) in zip(xy, xy[1:])) < min_m:
            continue
        kept, i = [], 0
        for p in osm._dp(xy, tol_m):
            while xy[i] != p:
                i += 1
            kept.append(w[i])
        out.append(kept)
    return out


FAST_KMH = 60.0            # above this the auto zoom may open out to 500 m


def auto_scale(dist: int | None, speed_kmh: float | None = None) -> int:
    """Vector map auto zoom (metres across 200 px): close in at the turn, where crossings are dense.
    Master (2026-12-21): 300 m at most, 500 m only above 60 km/h."""
    if speed_kmh is not None and speed_kmh > FAST_KMH and (dist is None or dist >= 150):
        return 500
    if dist is None:
        return 300
    # Master (2026-12-21): 300 m at most, 60 m at the turn
    return 60 if dist < 50 else 100 if dist < 100 else 200 if dist < 150 else 300


ROUTE_MATCH_M = 12.0       # Google's route (read off the screen) this close to the OSM route: draw the OSM one
ROUTE_CHECK_M = 150.0      # over this much of the way ahead


def _seg_dist(p, a, b) -> float:
    dx, dy = b[0] - a[0], b[1] - a[1]
    n = dx * dx + dy * dy
    t = 0.0 if n == 0 else max(0.0, min(1.0, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / n))
    return math.hypot(p[0] - a[0] - t * dx, p[1] - a[1] - t * dy)


def _samples(line, step: float, upto: float):
    out = [line[0]]
    done = 0.0
    for a, b in zip(line, line[1:]):
        L = math.hypot(b[0] - a[0], b[1] - a[1])
        k = 1
        while done + k * step <= done + L and len(out) * step <= upto:
            t = k * step / L
            out.append((a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])))
            k += 1
        done += L
        if done >= upto:
            break
    return out


TURN_MIN_DEG = 50.0        # a bend of the route this sharp is a turn


def first_turn(line, step: float = 10.0) -> int:
    """The side of the route's first turn: +1 right, -1 left, 0 none (metres, y ahead/north, x right/east)."""
    pts = _resample(line, step)
    for i in range(2, len(pts) - 2):
        a, b, c = pts[i - 2], pts[i], pts[i + 2]
        u = (b[0] - a[0], b[1] - a[1])
        v = (c[0] - b[0], c[1] - b[1])
        if math.hypot(*u) < 1 or math.hypot(*v) < 1:
            continue
        ang = math.degrees(math.atan2(u[0] * v[1] - u[1] * v[0], u[0] * v[0] + u[1] * v[1]))
        if abs(ang) >= TURN_MIN_DEG:
            return 1 if ang < 0 else -1
    return 0


def choose_route(osm_route, google_route, match_m: float = ROUTE_MATCH_M, check_m: float = ROUTE_CHECK_M,
                 turn: int = 0):
    """The route to draw (trip-frame metres) and whether it is Google's: the OSM route ahead follows the roads
    exactly, but where Google leads along a road OSM lacks (or the OSM guess went another way), Google's own line,
    read off the screen, is drawn instead (Master, 2026-12-21).

    turn: the side Google says the next turn goes (+1 right, -1 left; the banner's arrow, or the "Sau đó" chip
    while the banner says straight on), 0 unknown. A route turning the other way, or not at all, contradicts
    Google (Master, 2026-12-21: "Sau đó rẽ phải" means the route turns right somewhere): the other one is drawn when
    it agrees."""
    if len(google_route) < 2:
        return osm_route, False
    if len(osm_route) < 2:
        return google_route, True
    if turn:
        osm_ok, google_ok = first_turn(osm_route) == turn, first_turn(google_route) == turn
        if osm_ok != google_ok:
            return (google_route, True) if google_ok else (osm_route, False)
    d = [min(_seg_dist(p, a, b) for a, b in zip(osm_route, osm_route[1:]))
         for p in _samples(google_route, 10.0, check_m)]
    if max(d) > 2 * match_m or sum(d) / len(d) > match_m:
        return google_route, True
    return osm_route, False


FUSE_STEP_M = 10.0         # Google's route is looked at every 10 m
FUSE_SNAP_M = 10.0         # a point this close to a map road running the same way lies on that road
FUSE_HEAD_TOL = 35.0       # degrees between Google's line and that road


def _resample(line, step: float):
    """Points every step metres along the line (its first and last point kept)."""
    if len(line) < 2:
        return list(line)
    out = [line[0]]
    left = step
    for a, b in zip(line, line[1:]):
        L = math.hypot(b[0] - a[0], b[1] - a[1])
        pos = 0.0
        while L - pos >= left:
            pos += left
            t = pos / L
            out.append((a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])))
            left = step
        left -= L - pos
    if math.hypot(out[-1][0] - line[-1][0], out[-1][1] - line[-1][1]) > 0.5:
        out.append(line[-1])
    return out


def _nearest_on(p, a, b):
    dx, dy = b[0] - a[0], b[1] - a[1]
    n = dx * dx + dy * dy
    t = 0.0 if n == 0 else max(0.0, min(1.0, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / n))
    return (a[0] + t * dx, a[1] + t * dy)


def fuse_route(google, roads, snap_m: float = FUSE_SNAP_M, head_tol: float = FUSE_HEAD_TOL,
               step: float = FUSE_STEP_M):
    """Google's route line put onto the map (Master, 2026-12-21): where it runs along a map road it is moved onto
    that road; where the map has no road (an alley only Google knows) it keeps its place relative to the anchors
    around it, i.e. is moved as much as the parts before and after it were (shares by distance along the line).
    Returns (line, share of points on map roads); all in the same metres frame."""
    pts = _resample(google, step)
    if len(pts) < 2:
        return list(google), 0.0
    xs = [p[0] for p in pts]
    ys = [p[1] for p in pts]
    reach = 4 * snap_m   # roads this far out may still be reached with the anchors' moves
    x0, x1, y0, y1 = min(xs) - reach, max(xs) + reach, min(ys) - reach, max(ys) + reach
    segs = []
    for ln in roads:
        for a, b in zip(ln, ln[1:]):
            if max(a[0], b[0]) < x0 or min(a[0], b[0]) > x1 or max(a[1], b[1]) < y0 or min(a[1], b[1]) > y1:
                continue
            L = math.hypot(b[0] - a[0], b[1] - a[1])
            if L > 0:
                segs.append((a, b, (b[0] - a[0]) / L, (b[1] - a[1]) / L))
    cos_tol = math.cos(math.radians(head_tol))
    corr = []
    last = (0.0, 0.0)   # the newest anchor's move: Google's error grows slowly along the line, so it is carried
    for i, p in enumerate(pts):
        q0, q1 = pts[max(0, i - 1)], pts[min(len(pts) - 1, i + 1)]
        L = math.hypot(q1[0] - q0[0], q1[1] - q0[1])
        ux, uy = ((q1[0] - q0[0]) / L, (q1[1] - q0[1]) / L) if L > 0 else (0.0, 0.0)
        # looked for from where Google draws it and from there moved as the newest anchor was
        probes = [p] if last == (0.0, 0.0) else [p, (p[0] + last[0], p[1] + last[1])]
        best, best_d = None, snap_m
        for a, b, sx, sy in segs:
            if abs(ux * sx + uy * sy) < cos_tol:
                continue
            L = math.hypot(b[0] - a[0], b[1] - a[1])
            for e in probes:
                # only beside the piece (2 m past its ends): a road's dead end is no anchor for what goes on past it
                t = ((e[0] - a[0]) * sx + (e[1] - a[1]) * sy)
                if t < -2.0 or t > L + 2.0:
                    continue
                q = _nearest_on(e, a, b)
                d = math.hypot(q[0] - e[0], q[1] - e[1])
                if d < best_d or (d == best_d and best is None):
                    best, best_d = q, d
        if best is None:
            corr.append(None)
        else:
            last = (best[0] - p[0], best[1] - p[1])
            corr.append(last)
    on = [i for i, c in enumerate(corr) if c is not None]
    out = []
    for i, p in enumerate(pts):
        c = corr[i]
        if c is None:
            before = [j for j in on if j < i]
            after = [j for j in on if j > i]
            if before and after:
                j, k = before[-1], after[0]
                f = (i - j) / (k - j)
                c = (corr[j][0] + f * (corr[k][0] - corr[j][0]), corr[j][1] + f * (corr[k][1] - corr[j][1]))
            elif before:
                c = corr[before[-1]]
            elif after:
                c = corr[after[0]]
            else:
                c = (0.0, 0.0)
        q = (round(p[0] + c[0], 3), round(p[1] + c[1], 3))
        if not out or q != out[-1]:
            out.append(q)
    return out, len(on) / len(pts)


SCALE_STEPS = tuple(round(0.15 * 1.2 ** i, 4) for i in range(13))   # Google's metres a pixel tried
SCALE_MIN_SHARE = 0.7      # the best zoom must lay this much of Google's line on map roads
SCALE_MIN_M = 60.0         # Google's line must be this long to tell


def _length(line) -> float:
    return sum(math.hypot(b[0] - a[0], b[1] - a[1]) for a, b in zip(line, line[1:]))


def fit_scale(line_at, roads, steps=SCALE_STEPS):
    """Google's zoom read off the map itself (OSM as the anchor): line_at(k) is Google's route in metres at k metres
    a pixel; the middle of the k that lay it best on the map roads, or None (none lays it well, or every k does)."""
    shares = []
    for k in steps:
        line = line_at(k)
        if len(line) < 2 or _length(line) < SCALE_MIN_M:
            shares.append(0.0)
            continue
        shares.append(fuse_route(line, roads)[1])
    best = max(shares, default=0.0)
    if best < SCALE_MIN_SHARE:
        return None
    good = [k for k, sh in zip(steps, shares) if sh >= best - 0.05]
    if len(good) == len(steps):
        return None
    return good[len(good) // 2]


SNAP_ROUTE_M = 20.0        # the rider within this of the route drawn: put on it
SNAP_ROAD_M = 15.0         # else within this of a road going the rider's way: put on that road
SNAP_HEAD_TOL = 40.0       # degrees between the rider's course and the road
SNAP_HEAD_KEEP = 25.0      # within this, the road's own bearing is the heading (steadier than GPS course)


def _bearing(a, b) -> float:
    return math.degrees(math.atan2(b[0] - a[0], b[1] - a[1])) % 360


def _hdiff(a: float, b: float) -> float:
    return abs((a - b + 540) % 360 - 180)


def snap_pose(x: float, y: float, course: float | None, moving: bool, lines, route=()):
    """The rider put on the road the map shows (map matching, on the phone): GPS is often 5-30 m off, which put the
    watch's arrow beside the road and the route line away from it. Route first, then roads going the same way;
    standing (no trusted course), only the nearest within the distance. Returns (x, y, course)."""
    def best_on(lines_, limit, need_dir):
        best = None
        for pts in lines_:
            for a, b in zip(pts, pts[1:]):
                dx, dy = b[0] - a[0], b[1] - a[1]
                L2 = dx * dx + dy * dy
                if L2 < 1e-6:
                    continue
                t = max(0.0, min(1.0, ((x - a[0]) * dx + (y - a[1]) * dy) / L2))
                q = (a[0] + t * dx, a[1] + t * dy)
                d = math.hypot(x - q[0], y - q[1])
                if d > limit or (best is not None and d >= best[0]):
                    continue
                brg = _bearing(a, b)
                if need_dir and course is not None:
                    diff = min(_hdiff(brg, course), _hdiff((brg + 180) % 360, course))
                    if diff > SNAP_HEAD_TOL:
                        continue
                    if _hdiff(brg, course) > 90:
                        brg = (brg + 180) % 360
                best = (d, q, brg)
        return best

    use_dir = moving and course is not None
    hit = best_on([list(route)], SNAP_ROUTE_M, use_dir) if len(route) >= 2 else None
    if hit is None:
        hit = best_on([pts for _, pts in lines], SNAP_ROAD_M, use_dir)
    if hit is None:
        return x, y, course
    _, q, brg = hit
    if use_dir and _hdiff(brg, course) <= SNAP_HEAD_KEEP:
        course = brg
    return round(q[0], 3), round(q[1], 3), (None if course is None else round(course, 3))


def fnv8(data: bytes) -> int:
    """A tile's version: FNV-1a 32 of its bytes folded to 1..255 (0 = empty slot)."""
    h = 0x811C9DC5
    for b in data:
        h = ((h ^ b) * 0x01000193) & 0xFFFFFFFF
    v = (h ^ (h >> 8) ^ (h >> 16) ^ (h >> 24)) & 0xFF
    return v or 1


def _clip(a, b, x0, y0, x1, y1):
    """Liang-Barsky: the part of segment a-b inside the box, or None."""
    dx, dy = b[0] - a[0], b[1] - a[1]
    t0, t1 = 0.0, 1.0
    for p, q in ((-dx, a[0] - x0), (dx, x1 - a[0]), (-dy, a[1] - y0), (dy, y1 - a[1])):
        if p == 0:
            if q < 0:
                return None
            continue
        r = q / p
        if p < 0:
            if r > t1:
                return None
            if r > t0:
                t0 = r
        else:
            if r < t0:
                return None
            if r < t1:
                t1 = r
    return (a[0] + t0 * dx, a[1] + t0 * dy), (a[0] + t1 * dx, a[1] + t1 * dy), t0 > 0, t1 < 1


def tile_of(x: float, y: float) -> tuple[int, int]:
    return math.floor(x / TILE_M), math.floor(y / TILE_M)


def tile_pieces(lines, tx: int, ty: int):
    """(cls, local integer points) of every line inside tile (tx, ty), lines cut at the edges."""
    x0, y0 = tx * TILE_M, ty * TILE_M
    x1, y1 = x0 + TILE_M, y0 + TILE_M
    out = []
    for cls, pts in lines:
        cur: list[tuple[float, float]] = []
        for a, b in zip(pts, pts[1:]):
            c = _clip(a, b, x0, y0, x1, y1)
            if c is None:
                if len(cur) >= 2:
                    out.append((cls, cur))
                cur = []
                continue
            p, q, cut_in, cut_out = c
            if not cur or cut_in:
                if len(cur) >= 2:
                    out.append((cls, cur))
                cur = [p]
            cur.append(q)
            if cut_out:
                out.append((cls, cur))
                cur = []
        if len(cur) >= 2:
            out.append((cls, cur))
    res = []
    for cls, pc in out:
        loc: list[tuple[int, int]] = []
        for x, y in pc:
            q = (rnd(x - x0), rnd(y - y0))
            if not loc or loc[-1] != q:
                loc.append(q)
        if len(loc) >= 2:
            res.append((cls, loc))
    return res


def _steps(loc: list[tuple[int, int]]) -> list[tuple[int, int]]:
    """Points with no step longer than 127 m on either axis (long edges cut evenly)."""
    out = [loc[0]]
    for (ax, ay), (bx, by) in zip(loc, loc[1:]):
        n = max(1, -(-max(abs(bx - ax), abs(by - ay)) // 127))
        for k in range(1, n + 1):
            out.append((ax + (bx - ax) * k // n if bx >= ax else ax - (ax - bx) * k // n,
                        ay + (by - ay) * k // n if by >= ay else ay - (ay - by) * k // n))
    return out


def records(cls: int, loc: list[tuple[int, int]]) -> list[bytes]:
    pts = _steps(loc)
    out = []
    i = 0
    while i < len(pts) - 1:
        chunk = pts[i:i + REC_POINTS]
        b = bytearray([cls & 3, len(chunk)])
        b += chunk[0][0].to_bytes(2, "little", signed=True) + chunk[0][1].to_bytes(2, "little", signed=True)
        for (ax, ay), (bx, by) in zip(chunk, chunk[1:]):
            b += (bx - ax).to_bytes(1, "little", signed=True) + (by - ay).to_bytes(1, "little", signed=True)
        out.append(bytes(b))
        i += len(chunk) - 1
    return out


def tile_data(lines, tx: int, ty: int, budget: int = TILE_BYTES) -> bytes:
    """The tile's records, major roads first, then streets, then alleys, as many as fit the budget."""
    pieces = tile_pieces(lines, tx, ty)
    data = bytearray()
    for want in (0, 1, 2):
        for cls, loc in pieces:
            if cls != want:
                continue
            for r in records(cls, loc):
                if len(data) + len(r) <= budget:
                    data += r
    return bytes(data)


def pack(data: bytes) -> list[bytes]:
    """Records into message bodies of at most REC_MAX bytes (a record never spans two)."""
    out, cur, i = [], bytearray(), 0
    while i < len(data):
        n = 6 + 2 * (data[i + 1] - 1)
        if len(cur) + n > REC_MAX:
            out.append(bytes(cur))
            cur = bytearray()
        cur += data[i:i + n]
        i += n
    if cur or not out:
        out.append(bytes(cur))
    return out


def decode(data: bytes, tx: int, ty: int) -> list[tuple[int, list[tuple[int, int]]]]:
    """Back to (cls, trip-frame points): what the watch draws (tests)."""
    out, i = [], 0
    while i + 6 <= len(data):
        cls, n = data[i] & 3, data[i + 1]
        x = int.from_bytes(data[i + 2:i + 4], "little", signed=True)
        y = int.from_bytes(data[i + 4:i + 6], "little", signed=True)
        pts = [(tx * TILE_M + x, ty * TILE_M + y)]
        for k in range(n - 1):
            x += int.from_bytes(data[i + 6 + 2 * k:i + 7 + 2 * k], "little", signed=True)
            y += int.from_bytes(data[i + 7 + 2 * k:i + 8 + 2 * k], "little", signed=True)
            pts.append((tx * TILE_M + x, ty * TILE_M + y))
        out.append((cls, pts))
        i += 6 + 2 * (n - 1)
    return out


def wanted(x: float, y: float, course_deg: float | None, slots: int) -> list[tuple[int, int]]:
    """The tiles the watch should hold, best first: the rider's own, then the nearest to the point LEAD_M ahead."""
    px, py = x, y
    if course_deg is not None:
        t = math.radians(course_deg)
        px, py = x + LEAD_M * math.sin(t), y + LEAD_M * math.cos(t)
    me = tile_of(x, y)
    ahead = tile_of(px, py)
    cands = {(me[0] + i, me[1] + j) for i in (-1, 0, 1) for j in (-1, 0, 1)}
    cands |= {(ahead[0] + i, ahead[1] + j) for i in (-1, 0, 1) for j in (-1, 0, 1)}
    cands.discard(me)

    def score(k):
        cx, cy = (k[0] + 0.5) * TILE_M, (k[1] + 0.5) * TILE_M
        # distance from the point ahead to the tile (0 inside it)
        dx = max(k[0] * TILE_M - px, 0.0, px - (k[0] + 1) * TILE_M)
        dy = max(k[1] * TILE_M - py, 0.0, py - (k[1] + 1) * TILE_M)
        return (rnd(math.hypot(dx, dy)), rnd(math.hypot(cx - px, cy - py)), k)

    return ([me] + sorted(cands, key=score))[:max(1, slots)]


class World:
    """Downloaded roads in the trip frame (union of downloads, duplicates dropped)."""

    def __init__(self):
        self.origin: tuple[float, float] | None = None
        self.org = 0
        self.lines: list[tuple[int, list[tuple[float, float]]]] = []
        self.keys: set = set()
        self.cache: dict = {}

    def xy(self, lat: float, lon: float) -> tuple[float, float]:
        return osm.enu(lat, lon, self.origin[0], self.origin[1])

    def set_origin(self, lat: float, lon: float):
        self.origin = (lat, lon)
        self.org = self.org % 255 + 1
        self.lines, self.keys, self.cache = [], set(), {}

    def clear_roads(self):
        """Forget every road but keep the trip frame (tiles get new versions, so the watch is sent them again)."""
        self.lines, self.keys, self.cache = [], set(), {}

    def add_ways(self, ways, lat: float, lon: float):
        """ways: (cls, [(lat, lon)]) from one download centred at (lat, lon)."""
        if self.origin is None:
            self.set_origin(lat, lon)
        cx, cy = self.xy(lat, lon)
        kept = [(c, p) for c, p in self.lines
                if min((x - cx) ** 2 + (y - cy) ** 2 for x, y in p) <= KEEP_M ** 2]
        if len(kept) != len(self.lines):
            self.lines = kept
            self.keys = {self._key(c, p) for c, p in kept}
        for cls, ll in ways:
            pts = osm._dp([self.xy(a, b) for a, b in ll], SIMPLIFY_M)
            k = self._key(cls, pts)
            if k in self.keys:
                continue
            self.keys.add(k)
            self.lines.append((cls, pts))
        self.cache = {}

    @staticmethod
    def _key(cls, pts):
        return (cls, len(pts), rnd(pts[0][0]), rnd(pts[0][1]), rnd(pts[-1][0]), rnd(pts[-1][1]))

    def tile(self, k: tuple[int, int]) -> tuple[bytes, int]:
        if k not in self.cache:
            d = tile_data(self.lines, k[0], k[1])
            self.cache[k] = (d, fnv8(d))
        return self.cache[k]


class Session:
    """What goes to the watch: tiles into slots (one at a time), the pose, the route."""

    def __init__(self, world: World):
        self.world = world
        self.slots: list[tuple[int, int, int]] | None = None   # (tx, ty, ver) per slot from TILES_HELD; None: unknown
        self.pending: tuple[tuple[int, int], float] | None = None
        self.route_id = 0
        self.route_sent: tuple[list[tuple[int, int]], float] | None = None

    def held(self, org: int, slots: list[tuple[int, int, int]]):
        """TILES_HELD from the watch."""
        self.slots = list(slots) if org == self.world.org else [(0, 0, 0)] * len(slots)
        self.pending = None

    def forget(self):
        """The watch app restarted or the link came back: ask again."""
        self.slots, self.pending, self.route_sent = None, None, None

    def next_tile(self, x: float, y: float, course: float | None, t: float):
        """(key, slot, data, ver) of the tile to send now, or None."""
        if self.slots is None or self.world.origin is None:
            return None
        if self.pending and t - self.pending[1] < PENDING_S:
            return None
        want = wanted(x, y, course, len(self.slots))
        for k in want:
            data, ver = self.world.tile(k)
            if not data:
                continue
            here = [i for i, s in enumerate(self.slots) if (s[0], s[1]) == k and s[2]]
            if here and self.slots[here[0]][2] == ver:
                continue
            if here:
                slot = here[0]
            else:
                free = [i for i, s in enumerate(self.slots) if s[2] == 0]
                spare = [i for i, s in enumerate(self.slots) if (s[0], s[1]) not in want]
                if free:
                    slot = free[0]
                elif spare:
                    slot = spare[0]
                else:
                    return None
            return k, slot, data, ver
        return None

    def messages(self, enc, x: float, y: float, course: float | None, speed: float, scale: int, t: float,
                 route: list[tuple[float, float]] | None = None, age_ms: int = 0) -> list[bytes]:
        out = []
        nt = self.next_tile(x, y, course, t)
        if nt:
            k, slot, data, ver = nt
            out += enc.tile(k[0], k[1], self.world.org, ver, slot, data)
            self.pending = (k, t)
            # assume it lands (TILES_HELD corrects it)
            self.slots[slot] = (k[0], k[1], ver)
        if self.world.origin is not None:
            head = rnd((course or 0.0) * 10) % 3600
            out.append(enc.pose(self.world.org, rnd(x * 10), rnd(y * 10), head, rnd(speed * 100), age_ms, scale))
            pts = route_points(route or [])
            if self.route_sent is None or self.route_sent[0] != pts or t - self.route_sent[1] >= 10:
                if self.route_sent is None or self.route_sent[0] != pts:
                    self.route_id = self.route_id % 255 + 1
                out += enc.route(self.world.org, self.route_id, pts)
                self.route_sent = (pts, t)
        return out


def route_points(route: list[tuple[float, float]]) -> list[tuple[int, int]]:
    """The route ahead (trip metres) simplified, whole metres, at most ROUTE_MAX points."""
    if len(route) < 2:
        return []
    out, done = [], 0.0
    pts = osm._dp(route, SIMPLIFY_M)
    for i, p in enumerate(pts):
        if i:
            done += math.dist(pts[i - 1], p)
        q = (rnd(p[0]), rnd(p[1]))
        if not out or out[-1] != q:
            out.append(q)
        if done > ROUTE_AHEAD_M or len(out) == ROUTE_MAX:
            break
    return out if len(out) >= 2 else []
