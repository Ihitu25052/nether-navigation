"""Google Maps screen reader tests. Screenshots are Master's own and stay out of git: set GSCREEN_SAMPLES to the
folder with IMG_5686.png / IMG_5687.png (project files: gscreen/samples) to run the image tests."""
import os
from pathlib import Path
import unittest

import gscreen as g

SAMPLES = Path(os.environ.get("GSCREEN_SAMPLES", "/nonexistent"))
# what a person reads on each screenshot
EXPECT = {
    "IMG_5687.png": {"arrow": "straight", "then": "right", "route_dir": "up-right"},
    "IMG_5686.png": {"arrow": "straight", "then": "left", "route_dir": "up-left"},
}


@unittest.skipUnless(SAMPLES.is_dir(), "no screenshots (GSCREEN_SAMPLES)")
class Screenshots(unittest.TestCase):
    def test_reads_banner_chip_and_route(self):
        from PIL import Image
        for name, want in EXPECT.items():
            s = g.read(Image.open(SAMPLES / name))
            self.assertIsNotNone(s.banner, name)
            self.assertGreater(s.banner.w, 1000, name)
            self.assertIsNotNone(s.chip, name)
            self.assertEqual(s.arrow, want["arrow"], name)
            self.assertEqual(s.then_arrow, want["then"], name)
            self.assertIsNotNone(s.puck, name)
            pts = g.map_metres(s, 1170, 0.22)
            self.assertGreaterEqual(len(pts), 10, name)
            far = pts[-1]
            self.assertGreater(far[1], 50, name)  # ahead of the rider
            self.assertEqual(far[0] > 0, want["route_dir"] == "up-right", name)


class Text(unittest.TestCase):
    def test_banner(self):
        b = g.parse_banner(["về phía ул. Кольская"])
        self.assertEqual((b.dist_m, b.road), (None, "ул. Кольская"))
        b = g.parse_banner(["200 m", "Rẽ phải vào Nguyễn Huệ"])
        self.assertEqual((b.dist_m, b.road), (200, "Nguyễn Huệ"))
        b = g.parse_banner(["1,2 km", "Điện Biên Phủ"])
        self.assertEqual((b.dist_m, b.road), (1200, "Điện Biên Phủ"))

    def test_footer(self):
        f = g.parse_footer(["5 phút", "1,6 km · 14:22"])
        self.assertEqual((f.eta_min, f.remain_m, f.arrive_clock), (5, 1600, "14:22"))
        f = g.parse_footer(["2 phút", "800 m · 14:19"])
        self.assertEqual((f.eta_min, f.remain_m), (2, 800))
        f = g.parse_footer(["1 giờ 5 phút", "42 km · 15:30"])
        self.assertEqual((f.eta_min, f.remain_m), (65, 42000))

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
