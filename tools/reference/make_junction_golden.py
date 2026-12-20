"""junction-golden.json for NavCore JunctionTests: a synthetic street network (grid, a diagonal, a fork, an alley)
and crossings found for several riders and banners."""
import json
import math
import pathlib

import junction as J

OUT = pathlib.Path(__file__).resolve().parents[2] / "ios/NavCore/Tests/NavCoreTests/junction-golden.json"


def p(x: float, y: float) -> tuple[float, float]:
    """A lattice point, wobbled the same way in every line through it (crossings share their node, as in OSM)."""
    return float(x) + 0.3 * math.sin(x / 37 + y), float(y) + 0.7 * math.cos(x / 53)


def network():
    lines = []
    for y in range(-200, 601, 100):
        lines.append([p(x, y) for x in range(-200, 601, 20)])
    for x in range(-240, 601, 120):
        lines.append([p(x, y) for y in range(-200, 601, 25)])
    lines.append([(-200.0 + i * 17.0, -200.0 + i * 13.0) for i in range(48)])  # a diagonal bridge: no shared nodes
    lines.append([p(40, 300), (40.0, 340.0), (52.0, 380.0)])                    # an alley
    lines.append([p(240, 0), (262.0, 35.0), (300.0, 70.0)])                     # a fork off x=240
    return lines


CASES = [((3.0, 12.0), 2.0, "right", 188), ((0.0, 290.0), 92.0, "left", 40), ((242.0, -60.0), 0.0, "keep_right", 62),
         ((480.0, 410.0), 181.0, "sharp_left", 300), ((-150.0, 100.0), 88.0, "left", 135), ((5.0, 5.0), 45.0, "right", 90),
         ((100.0, 100.0), 30.0, "right", 120), ((360.0, 200.0), 270.0, "keep_left", 50)]


def main():
    lines = network()
    g = J.Graph(lines)
    out = []
    for rider, course, kind, dist in CASES:
        j = J.find(g, rider, course, kind, dist)
        out.append({"rider": list(rider), "course": course, "kind": kind, "dist": dist,
                    "want": None if j is None else {"node": list(j.node), "dist": j.dist, "angles": j.angles,
                                                    "exit": j.exit, "path": [list(p) for p in j.path],
                                                    "exit_line": [list(p) for p in j.exit_line]}})
    OUT.write_text(json.dumps({"lines": [[list(p) for p in ln] for ln in lines], "cases": out}))
    print(OUT, OUT.stat().st_size, sum(c["want"] is not None for c in out), "of", len(out))
    for c in out:
        print(c["kind"], c["dist"], None if c["want"] is None else (c["want"]["node"], c["want"]["angles"], c["want"]["exit"]))


if __name__ == "__main__":
    main()
