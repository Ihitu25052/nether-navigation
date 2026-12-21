"""OSM route drawn ahead of time from Google's share link (Master, 2026-12-21): the phone asks a free OSM router
(Valhalla, motor_scooter) for the whole trip, ONLY to draw it on the watch map. Every instruction (turn, metres,
text, which way) still comes from Google's screen; where Google's line leaves this route, Google's line is drawn
(vector.choose_route), and a rider off this route gets a new one. Twin: ios/NavCore/Sources/NavCore/Plan.swift."""
from __future__ import annotations

import json
import math
from urllib.parse import quote

VALHALLA = "https://valhalla1.openstreetmap.de/route"
PLAN_OFF_M = 40.0          # farther than this from the planned route: the rider left it
PLAN_AHEAD_M = 900.0       # the part sent to the watch
PLAN_BACK_SEGS = 2         # segments looked at behind the last place on the route (no jumping back on loops)


def request_url(lat0: float, lon0: float, lat1: float, lon1: float) -> str:
    body = {"locations": [{"lat": round(lat0, 6), "lon": round(lon0, 6)}, {"lat": round(lat1, 6), "lon": round(lon1, 6)}],
            "costing": "motor_scooter", "directions_type": "none"}
    return VALHALLA + "?json=" + quote(json.dumps(body, separators=(",", ":"), sort_keys=True), safe="")


def decode_polyline(s: str, precision: int = 6) -> list[tuple[float, float]]:
    """Google's encoded polyline (Valhalla uses 6 digits) -> [(lat, lon)]."""
    out, i, lat, lon, f = [], 0, 0, 0, 10.0 ** precision
    while i < len(s):
        vals = []
        for _ in range(2):
            shift = res = 0
            while True:
                b = ord(s[i]) - 63
                i += 1
                res |= (b & 0x1F) << shift
                shift += 5
                if b < 0x20:
                    break
            vals.append(~(res >> 1) if res & 1 else res >> 1)
        lat += vals[0]
        lon += vals[1]
        out.append((round(lat / f, precision), round(lon / f, precision)))
    return out


def encode_polyline(pts, precision: int = 6) -> str:
    out, plat, plon, f = [], 0, 0, 10.0 ** precision
    for lat, lon in pts:
        a, b = round(lat * f), round(lon * f)
        for v in (a - plat, b - plon):
            v = ~(v << 1) if v < 0 else v << 1
            while v >= 0x20:
                out.append(chr((0x20 | (v & 0x1F)) + 63))
                v >>= 5
            out.append(chr(v + 63))
        plat, plon = a, b
    return "".join(out)


def parse_response(js: dict) -> list[tuple[float, float]]:
    pts: list[tuple[float, float]] = []
    for leg in js.get("trip", {}).get("legs", []):
        for p in decode_polyline(leg.get("shape", "")):
            if not pts or p != pts[-1]:
                pts.append(p)
    return pts


def ahead(plan, p, hint: int = 0, m: float = PLAN_AHEAD_M, off_m: float = PLAN_OFF_M):
    """The planned route from the rider's place on it, m metres on (metres, x east / y north), and the segment it
    starts on; None when the rider is more than off_m from it."""
    if len(plan) < 2:
        return None
    best = None
    for i in range(max(0, hint - PLAN_BACK_SEGS), len(plan) - 1):
        a, b = plan[i], plan[i + 1]
        dx, dy = b[0] - a[0], b[1] - a[1]
        L2 = dx * dx + dy * dy
        t = 0.0 if L2 == 0 else max(0.0, min(1.0, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / L2))
        q = (a[0] + t * dx, a[1] + t * dy)
        d = math.hypot(p[0] - q[0], p[1] - q[1])
        if best is None or d < best[0] - 1e-9:
            best = (d, i, q)
    d, i, q = best
    if d > off_m:
        return None
    out, left = [q], m
    for j in range(i + 1, len(plan)):
        a, b = out[-1], plan[j]
        L = math.hypot(b[0] - a[0], b[1] - a[1])
        if L >= left:
            t = left / L if L else 0.0
            out.append((a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])))
            break
        out.append(b)
        left -= L
    return [(round(x, 3), round(y, 3)) for x, y in out], i
