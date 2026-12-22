"""Synthetic test trips (invented geometry near Ho Chi Minh City; no provider content)."""
from __future__ import annotations
import math
import random
from guidance import Fix, Projection

ORIGIN = (10.7720, 106.6980)


def mapkit_route_json(legs=((0, 300), (90, 400), (0, 250)), names=("Le Loi", "Nguyen Hue", "Ham Nghi")) -> dict:
    """legs: (heading deg, length m). Returns MapKit-shaped JSON with Vietnamese instructions like Apple's."""
    proj = Projection(*ORIGIN)
    x = y = 0.0
    steps = [{"instructions": "", "distance": 0, "polyline": [list(ORIGIN)]}]
    verbs = {"right": "Rẽ phải vào", "left": "Rẽ trái vào"}
    prev = None
    for (h, length), name in zip(legs, names):
        pts = [proj.latlon(x, y)]
        n = max(2, int(length // 25))
        for i in range(1, n + 1):
            d = length * i / n
            pts.append(proj.latlon(x + d * math.sin(math.radians(h)), y + d * math.cos(math.radians(h))))
        x += length * math.sin(math.radians(h)); y += length * math.cos(math.radians(h))
        if prev is None:
            text = f"Đi về phía bắc trên {name}"
        else:
            turn = (h - prev + 180) % 360 - 180
            text = f"{verbs['right' if turn > 0 else 'left']} {name}"
        steps.append({"instructions": text, "distance": length, "polyline": [list(p) for p in pts]})
        prev = h
    steps.append({"instructions": "Điểm đến ở bên phải", "distance": 0, "polyline": [list(proj.latlon(x, y))]})
    return {"transportType": "automobile", "steps": steps}


def trace(route_json: dict, speed=8.0, noise_m=4.0, seed=7, detour=None) -> list[Fix]:
    """1 Hz fixes along the route; detour=(start_m, end_m, offset_m) pushes the rider sideways."""
    proj = Projection(*ORIGIN)
    pts = [proj.xy(*p) for st in route_json["steps"] for p in st["polyline"]]
    clean = [pts[0]] + [p for a, p in zip(pts, pts[1:]) if math.dist(a, p) > 0.5]
    cum = [0.0]
    for a, b in zip(clean, clean[1:]):
        cum.append(cum[-1] + math.dist(a, b))
    rnd = random.Random(seed)
    out, s, t = [], 0.0, 0.0
    while s <= cum[-1] + speed:
        sc = min(s, cum[-1])
        i = max(j for j in range(len(cum) - 1) if cum[j] <= sc) if sc < cum[-1] else len(cum) - 2
        a, b = clean[i], clean[i + 1]
        f = (sc - cum[i]) / max(1e-9, cum[i + 1] - cum[i])
        x, y = a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f
        if detour and detour[0] <= s <= detour[1]:
            nx, ny = -(b[1] - a[1]), (b[0] - a[0])
            L = math.hypot(nx, ny) or 1
            x += nx / L * detour[2]; y += ny / L * detour[2]
        x += rnd.gauss(0, noise_m); y += rnd.gauss(0, noise_m)
        lat, lon = proj.latlon(x, y)
        out.append(Fix(lat, lon, accuracy_m=noise_m * 2, speed_mps=speed, t=t))
        s += speed; t += 1.0
    return out


def city_ways(seed: int = 3, size_m: float = 3000.0) -> list[tuple[int, list[tuple[float, float]]]]:
    """An invented city around ORIGIN for the vector map: (class, [(lat, lon)]) like vector.parse_overpass_classed.
    Avenues (class 0) every ~600 m, gently curved; streets (1) every ~150 m with jitter; short dead-end alleys (2)."""
    proj = Projection(*ORIGIN)
    r = random.Random(seed)
    h = size_m / 2
    ways = []

    def add(cls, pts):
        ways.append((cls, [proj.latlon(x, y) for x, y in pts]))

    for k in range(-2, 3):  # avenues north-south and east-west
        c = k * 600 + r.uniform(-60, 60)
        add(0, [(c + 25 * math.sin(y / 400), y) for y in range(int(-h), int(h) + 1, 50)])
        add(0, [(x, c + 20 * math.sin(x / 350 + k)) for x in range(int(-h), int(h) + 1, 50)])
    add(0, [(t - h, t - h + 120 * math.sin(t / 700)) for t in range(0, int(2 * h) + 1, 60)])  # a diagonal
    streets = []
    for k in range(-10, 11):
        c = k * 150 + r.uniform(-25, 25)
        if k % 4 == 0:
            continue
        a, b = r.uniform(-h, -h / 3), r.uniform(h / 3, h)
        add(1, [(c + r.uniform(-3, 3), y) for y in (a, (a + b) / 2, b)])
        streets.append(("v", c, a, b))
        a, b = r.uniform(-h, -h / 3), r.uniform(h / 3, h)
        add(1, [(x, c + r.uniform(-3, 3)) for x in (a, (a + b) / 2, b)])
        streets.append(("h", c, a, b))
    for kind, c, a, b in streets:
        t = a + r.uniform(10, 40)
        while t < b - 20:
            side = r.choice((-1, 1))
            L = r.uniform(30, 90)
            bend = r.uniform(-15, 15)
            if kind == "v":
                pts = [(c, t), (c + side * L * 0.6, t + bend * 0.3), (c + side * L, t + bend)]
            else:
                pts = [(t, c), (t + bend * 0.3, c + side * L * 0.6), (t + bend, c + side * L)]
            add(2, pts)
            t += r.uniform(35, 70)
    return ways
