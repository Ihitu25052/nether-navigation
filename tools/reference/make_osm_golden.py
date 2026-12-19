"""osm-golden.json for NavCore OsmTests: the synthetic city of test_osm, Google's view of it, and what osm.py makes
of it. Floats compare with a tolerance in Swift (same maths, maybe another libm)."""
import json
import math
import pathlib

import gscreen as g
import osm
import test_osm as t

OUT = pathlib.Path(__file__).resolve().parents[2] / "ios/NavCore/Tests/NavCoreTests/osm-golden.json"


def sim(m):
    return [m.s, m.theta, m.tx, m.ty]


def main():
    main_, alleys = t.city()
    lat0, lon0 = 21.0285, 105.8542

    def latlon(x, y):
        return (lat0 + math.degrees(y / osm.EARTH_R),
                lon0 + math.degrees(x / (osm.EARTH_R * math.cos(math.radians(lat0)))))
    ways = [[latlon(x, y) for x, y in ln] for ln in main_ + alleys]
    base = osm.base_lines(ways, lat0, lon0)
    grid = osm.Grid([[(float(x), float(y)) for x, y in ln] for ln in base])
    cases = []
    for rider, course, terr, serr, gerr in [((0, 10), 0, 4, 1.08, 12), ((150, -200), 90, -6, 0.93, 15),
                                             ((-150, 300), 180, 0, 1.12, 10)]:
        true = osm.guess(rider, course + terr, serr)
        k = 1.2
        scr = t.google_screen(main_, true, k, rider=rider, course=course)
        mpp = k * 390 / g.REF_W
        samples = osm.screen_samples(scr, 390, mpp)
        start = osm.guess((rider[0] + gerr, rider[1] - gerr), course)
        f = osm.fit_best(samples, grid, start)
        one = osm.fit(samples, grid, start)
        ang = osm.align_angle(scr, 390, mpp)
        cases.append({"puck": list(scr.puck), "route": scr.route_px, "roads": scr.roads_px, "width": 390, "mpp": mpp,
                      "start": sim(start), "samples": len(samples), "fit": sim(one.sim), "fitInliers": one.inliers,
                      "best": sim(f.sim), "ok": f.ok, "inliers": f.inliers, "angle": ang,
                      "view": list(osm.view(f.sim, ang)),
                      "extras": osm.extras(scr, 390, mpp, grid, f.sim) if f.ok else []})
    doc = {"lat0": lat0, "lon0": lon0, "ways": [[list(p) for p in w] for w in ways],
           "base": [[list(p) for p in ln] for ln in base], "query": osm.overpass_query(lat0, lon0), "cases": cases}
    OUT.write_text(json.dumps(doc, separators=(",", ":")))
    print(OUT, OUT.stat().st_size)


if __name__ == "__main__":
    main()
