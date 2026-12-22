"""Google Maps navigation screen reader (reference for the iPhone ReplayKit source, route source "google_screen").

Pure numpy + Pillow, no OCR: text comes from Apple Vision on the phone, and the parsers below turn that text into
data. From one screenshot of Google Maps (iOS, day mode, Vietnamese UI) it finds:
  - the instruction banner (dark teal) and the "Sau đó" chip under it;
  - the turn arrow in each, classified from its shape (straight / left / right, more kinds once samples exist);
  - the route line (violet) relative to the position puck (blue), heading-up, for the watch's mini map.
Text parsers read the banner ("200 m", "về phía ул. Кольская", "Rẽ phải vào Nguyễn Huệ") and the footer
("5 phút", "1,6 km · 14:22").
Calibrated on two screenshots from an iPhone with a 1170x2532 screen; other sizes are scaled from the width.
"""
from __future__ import annotations
from dataclasses import dataclass, field
import math
import re

try:  # pixel functions only; the text parsers and map maths work without numpy (virtual lab)
    import numpy as np
except ImportError:  # pragma: no cover
    np = None

REF_W = 1170


@dataclass
class Box:
    x0: int
    y0: int
    x1: int
    y1: int

    @property
    def w(self) -> int:
        return self.x1 - self.x0 + 1

    @property
    def h(self) -> int:
        return self.y1 - self.y0 + 1


@dataclass
class Screen:
    banner: Box | None = None
    chip: Box | None = None              # "Sau đó" (then) under the banner
    arrow: str | None = None             # banner arrow kind
    then_arrow: str | None = None        # chip arrow kind
    puck: tuple[float, float] | None = None
    route_px: list[tuple[int, int]] = field(default_factory=list)  # ordered from the puck, screen pixels
    roads_px: list[list[tuple[int, int]]] = field(default_factory=list)  # other roads, pixel polylines


def rgb(img) -> np.ndarray:
    a = np.asarray(img.convert("RGB") if hasattr(img, "convert") else img)
    return a.astype(np.int16)


def teal_mask(a):
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    return (r < 40) & (g > 60) & (g < 125) & (b > 60) & (b < 130) & (abs(g - b) < 15)


def route_mask(a):
    """Route line: violet in day mode, cyan in night mode."""
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    violet = (b > 200) & (r < 130) & (g < 70) & (b - r > 120)
    # (40,200,230) VN night; (106,228,251) RU night, but not the (101,216,255) street-name bubble
    cyan = ((r < 90) & (g > 190) & (b > 210)) | ((r >= 95) & (r <= 120) & (g >= 224) & (g <= 236) & (b >= 242))
    return violet | cyan


def puck_mask(a):
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    return (r < 50) & (g > 60) & (g < 120) & (b > 235)


def halo_mask(a):
    """The blue disc around the night marker (shown when the map is not following, e.g. standing)."""
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    return (b > 150) & (b - r > 90) & (g < 125) & (r < 100) & (b - g > 60)


HALO_MIN = 8000    # disc pixels at REF_W
HALO_SPREAD = 0.09  # the disc is compact: spread (std) under this fraction of the width


def white_mask(a):
    return (a[..., 0] > 200) & (a[..., 1] > 200) & (a[..., 2] > 200)


def find_banner(a) -> tuple[Box | None, Box | None]:
    """Main banner: teal rows wider than half the screen; chip: teal rows below it, narrower."""
    H, W = a.shape[:2]
    t = teal_mask(a[: H // 2])
    rows = t.sum(1)
    wide = np.where(rows > W * 0.6)[0]
    if len(wide) == 0:
        return None, None
    y0 = int(wide[0])
    y1 = y0
    while y1 + 1 < len(rows) and rows[y1 + 1] > W * 0.6:
        y1 += 1
    cols = np.where(t[y0:y1 + 1].sum(0) > (y1 - y0) * 0.5)[0]
    banner = Box(int(cols[0]), y0, int(cols[-1]), y1)
    chip = None
    y = y1 + 1
    narrow = []
    while y < len(rows) and W * 0.1 < rows[y] <= W * 0.6:
        narrow.append(y)
        y += 1
    if len(narrow) > 20:
        cy0, cy1 = narrow[0], narrow[-1]
        cc = np.where(t[cy0:cy1 + 1].sum(0) > (cy1 - cy0) * 0.5)[0]
        chip = Box(int(cc[0]), cy0, int(cc[-1]), cy1)
    return banner, chip


def corner(a) -> int:
    """Corner radius margin of Google's cards, in pixels of this screenshot."""
    return round(36 * a.shape[1] / REF_W)


def glyph(a, box: Box, x_from: float, x_to: float) -> np.ndarray | None:
    """White pixels inside part of a box (fractions of its width), cropped to their bounds."""
    r = corner(a)  # rounded corners show the map through: stay inside them
    sub = white_mask(a[box.y0 + r:box.y1 + 1 - r, max(box.x0 + r, box.x0 + int(box.w * x_from)):box.x0 + int(box.w * x_to)])
    ys, xs = np.where(sub)
    if len(xs) < 30:
        return None
    sub = sub[ys.min():ys.max() + 1]
    # the arrow is the top block of rows; the distance ("200m") may sit under it after a clear gap.
    # Google's straight arrow has a dashed stem: gaps between dashes are shorter than gap_px.
    gap_px = round(18 * a.shape[1] / REF_W)
    rows = sub.any(1)
    end, blank = 0, 0
    for y, on in enumerate(rows):
        if on:
            end, blank = y, 0
        else:
            blank += 1
            if blank >= gap_px:
                break
    sub = sub[:end + 1]
    ys, xs = np.where(sub)
    return sub[:, xs.min():xs.max() + 1]


def classify_arrow(m: np.ndarray | None) -> str | None:
    """Shape of a white arrow icon: where the head is compared with the stem.

    straight: tall, symmetric. right/left: the upper half leans to the head's side (Google draws ↱ / ↰)."""
    if m is None:
        return None
    h, w = m.shape
    ys, xs = np.nonzero(m)
    top, bottom = xs[ys < h / 2], xs[ys >= h / 2]
    if len(top) == 0 or len(bottom) == 0:
        return None
    lean = (top.mean() - bottom.mean()) / w
    if h > 1.4 * w and abs(lean) < 0.12:
        return "straight"
    if lean > 0.12:
        return "right"
    if lean < -0.12:
        return "left"
    return "straight" if abs(lean) < 0.05 else None


def chip_icon(a, chip: Box) -> np.ndarray | None:
    """The icon is the right-most white blob of the chip ("Sau đó ↱")."""
    r = corner(a)
    sub = white_mask(a[chip.y0 + r:chip.y1 + 1 - r, chip.x0 + r:chip.x1 + 1 - r])
    cols = sub.sum(0) > 0
    # split runs of columns with white; the last run is the icon
    runs, start = [], None
    for x, on in enumerate(cols):
        if on and start is None:
            start = x
        if not on and start is not None:
            runs.append((start, x - 1))
            start = None
    if start is not None:
        runs.append((start, len(cols) - 1))
    if not runs:
        return None
    # merge runs closer than 6 px (letters), the icon is separated by a wider gap
    merged = [list(runs[0])]
    for s, e in runs[1:]:
        if s - merged[-1][1] <= 6:
            merged[-1][1] = e
        else:
            merged.append([s, e])
    s, e = merged[-1]
    m = sub[:, s:e + 1]
    ys, xs = np.nonzero(m)
    return m[ys.min():ys.max() + 1, :] if len(ys) else None


PUCK_AT = (0.5, 0.772)  # where Google keeps the position marker during navigation (fraction of width, height)


def find_puck(a, top: int) -> tuple[float, float]:
    """The blue arrow in day mode; else (night mode draws a car) the fixed spot Google keeps it at."""
    H, W = a.shape[:2]
    m = puck_mask(a)
    m[:top] = False
    m[int(H * 0.86):] = False  # footer (the blue Gemini star lives there)
    m[:, :int(W * 0.25)] = False
    m[:, int(W * 0.75):] = False
    ys, xs = np.nonzero(m)
    if len(xs) >= 200 * (W / REF_W) ** 2:
        return float(xs.mean()), float(ys.mean())
    # night: the blue disc around the marker, where it is (Google may not keep it at the fixed spot)
    m = halo_mask(a)
    m[:top] = False
    m[int(H * 0.86):] = False
    m[:, :int(W * 0.15)] = False
    m[:, int(W * 0.85):] = False
    ys, xs = np.nonzero(m)
    if len(xs) >= HALO_MIN * (W / REF_W) ** 2:
        mx, my = float(xs.mean()), float(ys.mean())
        sd = math.sqrt(float(((xs - mx) ** 2).mean() + ((ys - my) ** 2).mean()) / 2)
        if sd < HALO_SPREAD * W:
            return mx, my
        # other blue on the map too (Google's tip bubble, a far route line): the round blob among them
        blob = halo_blob(m, W)
        if blob is not None:
            (bx, by), (x0, y0, x1, y1) = blob
            fx, fy = W * PUCK_AT[0], H * PUCK_AT[1]
            # the blob may hold the street label under the marker too: Google's own spot when it is inside
            return (fx, fy) if x0 <= fx <= x1 and y0 <= fy <= y1 else (bx, by)
    return W * PUCK_AT[0], H * PUCK_AT[1]


def halo_blob(m, W: int):
    """Centre and box of the biggest round, filled blob in the halo mask (looked at in 2x2 cells), or None."""
    H = m.shape[0]
    h2, w2 = H // 2, W // 2
    g = m[:h2 * 2, :w2 * 2].reshape(h2, 2, w2, 2).any(axis=(1, 3))
    seen = np.zeros_like(g)
    k = W / REF_W
    min_cells = HALO_MIN * k * k / 16
    best = None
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
        n = len(cells)
        if n < min_cells:
            continue
        ys = [c[0] for c in cells]
        xs = [c[1] for c in cells]
        bw, bh = max(xs) - min(xs) + 1, max(ys) - min(ys) + 1
        if not 0.6 <= bw / bh <= 1.6 or n < 0.45 * bw * bh:
            continue
        if best is None or n > best[0]:
            best = (n, (2 * sum(xs) / n + 1, 2 * sum(ys) / n + 1),
                    (2 * min(xs), 2 * min(ys), 2 * max(xs) + 2, 2 * max(ys) + 2))
    return None if best is None else (best[1], best[2])


def _runs(hits: list[tuple[float, bool]]) -> list[list[float]]:
    """Contiguous runs of angles that hit the route."""
    runs, cur = [], []
    for ang, on in hits:
        if on:
            cur.append(ang)
        elif cur:
            runs.append(cur)
            cur = []
    if cur:
        runs.append(cur)
    return runs


def route_points(a, puck, top: int, bottom: int, max_pts: int = 30, mask=None,
                 below_ok: bool = False) -> list[tuple[int, int]]:
    """Traces the route line (violet by day, cyan by night) from the marker forward, like a pen following it.

    Each step looks ahead on an arc (±100° around the current heading) for route pixels and moves to the middle of
    the hit; if nothing is there it looks further (overlays such as the play button cut the line). The first step
    searches all around the marker, preferring "up" (Google drives up the screen)."""
    H, W = a.shape[:2]
    m = route_mask(a) if mask is None else mask
    m[:top] = False
    m[bottom:] = False
    if puck is None or m.sum() < 50 * (W / REF_W) ** 2:
        return []
    R = 45 * W / REF_W

    def hit(x, y):
        xi, yi = int(round(x)), int(round(y))
        return 0 <= xi < W and 0 <= yi < H and bool(m[yi, xi])

    # start: nearest route pixel to the marker (the line may begin a little ahead of it)
    ys, xs = np.nonzero(m)
    d2 = (xs - puck[0]) ** 2 + (ys - puck[1]) ** 2
    # not below the marker: the street-name bubble there has cyan edges (the route goes up)
    if not below_ok:
        d2 = np.where(ys > puck[1] + R, np.inf, d2)
    j = int(d2.argmin())
    if not np.isfinite(d2[j]):
        return []
    if d2[j] > (16 * R) ** 2:
        return []
    cur = (float(xs[j]), float(ys[j]))
    best = None
    for r in (R, 2 * R):
        hits = [(ang, hit(cur[0] + r * math.sin(math.radians(ang)), cur[1] - r * math.cos(math.radians(ang))))
                for ang in range(-180, 180, 5)]
        runs = _runs(hits)
        if len(runs) > 1 and hits[0][1] and hits[-1][1]:  # a run across -180/180
            runs[0] = [x - 360 for x in runs[-1]] + runs[0]
            runs.pop()
        if runs:
            best = min((float(np.mean(rn)) for rn in runs), key=lambda ang: abs((ang + 180) % 360 - 180))
            break
    if best is None:
        return [(int(cur[0]), int(cur[1]))]
    heading = best
    pts = [(int(cur[0]), int(cur[1]))]
    for _ in range(200):
        moved = False
        for r in (R, 2 * R, 3 * R, 4 * R, 5 * R, 6 * R, 7 * R):
            hits = [(ang, hit(cur[0] + r * math.sin(math.radians(ang)), cur[1] - r * math.cos(math.radians(ang))))
                    for ang in np.arange(heading - 100, heading + 101, 5.0)]
            runs = _runs(hits)
            if runs:
                ang = float(np.mean(min(runs, key=lambda rn: abs(np.mean(rn) - heading))))
                cur = (cur[0] + r * math.sin(math.radians(ang)), cur[1] - r * math.cos(math.radians(ang)))
                heading = ang
                moved = True
                break
        if not moved or not (top <= cur[1] < bottom and 0 <= cur[0] < W):
            break
        pts.append((int(cur[0]), int(cur[1])))
    step = max(1, -(-len(pts) // max_pts))
    out = pts[::step]
    if out[-1] != pts[-1] and len(out) < max_pts:
        out.append(pts[-1])
    return out[:max_pts]


ROAD_CELL = 30     # cell size in pixels on a 1170 px wide screen
ROAD_LINES = 80    # most lines kept, nearest the rider first
PUCK_GAP = 1.2     # no nodes this many cells around the rider's marker
# the watch's map: 300 m = 200 px, a 205 px circle whose centre is 67 px (100 m) in front of the rider
ROAD_REACH_M = 320
ROAD_AHEAD_M = 100
ROAD_POINTS = 200  # with separators this fits the watch's 240-point buffer
ROUTE_GAP_M = 150  # a route that starts this close to the rider is joined to it


def is_day(a, top: int, bottom: int) -> bool:
    """Day theme: a light map (most of it near-white); night: dark navy."""
    reg = a[top:bottom:8, ::8]
    return bool(((reg[..., 0] > 200) & (reg[..., 1] > 200) & (reg[..., 2] > 200)).mean() > 0.3)


def road_mask(a, day: bool):
    """Other roads, drawn blue-grey: lighter than the night map, darker than the day map (labels and buttons are
    not this colour: day labels are darker, night labels and the route are bluer)."""
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    if day:
        return (r >= 120) & (r <= 190) & (b - r >= 12) & (b - r <= 50) & (g >= r) & (g <= b + 4)
    grey = (r >= 50) & (r <= 125) & (g >= 75) & (g <= 140) & (b >= 100) & (b <= 185) & (b - r >= 25) & (b - r <= 80)
    alt = (r >= 60) & (r <= 110) & (g >= 115) & (g <= 160) & (b >= 160) & (b <= 210) & (b - r >= 80) & (b - r <= 125)
    # b up to 185, b - r up to 80: the screen recorder gives (102,121,175) where a screenshot has (104,120,168)
    return grey | alt  # alt: an alternative route, (84,136,185) at night; it is a road too


def _dp(pts: list[tuple[int, int]], tol: float) -> list[tuple[int, int]]:
    """Douglas-Peucker: keeps the points that bend the line by more than tol pixels."""
    if len(pts) < 3:
        return pts
    (x0, y0), (x1, y1) = pts[0], pts[-1]
    dx, dy = x1 - x0, y1 - y0
    n = math.hypot(dx, dy)
    best, bi = -1.0, 0
    for i in range(1, len(pts) - 1):
        x, y = pts[i]
        d = abs(dy * (x - x0) - dx * (y - y0)) / n if n > 0 else math.hypot(x - x0, y - y0)
        if d > best:
            best, bi = d, i
    if best <= tol:
        return [pts[0], pts[-1]]
    return _dp(pts[:bi + 1], tol)[:-1] + _dp(pts[bi:], tol)


def thin(m):
    """Zhang-Suen thinning: a road of any width becomes its one-pixel centre line."""
    img = np.pad(m.astype(np.uint8), 1)
    while True:
        changed = False
        for step in (0, 1):
            p = img
            P2, P3, P4 = p[:-2, 1:-1], p[:-2, 2:], p[1:-1, 2:]
            P5, P6, P7 = p[2:, 2:], p[2:, 1:-1], p[2:, :-2]
            P8, P9 = p[1:-1, :-2], p[:-2, :-2]
            nb = [P2, P3, P4, P5, P6, P7, P8, P9]
            B = sum(x.astype(np.int16) for x in nb)
            A = sum(((nb[k] == 0) & (nb[(k + 1) % 8] == 1)).astype(np.int16) for k in range(8))
            if step == 0:
                c = (P2 * P4 * P6 == 0) & (P4 * P6 * P8 == 0)
            else:
                c = (P2 * P4 * P8 == 0) & (P2 * P6 * P8 == 0)
            kill = (p[1:-1, 1:-1] == 1) & (B >= 2) & (B <= 6) & (A == 1) & c
            if kill.any():
                img = img.copy()
                img[1:-1, 1:-1][kill] = 0
                changed = True
        if not changed:
            return img[1:-1, 1:-1].astype(bool)


def road_lines(a, puck, top: int, bottom: int, max_lines: int = ROAD_LINES, cell: float = ROAD_CELL,
               puck_gap: float = PUCK_GAP, mask=None) -> list[list[tuple[int, int]]]:
    """The roads around the route, as pixel polylines, for the watch to draw faintly under it.

    The map is cut into cells; a cell with a little road colour (a line, not a filled label) gets a node at the
    middle of that colour; neighbouring nodes are joined when the road colour runs between them; chains of joins
    are straightened. The route itself and the marker are left out."""
    H, W = a.shape[:2]
    C = 2 * max(4, round(cell * W / REF_W / 2))  # even, so the cells sit on the half-size grid
    top += top & 1
    m = (road_mask(a, is_day(a, top, bottom)) & ~route_mask(a)) if mask is None else mask(a).copy()
    m[:top] = False
    m[bottom:] = False
    sk = np.zeros_like(m)
    sk[::2, ::2] = thin(m[::2, ::2])  # day roads are wider than a cell: nodes come from their centre line
    cols, rows = W // C, max(0, (bottom - top) // C)
    node: dict[tuple[int, int], tuple[int, int]] = {}
    for j in range(rows):
        for i in range(cols):
            y0, x0 = top + j * C, i * C
            sub = sk[y0:y0 + C:2, x0:x0 + C:2]
            if int(sub.sum()) < 2:
                continue
            ys, xs = np.nonzero(sub)
            cx, cy = x0 + 2 * int(round(xs.mean())), y0 + 2 * int(round(ys.mean()))
            if puck and (cx - puck[0]) ** 2 + (cy - puck[1]) ** 2 < (puck_gap * C) ** 2:
                continue
            node[(i, j)] = (cx, cy)

    def near(x, y):
        return bool(m[max(0, y - 2):y + 3:2, max(0, x - 2):x + 3:2].any())

    def joined(p, q):
        (x0, y0), (x1, y1) = p, q
        return sum(near(round(x0 + (x1 - x0) * k / 9), round(y0 + (y1 - y0) * k / 9)) for k in range(1, 9)) >= 7

    adj: dict[tuple[int, int], list[tuple[int, int]]] = {k: [] for k in node}

    def link(u, v):
        adj[u].append(v)
        adj[v].append(u)

    for (i, j) in sorted(node, key=lambda k: (k[1], k[0])):
        for d in ((1, 0), (0, 1)):
            v = (i + d[0], j + d[1])
            if v in node and joined(node[(i, j)], node[v]):
                link((i, j), v)
    for (i, j) in sorted(node, key=lambda k: (k[1], k[0])):
        for di in (1, -1):
            v = (i + di, j + 1)
            if v not in node or not joined(node[(i, j)], node[v]):
                continue
            via = [(i + di, j), (i, j + 1)]
            if any(w in adj and (i, j) in adj[w] and v in adj[w] for w in via):
                continue
            link((i, j), v)
    seen: set[frozenset] = set()
    chains = []
    order = sorted(node, key=lambda k: (k[1], k[0]))
    for start in [k for k in order if len(adj[k]) != 2] + order:
        for nxt in sorted(adj[start], key=lambda k: (k[1], k[0])):
            if frozenset((start, nxt)) in seen:
                continue
            chain, prev, cur = [start], start, nxt
            seen.add(frozenset((prev, cur)))
            while True:
                chain.append(cur)
                if len(adj[cur]) != 2:
                    break
                n2 = adj[cur][0] if adj[cur][1] == prev else adj[cur][1]
                if frozenset((cur, n2)) in seen:
                    break
                seen.add(frozenset((cur, n2)))
                prev, cur = cur, n2
            chains.append(chain)
    # a thick road gives a ladder of small squares: drop the small loops, keep one of two parallel chains, then
    # join chains end to end where exactly two meet
    def small_loop(c):
        xs, ys = [node[k][0] for k in c], [node[k][1] for k in c]
        return c[0] == c[-1] and max(max(xs) - min(xs), max(ys) - min(ys)) < 2.5 * C
    chains = [c for c in chains if not small_loop(c)]
    kept, pairs = [], set()
    for c in chains:
        key = frozenset((c[0], c[-1]))
        if c[0] != c[-1] and key in pairs:
            continue
        pairs.add(key)
        kept.append(c)
    chains = kept
    merged = True
    while merged:
        merged = False
        for k in order:
            ends = [i for i, c in enumerate(chains) if c[0] != c[-1] and k in (c[0], c[-1])]
            if len(ends) != 2:
                continue
            a, b = chains[ends[0]], chains[ends[1]]
            if a[0] == k:
                a = a[::-1]
            if b[-1] == k:
                b = b[::-1]
            if a[0] == b[-1]:  # the two would close a loop
                continue
            chains = [c for i, c in enumerate(chains) if i not in ends] + [a + b[1:]]
            merged = True
            break
    chains = [[node[k] for k in c] for c in chains]
    lines = []
    for ch in chains:
        if sum(math.hypot(q[0] - p[0], q[1] - p[1]) for p, q in zip(ch, ch[1:])) < 1.5 * C:
            continue
        ln = _dp(ch, 0.35 * C)
        if len(ln) <= 3 and math.hypot(ln[-1][0] - ln[0][0], ln[-1][1] - ln[0][1]) < C:
            continue  # folded back on itself: two nodes side by side on one thick road
        lines.append(ln)
    if puck:
        lines.sort(key=lambda ln: min((x - puck[0]) ** 2 + (y - puck[1]) ** 2 for x, y in ln))
    return lines[:max_lines]


def read(img) -> Screen:
    a = rgb(img)
    H, W = a.shape[:2]
    s = Screen()
    s.banner, s.chip = find_banner(a)
    if s.banner:
        s.arrow = classify_arrow(glyph(a, s.banner, 0.0, 0.18))
    if s.chip:
        s.then_arrow = classify_arrow(chip_icon(a, s.chip))
    top = (s.chip or s.banner).y1 + 1 if s.banner else 0
    bottom = int(H * 0.86)  # footer card ("5 phút / Thoát") starts here
    s.puck = find_puck(a, top)
    s.route_px = route_points(a, s.puck, top, bottom)
    s.roads_px = road_lines(a, s.puck, top, bottom)
    return s


def bend_index(px: list[tuple[int, int]], min_turn: float = 35.0, span: int = 1) -> int | None:
    """First route point where the line turns by more than min_turn degrees (the next manoeuvre on screen)."""
    for i in range(span, len(px) - span):
        a, b, c = px[i - span], px[i], px[i + span]
        h1 = math.degrees(math.atan2(b[0] - a[0], a[1] - b[1]))
        h2 = math.degrees(math.atan2(c[0] - b[0], b[1] - c[1]))
        if abs((h2 - h1 + 180) % 360 - 180) > min_turn:
            return i
    return None


def estimate_scale(s: Screen, width_px: int, dist_m: int | None) -> float | None:
    """Metres per reference pixel from the banner distance and where the route bends on screen.

    Google zooms out on long straights and in near a turn, so this is measured per frame; None when the turn is
    not on screen (then the caller keeps its last value). Google's 3D tilt makes it a rough average."""
    if not dist_m or not s.puck or len(s.route_px) < 5:
        return None
    # the marker drives up the screen: a turn right under it shows as a bend between "up" and the line
    lead = [(s.puck[0], s.puck[1] + 60 * width_px / REF_W), s.puck]
    pts = lead + s.route_px
    i = bend_index(pts)
    if i is None:
        return None
    path = pts[1:i + 1]
    px = sum(math.dist(p, q) for p, q in zip(path, path[1:])) * REF_W / width_px
    if px < 60:
        return None  # the turn is under the marker: too close to measure
    return dist_m / px


# Measured on a video frame 800 m before a turn (Google zoomed out); Google zooms in near turns, so this is only
# the starting value until estimate_scale() measures the current frame.
DEFAULT_M_PER_PX = 1.0


def _frame(s: Screen, width_px: int, m_per_px: float, align: bool, angle: float | None = None):
    """Pixel -> contract metres around the puck, turned so the first ~40 m of route point up (see map_metres).

    angle (radians, clockwise from up) turns by that instead: with Google north-up it is the rider's course, so the
    watch stays heading-up whatever Google shows."""
    k = m_per_px * REF_W / width_px
    px, py = s.puck
    c, sn = 1.0, 0.0
    if angle is not None:
        c, sn = math.cos(angle), math.sin(angle)
    elif align and s.route_px:
        pts = [((x - px) * k, (py - y) * k) for x, y in s.route_px]
        ref = next((p for p in pts if math.hypot(*p) >= 40), pts[-1])
        ang = math.atan2(ref[0], ref[1])  # clockwise from up
        c, sn = math.cos(ang), math.sin(ang)

    def f(x, y):
        mx, my = (x - px) * k, (py - y) * k
        return round(mx * c - my * sn), round(mx * sn + my * c)
    return f


def map_metres(s: Screen, width_px: int, m_per_px: float = DEFAULT_M_PER_PX, align: bool = True,
               angle: float | None = None) -> list[tuple[int, int]]:
    """Route pixels -> contract metres (x right, y forward) around the puck.

    Google's view is heading-up, but its camera lags on bends and at the start (the night sample points the car
    to the right), so with align the picture is turned until the first ~40 m of route point straight up.
    m_per_px depends on Google's zoom, which the screen does not state: an estimate (see README)."""
    if not s.puck or not s.route_px:
        return []
    f = _frame(s, width_px, m_per_px, align, angle)
    pts = [f(x, y) for x, y in s.route_px]
    # Google's marker halo hides the first metres of the route: start the line at the rider
    if pts[0] != (0, 0) and math.hypot(*pts[0]) <= ROUTE_GAP_M:
        pts.insert(0, (0, 0))
    return pts


def road_metres(s: Screen, width_px: int, m_per_px: float = DEFAULT_M_PER_PX, scale_m: int = 300,
                max_points: int = ROAD_POINTS, angle: float | None = None) -> list[list[tuple[int, int]]]:
    """Other roads in the route's frame: polylines cut to the watch's round map (scale_m metres = 200 px; a 205 px
    circle 67 px ahead of the rider), nearest first, max_points in all (separators not counted)."""
    if not s.puck or not s.roads_px:
        return []
    reach_m = ROAD_REACH_M * scale_m // 300
    ahead_m = ROAD_AHEAD_M * scale_m // 300
    f = _frame(s, width_px, m_per_px, True, angle)
    out, budget = [], max_points
    for ln in s.roads_px:
        cur: list[tuple[int, int]] = []
        for x, y in ln:
            p = f(x, y)
            if p[0] ** 2 + (p[1] - ahead_m) ** 2 <= reach_m ** 2:
                cur.append(p)
                continue
            if len(cur) >= 2:
                out.append(cur)
            cur = []
        if len(cur) >= 2:
            out.append(cur)
    res = []
    for ln in out:
        if budget < 2:
            break
        ln = ln[:budget]
        res.append(ln)
        budget -= len(ln)
    return res


# ---- text from Vision OCR ---------------------------------------------------------------------------------------

_DIST = re.compile(r"(\d+(?:[.,]\d+)?)\s*(km|m)\b", re.I)
_TOWARD = re.compile(r"^(?:về phía|hướng về|toward|towards)\s+(.+)$", re.I)
_VERB = re.compile(r"^(?:đi thẳng|đi tiếp|tiếp tục|rẽ|quay đầu|chếch|giữ|nhập|đi theo|đến|head|continue|turn|keep|"
                   r"make|merge|take|slight|go straight|arrive)", re.I)
_MIN = re.compile(r"(\d+)\s*(?:phút|min)", re.I)
_HOURS = re.compile(r"(\d+)\s*(?:giờ|h|hr)\b(?:\s*(\d+)\b(?!\s*(?:km|m)\b))?", re.I)
_CLOCK = re.compile(r"\b(\d{1,2}):(\d{2})\b")


def metres(text: str) -> int | None:
    """"200 m" -> 200, "1,6 km" -> 1600, "0.5 km" -> 500."""
    m = _DIST.search(text)
    if not m:
        return None
    v = float(m.group(1).replace(",", "."))
    return round(v * 1000) if m.group(2).lower() == "km" else round(v)


@dataclass
class Banner:
    dist_m: int | None
    road: str
    instruction: str


def parse_banner(lines: list[str]) -> Banner:
    """Banner text lines, top to bottom. A distance line is optional (Google drops it on the first step)."""
    lines = _join_units([l.strip() for l in lines if l.strip()])
    dist, rest = None, []
    for ln in lines:
        if not ln:
            continue
        d = metres(ln) if dist is None and re.fullmatch(r"[\d.,]+\s*(?:km|m)", ln, re.I) else None
        if d is not None:
            dist = d
        else:
            rest.append(ln)
    text = " ".join(rest)
    from guidance import road_from  # same rules as MapKit instructions
    m = _TOWARD.match(text)
    road = m.group(1).strip() if m else (road_from(text) or ("" if _VERB.match(text) else text))
    return Banner(dist, road, text)


_NUM = re.compile(r"^\d+(?:[.,]\d+)?$")
_UNIT = re.compile(r"^k?m$", re.I)
_LEAD = re.compile(r"^(\d+(?:[.,]\d+)?\s*(?:km|m))\s+(.+)$", re.I)


def _join_units(lines: list[str]) -> list[str]:
    """OCR may split Google's "800m" (small grey unit) into "800" and "m", or merge it with the street."""
    out = []
    unit = next((l for l in lines if _UNIT.match(l)), None)
    for l in lines:
        if _UNIT.match(l):
            continue
        if _NUM.match(l):
            u = unit or ("km" if ("," in l or "." in l) else "m")
            out.append(f"{l} {u}")
            continue
        m = _LEAD.match(l)
        if m:
            out += [m.group(1), m.group(2)]
            continue
        out.append(l)
    return out


@dataclass
class Footer:
    eta_min: int | None
    remain_m: int | None
    arrive_clock: str | None


def parse_footer(lines: list[str]) -> Footer:
    text = " ".join(lines)
    mins = _MIN.search(text)
    hours = _HOURS.search(text)
    eta = (int(hours.group(1)) * 60 if hours else 0) + (int(mins.group(1)) if mins else 0)
    if hours and not mins and hours.group(2):  # "1 giờ 3" (Google cuts "phút" when the line is full)
        eta += int(hours.group(2))
    clock = _CLOCK.search(text)
    return Footer(eta if (mins or hours) else None, metres(text), clock.group(0) if clock else None)
