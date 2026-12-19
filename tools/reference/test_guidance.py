"""Guidance engine + MapKit adapter tests; optional end-to-end run into nav-dyn on the SDK simulator
(NAV_DYN_SIM, SDK_ROOT)."""
import json
import math
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest

import fixtures
import frames
import guidance as gd
import navcontract as nc


def run_trip(rj, **kw):
    g = gd.Guidance(gd.route_from_mapkit(rj))
    per_fix = [g.update(f) for f in fixtures.trace(rj, **kw)]
    return g, per_fix


def of(kind, msgs):
    return [m for m in msgs if m[0] == kind]


class Geometry(unittest.TestCase):
    def test_turn_classification(self):
        cases = {0: "straight", 15: "straight", 30: "keep_right", -30: "keep_left", 90: "right", -90: "left",
                 150: "sharp_right", -150: "sharp_left", 178: "uturn", -179: "uturn"}
        for angle, kind in cases.items():
            self.assertEqual(gd.classify(angle), kind, angle)
        self.assertEqual(gd.turn_angle(350, 80), 90)
        self.assertEqual(gd.turn_angle(10, 280), -90)

    def test_manoeuvres_from_mapkit_geometry(self):
        rj = fixtures.mapkit_route_json(((0, 300), (90, 400), (0, 250), (-60, 200)), ("A", "B", "C", "D"))
        _, line, mans = gd.build(gd.route_from_mapkit(rj))
        self.assertAlmostEqual(line.length, 1150, delta=1)
        self.assertEqual([(round(m.s), m.kind, m.road) for m in mans],
                         [(300, "right", "B"), (700, "left", "C"), (950, "left", "D"), (1150, "arrive", "D")])

    def test_text_hints(self):
        self.assertEqual(gd.text_kind("Tại vòng xuyến, đi theo lối ra thứ 2"), ("roundabout", 2))
        self.assertEqual(gd.text_kind("At the roundabout, take the 3rd exit"), ("roundabout", 3))
        self.assertEqual(gd.text_kind("Rẽ phải vào Nguyễn Huệ"), (None, 0))
        self.assertEqual(gd.road_from("Rẽ phải vào Nguyễn Huệ"), "Nguyễn Huệ")
        self.assertEqual(gd.road_from("Turn left onto Ham Nghi Street."), "Ham Nghi Street")

    def test_projection_roundtrip(self):
        p = gd.Projection(*fixtures.ORIGIN)
        lat, lon = p.latlon(1234.5, -678.9)
        x, y = p.xy(lat, lon)
        self.assertAlmostEqual(x, 1234.5, places=3); self.assertAlmostEqual(y, -678.9, places=3)


class Trip(unittest.TestCase):
    def test_full_trip(self):
        g, per_fix = run_trip(fixtures.mapkit_route_json())
        msgs = [m for batch in per_fix for m in batch]
        self.assertEqual(g.state, "arrived")
        self.assertEqual([m[4] for m in of(nc.ALERT, msgs)], [1, 2, 1, 2, 4])  # pre/now x2, arrive
        man = [(m[4], struct.unpack("<I", m[6:10])[0]) for m in of(nc.MANEUVER, msgs)]
        self.assertEqual(man[0][0], nc.KINDS["right"])
        self.assertEqual(man[-1], (nc.KINDS["arrive"], 0))
        # distance to the right turn shrinks monotonically while approaching it (noise 4 m)
        right = [d for k, d in man if k == nc.KINDS["right"]]
        self.assertTrue(all(b <= a + 1 for a, b in zip(right, right[1:])), right)
        for m in msgs:
            self.assertLessEqual(len(m), nc.MSG_MAX)
        self.assertLessEqual(max(len(b) for b in per_fix), 4)  # at most 4 messages per fix (watch inbox)

    def test_heading_up_map(self):
        rj = fixtures.mapkit_route_json()
        g = gd.Guidance(gd.route_from_mapkit(rj))
        tr = fixtures.trace(rj, noise_m=0)
        for f in tr[:20]:  # 152 m along the first (northbound) leg
            g.update(f)
        pts = g.map_points()
        ahead = [p for p in pts if p[1] > 0]
        self.assertTrue(all(abs(x) <= 1 for x, y in ahead if y < 140), pts)       # straight up first
        self.assertTrue(any(x > 100 and abs(y - 148) < 5 for x, y in ahead), pts)  # then off to the right
        self.assertTrue(any(y < 0 for x, y in pts))                                 # a little behind

    def test_off_route_requests_reroute_once(self):
        rj = fixtures.mapkit_route_json()
        g = gd.Guidance(gd.route_from_mapkit(rj))
        msgs = []
        for f in fixtures.trace(rj, noise_m=2, detour=(100, 220, 80)):
            msgs += g.update(f)
            if g.needs_reroute:
                break
        self.assertEqual(g.state, "rerouting")
        self.assertEqual([m[4] for m in of(nc.ALERT, msgs)][-1], nc.ALERTS["reroute"])
        st = of(nc.STATUS, msgs)[-1]
        self.assertEqual(st[4], nc.STATES["rerouting"])
        self.assertEqual(st[11], gd.SOURCE_IDS["apple_mapkit"])
        # the app fetches a new route from where the rider is; guidance resumes
        g.set_route(gd.route_from_mapkit(fixtures.mapkit_route_json(((90, 300), (0, 200)), ("X", "Y"))))
        self.assertEqual((g.state, g.needs_reroute), ("enroute", False))

    def test_gps_jitter_does_not_trigger_reroute(self):
        g, _ = run_trip(fixtures.mapkit_route_json(), noise_m=8, seed=3)
        self.assertEqual(g.state, "arrived")

    def test_bad_input(self):
        with self.assertRaises(ValueError):
            gd.route_from_mapkit({"steps": []})
        with self.assertRaises(ValueError):
            gd.build(gd.Route([gd.Step([(10.0, 106.0)])]))


SIM, SDK = os.environ.get("NAV_DYN_SIM"), os.environ.get("SDK_ROOT")


@unittest.skipUnless(SIM and SDK, "set NAV_DYN_SIM and SDK_ROOT")
class EndToEndSimulator(unittest.TestCase):
    """MapKit-shaped route -> guidance engine -> contract v0 -> nav-dyn in the SDK simulator, 1 fix per second."""

    def test_trip_on_watch(self):
        rj = fixtures.mapkit_route_json()
        g = gd.Guidance(gd.route_from_mapkit(rj))
        enc_settings = nc.Encoder(60000).settings(True)
        lines, shots = [f"mx {enc_settings.hex()}"], {}
        for i, f in enumerate(fixtures.trace(rj)):
            for m in g.update(f):
                lines.append("mx " + m.hex())
            if i in (12, 60):
                lines.append("wait 300"); lines.append(f"shot fix{i}"); shots[f"fix{i}"] = i
                lines.append("wait 700")
            else:
                lines.append("wait 1000")
        last_seq = g.enc.seq - 1
        with tempfile.TemporaryDirectory() as d:
            d = Path(d)
            (d / "s.txt").write_text("\n".join(lines) + "\n")
            subprocess.run([SIM, "--headless", "--frames", str(d), "--script", str(d / "s.txt"), "--store",
                            str(d / "store"), "--fresh", "--wall", "120000"], env=dict(os.environ, WP2_SIM_ROOT=SDK),
                           capture_output=True, timeout=180)
            log = [json.loads(l) for l in (d / "log.jsonl").read_text().splitlines() if l]
            acks = {a.seq: a for a in (nc.parse_ack(bytes.fromhex(e["hex"])) for e in log if e.get("ev") == "send")}
            self.assertEqual(frames.check(frames.read_png((d / "fix12.png").read_bytes()),
                                          {"arrow": "right", "banner": False}), (True, unittest.mock.ANY))
            self.assertEqual(frames.check(frames.read_png((d / "fix60.png").read_bytes()),
                                          {"arrow": "left", "banner": False}), (True, unittest.mock.ANY))
            final = acks[last_seq]
            self.assertEqual((final.state, final.kind, final.stale, final.played, final.failed),
                             (nc.STATES["arrived"], nc.KINDS["arrive"], False, 5, 0))
            self.assertFalse(any(a.stale for a in acks.values()))


import unittest.mock  # noqa: E402

if __name__ == "__main__":
    unittest.main()
