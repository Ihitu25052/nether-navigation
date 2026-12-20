"""vector-golden.json for NavCore VectorTests: tiles cut from a small invented city (trip-frame lines, after the
World's simplification), the tiles a rider wants, and the v0.5 messages."""
import json
import pathlib

import fixtures
import navcontract as nc
import vector as v

OUT = pathlib.Path(__file__).resolve().parents[2] / "ios/NavCore/Tests/NavCoreTests/vector-golden.json"


def main():
    w = v.World()
    w.add_ways(fixtures.city_ways(seed=5, size_m=1400), *fixtures.ORIGIN)
    lines = [[c, [[round(x, 6), round(y, 6)] for x, y in p]] for c, p in w.lines]
    flines = [(c, [tuple(q) for q in p]) for c, p in lines]
    tiles = []
    for k in [(0, 0), (-1, 0), (0, -1), (-1, -1), (2, 2)]:
        d = v.tile_data(flines, *k)
        tiles.append({"key": list(k), "hex": d.hex(), "ver": v.fnv8(d), "parts": [b.hex() for b in v.pack(d)],
                      "small": v.tile_data(flines, *k, budget=500).hex()})
    special = [[1, [[-100.4, 300.0], [100.6, 340.0]]], [1, [[10.0, 10.0], [900.0, 20.0]]],
               [2, [[5.0 + 7 * i, 500.0 + (i % 2) * 5] for i in range(140)]],
               [0, [[1023.5, -3.0], [-0.5, 1030.0]]], [1, [[200.0, -50.0], [200.0, 1100.0], [-40.0, 1100.0]]]]
    sp = [(c, [tuple(q) for q in p]) for c, p in special]
    special_tiles = [{"key": [tx, ty], "hex": v.tile_data(sp, tx, ty).hex()} for tx in (-1, 0) for ty in (-1, 0, 1)]
    wanted = [{"x": x, "y": y, "course": c, "slots": s, "want": [list(k) for k in v.wanted(x, y, c, s)]}
              for x, y, c, s in [(100.0, 100.0, None, 4), (500.0, 900.0, 0.0, 4), (-30.0, 1020.0, 270.0, 6),
                                 (2047.0, -1.0, 135.0, 9), (10.0, 10.0, 45.0, 1), (-700.0, -300.0, 200.0, 16)]]
    enc = nc.Encoder(start=7)
    data = bytes.fromhex(tiles[0]["hex"])
    msgs = {
        "tile": [m.hex() for m in enc.tile(-1, 2, 3, data and v.fnv8(data), 1, data)],
        "pose": enc.pose(3, -12345, 67890, 3605, 812, 120, 300).hex(),
        "route": [m.hex() for m in enc.route(3, 9, [(1000 + i * 10, -500 + i * 3) for i in range(60)])],
        "route_clear": [m.hex() for m in enc.route(3, 10, [])],
    }
    route_in = [(0.0, float(i)) for i in range(0, 1200, 5)] + [(float(i), 1200.0) for i in range(5, 300, 7)]
    out = {"lines": lines, "tiles": tiles, "special": special, "special_tiles": special_tiles, "wanted": wanted,
           "msgs": msgs, "fnv8": {h: v.fnv8(bytes.fromhex(h)) for h in ["", "00", "616263", tiles[1]["hex"][:200]]},
           "route_in": [list(p) for p in route_in], "route_out": [list(p) for p in v.route_points(route_in)],
           "classes": {h: v.classify(h) for h in ["primary", "trunk_link", "residential", "service", "track", "x"]}}
    OUT.write_text(json.dumps(out, separators=(",", ":")) + "\n")
    print(OUT, OUT.stat().st_size, "bytes", len(lines), "lines")


if __name__ == "__main__":
    main()
