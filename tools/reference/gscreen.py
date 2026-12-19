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
    cyan = (r < 90) & (g > 190) & (b > 210)
    return violet | cyan


def puck_mask(a):
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    return (r < 50) & (g > 60) & (g < 120) & (b > 235)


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
    return W * PUCK_AT[0], H * PUCK_AT[1]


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


def route_points(a, puck, top: int, bottom: int, max_pts: int = 30) -> list[tuple[int, int]]:
    """Traces the route line (violet by day, cyan by night) from the marker forward, like a pen following it.

    Each step looks ahead on an arc (±100° around the current heading) for route pixels and moves to the middle of
    the hit; if nothing is there it looks further (overlays such as the play button cut the line). The first step
    searches all around the marker, preferring "up" (Google drives up the screen)."""
    H, W = a.shape[:2]
    m = route_mask(a)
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
    j = int(d2.argmin())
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


def map_metres(s: Screen, width_px: int, m_per_px: float = DEFAULT_M_PER_PX, align: bool = True) -> list[tuple[int, int]]:
    """Route pixels -> contract metres (x right, y forward) around the puck.

    Google's view is heading-up, but its camera lags on bends and at the start (the night sample points the car
    to the right), so with align the picture is turned until the first ~40 m of route point straight up.
    m_per_px depends on Google's zoom, which the screen does not state: an estimate (see README)."""
    if not s.puck or not s.route_px:
        return []
    k = m_per_px * REF_W / width_px
    pts = [((x - s.puck[0]) * k, (s.puck[1] - y) * k) for x, y in s.route_px]
    if align:
        ref = next((p for p in pts if math.hypot(*p) >= 40), pts[-1])
        ang = math.atan2(ref[0], ref[1])  # clockwise from up
        c, sn = math.cos(ang), math.sin(ang)
        pts = [(x * c - y * sn, x * sn + y * c) for x, y in pts]
    return [(round(x), round(y)) for x, y in pts]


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
