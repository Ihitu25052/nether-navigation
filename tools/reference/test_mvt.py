import gzip
import json
import pathlib
import unittest

import mvt

GOLDEN = pathlib.Path(__file__).resolve().parents[2] / "ios/NavCore/Tests/NavCoreTests/mvt-golden.json"


class Mvt(unittest.TestCase):
    def setUp(self):
        self.g = json.loads(GOLDEN.read_text())
        self.data = bytes.fromhex(self.g["tile"])

    def test_golden(self):
        roads = mvt.decode_roads(self.data, self.g["z"], self.g["x"], self.g["y"])
        self.assertEqual([[c, [[round(a, 9), round(b, 9)] for a, b in p]] for c, p in roads], self.g["roads"])

    def test_gzip_and_classes(self):
        roads = mvt.decode_roads(gzip.compress(self.data), self.g["z"], self.g["x"], self.g["y"])
        self.assertEqual(sorted(c for c, _ in roads), [0, 1, 1, 2, 2])   # no footway, nothing outside the tile

    def test_tiles_around(self):
        t = mvt.tiles_around(21.0285, 105.8542)
        x, y = mvt.tile_xy(21.0285, 105.8542)
        self.assertEqual(t[0], (int(x), int(y)))
        self.assertTrue(4 <= len(t) <= 9)
        lat, lon = mvt.latlon(14, int(x), int(y), 4096, (x % 1) * 4096, (y % 1) * 4096)
        self.assertAlmostEqual(lat, 21.0285, places=6)
        self.assertAlmostEqual(lon, 105.8542, places=6)

    def test_names(self):
        names = mvt.decode_names(self.data, self.g["z"], self.g["x"], self.g["y"])
        self.assertEqual([n for n, _ in names], [["Кольская улица", "Kolskaya"], ["Енисейская улица"]])
        self.assertEqual([[n, [[round(a, 9), round(b, 9)] for a, b in p]] for n, p in names], self.g["names"])

    def test_url(self):
        self.assertEqual(mvt.tile_url("https://t/p/v1/{z}/{x}/{y}.pbf", 14, 1, 2), "https://t/p/v1/14/1/2.pbf")


if __name__ == "__main__":
    unittest.main()
