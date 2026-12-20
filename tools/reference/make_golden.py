"""Writes ios/NavCore/Tests/NavCoreTests/golden.json: the Python reference's output, checked by the Swift tests."""
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).parent))
import fixtures  # noqa: E402
import guidance as gd  # noqa: E402
import navcontract as nc  # noqa: E402
import screen_guidance as sg  # noqa: E402


def trip(name, rj, **kw):
    g = gd.Guidance(gd.route_from_mapkit(rj))
    fixes = fixtures.trace(rj, **kw)
    out = []
    for f in fixes:
        msgs = g.update(f)
        out.append({"fix": [f.lat, f.lon, f.accuracy_m, f.speed_mps], "msgs": [m.hex() for m in msgs],
                    "needs_reroute": g.needs_reroute})
    _, line, mans = gd.build(gd.route_from_mapkit(rj))
    return {"name": name, "route": rj, "length": line.length,
            "maneuvers": [[m.s, m.kind, m.road, m.exit_no] for m in mans], "steps": out}


def contract():
    e = nc.Encoder(0x1234)
    v = [("maneuver", e.maneuver("left", 250, "Nguyễn Huệ", 0, 400, True)),
         ("maneuver_long_road", e.maneuver("roundabout", 1500, "Đường Cách Mạng Tháng Tám Quận 3", 2)),
         ("alert", e.alert("turn_now")),
         ("status", e.status("enroute", 7, 3200, 1)),
         ("settings", e.settings(False, 0, 200, 30)),
         ("query", e.query())]
    pts = [(i * 3 - 40, i * 7) for i in range(40)]
    for i, m in enumerate(e.map_segments(pts, 300)):
        v.append((f"map_{i}", m))
    lines = [[(i * 5 - 200, i * 9 - 100) for i in range(25)], [(-150, 40), (0, 45), (150, 60)],
             [(300, -10), (310, 200), (320, 320), (330, 330)]]
    for i, m in enumerate(e.roads(lines, 300)):
        v.append((f"roads_{i}", m))
    v.append(("roads_clear", e.roads([], 300)[0]))
    v.append(("motion", e.motion(-1234, 24, True, 1150, 420, 98)))
    v.append(("junction", e.junction(7, 180, [-92, 0, 88, 145], 2)))
    v.append(("junction_clear", e.junction(0, 0, [], 0)))
    ack = bytes.fromhex("81") + bytes(range(1, 21))
    a = nc.parse_ack(ack)
    return {"vectors": [[n, m.hex()] for n, m in v], "map_points": pts, "road_lines": lines,
            "ack": {"hex": ack.hex(), "fields": [a.seq, a.stale, a.vibrate_on, a.played, a.suppressed, a.msgs,
                                                 a.map_view, a.kind, a.dist_m, a.state, a.map_points, a.failed]},
            "ascii": [[s, nc.ascii_road(s).decode()] for s in ["Nguyễn Huệ", "Đinh Tiên Hoàng", "Lê Lợi ☕", ""]]}


def main():
    trips = [trip("basic", fixtures.mapkit_route_json()),
             trip("four_legs", fixtures.mapkit_route_json(((0, 300), (90, 400), (0, 250), (-60, 200)),
                                                          ("A", "B", "Đường C", "D"))),
             trip("detour", fixtures.mapkit_route_json(), detour=(350, 520, 80))]
    text = {"rt": [[s, list(gd.text_kind(s)), gd.road_from(s)] for s in [
        "Tại vòng xuyến, đi theo lối ra thứ 2", "At the roundabout, take the 3rd exit",
        "Rẽ phải vào Nguyễn Huệ", "Turn left onto Ham Nghi Street.", "Đi về phía bắc trên Lê Lợi", "Continue"]]}
    sgd = sg.ScreenGuidance()
    screen = [{"arrow": r.arrow, "banner_lines": r.banner_lines, "footer_lines": r.footer_lines, "puck": r.puck,
               "route": r.route, "roads": r.roads, "msgs": [m.hex() for m in sgd.update(r)]} for r in sg.synthetic_trip()]
    out = Path(__file__).resolve().parents[2] / "ios/NavCore/Tests/NavCoreTests/golden.json"
    out.write_text(json.dumps({"contract": contract(), "trips": trips, "text": text, "screen": screen}, ensure_ascii=False))
    print(out, out.stat().st_size)


if __name__ == "__main__":
    main()
