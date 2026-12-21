"""Vector map 1.0 (contract v0.5): tiles, packing, slots, pose and route messages."""
import math
import struct
import unittest

import fixtures
import navcontract as nc
import vector as v


def world():
    w = v.World()
    w.add_ways(fixtures.city_ways(), *fixtures.ORIGIN)
    return w


class Tiles(unittest.TestCase):
    def test_records_round_trip(self):
        w = world()
        data, ver = w.tile((0, 0))
        self.assertTrue(0 < len(data) <= v.TILE_BYTES)
        self.assertTrue(1 <= ver <= 255)
        lines = v.decode(data, 0, 0)
        for cls, pts in lines:
            for x, y in pts:
                self.assertTrue(0 <= x <= v.TILE_M and 0 <= y <= v.TILE_M)
        # majors first, then streets, then alleys
        order = [c for c, _ in lines]
        self.assertEqual(order, sorted(order))

    def test_cut_at_edge_joins(self):
        line = [(0, [(-100.4, 300.0), (100.6, 340.0)])]
        a = v.decode(v.tile_data(line, -1, 0), -1, 0)
        b = v.decode(v.tile_data(line, 0, 0), 0, 0)
        self.assertEqual(a[0][1][-1], b[0][1][0])
        self.assertEqual(a[0][1][-1][0], 0)

    def test_long_edges_are_stepped(self):
        data = v.tile_data([(1, [(10.0, 10.0), (900.0, 20.0)])], 0, 0)
        (cls, pts), = v.decode(data, 0, 0)
        self.assertEqual((pts[0], pts[-1]), ((10, 10), (900, 20)))
        self.assertTrue(all(abs(b[0] - a[0]) <= 127 for a, b in zip(pts, pts[1:])))

    def test_long_line_splits_into_records(self):
        pts = [(5.0 + 7 * i, 500.0 + (i % 2) * 5) for i in range(140)]
        data = v.tile_data([(2, pts)], 0, 0)
        lines = v.decode(data, 0, 0)
        self.assertGreater(len(lines), 2)
        for a, b in zip(lines, lines[1:]):
            self.assertEqual(a[1][-1], b[1][0])

    def test_pack(self):
        data, _ = world().tile((0, 0))
        bodies = v.pack(data)
        self.assertEqual(b"".join(bodies), data)
        self.assertTrue(all(len(b) <= v.REC_MAX for b in bodies))
        msgs = nc.Encoder().tile(0, -1, 1, 7, 2, data)
        self.assertTrue(all(len(m) <= nc.MSG_MAX for m in msgs))
        self.assertEqual(msgs[0][0], nc.TILE)
        self.assertEqual(struct.unpack_from("<hhBBBBB", msgs[-1], 4), (0, -1, 1, 7, 2, len(msgs) - 1, len(msgs)))

    def test_budget(self):
        data, _ = world().tile((0, 0))
        small = v.tile_data(world().lines, 0, 0, budget=600)
        self.assertLessEqual(len(small), 600)
        self.assertTrue(data.startswith(small[:6]))


class Slots(unittest.TestCase):
    def test_wanted(self):
        self.assertEqual(v.wanted(100, 100, None, 4)[0], (0, 0))
        w = v.wanted(500, 900, 0.0, 4)  # riding north near the top of tile (0, 0)
        self.assertEqual(w[:2], [(0, 0), (0, 1)])
        self.assertEqual(len(w), 4)

    def test_session_flow(self):
        w = world()
        s = v.Session(w)
        enc = nc.Encoder()
        msgs = s.messages(enc, 100, 100, 0.0, 8.0, 300, t=0)
        self.assertFalse(any(m[0] == nc.TILE for m in msgs))  # no TILES_HELD yet
        self.assertTrue(any(m[0] == nc.POSE for m in msgs))
        s.held(w.org, [(0, 0, 0)] * 4)
        msgs = s.messages(enc, 100, 100, 0.0, 8.0, 300, t=1)
        tiles = [m for m in msgs if m[0] == nc.TILE]
        self.assertEqual(struct.unpack_from("<hhBBB", tiles[0], 4)[:2], (0, 0))
        # in flight: nothing more until TILES_HELD or the timeout
        self.assertFalse(any(m[0] == nc.TILE for m in s.messages(enc, 100, 100, 0.0, 8.0, 300, t=2)))
        s.held(w.org, [(0, 0, w.tile((0, 0))[1])] + [(0, 0, 0)] * 3)
        tiles = [m for m in s.messages(enc, 100, 100, 0.0, 8.0, 300, t=3) if m[0] == nc.TILE]
        tx, ty, org, ver, slot = struct.unpack_from("<hhBBB", tiles[0], 4)
        self.assertEqual(slot, 1)
        self.assertNotEqual((tx, ty), (0, 0))

    def test_full_slots_replace_unwanted(self):
        w = world()
        s = v.Session(w)
        s.held(w.org, [(5, 5, 9), (0, 0, w.tile((0, 0))[1])])
        k, slot, _, _ = s.next_tile(100, 900, 0.0, 0)
        self.assertEqual((k, slot), ((0, 1), 0))

    def test_other_trip_frame_is_empty(self):
        w = world()
        s = v.Session(w)
        s.held((w.org + 1) % 256, [(0, 0, 33)] * 2)
        self.assertEqual(s.slots, [(0, 0, 0)] * 2)


class Messages(unittest.TestCase):
    def test_pose(self):
        m = nc.Encoder().pose(3, -12345, 67890, 3605, 812, 120, 300)
        self.assertEqual(len(m), 4 + 18)
        self.assertEqual(struct.unpack_from("<BiiHHHHB", m, 4), (3, -12345, 67890, 5, 812, 120, 300, 0))

    def test_route(self):
        pts = [(1000 + i * 10, -500 + i * 3) for i in range(60)]
        msgs = nc.Encoder().route(1, 4, pts)
        self.assertEqual(len(msgs), 3)
        self.assertTrue(all(len(m) <= nc.MSG_MAX for m in msgs))
        self.assertEqual(struct.unpack_from("<BBBBBii", msgs[1], 4), (1, 4, 1, 3, 27, 1000, -500))
        clear = nc.Encoder().route(1, 5, [])
        self.assertEqual(len(clear), 1)
        self.assertEqual(clear[0][8], 0)

    def test_route_points(self):
        r = [(0.0, float(i)) for i in range(0, 2000, 5)]
        pts = v.route_points(r)
        self.assertEqual(pts[0], (0, 0))
        self.assertLessEqual(pts[-1][1], 2000)
        self.assertGreaterEqual(pts[-1][1], 900)

    def test_tiles_held(self):
        b = bytes([0x82, 2, 2]) + struct.pack("<hhB", -1, 3, 17) + struct.pack("<hhB", 0, 0, 0)
        self.assertEqual(nc.parse_tiles_held(b), (2, [(-1, 3, 17), (0, 0, 0)]))

    def test_clean_traced(self):
        lat0, lon0 = 21.03, 105.85
        m = 1 / 111195.0
        k = m / math.cos(math.radians(lat0))
        zig = [(lat0 + (2 if i % 2 else -2) * m, lon0 + 10 * i * k) for i in range(11)]  # 100 m, +-2 m wobble
        stub = [(lat0, lon0), (lat0 + 20 * m, lon0)]                                    # 20 m spur
        bend = [(lat0, lon0), (lat0 + 50 * m, lon0), (lat0 + 50 * m, lon0 + 50 * k)]    # a real corner stays
        out = v.clean_traced([zig, stub, bend])
        self.assertEqual(len(out), 2)
        self.assertEqual(out[0], [zig[0], zig[-1]])
        self.assertEqual(out[1], bend)

    def test_auto_scale(self):
        self.assertEqual([v.auto_scale(d) for d in (None, 10, 49, 50, 99, 100, 149, 200, 260)],
                         [300, 60, 60, 100, 100, 200, 200, 300, 300])
        # Master: 500 m only above 60 km/h, and never close to the turn
        self.assertEqual([v.auto_scale(d, 70) for d in (None, 49, 149, 150, 400)], [500, 60, 200, 500, 500])
        self.assertEqual(v.auto_scale(None, 60), 300)

    def test_route_agrees_with_the_chip(self):
        # "về phía X, Sau đó rẽ phải": an OSM guess straight on loses to Google's line turning right
        osm = [(0, 0), (0, 200)]
        google = [(0, 0), (0, 40), (150, 45)]
        self.assertEqual(v.first_turn(google), 1)
        self.assertEqual(v.first_turn([(0, 0), (0, 40), (-150, 45)]), -1)
        self.assertEqual(v.first_turn(osm), 0)
        self.assertEqual(v.choose_route(osm, google, turn=1), (google, True))
        # Google's line read wrong (straight on) while OSM turns right as the chip says: OSM
        self.assertEqual(v.choose_route(google, osm, turn=1), (google, False))

    def test_snap_pose(self):
        roads = [(1, [(0.0, -200.0), (0.0, 200.0)]), (1, [(-200.0, 50.0), (200.0, 50.0)])]
        # moving north 8 m east of the north-south road, GPS course 10° off: on the road, heading the road's
        self.assertEqual(v.snap_pose(8.0, 0.0, 10.0, True, roads), (0.0, 0.0, 0.0))
        # going south on it: the road's bearing the other way round
        self.assertEqual(v.snap_pose(8.0, 0.0, 175.0, True, roads), (0.0, 0.0, 180.0))
        # near the crossing, heading east: the east-west road, not the nearer north-south one
        self.assertEqual(v.snap_pose(3.0, 42.0, 85.0, True, roads), (3.0, 50.0, 90.0))
        # too far: left as is
        self.assertEqual(v.snap_pose(30.0, 0.0, 0.0, True, roads), (30.0, 0.0, 0.0))
        # standing: nearest road, compass heading kept
        self.assertEqual(v.snap_pose(5.0, 0.0, 123.0, False, roads), (0.0, 0.0, 123.0))
        # the route drawn wins over a nearer road
        route = [(12.0, -100.0), (12.0, 100.0)]
        self.assertEqual(v.snap_pose(4.0, 0.0, 0.0, True, roads, route), (12.0, 0.0, 0.0))

    def test_choose_route(self):
        osm = [(0.0, 0.0), (0.0, 100.0), (100.0, 100.0)]
        near = [(2.0, 0.0), (3.0, 101.0), (100.0, 103.0)]          # Google's line a few metres off: OSM drawn
        other = [(0.0, 0.0), (0.0, 50.0), (-80.0, 60.0)]          # Google turns into a lane OSM lacks
        self.assertEqual(v.choose_route(osm, near), (osm, False))
        self.assertEqual(v.choose_route(osm, other), (other, True))
        self.assertEqual(v.choose_route([], near), (near, True))
        self.assertEqual(v.choose_route(osm, []), (osm, False))

    def test_fnv8(self):
        self.assertEqual(v.fnv8(b""), v.fnv8(b"") or 1)
        self.assertNotEqual(v.fnv8(b"abc"), 0)


if __name__ == "__main__":
    unittest.main()
