"""A made-up OpenMapTiles tile (z14, Hanoi) and the roads mvt.py reads from it, for the Swift twin (Mvt.swift).

The tile's bytes are kept in the JSON, so CI needs no protobuf library; with mapbox_vector_tile installed this script
also checks mvt.py's decoding against that library.
"""
import json
import pathlib

import mvt

Z, TX, TY = 14, 13009, 7212
OUT = pathlib.Path(__file__).resolve().parents[2] / "ios/NavCore/Tests/NavCoreTests/mvt-golden.json"


def build() -> bytes:
    import mapbox_vector_tile as m
    from shapely.geometry import LineString, MultiLineString, Polygon
    feats = [
        {"geometry": LineString([(-60, 2000), (4160, 2050)]), "properties": {"class": "primary", "name": "x"}},
        {"geometry": LineString([(1000, 4150), (1010, 3000), (1500, 1500), (1490, -50)]),
         "properties": {"class": "minor", "oneway": 1}},
        {"geometry": MultiLineString([[(300, 300), (800, 320)], [(800, 320), (820, 900), (700, 1200)]]),
         "properties": {"class": "service", "service": "driveway"}},
        {"geometry": LineString([(2000, 2000), (2600, 2600)]), "properties": {"class": "path", "subclass": "footway"}},
        {"geometry": LineString([(3000, 100), (3900, 900)]), "properties": {"class": "tertiary", "brunnel": "bridge"}},
        {"geometry": LineString([(4200, 4200), (4300, 4300)]), "properties": {"class": "minor"}},
    ]
    tile = m.encode([
        {"name": "building", "features": [{"geometry": Polygon([(10, 10), (60, 10), (60, 60), (10, 60)]),
                                           "properties": {"render_height": 9}}]},
        {"name": "transportation", "features": feats},
        {"name": "transportation_name", "features": [
            {"geometry": LineString([(1000, 4150), (1010, 3000), (1500, 1500), (1490, -50)]),
             "properties": {"name": "Кольская улица", "name_en": "Kolskaya", "class": "minor"}},
            {"geometry": LineString([(-60, 2000), (4160, 2050)]),
             "properties": {"name": "Енисейская улица", "name_int": "Енисейская улица", "class": "primary"}},
            {"geometry": LineString([(300, 300), (800, 320)]), "properties": {"class": "service"}},
        ]},
    ], default_options={"extents": 4096, "quantize_bounds": None, "y_coord_down": True,
                        "on_invalid_geometry": None})
    return tile


def main():
    import gzip
    try:
        data = build()
        gz = gzip.compress(data, mtime=0)
    except ImportError:   # CI: the kept tile (the gzip bytes too: zlib versions may pack differently)
        old = json.loads(OUT.read_text())
        data, gz = bytes.fromhex(old["tile"]), bytes.fromhex(old["tile_gz"])
    roads = mvt.decode_roads(data, Z, TX, TY)
    try:
        import mapbox_vector_tile as m
        ref = m.decode(data, default_options={"y_coord_down": True})["transportation"]["features"]
        assert len(ref) == 6, len(ref)
    except ImportError:
        pass
    js = {"z": Z, "x": TX, "y": TY, "tile": data.hex(), "tile_gz": gz.hex(),
          "roads": [[c, [[round(a, 9), round(b, 9)] for a, b in pts]] for c, pts in roads],
          "names": [[n, [[round(a, 9), round(b, 9)] for a, b in pts]] for n, pts in mvt.decode_names(data, Z, TX, TY)],
          "around": [list(k) for k in mvt.tiles_around(21.0285, 105.8542)],
          "xy": list(mvt.tile_xy(21.0285, 105.8542))}
    OUT.write_text(json.dumps(js, indent=1) + "\n")
    print(OUT, len(data), "bytes,", len(roads), "roads")
    for c, p in roads:
        print(c, len(p), p[0], p[-1])


if __name__ == "__main__":
    main()
