"""Apple Maps (and OSM) as the watch's map picture, placed by Google's own geometry (reference for Blend.swift).

Google stays the guide: the route cells, the turn and the metres come from Google's screen only. The background
comes from a class map of the world around the phone (WorldMap: Apple's dark muted pictures, north up, plus OSM
roads), turned and scaled into Google's current view by the OSM/Apple fit (osm.fit: anchor metres -> Google screen
metres, so it follows Google's rotation and zoom frame by frame). The result has raster.py's layout, so the watch
draws it like Google's shrunk picture; when the fit is poor the phone sends Google's picture instead.
"""
from __future__ import annotations

import math

import numpy as np

import apple
import gscreen as g
import osm
import raster as R

RES_M = 2.0                       # world cell, metres
SIZE = int(apple.TILE_M * apple.GRID / RES_M)   # 1800 cells: 3600 m, the 3 x 3 Apple pictures
ROAD_HALF_M = 3.0                 # OSM roads are drawn this wide each side
BUILDING = (42, 58, 82)           # Apple dark muted building colour
BUILDING_TOL = 10                 # |dr|+|dg|+|db|
ROAD_MIN = 3                      # of 9 samples: one alone drew every alley as a full cell (a jumble on the watch)


class WorldMap:
    """Classes (0 ground, 1 building, 2 road) on a north-up grid centred on (lat0, lon0); row 0 is the north edge."""

    def __init__(self, lat0: float, lon0: float, size: int = SIZE, res: float = RES_M):
        self.lat0, self.lon0, self.size, self.res = lat0, lon0, size, res
        self.c = np.zeros((size, size), np.uint8)

    def cell(self, e: float, n: float) -> tuple[int, int]:
        h = self.size * self.res / 2
        return int(math.floor((e + h) / self.res)), int(math.floor((h - n) / self.res))

    def at(self, e: float, n: float) -> int:
        i, j = self.cell(e, n)
        return int(self.c[j, i]) if 0 <= i < self.size and 0 <= j < self.size else 0

    def add_apple(self, a, lat: float, lon: float):
        """One Apple picture (dark muted, north up, TILE_M across) centred on (lat, lon)."""
        a = np.asarray(a)[..., :3].astype(np.int32)
        H, W = a.shape[:2]
        k = apple.TILE_M / W
        oe, on = osm.enu(lat, lon, self.lat0, self.lon0)
        road = apple.apple_dark_mask(a)
        bd = (np.abs(a[..., 0] - BUILDING[0]) + np.abs(a[..., 1] - BUILDING[1]) + np.abs(a[..., 2] - BUILDING[2])
              <= BUILDING_TOL)
        cls = np.where(road, 2, np.where(bd, 1, 0)).astype(np.uint8)
        ys, xs = np.nonzero(cls)
        for x, y, v in zip(xs.tolist(), ys.tolist(), cls[ys, xs].tolist()):
            i, j = self.cell(oe + (x + 0.5 - W / 2) * k, on + (H / 2 - y - 0.5) * k)
            if 0 <= i < self.size and 0 <= j < self.size and v > self.c[j, i]:
                self.c[j, i] = v

    def add_ways(self, ways: list[list[tuple[float, float]]]):
        """(lat, lon) road lines (OpenStreetMap), ROAD_HALF_M each side."""
        r = max(0, int(ROAD_HALF_M / self.res))
        for w in ways:
            pts = [osm.enu(la, lo, self.lat0, self.lon0) for la, lo in w]
            for (e0, n0), (e1, n1) in zip(pts, pts[1:]):
                steps = max(1, int(math.hypot(e1 - e0, n1 - n0) / (self.res / 2)))
                for s in range(steps + 1):
                    i, j = self.cell(e0 + (e1 - e0) * s / steps, n0 + (n1 - n0) * s / steps)
                    for dj in range(-r, r + 1):
                        for di in range(-r, r + 1):
                            if 0 <= i + di < self.size and 0 <= j + dj < self.size:
                                self.c[j + dj, i + di] = 2


def compose(google: bytes, world: WorldMap, sim: osm.Sim, anchor: tuple[float, float], m_per_px: float,
            zoom: float = 1.0, me: tuple[int, int] = R.ME) -> bytes:
    """The watch picture: world classes seen through Google's view, Google's route on top.

    google: raster.frame of this Google frame (its route cells, and its roads where the world has none);
    sim: anchor metres -> Google screen metres (osm.fit); anchor: (lat, lon) of the fit's frame;
    m_per_px: Google metres per reference pixel (gscreen.estimate_scale); me: the rider in the picture (raster.CENTRE
    for a centred one)."""
    gc = R.decode(google)
    inv = osm._inverse(sim)
    ae, an = osm.enu(anchor[0], anchor[1], world.lat0, world.lon0)
    mpw = m_per_px * g.REF_W / (R.FIT_PX * zoom)  # metres per watch pixel
    out = np.zeros((R.GRID, R.GRID), np.uint8)
    cx, cy, r = R.CIRCLE
    for j in range(R.GRID):
        for i in range(R.GRID):
            X, Y = i * R.CELL + R.CELL // 2, j * R.CELL + R.CELL // 2
            if (X - cx) ** 2 + (Y - cy) ** 2 > r * r:
                continue
            gv = int(gc[j, i])
            if gv == 3:
                out[j, i] = 3
                continue
            # a watch cell spans several world cells: SUB x SUB samples, a road wins with ROAD_MIN, a building with half
            cnt = [0, 0, 0]
            for sj in range(R.SUB):
                for si in range(R.SUB):
                    wx = i * R.CELL + (2 * si + 1) * R.CELL / (2 * R.SUB)
                    wy = j * R.CELL + (2 * sj + 1) * R.CELL / (2 * R.SUB)
                    e, n = inv.apply((wx - me[0]) * mpw, (me[1] - wy) * mpw)
                    cnt[world.at(e + ae, n + an)] += 1
            v = 2 if cnt[2] >= ROAD_MIN else 1 if cnt[1] * 2 >= R.SUB * R.SUB else 0
            out[j, i] = 2 if (v == 0 and gv == 2) else v
    return R.encode(out)
