import unittest

import plan as P


class PlanTests(unittest.TestCase):
    def test_polyline(self):
        # Google's own example, 5 digits
        self.assertEqual(P.decode_polyline("_p~iF~ps|U_ulLnnqC_mqNvxq`@", 5),
                         [(38.5, -120.2), (40.7, -120.95), (43.252, -126.453)])
        pts = [(21.028511, 105.854167), (21.0301, 105.8512), (20.99, 105.9)]
        self.assertEqual(P.decode_polyline(P.encode_polyline(pts)), pts)

    def test_response(self):
        a = [(21.0, 105.0), (21.001, 105.0)]
        b = [(21.001, 105.0), (21.001, 105.002)]
        js = {"trip": {"legs": [{"shape": P.encode_polyline(a)}, {"shape": P.encode_polyline(b)}]}}
        self.assertEqual(P.parse_response(js), [(21.0, 105.0), (21.001, 105.0), (21.001, 105.002)])

    def test_url(self):
        u = P.request_url(21.0285, 105.8542, 21.03, 105.85)
        self.assertTrue(u.startswith(P.VALHALLA + "?json=%7B%22costing%22%3A%22motor_scooter%22"))

    def test_ahead(self):
        plan = [(0, 0), (0, 500), (600, 500), (600, 1500)]
        pts, i = P.ahead(plan, (5, 100))
        self.assertEqual(i, 0)
        self.assertEqual(pts, [(0, 100), (0, 500), (500, 500)])     # 400 + 500 = 900 m
        self.assertIsNone(P.ahead(plan, (60, 100)))                 # off the route
        # a loop: the rider past the start is not put back there
        loop = [(0, 0), (0, 100), (10, 100), (10, 0), (10, -100)]
        self.assertEqual(P.ahead(loop, (8, -5), hint=3)[1], 3)
        self.assertEqual(P.ahead(loop, (4, 2), hint=4)[1], 2)      # the start (2 m nearer) is behind
        self.assertEqual(P.ahead(loop, (2, 2), hint=0)[1], 0)


if __name__ == "__main__":
    unittest.main()
