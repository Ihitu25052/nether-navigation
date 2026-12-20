import json
import pathlib
import unittest

import navcontract as nc
import vi_guide as g

GOLDEN = pathlib.Path(__file__).resolve().parents[2] / "ios/NavCore/Tests/NavCoreTests/vi-guide-golden.json"


class ViGuide(unittest.TestCase):
    def test_examples(self):
        self.assertEqual(g.guide("về phía ул. Кольская", "", 0), "Đi thẳng về phía phố Kolskaya")
        self.assertEqual(g.guide("ул. Кольская", "", 2), "Rẽ phải vào phố Kolskaya")
        self.assertEqual(g.guide("", "", 8, 2), "Vào vòng xuyến, lối ra thứ 2")
        self.assertEqual(g.guide("Rẽ phải vào Lê Văn Lương", "", 2), "Rẽ phải vào Lê Văn Lương")
        self.assertEqual(g.guide("Turn left onto Main St", "", 1), "Rẽ trái vào Main St")

    def test_cut_whole_letters(self):
        t = g.cut("ệ" * 100)
        self.assertLessEqual(len(t.encode()), g.GUIDE_MAX)
        self.assertEqual(t, "ệ" * 40)

    def test_merge(self):
        self.assertEqual(g.merge_ocr("về phía yn. Konbckag", "ве phia ул. Кольская"), "về phía ул. Кольская")
        self.assertEqual(g.merge_ocr("Rẽ phải vào Lê Lợi", "Pe phai vao Le Loi"), "Rẽ phải vào Lê Lợi")

    def test_golden_fresh(self):
        js = json.loads(GOLDEN.read_text())
        enc = nc.Encoder()
        for c in js["cases"]:
            self.assertEqual(g.guide(c["instruction"], c["road"], c["kind"], c["exit"]), c["text"])
            self.assertEqual(enc.guide(c["text"]).hex(), c["msg"])
        msg = bytes.fromhex(js["cases"][0]["msg"])
        self.assertEqual(msg[0], nc.GUIDE)
        self.assertLessEqual(len(msg), nc.MSG_MAX)


if __name__ == "__main__":
    unittest.main()
