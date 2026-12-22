"""Draw text with the generated watch font tables (same decoding as nav-dyn), for a look before building."""
import re
import sys

from PIL import Image


def load(path):
    src = open(path).read()
    H = int(re.search(r"pub const H: i32 = (\d+);", src).group(1))
    codes = [int(v) for v in re.search(r"CODES: \[u16; \d+\] = \[(.*?)\];", src).group(1).split(", ")]
    meta = [tuple(int(x) for x in m) for m in re.findall(r"\((\d+), (\d+), (\d+), (-?\d+), (\d+), (\d+)\)", src)]
    bits = [int(v) for v in re.search(r"BITS: \[u8; \d+\] = \[(.*?)\];", src).group(1).split(", ")]
    return H, dict(zip(codes, meta)), bits


def draw(img, x, y, text, H, glyphs, bits):
    px = img.load()
    for ch in text:
        g = glyphs.get(ord(ch)) or glyphs[ord("?")]
        off, w, adv, x0, top, h = g
        for k in range(w * h):
            v = (bits[off + k // 4] >> (2 * (k % 4))) & 3
            if v:
                px[x + x0 + k % w, y + top + k // w] = (85 * v,) * 3
        x += adv
    return x


if __name__ == "__main__":
    H, g, b = load(sys.argv[1])
    lines = sys.argv[3:]
    im = Image.new("RGB", (480, (H + 4) * len(lines) + 8))
    for i, t in enumerate(lines):
        draw(im, 6, 4 + i * (H + 4), t, H, g, b)
    im.save(sys.argv[2])
    print("tops", min(m[4] for m in g.values()), "max bottom", max(m[4] + m[5] for m in g.values()))
