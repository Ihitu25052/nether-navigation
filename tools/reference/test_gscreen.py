"""Google Maps screen reader tests. Screenshots are Master's own and stay out of git: set GSCREEN_SAMPLES to the
folder with IMG_5686.png, IMG_5687.png, night_200m.jpeg, v1-v3.png (project files: gscreen/samples) to run the image tests."""
import os
from pathlib import Path
import unittest

import gscreen as g

SAMPLES = Path(os.environ.get("GSCREEN_SAMPLES", "/nonexistent"))
# what a person reads on each screenshot
EXPECT = {
    "IMG_5687.png": {"arrow": "straight", "then": "right", "route_dir": "up-right"},
    "IMG_5686.png": {"arrow": "straight", "then": "left", "route_dir": "up-left"},
    # night mode, Vietnam, distance in the banner, car icon instead of the blue arrow, cyan route
    "night_200m.jpeg": {"arrow": "straight", "then": "left", "route_dir": None},
    # frames from Master's screen recording (393 px wide, night, right turn onto Liên Hà at 800 m / 40 m / now)
    "v1.png": {"arrow": "right", "then": None, "route_dir": "up-right", "dist": 800, "scale": (0.7, 1.6)},
    "v2.png": {"arrow": "right", "then": None, "route_dir": "up-right", "dist": 40, "scale": None},
    "v3.png": {"arrow": "right", "then": None, "route_dir": "up-right"},
}


@unittest.skipUnless(SAMPLES.is_dir(), "no screenshots (GSCREEN_SAMPLES)")
class Screenshots(unittest.TestCase):
    def test_reads_banner_chip_and_route(self):
        from PIL import Image
        for name, want in EXPECT.items():
            s = g.read(Image.open(SAMPLES / name))
            self.assertIsNotNone(s.banner, name)
            self.assertGreater(s.banner.w, 0.75 * Image.open(SAMPLES / name).size[0], name)
            self.assertEqual(s.chip is not None, want["then"] is not None, name)
            self.assertEqual(s.arrow, want["arrow"], name)
            self.assertEqual(s.then_arrow, want["then"], name)
            if "dist" in want:
                k = g.estimate_scale(s, Image.open(SAMPLES / name).size[0], want["dist"])
                if want["scale"] is None:
                    self.assertIsNone(k, name)
                else:
                    self.assertTrue(want["scale"][0] < k < want["scale"][1], (name, k))
            self.assertIsNotNone(s.puck, name)
            width = Image.open(SAMPLES / name).size[0]
            pts = g.map_metres(s, width)
            self.assertGreaterEqual(len(pts), 5, name)
            far = pts[-1]
            self.assertGreater(far[1], 50, name)  # ahead of the rider
            if want["route_dir"]:
                raw = g.map_metres(s, width, align=False)[-1]
                self.assertEqual(raw[0] > 0, want["route_dir"] == "up-right", name)

    def test_marker_beside_google_tip_bubble(self):
        """Standing, heading-up, a blue tip bubble on the map (IMG_5759): the marker is the round blue disc mid-screen,
        not Google's usual spot low on the screen."""
        from PIL import Image
        name = "IMG_5759_ru_night_standing_bubble.png"
        if not (SAMPLES / name).exists():
            self.skipTest(name)
        im = Image.open(SAMPLES / name)
        s = g.read(im)
        x, y = s.puck
        self.assertAlmostEqual(x / im.size[0], 0.5, delta=0.03)
        self.assertAlmostEqual(y / im.size[1], 0.54, delta=0.03)
        self.assertEqual((s.arrow, s.then_arrow), ("straight", "right"))
        raw = g.map_metres(s, im.size[0], align=False)
        self.assertGreater(raw[-1][0], 0)  # the route goes off to the right

    def test_zoom_from_the_map(self):
        """IMG_5762 (standing, no metres on the banner) on the OpenFreeMap tile around it: Google's zoom is found
        from the roads (0.37 m a pixel at 1170 px; the old guess, 1.0, drew the route 3x too long)."""
        import math
        from PIL import Image
        import mvt
        import vector as V
        name, tile = "IMG_5762_ru_night_standing_alt_routes.png", "ofm_14_9905_5113.pbf"
        if not (SAMPLES / name).exists() or not (SAMPLES / tile).exists():
            self.skipTest(name)
        lat0, lon0 = 55.857009, 37.654014   # the crossing the rider stood at (Кольская / Радужная)
        k = math.cos(math.radians(lat0)) * math.pi / 180 * 6371008.8
        roads = [[((lo - lon0) * k, (la - lat0) * math.pi / 180 * 6371008.8) for la, lo in ln]
                 for _, ln in mvt.decode_roads((SAMPLES / tile).read_bytes(), 14, 9905, 5113)]
        im = Image.open(SAMPLES / name)
        s = g.read(im)
        got = V.fit_scale(lambda m: g.map_metres(s, im.size[0], m_per_px=m, align=False), roads)
        self.assertIsNotNone(got)
        self.assertLess(abs(got - 0.37), 0.08)
        raw = g.map_metres(s, im.size[0], m_per_px=got, align=False)
        self.assertGreater(raw[-1][0], 3 * abs(raw[-1][1]))   # Google's active route: off to the east

    def test_reads_roads_around_the_route(self):
        from PIL import Image
        for name in EXPECT:
            im = Image.open(SAMPLES / name)
            s = g.read(im)
            self.assertGreaterEqual(len(s.roads_px), 5, name)
            a = g.rgb(im)
            on_route = sum(bool(g.route_mask(a)[y, x]) for ln in s.roads_px for x, y in ln)
            self.assertLessEqual(on_route, 1, name)
            roads = g.road_metres(s, im.size[0])
            self.assertLessEqual(sum(len(ln) for ln in roads), g.ROAD_POINTS, name)
            self.assertTrue(all(x * x + (y - g.ROAD_AHEAD_M) ** 2 <= g.ROAD_REACH_M ** 2
                                for ln in roads for x, y in ln), name)


class Text(unittest.TestCase):
    def test_banner(self):
        b = g.parse_banner(["về phía ул. Кольская"])
        self.assertEqual((b.dist_m, b.road), (None, "ул. Кольская"))
        b = g.parse_banner(["200 m", "Rẽ phải vào Nguyễn Huệ"])
        self.assertEqual((b.dist_m, b.road), (200, "Nguyễn Huệ"))
        b = g.parse_banner(["200m", "Đi thẳng"])
        self.assertEqual((b.dist_m, b.road), (200, ""))
        self.assertEqual(g.parse_banner(["Liên Hà", "800", "m"]).dist_m, 800)
        b = g.parse_banner(["800m Liên Hà"])
        self.assertEqual((b.dist_m, b.road), (800, "Liên Hà"))
        self.assertEqual(g.parse_banner(["1,2", "Điện Biên Phủ"]).dist_m, 1200)
        b = g.parse_banner(["1,2 km", "Điện Biên Phủ"])
        self.assertEqual((b.dist_m, b.road), (1200, "Điện Biên Phủ"))

    def test_footer(self):
        f = g.parse_footer(["5 phút", "1,6 km · 14:22"])
        self.assertEqual((f.eta_min, f.remain_m, f.arrive_clock), (5, 1600, "14:22"))
        f = g.parse_footer(["2 phút", "800 m · 14:19"])
        self.assertEqual((f.eta_min, f.remain_m), (2, 800))
        f = g.parse_footer(["1 giờ 5 phút", "42 km · 15:30"])
        self.assertEqual((f.eta_min, f.remain_m), (65, 42000))
        f = g.parse_footer(["1 giờ 3", "27 km · 19:25"])
        self.assertEqual((f.eta_min, f.remain_m, f.arrive_clock), (63, 27000, "19:25"))

    def test_arrow_shapes(self):
        import numpy as np
        up = np.zeros((60, 30), bool)
        up[:, 13:17] = True
        up[0:10, 5:25] = True
        self.assertEqual(g.classify_arrow(up), "straight")
        right = np.zeros((40, 40), bool)
        right[20:, 0:6] = True      # stem bottom-left
        right[18:24, 0:40] = True   # bar
        right[5:18, 30:40] = True   # head up-right
        self.assertEqual(g.classify_arrow(right), "right")
        self.assertEqual(g.classify_arrow(right[:, ::-1]), "left")


if __name__ == "__main__":
    unittest.main()
