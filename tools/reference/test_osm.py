"""OSM layer: a synthetic city where Google shows only the main roads and OSM also has the alleys."""
import math
import random
import unittest

import gscreen as g
import navcontract as nc
import osm


def city(seed=1):
    """Anchor-frame lines: main roads every 150 m, alleys between them (only in OSM)."""
    rnd = random.Random(seed)
    main, alleys = [], []
    for v in range(-600, 601, 150):
        main.append([(float(v), float(y)) for y in range(-600, 601, 50)])
        main.append([(float(x), float(v)) for x in range(-600, 601, 50)])
    for _ in range(160):
        x, y = rnd.uniform(-560, 560), rnd.uniform(-560, 560)
        ln = [(x, y)]
        for _ in range(rnd.randint(2, 4)):
            ang = rnd.choice([0, 90, 180, 270]) + rnd.uniform(-20, 20)
            L = rnd.uniform(25, 60)
            x, y = x + L * math.cos(math.radians(ang)), y + L * math.sin(math.radians(ang))
            ln.append((x, y))
        alleys.append(ln)
    return main, alleys


def google_screen(main, true: osm.Sim, k: float, W=390, H=844, puck=(195, 650), seed=2, rider=(0, 10),
                  course=0.0) -> g.Screen:
    """What Google would draw: the main roads in pixels (with ~1 m wobble), the route up one of them."""
    rnd = random.Random(seed)
    scr = g.Screen()
    scr.puck = puck
    top, bottom = 130, int(H * 0.86)

    def px(p):
        sx, sy = true.apply(*p)
        return round(puck[0] + (sx + rnd.uniform(-1, 1)) / k), round(puck[1] - (sy + rnd.uniform(-1, 1)) / k)
    for ln in main:
        cur = []
        for p in ln:
            q = px(p)
            if 0 <= q[0] < W and top <= q[1] < bottom:
                cur.append(q)
            elif len(cur) >= 2:
                scr.roads_px.append(cur)
                cur = []
            else:
                cur = []
        if len(cur) >= 2:
            scr.roads_px.append(cur)
    # the route: 250 m along the road the rider is on
    dx, dy = math.sin(math.radians(course)), math.cos(math.radians(course))
    scr.route_px = [px((rider[0] + d * dx, rider[1] + d * dy)) for d in range(0, 260, 20)]
    return scr


class Fit(unittest.TestCase):
    def setUp(self):
        self.main, self.alleys = city()
        self.grid = osm.Grid(self.main + self.alleys)
        self.k = 1.2  # metres per pixel on the 390 px screen

    def case(self, rider, course, true_err_deg, s_err, gps_err):
        """Rider at `rider` (anchor frame) on a main road heading `course`; Google's picture is turned by
        true_err_deg and scaled by s_err against that; our GPS is gps_err metres off."""
        true = osm.guess(rider, course + true_err_deg, s_err)
        scr = google_screen(self.main, true, self.k, rider=rider, course=course)
        samples = osm.screen_samples(scr, 390, self.k * 390 / g.REF_W)
        start = osm.guess((rider[0] + gps_err, rider[1] - gps_err), course)
        f = osm.fit_best(samples, self.grid, start)
        err = max(math.dist(f.sim.apply(x, y), true.apply(x, y)) for x, y in
                  [(rider[0] + dx, rider[1] + dy) for dx in (-300, 300) for dy in (-300, 300)])
        return f, err

    def test_recovers_turn_scale_and_shift(self):
        for rider, course, terr, serr, gerr in [((0, 10), 0, 4, 1.08, 12), ((150, -200), 90, -6, 0.93, 15),
                                                 ((-300, 75), 270, 3, 1.0, 8), ((-150, 300), 180, 0, 1.12, 10)]:
            f, err = self.case(rider, course, terr, serr, gerr)
            self.assertTrue(f.ok, (rider, f))
            self.assertLess(err, 4.0, (rider, f))  # metres, 300 m from the rider

    def test_refuses_a_picture_that_is_not_there(self):
        rnd = random.Random(5)
        scr = g.Screen()
        scr.puck = (195, 650)
        scr.roads_px = [[(rnd.randint(0, 389), rnd.randint(130, 720)) for _ in range(2)] for _ in range(25)]
        samples = osm.screen_samples(scr, 390, 1.0)
        f = osm.fit(samples, self.grid, osm.guess((37, 37), 45))
        self.assertFalse(f.ok, f)

    def test_extras_are_google_roads_osm_lacks(self):
        true = osm.guess((0, 10), 0, 1.0)
        scr = google_screen(self.main, true, self.k)
        scr.roads_px.append([(130, 300), (130, 200)])  # a road OSM does not have (x = -78 m, between mains)
        ex = osm.extras(scr, 390, self.k * 390 / g.REF_W, osm.Grid(self.main), true)
        self.assertGreaterEqual(len(ex), 1, ex)
        self.assertTrue(all(abs(x - 130) <= 1 for ln in ex for x, _ in ln), ex)
        self.assertGreaterEqual(sum(abs(ln[0][1] - ln[-1][1]) for ln in ex), 60)

    def test_view_matches_frame(self):
        """The watch's transform puts an anchor point where map_metres puts the same pixel."""
        true = osm.guess((0, 10), 0, 1.05)
        scr = google_screen(self.main, true, self.k)
        scr.route_px = [(195, 650), (230, 560), (270, 470)]
        mpp = self.k * 390 / g.REF_W
        ang = osm.align_angle(scr, 390, mpp)
        a, b, ux, uy = osm.view(true, ang)
        f = g._frame(scr, 390, mpp, True)
        for p in [(0, 160), (150, 100), (-150, -40)]:
            sx, sy = true.apply(*p)
            want = f(195 + sx / self.k, 650 - sy / self.k)
            got = ((a * p[0] - b * p[1]) / 4096 + ux, (b * p[0] + a * p[1]) / 4096 + uy)
            self.assertLess(math.dist(want, got), 1.5, (p, want, got))


class Base(unittest.TestCase):
    def test_base_is_near_first_and_fits_the_watch(self):
        lat0, lon0 = 21.0285, 105.8542
        ways = [[(lat0 + i * 1e-4, lon0 + j * 1e-4) for i in range(40)] for j in range(-60, 61, 2)]
        lines = osm.base_lines(ways, lat0, lon0)
        self.assertLessEqual(sum(len(ln) for ln in lines) + len(lines) - 1, osm.BASE_POINTS)
        self.assertTrue(all(x * x + y * y <= osm.BASE_RADIUS_M ** 2 + 2 for ln in lines for x, y in ln))
        msgs = nc.Encoder().osm_base(3, lines)
        self.assertTrue(all(len(m) <= nc.MSG_MAX and m[0] == nc.OSM_BASE and m[4] == 3 for m in msgs))
        self.assertEqual([m[5] for m in msgs], list(range(len(msgs))))

    def test_query(self):
        q = osm.overpass_query(21.0285, 105.8542)
        self.assertIn("out geom", q)
        self.assertIn("residential", q)


if __name__ == "__main__":
    unittest.main()


class Guidance(unittest.TestCase):
    def test_trip_sends_base_view_and_only_extras(self):
        import screen_guidance as sg
        lat0, lon0 = 21.0285, 105.8542
        main, alleys = city()

        def latlon(x, y):
            return (lat0 + math.degrees(y / osm.EARTH_R),
                    lon0 + math.degrees(x / (osm.EARTH_R * math.cos(math.radians(lat0)))))
        ways = [[latlon(x, y) for x, y in ln] for ln in main + alleys]
        gd = sg.ScreenGuidance()
        gd.layer.set_ways(ways, lat0, lon0)
        true = osm.guess((0, 10), 6, 1.07)  # Google: turned 6 degrees, scale 7 % off our estimate
        scr = google_screen(main, true, g.DEFAULT_M_PER_PX * g.REF_W / 390, rider=(0, 10))  # the guidance's first k
        scr.roads_px.append([(130, 300), (130, 200)])  # a road OSM lacks (x = -195 m)
        rep = sg.Report(390, 844, True, "right", None, ["120 m", "Ngõ 12"], ["5 phút", "1,2 km · 21:00"],
                        scr.puck, scr.route_px, scr.roads_px)
        gd.set_rider(*latlon(8, 2), 0.0)  # GPS 10 m off
        kinds = []
        roads_pts = []
        for _ in range(3):
            msgs = gd.update(rep)
            kinds.append([m[0] for m in msgs])
            for m in msgs:
                if m[0] == nc.ROADS:
                    roads_pts.append(m[7])
        self.assertIn(nc.OSM_BASE, kinds[0])
        self.assertNotIn(nc.OSM_BASE, kinds[1])
        for k in kinds:
            self.assertLess(k.index(nc.VIEW), k.index(nc.MAP_SEG))
        self.assertTrue(gd.fit.ok, gd.fit)
        view = [m for m in msgs if m[0] == nc.VIEW][-1]
        self.assertEqual(view[5], 1)  # shown
        self.assertTrue(roads_pts and all(n <= 6 for n in roads_pts), roads_pts)  # just the extra road
