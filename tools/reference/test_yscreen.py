import os
import unittest

import numpy as np

import gscreen as G
import yscreen as Y

SAMPLES = os.environ.get("YSCREEN_SAMPLES")  # project files yscreen/samples (not in git)


def synthetic(route_dx: int = 0):
    """A 390x844 Yandex-like frame: blue banner with a white up arrow, red marker in a white ring, lilac dashes up
    (bending right by route_dx at the top). Same picture as YScreenTests.synthetic."""
    W, H = 390, 844
    a = np.zeros((H, W, 3), np.uint8)
    a[...] = (43, 80, 77)
    a[48:110, 12:150] = (23, 103, 255)
    a[60:100, 30:36] = (255, 255, 255)          # arrow stem
    for i in range(10):                         # arrow head
        a[60 + i, 33 - i:36 + i] = (255, 255, 255)
    cx, cy = 195, 600
    yy, xx = np.mgrid[0:H, 0:W]
    d = np.hypot(xx - cx, yy - cy)
    a[d <= 13] = (255, 255, 255)
    a[d <= 9] = (255, 68, 53)
    for y in range(200, 585):
        if (y // 8) % 3 != 2:
            a[y, cx - 3:cx + 4] = (166, 166, 248)
    for x in range(cx, cx + route_dx):
        if (x // 8) % 3 != 2:
            a[197:204, x] = (166, 166, 248)
    return a


class YScreenTests(unittest.TestCase):
    def test_synthetic(self):
        s = Y.read(synthetic(80))
        self.assertEqual((s.banner.x0, s.banner.y0, s.banner.x1, s.banner.y1), (12, 48, 149, 109))
        self.assertEqual(s.arrow, "straight")
        self.assertAlmostEqual(s.puck[0], 195, delta=2)
        self.assertAlmostEqual(s.puck[1], 600, delta=2)
        self.assertGreaterEqual(len(s.route_px), 5)
        self.assertLess(s.route_px[0][1], 600)
        self.assertGreater(s.route_px[-1][0], 230)      # followed the bend to the right

    def test_units(self):
        self.assertEqual(Y.latin_units("230 м"), "230 m")
        self.assertEqual(Y.latin_units("1,2 км"), "1,2 km")
        self.assertEqual(Y.latin_units("Ещё 1 ч 5 мин • 12 км"), "Ещё 1 h 5 min • 12 km")
        self.assertEqual(Y.latin_units("улица Мира 5"), "улица Мира 5")
        f = G.parse_footer([Y.latin_units("Ещё 5 мин • 420 м")])
        self.assertEqual((f.eta_min, f.remain_m), (5, 420))
        self.assertEqual(G.parse_banner([Y.latin_units("230 м")]).dist_m, 230)

    @unittest.skipUnless(SAMPLES, "YSCREEN_SAMPLES not set")
    def test_samples(self):
        from PIL import Image
        want = {"IMG_5784": (1512, "up"), "IMG_5785": (1814, "up"), "IMG_5786": (1186, "left"), "IMG_5787": (1814, "up")}
        for f in sorted(os.listdir(SAMPLES)):
            key = f[:8]
            if key not in want:
                continue
            im = Image.open(os.path.join(SAMPLES, f)).convert("RGB")
            for k, pic in ((1.0, im), (390 / im.width, im.resize((390, round(im.height * 390 / im.width))))):
                s = Y.read(pic)       # full size, and the 390 px the broadcast extension works at
                y, way = want[key]
                self.assertEqual(s.arrow, "straight", f)
                self.assertAlmostEqual(s.puck[1], y * k, delta=6, msg=f)
                self.assertGreaterEqual(len(s.route_px), 8, f)
                dx = s.route_px[-1][0] - s.puck[0]
                dy = s.puck[1] - s.route_px[-1][1]
                self.assertEqual("left" if dx < -abs(dy) else "up", way, f)


if __name__ == "__main__":
    unittest.main()
