"""Yandex Maps navigation screen reader (reference for the iPhone ReplayKit source; Master, 2026-12-22).

Same output as gscreen.read (a gscreen.Screen), so the rest of the Google-screen pipeline (scale fitted on the
map, route matched to OSM, guidance text) works unchanged. Found on Yandex's dark navigation screen:
  - the manoeuvre banner: a blue (23,103,255) rounded box at the top left, white arrow + "230 м";
  - the position marker: a red (255,68,53) disc in a white ring, with a small red heading tip;
  - the route: a lilac (166,166,248) dashed line with a dark edge (green/yellow/red traffic lines are ignored);
  - the footer "Ещё 5 мин • 420 м" (text from Vision OCR, parsed by parse_footer).
North-up and heading-up views both work: the caller turns the picture by the route / the rider's course.
Calibrated on four 1170x2532 screenshots (walking route, Moscow, night theme); other sizes scale from the width.
"""
from __future__ import annotations

import math
import re

import numpy as np

from gscreen import REF_W, Box, Screen, classify_arrow, glyph, rgb, route_points

FOOTER_AT = 0.875          # the footer card starts below this fraction of the height
PUCK_MIN = 1200            # red disc pixels at REF_W (about 57 px across)
PUCK_MAX = 4500


def banner_mask(a):
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    return (r < 70) & (g > 75) & (g < 135) & (b > 230)


def route_mask(a):
    """The lilac route dashes; not the blue banner, the blue POI labels (115,126,202) nor traffic colours."""
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    return (b > 225) & (r > 140) & (r < 200) & (g > 135) & (g < 195) & (abs(r - g) < 20)


def red_mask(a):
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    return (r > 225) & (g < 105) & (b < 95)


def find_banner(a) -> Box | None:
    """The blue box at the top left: rows of banner blue wider than a fifth of the screen, in the top 20 %."""
    H, W = a.shape[:2]
    m = banner_mask(a[: int(H * 0.2)])
    rows = m.sum(1)
    wide = np.where(rows > W * 0.2)[0]
    if len(wide) == 0:
        return None
    y0 = y1 = int(wide[0])
    while y1 + 1 < len(rows) and rows[y1 + 1] > W * 0.1:
        y1 += 1
    if (y1 - y0) < 40 * W / REF_W:
        return None
    cols = np.where(m[y0:y1 + 1].sum(0) > (y1 - y0) * 0.5)[0]
    return Box(int(cols[0]), y0, int(cols[-1]), y1)


def _blobs(m, step: int = 2):
    """Connected blobs of a mask looked at in step x step cells: (cells, (cx, cy), (x0, y0, x1, y1)) in pixels."""
    H, W = m.shape
    h2, w2 = H // step, W // step
    g = m[:h2 * step, :w2 * step].reshape(h2, step, w2, step).any(axis=(1, 3))
    seen = np.zeros_like(g)
    out = []
    for y0, x0 in zip(*np.nonzero(g)):
        if seen[y0, x0]:
            continue
        stack, cells = [(y0, x0)], []
        seen[y0, x0] = True
        while stack:
            y, x = stack.pop()
            cells.append((y, x))
            for yy, xx in ((y - 1, x), (y + 1, x), (y, x - 1), (y, x + 1)):
                if 0 <= yy < h2 and 0 <= xx < w2 and g[yy, xx] and not seen[yy, xx]:
                    seen[yy, xx] = True
                    stack.append((yy, xx))
        ys = [c[0] for c in cells]
        xs = [c[1] for c in cells]
        n = len(cells)
        out.append((n, (step * sum(xs) / n + step / 2, step * sum(ys) / n + step / 2),
                    (step * min(xs), step * min(ys), step * max(xs) + step, step * max(ys) + step)))
    return out


def find_puck(a, top: int, bottom: int) -> tuple[float, float] | None:
    """The red disc with a white ring round it (the "Я Карты" pill, the red badges, traffic jams and red POI icons
    have no ring or are not round)."""
    H, W = a.shape[:2]
    m = red_mask(a)
    m[:top] = False
    m[bottom:] = False
    k2 = (W / REF_W) ** 2
    white = (a[..., 0] > 235) & (a[..., 1] > 235) & (a[..., 2] > 235)
    best = None
    for n, (cx, cy), (x0, y0, x1, y1) in _blobs(m):
        area = n * 4
        bw, bh = x1 - x0, y1 - y0
        if not PUCK_MIN * k2 <= area <= PUCK_MAX * k2 or not 0.75 <= bw / max(1, bh) <= 1.33:
            continue
        r = (bw + bh) / 4
        ring = [white[int(cy + 1.3 * r * math.sin(t)), int(cx + 1.3 * r * math.cos(t))]
                for t in np.linspace(0, 2 * math.pi, 24, endpoint=False)
                if 0 <= cy + 1.3 * r * math.sin(t) < H and 0 <= cx + 1.3 * r * math.cos(t) < W]
        share = sum(ring) / max(1, len(ring))
        if share >= 0.6 and (best is None or share > best[0]):
            best = (share, (float(cx), float(cy)))
    return None if best is None else best[1]


def read(img) -> Screen:
    a = rgb(img)
    H, W = a.shape[:2]
    s = Screen()
    s.banner = find_banner(a)
    if s.banner:
        s.arrow = classify_arrow(glyph(a, s.banner, 0.0, 0.3))
    top = int(H * 0.04)              # status bar; the route may run up beside the banner
    bottom = int(H * FOOTER_AT)
    s.puck = find_puck(a, top, bottom)
    if s.puck is not None:
        s.route_px = route_points(a, s.puck, top, bottom, mask=route_mask(a), below_ok=True)
    return s


# ---- text from Vision OCR (Russian UI) --------------------------------------------------------------------------

_UNITS = [(re.compile(r"(?<=\d)\s*км(?![а-яё])", re.I), " km"), (re.compile(r"(?<=\d)\s*мин(?![а-яё])", re.I), " min"),
          (re.compile(r"(?<=\d)\s*ч(?![а-яё])\.?", re.I), " h"), (re.compile(r"(?<=\d)\s*м(?![а-яё])", re.I), " m")]


def latin_units(line: str) -> str:
    """Yandex's Russian units turned into the ones gscreen's parsers read: "230 м" -> "230 m",
    "Ещё 1 ч 5 мин • 12 км" -> "Ещё 1 h 5 min • 12 km". Done in the broadcast extension before the report is sent."""
    out = line.replace("\u00a0", " ")
    for r, u in _UNITS:
        out = r.sub(u, out)
    return out
