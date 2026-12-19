"""Apple Maps pictures as a road source for the watch's map background (reference for NavCore AppleRoads.swift).

Google stays the route source. The phone draws Apple Maps itself (MKMapSnapshotter, dark, muted, no places): north
up, a known centre and span, so every pixel has a known place; roads are read from the picture with gscreen's road
tracer and turned into (lat, lon) lines, which then go through osm.Layer like OpenStreetMap ways."""
from __future__ import annotations

import math

import gscreen as g
import osm

TILE_M = 1200.0      # one picture: 1200 m across, the zoom where Apple still draws the alleys
GRID = 3             # 3 x 3 pictures around the phone: 3600 m, as much as an OSM download covers
CELL_M = 20.0        # the tracer's cell, in metres


def apple_dark_mask(a):
    """Roads in Apple's dark muted map: (58,73,94) to (75,92,116); the ground is (34,48,67), buildings (42,58,82),
    labels lighter or darker than that."""
    r, gg, b = a[..., 0].astype(int), a[..., 1].astype(int), a[..., 2].astype(int)
    return (r >= 52) & (r <= 90) & (gg >= 66) & (gg <= 108) & (b >= 86) & (b <= 132) & (b - r >= 30) & (b - r <= 46)


def lines_px(a) -> list[list[tuple[int, int]]]:
    H, W = a.shape[:2]
    m_per_px = TILE_M / W
    cell = CELL_M / m_per_px * g.REF_W / W  # road_lines scales its cell by W / REF_W
    return g.road_lines(a, None, 0, H, max_lines=10 ** 6, cell=cell, mask=apple_dark_mask)


def ways(a, lat0: float, lon0: float) -> list[list[tuple[float, float]]]:
    """Road lines of one picture centred on (lat0, lon0) as (lat, lon) polylines."""
    H, W = a.shape[:2]
    k = TILE_M / W
    out = []
    for ln in lines_px(a):
        out.append([_latlon((x - W / 2) * k, (H / 2 - y) * k, lat0, lon0) for x, y in ln])
    return out


def _latlon(e: float, n: float, lat0: float, lon0: float) -> tuple[float, float]:
    return (lat0 + math.degrees(n / osm.EARTH_R),
            lon0 + math.degrees(e / (osm.EARTH_R * math.cos(math.radians(lat0)))))


def tile_centres(lat: float, lon: float) -> list[tuple[float, float]]:
    """Centres of the GRID x GRID pictures around (lat, lon), row by row from the north-west."""
    h = (GRID - 1) / 2
    return [_latlon((i - h) * TILE_M, (h - j) * TILE_M, lat, lon) for j in range(GRID) for i in range(GRID)]
