import Foundation

/// Apple Maps pictures (MKMapSnapshotter: dark, muted, no places, north up) as a road source for the watch's map
/// background; Google stays the route source. Swift twin of tools/reference/apple.py.
public enum AppleRoads {
    public static let tileM = 1200.0
    public static let grid = 3
    static let cellM = 20.0

    /// Roads in Apple's dark muted map: (58,73,94) to (75,92,116) on (34,48,67) ground, (42,58,82) buildings.
    static func dark(_ c: (Int, Int, Int)) -> Bool {
        let (r, g, b) = c
        return r >= 52 && r <= 90 && g >= 66 && g <= 108 && b >= 86 && b <= 132 && b - r >= 30 && b - r <= 46
    }

    static func linesPx(_ img: RGBAImage) -> [[(x: Int, y: Int)]] {
        let W = Double(img.width)
        let cell = cellM / (tileM / W) * GScreen.refW / W
        return GScreen.roadLines(img, puck: (0, 0), top: 0, bottom: img.height, maxLines: Int.max, cell: cell,
                                 isRoad: dark, nearFirst: false)
    }

    /// Road lines of one picture centred on (lat0, lon0), as (lat, lon) polylines.
    public static func ways(_ img: RGBAImage, lat0: Double, lon0: Double) -> [[(lat: Double, lon: Double)]] {
        let W = Double(img.width), H = Double(img.height), k = tileM / W
        return linesPx(img).map { ln in
            ln.map { latlon((Double($0.x) - W / 2) * k, (H / 2 - Double($0.y)) * k, lat0, lon0) }
        }
    }

    static func latlon(_ e: Double, _ n: Double, _ lat0: Double, _ lon0: Double) -> (lat: Double, lon: Double) {
        (lat0 + n / Osm.earthR * 180 / .pi, lon0 + e / (Osm.earthR * cos(lat0 * .pi / 180)) * 180 / .pi)
    }

    /// Centres of the grid x grid pictures around (lat, lon), row by row from the north-west.
    public static func tileCentres(lat: Double, lon: Double) -> [(lat: Double, lon: Double)] {
        let h = Double(grid - 1) / 2
        var out: [(lat: Double, lon: Double)] = []
        for j in 0..<grid { for i in 0..<grid { out.append(latlon((Double(i) - h) * tileM, (h - Double(j)) * tileM, lat, lon)) } }
        return out
    }
}
