"""Synthetic Google-Maps-like frames + what gscreen.py reads from them, for the Swift twin's tests
(ios/NavCore/Tests/NavCoreTests/gscreen-golden.json). No real screenshots go into git."""
import base64
import json
from pathlib import Path
import sys
import zlib

from PIL import Image, ImageDraw

sys.path.insert(0, str(Path(__file__).parent))
import gscreen as g  # noqa: E402
import raster  # noqa: E402

TEAL, WHITE = (1, 95, 97), (255, 255, 255)


def frame(night: bool, arrow: str, then: str | None, route, w=390, h=844):
    bg = (26, 62, 94) if night else (246, 246, 242)
    line = (2, 231, 254) if night else (71, 13, 251)
    im = Image.new("RGB", (w, h), bg)
    d = ImageDraw.Draw(im)
    d.rounded_rectangle([8, 44, w - 8, 140], 12, fill=TEAL)
    if then:
        d.rounded_rectangle([8, 120, 125, 193], 12, fill=TEAL)
        d.rectangle([8, 120, 125, 140], fill=TEAL)
        d.text((20, 150), "Sau do", fill=WHITE)
        ox, oy = 92, 150   # icon box 20x20
        if then == "right":
            d.rectangle([ox, oy + 8, ox + 3, oy + 22], fill=WHITE)
            d.rectangle([ox, oy + 8, ox + 18, oy + 11], fill=WHITE)
            d.polygon([(ox + 14, oy + 2), (ox + 22, oy + 9), (ox + 14, oy + 16)], fill=WHITE)
        else:
            d.rectangle([ox + 18, oy + 8, ox + 21, oy + 22], fill=WHITE)
            d.rectangle([ox + 3, oy + 8, ox + 21, oy + 11], fill=WHITE)
            d.polygon([(ox + 7, oy + 2), (ox - 1, oy + 9), (ox + 7, oy + 16)], fill=WHITE)
    ax, ay = 38, 62
    if arrow == "straight":
        d.rectangle([ax - 2, ay + 8, ax + 2, ay + 34], fill=WHITE)
        d.polygon([(ax, ay), (ax - 10, ay + 12), (ax + 10, ay + 12)], fill=WHITE)
    else:
        s = 1 if arrow == "right" else -1
        d.rectangle([ax - 2, ay + 14, ax + 2, ay + 34], fill=WHITE)
        d.line([(ax, ay + 16), (ax + s * 14, ay + 16)], fill=WHITE, width=5)
        d.polygon([(ax + s * 12, ay + 8), (ax + s * 22, ay + 16), (ax + s * 12, ay + 24)], fill=WHITE)
    d.text((24, 110), "200m", fill=WHITE)
    road = (80, 105, 135) if night else (150, 166, 182)
    for r in ROADS:
        d.line(r, fill=road, width=5 if night else 7)
    d.line(route, fill=line, width=10)
    if not night:
        px, py = route[0]
        d.polygon([(px, py - 14), (px - 10, py + 10), (px + 10, py + 10)], fill=(13, 83, 255))
    return im


ROADS = [[(0, 300), (389, 330)], [(60, 200), (70, 800)], [(250, 560), (389, 700)], [(300, 220), (340, 600)]]

CASES = [
    ("day_straight_then_right", False, "straight", "right", [(195, 652), (195, 400), (330, 380)]),
    ("night_right", True, "right", None, [(195, 652), (195, 500), (380, 470)]),
    ("night_left_then_left", True, "left", "left", [(195, 652), (230, 450), (60, 420)]),
]


def main():
    out = []
    for name, night, arrow, then, route in CASES:
        im = frame(night, arrow, then, route)
        s = g.read(im)
        rgba = im.convert("RGBA").tobytes()
        out.append({"name": name, "w": im.size[0], "h": im.size[1],
                    "zlib": base64.b64encode(zlib.compress(rgba, 9)).decode(),
                    "want": {"arrow": arrow, "then": then},
                    "py": {"arrow": s.arrow, "then": s.then_arrow, "puck": s.puck, "route": s.route_px,
                           "banner": [s.banner.x0, s.banner.y0, s.banner.x1, s.banner.y1] if s.banner else None,
                           "map": g.map_metres(s, im.size[0]), "roads": s.roads_px,
                           "road_m": g.road_metres(s, im.size[0]),
                           "raster": base64.b64encode(raster.frame(im, s)).decode(),
                           "raster_zoom": base64.b64encode(raster.frame(im, s, zoom=1.3)).decode(),
                           "raster_centred": base64.b64encode(raster.frame(im, s, centre=True)).decode()}})
        assert len(s.roads_px) >= 3, (name, s.roads_px)
        assert s.arrow == arrow and s.then_arrow == then, (name, s.arrow, s.then_arrow)
    dst = Path(__file__).resolve().parents[2] / "ios/NavCore/Tests/NavCoreTests/gscreen-golden.json"
    dst.write_text(json.dumps(out))
    print(dst, dst.stat().st_size)


if __name__ == "__main__":
    main()
