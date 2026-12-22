"""Golden cases for the Swift twin of vi_guide.py and the GUIDE message (ios/NavCore/Tests/NavCoreTests)."""
import json
import pathlib

import navcontract as nc
import vi_guide as g

CASES = [("về phía у. Кольская", "", 0, 0), ("về phía yn. Кольская", "", 0, 0), ("về phía уn. Кольская", "", 0, 0),
         ("về phía ул. Кольская", "ул. Кольская", 0, 0), ("ул. Кольская", "ул. Кольская", 2, 0),
         ("Кольская ул.", "", 1, 0), ("Rẽ phải vào Lê Văn Lương", "Lê Văn Lương", 2, 0), ("", "", 8, 2),
         ("Проспект Мира", "", 4, 0), ("Мира", "", 11, 0), ("", "", 12, 0), ("", "", 17, 0), ("Ярославское ш., МКАД", "", 3, 0), ("", "", 9, 0), ("Đến Hồ Gươm", "", 9, 0),
         ("Большой Купавенский пр.", "", 2, 0), ("Щёлковское шоссе", "", 5, 0), ("Turn left onto Main St", "", 1, 0),
         ("Keep right toward Ленинградское шоссе", "", 4, 0), ("Make a U-turn", "", 7, 0), ("Arrive at Home", "", 9, 0),
         ("Nguyễn Trãi", "Nguyễn Trãi", 0, 0), ("", "Đường Láng", 7, 0), ("Tại vòng xuyến, đi theo lối ra thứ 3", "", 8, 3),
         ("ул. " + "Очень Длинное Название Улицы Которое Не Влезает " * 3, "", 2, 0)]
KIND_CASES = [("Tại vòng xuyến, đi theo lối ra thứ 2", "left"), ("Chếch sang phải vào Lê Lợi", "right"),
              ("Rẽ trái gấp vào X", "left"), ("Quay đầu", "left"), ("Giữ bên trái để đi tiếp", "straight"),
              ("Nhập vào QL1A", "straight"), ("Đi theo lối ra bên phải về phía MKAD", "right"),
              ("Điểm đến nằm bên phải", "straight"), ("về phía ул. Кольская", "straight"), ("Rẽ phải vào phố", "right"),
              ("ул. Кольская", "right"), ("Turn slight left onto X", None), ("Take exit 5", "right"),
              ("Đi phà qua sông", "straight"), ("At the roundabout, take the 3rd exit", None), ("", None)]
MERGES = [("về phía yn. Konbckag", "ве phia ул. Кольская"), ("Rẽ phải vào Lê Lợi", "Pe phai vao Le Loi"),
          ("yл. Kольcкaя", "ул. Кольская")]


def main():
    enc = nc.Encoder()
    cases = []
    for ins, road, kind, ex in CASES:
        text = g.guide(ins, road, kind, ex)
        cases.append({"instruction": ins, "road": road, "kind": kind, "exit": ex, "text": text,
                      "msg": enc.guide(text).hex()})
    merges = [{"vi": a, "ru": b, "out": g.merge_ocr(a, b)} for a, b in MERGES]
    kinds = []
    for t, a in KIND_CASES:
        k, ex = g.banner_kind(t, a)
        kinds.append({"text": t, "arrow": a, "kind": k, "exit": ex})
    out = pathlib.Path(__file__).resolve().parents[2] / "ios/NavCore/Tests/NavCoreTests/vi-guide-golden.json"
    out.write_text(json.dumps({"cases": cases, "merges": merges, "kinds": kinds}, ensure_ascii=False, indent=1) + "\n")
    print(out)
    for c in cases:
        print(c["text"])


if __name__ == "__main__":
    main()
