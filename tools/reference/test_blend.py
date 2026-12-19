import unittest

import numpy as np

import blend
import osm
import raster as R


class BlendTest(unittest.TestCase):
    def test_world_road_lands_where_google_shows_it(self):
        lat0, lon0 = 21.0, 105.8
        w = blend.WorldMap(lat0, lon0, size=400, res=2.0)
        la, lo = lat0 + 120 / osm.EARTH_R * 57.29577951308232, lon0  # 120 m north
        w.add_ways([[(la, lo - 0.003), (la, lo + 0.003)]])        # an east-west road 120 m north of the rider
        empty = R.encode(np.zeros((R.GRID, R.GRID), np.uint8))
        # Google heading north, nothing turned: anchor metres = screen metres
        out = R.decode(blend.compose(empty, w, osm.Sim(), (lat0, lon0), m_per_px=1.0))
        mpw = 1.0 * 1170 / R.FIT_PX
        row = int((R.ME[1] - 120 / mpw) // R.CELL)
        self.assertTrue((out[row - 1:row + 2, R.ME[0] // R.CELL] == 2).any())
        # turned by 90 degrees (Google heading east): the road now runs up the screen, left of the rider
        out = R.decode(blend.compose(empty, w, osm.Sim(theta=np.pi / 2), (lat0, lon0), m_per_px=1.0))
        col = int((R.ME[0] - 120 / mpw) // R.CELL)
        self.assertTrue((out[R.ME[1] // R.CELL, col - 1:col + 2] == 2).any())

    def test_google_route_stays_on_top(self):
        w = blend.WorldMap(21.0, 105.8, size=200, res=2.0)
        w.c[:] = 2
        g = np.zeros((R.GRID, R.GRID), np.uint8)
        g[50, 77] = 3
        out = R.decode(blend.compose(R.encode(g), w, osm.Sim(), (21.0, 105.8), 1.0))
        self.assertEqual(out[50, 77], 3)


if __name__ == "__main__":
    unittest.main()
