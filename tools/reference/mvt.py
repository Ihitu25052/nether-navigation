"""Roads from OpenFreeMap vector tiles (OpenMapTiles schema, Mapbox Vector Tile protobuf): no key, the same base map
G Navigation uses; Overpass (osm.py) stays as the fallback (it is blocked in some countries).

Pure Python, no protobuf library: the Swift twin (ios/NavCore/Sources/NavCore/Mvt.swift) decodes the same bytes and
is compared with mvt-golden.json (make_mvt_golden.py).
"""
from __future__ import annotations

import gzip
import math

ZOOM = 14                 # OpenFreeMap's deepest level: every road is there (~1.5 km a tile at 55 degrees north)
TILEJSON = "https://tiles.openfreemap.org/planet"
RADIUS_M = 1200.0         # tiles touching this square around the rider are fetched

# OpenMapTiles transportation classes -> watch classes 0 major, 1 street, 2 alley; None = not drawn
MAJOR = ("motorway", "trunk", "primary", "secondary", "motorway_construction", "trunk_construction",
         "primary_construction", "secondary_construction")
STREET = ("tertiary", "minor", "tertiary_construction", "minor_construction", "busway", "bus_guideway")
ALLEY = ("service", "track", "service_construction", "track_construction", "raceway")


def classify(cls: str | None) -> int | None:
    if cls in MAJOR:
        return 0
    if cls in STREET:
        return 1
    if cls in ALLEY:
        return 2
    return None   # path, rail, ferry, transit, aerialway, pier, bridge areas ...


def _varint(b: bytes, i: int) -> tuple[int, int]:
    v, s = 0, 0
    while True:
        c = b[i]
        i += 1
        v |= (c & 0x7F) << s
        if c < 0x80:
            return v, i
        s += 7


def _fields(b: bytes):
    """(field number, wire type, value) of one protobuf message; length-delimited values as bytes."""
    i = 0
    while i < len(b):
        key, i = _varint(b, i)
        f, wt = key >> 3, key & 7
        if wt == 0:
            v, i = _varint(b, i)
        elif wt == 1:
            v, i = b[i:i + 8], i + 8
        elif wt == 2:
            n, i = _varint(b, i)
            v, i = b[i:i + n], i + n
        elif wt == 5:
            v, i = b[i:i + 4], i + 4
        else:
            raise ValueError(f"wire type {wt}")
        yield f, wt, v


def _packed(b: bytes) -> list[int]:
    out, i = [], 0
    while i < len(b):
        v, i = _varint(b, i)
        out.append(v)
    return out


def _string_value(b: bytes) -> str | None:
    for f, _, v in _fields(b):
        if f == 1:
            return v.decode("utf-8", "replace")
    return None


def _lines(geom: list[int]) -> list[list[tuple[int, int]]]:
    """MVT line geometry (MoveTo/LineTo, zigzag deltas) -> lines of tile points."""
    out: list[list[tuple[int, int]]] = []
    x = y = 0
    i = 0
    cur: list[tuple[int, int]] = []
    while i < len(geom):
        cmd, n = geom[i] & 7, geom[i] >> 3
        i += 1
        if cmd == 7:          # ClosePath (polygons only)
            continue
        for _ in range(n):
            dx, dy = geom[i], geom[i + 1]
            i += 2
            x += (dx >> 1) ^ -(dx & 1)
            y += (dy >> 1) ^ -(dy & 1)
            if cmd == 1:
                if len(cur) >= 2:
                    out.append(cur)
                cur = [(x, y)]
            else:
                cur.append((x, y))
    if len(cur) >= 2:
        out.append(cur)
    return out


def _clip(a, b, lo, hi):
    """Liang-Barsky against the square [lo, hi]^2: the part of a-b inside, or None."""
    dx, dy = b[0] - a[0], b[1] - a[1]
    t0, t1 = 0.0, 1.0
    for p, q in ((-dx, a[0] - lo), (dx, hi - a[0]), (-dy, a[1] - lo), (dy, hi - a[1])):
        if p == 0:
            if q < 0:
                return None
            continue
        r = q / p
        if p < 0:
            if r > t1:
                return None
            t0 = max(t0, r)
        else:
            if r < t0:
                return None
            t1 = min(t1, r)
    return (a[0] + t0 * dx, a[1] + t0 * dy), (a[0] + t1 * dx, a[1] + t1 * dy), t0 > 0, t1 < 1


def _inside(line, extent: int) -> list[list[tuple[float, float]]]:
    """A line cut to the tile itself (tiles carry a buffer: the next tile has the same road)."""
    out, cur = [], []
    for a, b in zip(line, line[1:]):
        c = _clip(a, b, 0, extent)
        if c is None:
            if len(cur) >= 2:
                out.append(cur)
            cur = []
            continue
        p, q, cut_in, cut_out = c
        if not cur or cut_in:
            if len(cur) >= 2:
                out.append(cur)
            cur = [p]
        cur.append(q)
        if cut_out:
            out.append(cur)
            cur = []
    if len(cur) >= 2:
        out.append(cur)
    return [l for l in out if any(l[k] != l[0] for k in range(1, len(l)))]


def latlon(z: int, tx: int, ty: int, extent: int, px: float, py: float) -> tuple[float, float]:
    n = 2 ** z
    lon = (tx + px / extent) / n * 360.0 - 180.0
    lat = math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * (ty + py / extent) / n))))
    return lat, lon


def decode_roads(data: bytes, z: int, tx: int, ty: int) -> list[tuple[int, list[tuple[float, float]]]]:
    """The roads of one tile: (watch class, [(lat, lon)]), cut to the tile."""
    if data[:2] == b"\x1f\x8b":
        data = gzip.decompress(data)
    out = []
    for f, _, layer in _fields(data):
        if f != 3:
            continue
        name, keys, values, feats, extent = "", [], [], [], 4096
        for g, _, v in _fields(layer):
            if g == 1:
                name = v.decode("utf-8", "replace")
            elif g == 2:
                feats.append(v)
            elif g == 3:
                keys.append(v.decode("utf-8", "replace"))
            elif g == 4:
                values.append(_string_value(v))
            elif g == 5:
                extent = v
        if name != "transportation":
            continue
        try:
            ci = keys.index("class")
        except ValueError:
            continue
        for fb in feats:
            tags, gtype, geom = [], 0, []
            for g, _, v in _fields(fb):
                if g == 2:
                    tags = _packed(v)
                elif g == 3:
                    gtype = v
                elif g == 4:
                    geom = _packed(v)
            if gtype != 2:
                continue
            cls = None
            for k in range(0, len(tags) - 1, 2):
                if tags[k] == ci and tags[k + 1] < len(values):
                    cls = classify(values[tags[k + 1]])
            if cls is None:
                continue
            for line in _lines(geom):
                for piece in _inside(line, extent):
                    out.append((cls, [latlon(z, tx, ty, extent, x, y) for x, y in piece]))
    return out


def tile_xy(lat: float, lon: float, z: int = ZOOM) -> tuple[float, float]:
    n = 2 ** z
    x = (lon + 180.0) / 360.0 * n
    y = (1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * n
    return x, y


def tiles_around(lat: float, lon: float, radius_m: float = RADIUS_M, z: int = ZOOM) -> list[tuple[int, int]]:
    """Tiles touching the square of radius_m around (lat, lon), the rider's own first, then by distance."""
    dlat = math.degrees(radius_m / 6371008.8)
    dlon = dlat / max(0.01, math.cos(math.radians(lat)))
    x0, y0 = tile_xy(lat + dlat, lon - dlon, z)
    x1, y1 = tile_xy(lat - dlat, lon + dlon, z)
    cx, cy = tile_xy(lat, lon, z)
    keys = [(x, y) for x in range(math.floor(x0), math.floor(x1) + 1) for y in range(math.floor(y0), math.floor(y1) + 1)]
    return sorted(keys, key=lambda k: ((k[0] + 0.5 - cx) ** 2 + (k[1] + 0.5 - cy) ** 2, k))


def tile_url(template: str, z: int, x: int, y: int) -> str:
    """TileJSON's "tiles"[0] with {z}/{x}/{y} filled in."""
    return template.replace("{z}", str(z)).replace("{x}", str(x)).replace("{y}", str(y))


NAME_KEYS = ("name", "name:latin", "name_en", "name_int")   # the street's names in the transportation_name layer


def decode_names(data: bytes, z: int, tx: int, ty: int) -> list[tuple[list[str], list[tuple[float, float]]]]:
    """Street names of one tile (transportation_name layer): ([names, distinct, NAME_KEYS order], [(lat, lon)]).
    The line is the named street (OpenMapTiles merges a street's pieces), cut to the tile; used to find the street
    Google's banner names (roadnames.py)."""
    if data[:2] == b"\x1f\x8b":
        data = gzip.decompress(data)
    out = []
    for f, _, layer in _fields(data):
        if f != 3:
            continue
        name, keys, values, feats, extent = "", [], [], [], 4096
        for g, _, v in _fields(layer):
            if g == 1:
                name = v.decode("utf-8", "replace")
            elif g == 2:
                feats.append(v)
            elif g == 3:
                keys.append(v.decode("utf-8", "replace"))
            elif g == 4:
                values.append(_string_value(v))
            elif g == 5:
                extent = v
        if name != "transportation_name":
            continue
        for fb in feats:
            tags, gtype, geom = [], 0, []
            for g, _, v in _fields(fb):
                if g == 2:
                    tags = _packed(v)
                elif g == 3:
                    gtype = v
                elif g == 4:
                    geom = _packed(v)
            if gtype != 2:
                continue
            got = {}
            for k in range(0, len(tags) - 1, 2):
                if tags[k] < len(keys) and tags[k + 1] < len(values):
                    key, val = keys[tags[k]], values[tags[k + 1]]
                    if key in NAME_KEYS and val:
                        got[key] = val
            names = []
            for key in NAME_KEYS:
                if key in got and got[key] not in names:
                    names.append(got[key])
            if not names:
                continue
            for line in _lines(geom):
                for piece in _inside(line, extent):
                    out.append((names, [latlon(z, tx, ty, extent, x, y) for x, y in piece]))
    return out
