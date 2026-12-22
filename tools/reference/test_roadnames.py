"""Street names from Google's banner against the map's (roadnames.py) and the crossing chosen by them."""
import unittest

import junction as J
import roadnames as R
import vector as V


class Names(unittest.TestCase):
    def test_same(self):
        yes = [("ул. Кольская", "Кольская улица"), ("Nguyễn Huệ", "Đường Nguyễn Huệ"), ("Liên Hà", "Ngõ Liên Hà"),
               ("пр-д Нансена", "проезд Нансена"), ("Кольская", "улица Кольская"), ("Ngõ 5", "ngõ 5"),
               ("Ёлочная ул.", "Елочная улица")]
        no = [("ул. Кольская", "Енисейская улица"), ("phố Huế", "Hàng Bài"), ("Ngõ 5", "Ngõ 7"), ("ул.", "улица"),
              ("", "Кольская улица")]
        for a, b in yes:
            self.assertTrue(R.same(a, b), (a, b))
        for a, b in no:
            self.assertFalse(R.same(a, b), (a, b))

    def test_crossing_by_name(self):
        # two right turns 10 m apart (100 m and 110 m ahead): the banner's street decides, the metres only narrow
        lines = [[(0, 0), (0, 100), (0, 110), (0, 200)], [(0, 100), (150, 100)], [(0, 110), (150, 110)],
                 [(0, 60), (-100, 60)]]
        g = J.Graph(lines)
        named = [(["Кольская улица"], [(0, 100), (150, 100)]), (["Енисейская улица"], [(0, 110), (150, 110)])]
        want = {"ул. Кольская": (0.0, 100.0), "ул. Енисейская": (0.0, 110.0), "": (0.0, 110.0),
                "ул. Снежная": (0.0, 110.0)}
        for road, node in want.items():
            j = J.find(g, (0, 0), 0.0, "right", 108, R.on_street(road, named))
            self.assertEqual(j.node, node, road)
        self.assertIsNone(R.on_street("", named))


class Fuse(unittest.TestCase):
    def test_scale_from_the_map(self):
        # a route that turns right after 120 m and left after 60 m more: only the right zoom lays it on the roads
        roads = [[(0, -50), (0, 120), (0, 300)], [(-50, 120), (0, 120), (200, 120)], [(60, 120), (60, 300)],
                 [(-50, 40), (200, 40)]]
        px = [(0, 0), (0, 300), (150, 300), (150, 600)]   # pixels; the true zoom is 0.4 m a pixel
        k = V.fit_scale(lambda k: [(x * k, y * k) for x, y in px], roads)
        self.assertIsNotNone(k)
        self.assertLess(abs(k - 0.4), 0.06)
        self.assertIsNone(V.fit_scale(lambda k: [(0.0, 0.0), (0.0, 30 * k)], roads))   # too short to tell


    def test_onto_roads_and_alley_by_anchors(self):
        roads = [[(0, 0), (200, 0)], [(100, 0), (100, 200)]]
        out, share = V.fuse_route([(0, 5), (150, 5), (150, 80)], roads)
        self.assertEqual(out[:3], [(0.0, 0.0), (10.0, 0.0), (20.0, 0.0)])  # 5 m off: onto the road
        self.assertEqual(out[-1], (150.0, 75.0))   # the alley the map lacks moves with its anchor
        self.assertAlmostEqual(share, 0.625)

    def test_between_anchors(self):
        # Google's line 4 m north of a road, then a detour 50 m north through yards the map lacks, then a road
        # again 8 m south of Google's line: the detour moves by shares of both moves (by distance along the line)
        roads = [[(0, 0), (100, 0)], [(160, 0), (300, 0)]]
        out, _ = V.fuse_route([(0, 4), (100, 4), (100, 54), (160, 54), (160, -8), (300, -8)], roads)
        self.assertTrue(all(p[1] == 0 for p in out if p[0] < 100 or p[0] > 165), out)
        top = [p for p in out if 100 < p[0] < 160]
        self.assertTrue(top and all(46 <= p[1] <= 62 for p in top), top)
        self.assertLess(top[0][1], top[-1][1])   # -4 at its start, +8 at its end

    def test_no_roads(self):
        out, share = V.fuse_route([(0, 0), (0, 30)], [])
        self.assertEqual(out, [(0.0, 0.0), (0.0, 10.0), (0.0, 20.0), (0.0, 30.0)])
        self.assertEqual(share, 0.0)


if __name__ == "__main__":
    unittest.main()
