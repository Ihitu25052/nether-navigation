"""Simulator script for the vector map (nav-dyn v13): tiles into 4 slots, a ride with POSE every second.

python3 sim_vector.py OUT.script  -> then: cmf-watch-sdk/scripts/sim nav-dyn --headless --script OUT.script --frames DIR
Invented city (fixtures.city_ways); what the phone would send, in the order it would send it."""
import math
import sys

import fixtures
import navcontract as nc
import vector as v


def ride():
    w = v.World()
    ways = fixtures.city_ways()
    w.add_ways(ways, *fixtures.ORIGIN)
    majors = [p for c, p in w.lines if c == 0]
    ns = min(majors[:10:2], key=lambda p: abs(p[0][0]))     # the north-south avenue nearest x = 0
    ew = min(majors[1:10:2], key=lambda p: abs(p[0][1]))    # the east-west avenue nearest y = 0
    # where the two avenues cross
    for i in range(len(ns) - 1):
        for k in range(len(ew) - 1):
            x = _cross(ns[i], ns[i + 1], ew[k], ew[k + 1])
            if x:
                route = [p for p in ns[:i + 1] if p[1] > -700] + [x] + [q for q in ew[k + 1:] if q[0] - x[0] <= 500]
                return w, route
    raise RuntimeError("no crossing")


def _cross(a, b, c, d):
    den = (b[0] - a[0]) * (d[1] - c[1]) - (b[1] - a[1]) * (d[0] - c[0])
    if den == 0:
        return None
    t = ((c[0] - a[0]) * (d[1] - c[1]) - (c[1] - a[1]) * (d[0] - c[0])) / den
    u = ((c[0] - a[0]) * (b[1] - a[1]) - (c[1] - a[1]) * (b[0] - a[0])) / den
    return (a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1])) if 0 <= t <= 1 and 0 <= u <= 1 else None


def dense(route, step):
    out = []
    for a, b in zip(route, route[1:]):
        n = max(1, int(math.dist(a, b) // step))
        out += [(a[0] + (b[0] - a[0]) * i / n, a[1] + (b[1] - a[1]) * i / n) for i in range(n)]
    return out + [route[-1]]


def main(path):
    w, route = ride()
    enc = nc.Encoder()
    s = v.Session(w)
    lines = ["wait 300", "mx " + enc.settings(True, sound=False).hex(), "wait 60"]
    pts = dense(route, 8.0)  # 8 m/s, one pose a second
    cum = [0.0]
    for a, b in zip(pts, pts[1:]):
        cum.append(cum[-1] + math.dist(a, b))
    # the corner is where the route leaves the NS avenue: the first point after which x grows a lot
    ci = next(i for i in range(len(pts) - 1) if pts[i + 1][0] - pts[i][0] > 6)
    s.held(w.org, [(0, 0, 0)] * 4)
    shots = {3: "v13_start", 20: "v13_tiles", ci - 30: "v13_240m", ci - 12: "v13_100m", ci - 3: "v13_25m", ci + 6: "v13_after_turn"}
    tap_done = False
    for i, p in enumerate(pts[:-1]):
        q = pts[i + 1]
        course = math.degrees(math.atan2(q[0] - p[0], q[1] - p[1])) % 360
        to_turn = max(0, round(cum[ci] - cum[i])) if i <= ci else 9999
        kind = "right" if i <= ci else "straight"
        dist = to_turn if i <= ci else max(0, round(cum[-1] - cum[i]))
        lines.append("mx " + enc.maneuver(kind, dist, "Le Loi" if i <= ci else "Nguyen Hue").hex())
        lines.append("wait 40")
        scale = 120 if dist < 80 else 200 if dist < 150 else 300 if dist < 250 else 500
        ahead = [p] + [x for x in pts[i + 1:i + 120]]
        msgs = s.messages(enc, p[0], p[1], course, 8.0, scale, t=float(i), route=ahead)
        # the watch's TILES_HELD after each tile: the slot holds it now (as the session assumed)
        if any(m[0] == nc.TILE for m in msgs):
            s.held(w.org, list(s.slots))
        for m in msgs:
            lines.append("mx " + m.hex())
            lines.append("wait 40")
        if not tap_done:
            lines.append("t 233 200")
            tap_done = True
        if i in shots:
            lines.append("wait 100")
            lines.append("shot " + shots[i])
        used = 40 * (len(msgs) + 1) + (100 if i in shots else 0)
        lines.append(f"wait {max(40, 1000 - used)}")
    lines.append("shot v13_end")
    open(path, "w").write("\n".join(lines) + "\n")
    print(len(lines), "lines; corner at pose", ci, "of", len(pts))


if __name__ == "__main__":
    main(sys.argv[1])
