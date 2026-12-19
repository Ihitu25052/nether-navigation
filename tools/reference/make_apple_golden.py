"""apple-golden.json for NavCore AppleRoadsTests: a synthetic picture in Apple's dark muted colours and what apple.py
reads from it. No real map pictures go into git."""
import base64
import json
import pathlib
import random
import zlib

import numpy as np
from PIL import Image, ImageDraw

import apple

OUT = pathlib.Path(__file__).resolve().parents[2] / "ios/NavCore/Tests/NavCoreTests/apple-golden.json"


def picture(seed=3, size=600):
    rnd = random.Random(seed)
    im = Image.new("RGB", (size, size), (34, 48, 67))
    d = ImageDraw.Draw(im)
    for _ in range(40):
        x, y = rnd.randint(0, size), rnd.randint(0, size)
        d.rectangle([x, y, x + rnd.randint(10, 50), y + rnd.randint(10, 40)], fill=(42, 58, 82))
    for c, w in [((58, 73, 94), 3), ((66, 81, 104), 5), ((71, 87, 111), 7)]:
        for _ in range(6):
            pts = [(rnd.randint(0, size), rnd.randint(0, size))]
            for _ in range(rnd.randint(1, 3)):
                pts.append((pts[-1][0] + rnd.randint(-250, 250), pts[-1][1] + rnd.randint(-250, 250)))
            d.line(pts, fill=c, width=w)
    return im


def main():
    im = picture()
    a = np.asarray(im)
    lat0, lon0 = 21.0285, 105.8542
    doc = {"w": im.size[0], "h": im.size[1], "zlib": base64.b64encode(zlib.compress(im.convert("RGBA").tobytes(), 9)).decode(),
           "lat0": lat0, "lon0": lon0, "lines": apple.lines_px(a),
           "ways": [[list(p) for p in w] for w in apple.ways(a, lat0, lon0)],
           "tiles": [list(p) for p in apple.tile_centres(lat0, lon0)]}
    assert len(doc["lines"]) >= 10, len(doc["lines"])
    OUT.write_text(json.dumps(doc, separators=(",", ":")))
    print(OUT, OUT.stat().st_size, len(doc["lines"]))


if __name__ == "__main__":
    main()
