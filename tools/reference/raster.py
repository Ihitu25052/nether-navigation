"""Google Maps' screen, shrunk onto the watch's round map as a 4-class picture (contract v0.3 SCREEN 0x0A).

The watch's map circle (centre 233,233, radius 205) gets Google's map with the rider's marker on the watch's
rider spot (233,300), shrunk so Google's full width spans FIT_PX watch pixels (times `zoom`). The picture is a
grid of CELL x CELL watch-pixel cells, GRID x GRID of them, each one class:

    0 background   1 other (buildings, parks, labels)   2 road   3 route

Run-length coded, row by row from the top: one byte per run, class << 6 | (run - 1), runs of 1..64 cells, never
across a row end. Cells outside the circle are 0. Integer maths only, so Swift (Raster.swift) gives the same bytes.
Google's floating buttons are blanked (BLANKS) so they do not show up as blobs.
"""
from __future__ import annotations

import numpy as np

import gscreen as g

CELL = 3            # watch pixels per cell side
GRID = 155          # cells per side: 465 px
FIT_PX = 410        # Google's width spans this many watch pixels at zoom 1 (the map circle's diameter)
ME = (233, 300)     # the rider on the watch
CIRCLE = (233, 233, 205)
CENTRE = (233, 233)  # the rider in a centred picture (Google north-up: map all around the marker, the watch turns it)
CENTRED_BELOW = 0.66  # Google's marker above this fraction of the height: Google is not heading-up (north-up)
SUB = 3             # samples per cell side
ROUTE_MIN = 2       # of SUB*SUB samples: a cell is route with this many route samples,
ROAD_MIN = 2        # road with this many road samples (Google's roads are about one cell wide),
OTHER_MIN = 5       # other with this many non-background samples
BG_DIFF = 36        # |dr|+|dg|+|db| from the background colour that counts as "other"
FILL_MAX = 150      # night: brightest channel of a fill (labels are lighter)
FILL_MIN = 180      # day: darkest channel of a fill (labels are darker)
HALO_PX = 30        # watch pixels around the rider: Google's blue marker halo is a grey disk, not a road
MAX_BYTES = 6000    # the watch keeps this much (a frame that codes longer is not sent)
# Google's buttons over the map (fractions of width, height): compass/search/mute/routes, report, speed
BLANKS = ((0.80, 0.42, 1.00, 0.745), (0.62, 0.755, 1.00, 0.845), (0.00, 0.755, 0.20, 0.86))


def background(a, top: int, bottom: int) -> tuple[int, int, int]:
    """The map's most common colour (16 levels per channel, bucket centre) on a 4-px grid."""
    reg = a[top:bottom:4, ::4].reshape(-1, 3).astype(np.int32)
    q = (reg[:, 0] >> 4) * 256 + (reg[:, 1] >> 4) * 16 + (reg[:, 2] >> 4)
    counts = np.bincount(q, minlength=4096)
    best = int(np.argmax(counts))  # lowest bucket wins a tie, as in Swift
    return ((best >> 8) << 4) + 8, (((best >> 4) & 15) << 4) + 8, ((best & 15) << 4) + 8


def classes(a, top: int, bottom: int, day: bool) -> np.ndarray:
    """Per-pixel class (0..3) of the map region; outside it and under Google's buttons 0."""
    H, W = a.shape[:2]
    br, bgc, bb = background(a, top, bottom)
    diff = np.abs(a[..., 0].astype(np.int32) - br) + np.abs(a[..., 1].astype(np.int32) - bgc) \
        + np.abs(a[..., 2].astype(np.int32) - bb)
    # "other" = filled areas (buildings, parks) only, not street names or place labels: at night a fill is a bit
    # lighter than the ground and still dark (labels are white with a dark outline, name bubbles bright blue); by
    # day a fill is a bit darker than the ground and still light (labels are dark grey)
    r, gg, b = (a[..., k].astype(np.int32) for k in range(3))
    hi, lo = np.maximum(np.maximum(r, gg), b), np.minimum(np.minimum(r, gg), b)
    lum, blum = r + gg + b, br + bgc + bb
    fill = ((lum > blum) & (hi <= FILL_MAX)) if not day else ((lum < blum) & (lo >= FILL_MIN))
    c = np.where((diff > BG_DIFF) & fill, 1, 0).astype(np.uint8)
    c[g.road_mask(a, day)] = 2
    c[g.route_mask(a)] = 3
    c[:top] = 0
    c[bottom:] = 0
    for x0, y0, x1, y1 in BLANKS:
        c[int(H * y0):int(H * y1), int(W * x0):int(W * x1)] = 0
    return c


def centred(puck_y: float, height: int) -> bool:
    """Google keeps its marker low while heading-up (PUCK_AT 0.772) and mid-screen while north-up: then the picture
    is centred on the rider so the watch can turn it any way (contract v0.4 MOTION)."""
    return puck_y < height * CENTRED_BELOW


def cells(a, puck, top: int, bottom: int, zoom: float = 1.0, me: tuple[int, int] = ME) -> np.ndarray:
    """GRID x GRID classes. Watch pixel (X, Y) shows Google pixel puck + (X - me) * W / (FIT_PX * zoom)."""
    a = np.asarray(a)[..., :3].astype(np.int16)
    H, W = a.shape[:2]
    c = classes(a, top, bottom, g.is_day(a, top, bottom))
    # Google pixels per watch pixel, in 1/1024
    k = int(W * 1024 / (FIT_PX * zoom) + 0.5)
    px, py = int(puck[0] * 1024 + 0.5), int(puck[1] * 1024 + 0.5)
    out = np.zeros((GRID, GRID), np.uint8)
    cx, cy, r = CIRCLE
    for j in range(GRID):
        for i in range(GRID):
            X, Y = i * CELL + CELL // 2, j * CELL + CELL // 2
            if (X - cx) ** 2 + (Y - cy) ** 2 > r * r:
                continue
            n = [0, 0, 0, 0]
            for sj in range(SUB):
                for si in range(SUB):
                    # sample at the centres of a SUB x SUB split of the cell, in 1/(2*SUB) watch pixels
                    wx2 = (i * CELL * 2 * SUB + (2 * si + 1) * CELL) - me[0] * 2 * SUB
                    wy2 = (j * CELL * 2 * SUB + (2 * sj + 1) * CELL) - me[1] * 2 * SUB
                    gx = (px + wx2 * k // (2 * SUB)) >> 10
                    gy = (py + wy2 * k // (2 * SUB)) >> 10
                    if 0 <= gx < W and 0 <= gy < H:
                        n[c[gy, gx]] += 1
            if n[3] >= ROUTE_MIN:
                out[j, i] = 3
            elif (X - me[0]) ** 2 + (Y - me[1]) ** 2 <= HALO_PX * HALO_PX:
                out[j, i] = 1  # a plain grey disk, as Google's halo
            elif n[2] >= ROAD_MIN:
                out[j, i] = 2
            elif n[1] + n[2] + n[3] >= OTHER_MIN:
                out[j, i] = 1
    return out


def encode(grid: np.ndarray) -> bytes:
    out = bytearray()
    for row in grid:
        i = 0
        while i < len(row):
            v = int(row[i])
            n = 1
            while i + n < len(row) and row[i + n] == v and n < 64:
                n += 1
            out.append(v << 6 | (n - 1))
            i += n
    return bytes(out)


def decode(data: bytes) -> np.ndarray:
    flat = []
    for b in data:
        flat += [b >> 6] * ((b & 63) + 1)
    return np.array(flat, np.uint8).reshape(GRID, GRID)


def frame(img, s: g.Screen | None = None, zoom: float = 1.0, centre: bool | None = None) -> bytes | None:
    """The coded picture of one Google frame, or None (no map on screen, or too long for the watch).
    centre None: by where Google keeps its marker (centred())."""
    a = g.rgb(img)
    s = s or g.read(img)
    if not s.puck or not s.banner or s.banner.w < a.shape[1] * 0.85:
        return None  # no banner, or a small one: Google is not full screen (app switcher, picture in picture)
    H = a.shape[0]
    top = (s.chip or s.banner).y1 + 1 if s.banner else 0
    bottom = int(H * 0.86)
    if centre is None:
        centre = centred(s.puck[1], H)
    data = encode(cells(a, s.puck, top, bottom, zoom, CENTRE if centre else ME))
    return data if len(data) <= MAX_BYTES else None
