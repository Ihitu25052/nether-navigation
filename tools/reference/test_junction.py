import math
import unittest

import junction as J


def grid_city():
    """Streets every 100 m east-west and north-south over 600 m, one alley at x=150 going east off y=200 north."""
    lines = []
    for y in range(-100, 501, 100):
        lines.append([(float(x), float(y)) for x in range(-100, 501, 25)])
    for x in range(-100, 501, 100):
        lines.append([(float(x), float(y)) for y in range(-100, 501, 25)])
    lines.append([(150.0, 300.0), (150.0, 340.0)])  # dead-end alley north off y=300, between crossings
    return lines


class JunctionTest(unittest.TestCase):
    def setUp(self):
        self.g = J.Graph(grid_city())

    def test_right_turn_at_the_banner_distance(self):
        # riding north on x=0 at y=12; Google: right in 188 m -> the crossing at y=200
        j = J.find(self.g, (3.0, 12.0), 2.0, "right", 188)
        self.assertIsNotNone(j)
        self.assertEqual(j.node, (0.0, 200.0))
        self.assertAlmostEqual(j.dist, 188, delta=1)
        self.assertEqual(j.angles, [-90, 0, 90])
        self.assertEqual(j.exit, 2)
        self.assertEqual(j.path[-1], (0.0, 200.0))
        self.assertEqual(j.exit_line[-1], (100.0, 200.0))  # east along y=200, whole edges past EXIT_M

    def test_left_picks_the_nearer_crossing_with_a_left(self):
        j = J.find(self.g, (0.0, 0.0), 0.0, "left", 95)
        self.assertEqual(j.node, (0.0, 100.0))
        self.assertEqual(j.angles[j.exit], -90)

    def test_dead_end_alley_counts(self):
        # riding east on y=300 from x=0: Google says left in 150 m -> the alley at x=150
        j = J.find(self.g, (0.0, 300.0), 90.0, "left", 150)
        self.assertEqual(j.node, (150.0, 300.0))
        self.assertEqual(j.angles, [-90, 0])
        self.assertEqual(j.exit, 0)

    def test_course_backwards_rides_south(self):
        j = J.find(self.g, (0.0, 390.0), 180.0, "right", 190)
        self.assertEqual(j.node, (0.0, 200.0))  # riding south, right = west
        self.assertEqual(j.exit_line[-1], (-100.0, 200.0))

    def test_nothing_without_a_road_or_a_kind(self):
        self.assertIsNone(J.find(self.g, (50.0, 50.0), 45.0, "right", 100))  # 50 m from any road
        self.assertIsNone(J.find(self.g, (0.0, 0.0), 0.0, "straight", 100))
        self.assertIsNone(J.find(self.g, (0.0, 0.0), 0.0, "roundabout", 100))

    def test_cw_angle(self):
        self.assertAlmostEqual(J.cw_angle((0, 1), (1, 0)), 90)
        self.assertAlmostEqual(J.cw_angle((0, 1), (-1, 0)), -90)
        self.assertAlmostEqual(abs(J.cw_angle((0, 1), (0, -1))), 180)
        self.assertAlmostEqual(J.cw_angle((1, 0), (math.sqrt(0.5), -math.sqrt(0.5))), 45)


if __name__ == "__main__":
    unittest.main()
