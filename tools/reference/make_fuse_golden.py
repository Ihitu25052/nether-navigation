"""Cases for the Swift twins of roadnames.py, Junction.find(on_street) and vector.fuse_route (fuse-golden.json)."""
import json
import math
import pathlib

import junction as J
import roadnames as R
import vector as V

OUT = pathlib.Path(__file__).resolve().parents[2] / "ios/NavCore/Tests/NavCoreTests/fuse-golden.json"

PAIRS = [("ул. Кольская", "Кольская улица"), ("Nguyễn Huệ", "Đường Nguyễn Huệ"), ("Liên Hà", "Ngõ Liên Hà"),
         ("пр-д Нансена", "проезд Нансена"), ("Кольская", "улица Кольская"), ("Ngõ 5", "ngõ 5"),
         ("Ёлочная ул.", "Елочная улица"), ("ул. Кольская", "Енисейская улица"), ("phố Huế", "Hàng Bài"),
         ("Ngõ 5", "Ngõ 7"), ("ул.", "улица"), ("", "Кольская улица"), ("Phố Huế", "PHỐ HUẾ"),
         ("Lê Duẩn", "Le Duan"), ("1-я ул. Бебеля", "1-я улица Бебеля"), ("Main St", "Main Street")]


def junction_cases():
    lines = [[(0, 0), (0, 100), (0, 110), (0, 200)], [(0, 100), (150, 100)], [(0, 110), (150, 110)],
             [(0, 60), (-100, 60)], [(0, 100), (-120, 100)]]
    named = [(["Кольская улица"], [(0, 100), (150, 100)]), (["Енисейская улица", "Yeniseyskaya"], [(0, 110), (150, 110)]),
             (["Снежная улица"], [(0, 60), (-100, 60)])]
    out = []
    for road, kind, dist in [("ул. Кольская", "right", 108), ("ул. Енисейская", "right", 104), ("", "right", 108),
                             ("ул. Снежная", "right", 108), ("ул. Снежная", "left", 70), ("ул. Кольская", "left", 100)]:
        j = J.find(J.Graph(lines), (0, 0), 0.0, kind, dist, R.on_street(road, named))
        out.append({"road": road, "kind": kind, "dist": dist,
                    "node": None if j is None else list(j.node), "exit": None if j is None else j.exit})
    return {"lines": [[list(p) for p in ln] for ln in lines], "named": [[n, [list(p) for p in ln]] for n, ln in named],
            "cases": out}


def fuse_cases():
    roads = [[(0, 0), (100, 0)], [(160, 0), (300, 0)], [(100, 0), (100, -150)], [(160, 0), (220, 80), (260, 200)]]
    googles = [[(0, 4), (100, 4), (100, 54), (160, 54), (160, -8), (300, -8)],
               [(0, 5), (150, 5), (150, 80)],
               [(3, -2), (97, -3), (103, -60), (104, -140)],
               [(-5, 1), (162, 3), (221, 84), (258, 196)],
               [(0, 30), (80, 32)]]
    out = []
    for g in googles:
        f, share = V.fuse_route(g, roads)
        out.append({"google": [list(p) for p in g], "out": [list(p) for p in f], "share": round(share, 9)})
    return {"roads": [[list(p) for p in ln] for ln in roads], "cases": out}


SCALE_PX = [(0, 0), (0, 60), (0, 130), (90, 130), (200, 135)]   # Google's route in pixels (x right, y ahead)
SCALE_ROADS = [[(-100, 0), (0, 0), (0, 52), (0, 200)], [(-100, 52), (0, 52), (300, 52)], [(0, 113), (300, 113)],
               [(30, -50), (30, 200)]]


def scale_case():
    at = lambda k: [(x * k, y * k) for x, y in SCALE_PX]  # noqa: E731
    return {"px": [list(p) for p in SCALE_PX], "roads": [[list(p) for p in ln] for ln in SCALE_ROADS],
            "steps": list(V.SCALE_STEPS), "k": V.fit_scale(at, SCALE_ROADS),
            "short_k": V.fit_scale(lambda k: [(0.0, 0.0), (0.0, 30 * k)], SCALE_ROADS)}


def main():
    js = {"pairs": [[a, b, R.same(a, b)] for a, b in PAIRS],
          "core": {a: sorted(R.core(a)) for a, _ in PAIRS},
          "junction": junction_cases(), "fuse": fuse_cases(), "scale": scale_case()}
    OUT.write_text(json.dumps(js, ensure_ascii=False, indent=1) + "\n")
    print(OUT)
    for a, b, s in js["pairs"]:
        print(s, a, "|", b)
    for c in js["junction"]["cases"]:
        print(c)
    print("scale", js["scale"]["k"], js["scale"]["short_k"])
    for c in js["fuse"]["cases"]:
        print(c["share"], c["out"][:4], "...", c["out"][-2:])


if __name__ == "__main__":
    main()
