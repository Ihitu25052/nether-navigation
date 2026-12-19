"""blend-golden.json for NavCore BlendTests: a synthetic Apple picture and OSM lines into a small WorldMap, and the
watch picture composed through a fixed fit over a synthetic Google frame. No real map pictures go into git."""
import base64
import json
import pathlib
import zlib

import numpy as np

import blend
import gscreen as g
import make_apple_golden
import make_gscreen_golden as mg
import osm
import raster

OUT = pathlib.Path(__file__).resolve().parents[2] / "ios/NavCore/Tests/NavCoreTests/blend-golden.json"
LAT0, LON0 = 21.0285, 105.8542


def main():
    tile = make_apple_golden.picture()
    w = blend.WorldMap(LAT0, LON0, size=500, res=2.0)
    w.add_apple(np.asarray(tile), LAT0 + 0.0005, LON0 - 0.0007)
    ways = [[(LAT0 - 0.002, LON0 - 0.003), (LAT0 + 0.002, LON0 + 0.001), (LAT0 + 0.003, LON0 + 0.004)]]
    w.add_ways(ways)
    name, night, arrow, then, route = mg.CASES[1]
    im = mg.frame(night, arrow, then, route)
    gpic = raster.frame(im, g.read(im))
    sim = osm.Sim(0.93, 0.41, 35.0, -60.0)
    anchor = (LAT0 + 0.0011, LON0 + 0.0004)
    out = blend.compose(gpic, w, sim, anchor, 0.9)
    doc = {"tile_w": tile.size[0], "tile_h": tile.size[1],
           "tile": base64.b64encode(zlib.compress(tile.convert("RGBA").tobytes(), 9)).decode(),
           "tile_at": [LAT0 + 0.0005, LON0 - 0.0007], "lat0": LAT0, "lon0": LON0, "size": 500, "res": 2.0,
           "ways": [[list(p) for p in wy] for wy in ways],
           "world": base64.b64encode(zlib.compress(w.c.tobytes(), 9)).decode(),
           "google": base64.b64encode(gpic).decode(), "sim": [sim.s, sim.theta, sim.tx, sim.ty],
           "anchor": list(anchor), "mpp": 0.9, "out": base64.b64encode(out).decode()}
    OUT.write_text(json.dumps(doc))
    print(OUT, OUT.stat().st_size, np.bincount(w.c.ravel(), minlength=3), len(out),
          np.bincount(raster.decode(out).ravel(), minlength=4))


if __name__ == "__main__":
    main()
