import Foundation

/// Google Maps' screen shrunk onto the watch's round map as 4 classes, run-length coded (contract v0.3 SCREEN).
/// Twin of tools/reference/raster.py (see there for the layout); integer maths so both give the same bytes.
public enum Raster {
    public static let cell = 3, grid = 155, fitPx = 410
    public static let me = (x: 233, y: 300)
    /// The rider in a centred picture (Google north-up: map all around the marker, the watch turns it).
    public static let centre = (x: 233, y: 233)
    static let centredBelow = 0.66
    static let circle = (x: 233, y: 233, r: 205)
    static let sub = 3, routeMin = 2, roadMin = 2, otherMin = 5, bgDiff = 36, haloPx = 30
    static let fillMax = 150, fillMin = 180
    public static let maxBytes = 6000
    static let blanks: [(Double, Double, Double, Double)] = [(0.80, 0.42, 1.00, 0.745), (0.62, 0.755, 1.00, 0.845),
                                                             (0.00, 0.755, 0.20, 0.86)]

    /// The map's most common colour (16 levels per channel, bucket centre) on a 4-px grid.
    static func background(_ img: RGBAImage, top: Int, bottom: Int) -> (Int, Int, Int) {
        var counts = [Int](repeating: 0, count: 4096)
        for y in stride(from: top, to: bottom, by: 4) {
            for x in stride(from: 0, to: img.width, by: 4) {
                let (r, g, b) = img.rgb(x, y)
                counts[(r >> 4) * 256 + (g >> 4) * 16 + (b >> 4)] += 1
            }
        }
        var best = 0
        for i in 1..<4096 where counts[i] > counts[best] { best = i }
        return (((best >> 8) << 4) + 8, (((best >> 4) & 15) << 4) + 8, ((best & 15) << 4) + 8)
    }

    @inline(__always) static func floorDiv(_ a: Int, _ b: Int) -> Int {
        let q = a / b
        return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
    }

    /// grid x grid classes, row by row. Watch pixel (X, Y) shows Google pixel puck + (X - me) * W / (fitPx * zoom).
    /// Google keeps its marker low while heading-up and mid-screen while north-up: then the picture is centred on
    /// the rider so the watch can turn it any way (contract v0.4 MOTION). raster.centred.
    public static func centred(puckY: Double, height: Int) -> Bool { puckY < Double(height) * centredBelow }

    public static func cells(_ img: RGBAImage, puck: (x: Double, y: Double), top: Int, bottom: Int,
                             zoom: Double = 1, me: (x: Int, y: Int) = Raster.me) -> [UInt8] {
        let W = img.width, H = img.height
        let day = GScreen.isDay(img, top: top, bottom: bottom)
        let bg = background(img, top: top, bottom: bottom)
        let blanked = blanks.map { (Int(Double(W) * $0.0), Int(Double(H) * $0.1), Int(Double(W) * $0.2),
                                    Int(Double(H) * $0.3)) }
        func cls(_ x: Int, _ y: Int) -> Int {
            if y < top || y >= bottom { return 0 }
            for b in blanked where x >= b.0 && x < b.2 && y >= b.1 && y < b.3 { return 0 }
            let c = img.rgb(x, y)
            if GScreen.route(c) { return 3 }
            if GScreen.road(c, day: day) { return 2 }
            // "other" = filled areas only, not labels (raster.py classes)
            guard abs(c.0 - bg.0) + abs(c.1 - bg.1) + abs(c.2 - bg.2) > bgDiff else { return 0 }
            let lum = c.0 + c.1 + c.2, blum = bg.0 + bg.1 + bg.2
            let fill = day ? lum < blum && min(c.0, c.1, c.2) >= fillMin : lum > blum && max(c.0, c.1, c.2) <= fillMax
            return fill ? 1 : 0
        }
        let k = Int(Double(W) * 1024 / (Double(fitPx) * zoom) + 0.5)
        let px = Int(puck.x * 1024 + 0.5), py = Int(puck.y * 1024 + 0.5)
        var out = [UInt8](repeating: 0, count: grid * grid)
        for j in 0..<grid {
            for i in 0..<grid {
                let X = i * cell + cell / 2, Y = j * cell + cell / 2
                let dx = X - circle.x, dy = Y - circle.y
                if dx * dx + dy * dy > circle.r * circle.r { continue }
                var n = [0, 0, 0, 0]
                for sj in 0..<sub {
                    for si in 0..<sub {
                        let wx2 = i * cell * 2 * sub + (2 * si + 1) * cell - me.x * 2 * sub
                        let wy2 = j * cell * 2 * sub + (2 * sj + 1) * cell - me.y * 2 * sub
                        let gx = (px + floorDiv(wx2 * k, 2 * sub)) >> 10
                        let gy = (py + floorDiv(wy2 * k, 2 * sub)) >> 10
                        if gx >= 0, gx < W, gy >= 0, gy < H { n[cls(gx, gy)] += 1 }
                    }
                }
                let hx = X - me.x, hy = Y - me.y
                let halo = hx * hx + hy * hy <= haloPx * haloPx // Google's marker halo: a grey disk, not a road
                let v: UInt8 = n[3] >= routeMin ? 3 : halo ? 1 : n[2] >= roadMin ? 2
                    : n[1] + n[2] + n[3] >= otherMin ? 1 : 0
                out[j * grid + i] = v
            }
        }
        return out
    }

    /// One byte per run: class << 6 | (run - 1), runs of 1...64 within a row.
    public static func encode(_ cells: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        for j in 0..<grid {
            let row = cells[(j * grid)..<((j + 1) * grid)]
            var i = row.startIndex
            while i < row.endIndex {
                let v = row[i]
                var n = 1
                while i + n < row.endIndex, row[i + n] == v, n < 64 { n += 1 }
                out.append(v << 6 | UInt8(n - 1))
                i += n
            }
        }
        return out
    }

    /// The coded picture of one frame, or nil (no marker, or too long for the watch).
    /// centre nil: by where Google keeps its marker (centred(puckY:height:)).
    public static func frame(_ img: RGBAImage, reading s: ScreenReading, zoom: Double = 1,
                             centre: Bool? = nil) -> [UInt8]? {
        // no banner, or a small one: Google is not full screen (app switcher, picture in picture)
        guard let p = s.puck, let b = s.banner, Double(b.w) >= Double(img.width) * 0.85 else { return nil }
        let top = (s.chip ?? s.banner).map { $0.y1 + 1 } ?? 0
        let bottom = Int(Double(img.height) * 0.86)
        let c = centre ?? centred(puckY: p.y, height: img.height)
        let data = encode(cells(img, puck: p, top: top, bottom: bottom, zoom: zoom, me: c ? Raster.centre : Raster.me))
        return data.count <= maxBytes ? data : nil
    }
}
