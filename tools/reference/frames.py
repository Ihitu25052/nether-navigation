"""Panel-frame checks for nav-dyn (pure Python; QEMU PPM frames and simulator PNG shots).

Colours are classified by hue, not brightness: the QEMU panel is dimmed by the virtual backlight
(Stage 03C R01: peak channel 160), the simulator is not.
"""
from __future__ import annotations
import struct
import zlib

W = H = 466
# Interior points of the left / straight / right arrowheads (same geometry as Nav Probe, Stage 03C R02).
ARROW_SAMPLES = ((195, 207), (233, 120), (270, 207))
ARROWS = {"left": (True, False, False), "straight": (False, True, False), "right": (False, False, True),
          "none": (False, False, False)}
# Corners of the red NO DATA banner (x 133..333, y 36..76), away from its black text.
BANNER_SAMPLES = ((140, 40), (325, 40), (140, 70), (325, 70))


def is_mint(r, g, b):
    return g >= 64 and g >= 2 * r and 2 * g >= 3 * b


def is_red(r, g, b):
    return r >= 64 and r >= 2 * g + 16 and r >= 2 * b + 16


def is_cyan(r, g, b):
    return g >= 64 and b >= 64 and g >= 2 * r + 16 and b >= 2 * r + 16 and 3 * abs(g - b) <= max(g, b)


def pixel(rgb, x, y):
    i = (y * W + x) * 3
    return rgb[i], rgb[i + 1], rgb[i + 2]


def patch(rgb, x, y, test, need=7):
    """True if at least `need` of the 3x3 samples (2 px apart) around x,y pass `test`."""
    return sum(test(*pixel(rgb, x + dx, y + dy)) for dx in (-2, 0, 2) for dy in (-2, 0, 2)) >= need


def arrow_signature(rgb):
    return tuple(patch(rgb, x, y, is_mint) for x, y in ARROW_SAMPLES)


def banner(rgb):
    return all(patch(rgb, x, y, is_red) for x, y in BANNER_SAMPLES)


def route_hits(rgb, points):
    return [patch(rgb, x, y, is_cyan, need=5) for x, y in points]


def check(rgb, expect: dict) -> tuple[bool, dict]:
    """expect: arrow (left/straight/right/none), banner (bool), route_on / route_off (pixel lists)."""
    seen = {"arrow_signature": list(arrow_signature(rgb)), "banner": banner(rgb)}
    ok = True
    if "arrow" in expect:
        ok &= tuple(seen["arrow_signature"]) == ARROWS[expect["arrow"]]
    if "banner" in expect:
        ok &= seen["banner"] == expect["banner"]
    if "route_on" in expect:
        seen["route_on"] = route_hits(rgb, expect["route_on"])
        ok &= all(seen["route_on"])
    if "route_off" in expect:
        seen["route_off"] = route_hits(rgb, expect["route_off"])
        ok &= not any(seen["route_off"])
    return bool(ok), seen


def parse_ppm(data: bytes):
    magic, size, maximum, rgb = data.split(b"\n", 3)
    w, h = map(int, size.split())
    if magic != b"P6" or maximum.strip() != b"255" or (w, h) != (W, H) or len(rgb) != w * h * 3:
        raise ValueError("Expected complete 466 x 466 RGB panel frame")
    return rgb


def png_bytes(rgb: bytes, w: int = W, h: int = H) -> bytes:
    if len(rgb) != w * h * 3:
        raise ValueError("Invalid RGB frame")
    raw = b"".join(b"\0" + rgb[y * w * 3:(y + 1) * w * 3] for y in range(h))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 6)) + chunk(b"IEND", b""))


def read_png(data: bytes) -> bytes:
    """8-bit RGB or RGBA PNG (any filter) -> 466x466 RGB bytes. For simulator shots."""
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError("not a PNG")
    pos, idat, w, h, ctype = 8, b"", 0, 0, 0
    while pos < len(data):
        n, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + n]
        pos += 12 + n
        if kind == b"IHDR":
            w, h, depth, ctype, _, _, interlace = struct.unpack(">IIBBBBB", body)
            if depth != 8 or ctype not in (2, 6) or interlace:
                raise ValueError("unsupported PNG")
        elif kind == b"IDAT":
            idat += body
    bpp = 3 if ctype == 2 else 4
    raw, stride = zlib.decompress(idat), w * bpp
    out, prev = bytearray(), bytearray(stride)
    for y in range(h):
        f, line = raw[y * (stride + 1)], bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for i in range(stride):
            a = line[i - bpp] if i >= bpp else 0
            b, c = prev[i], (prev[i - bpp] if i >= bpp else 0)
            if f == 1: line[i] = (line[i] + a) & 255
            elif f == 2: line[i] = (line[i] + b) & 255
            elif f == 3: line[i] = (line[i] + (a + b) // 2) & 255
            elif f == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        prev = line
        out += line if bpp == 3 else b"".join(line[i:i + 3] for i in range(0, stride, 4))
    if (w, h) != (W, H):
        raise ValueError(f"frame {w}x{h}")
    return bytes(out)
