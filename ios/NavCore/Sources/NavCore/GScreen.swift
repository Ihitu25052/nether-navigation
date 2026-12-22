import Foundation

// Google Maps navigation screen reader, the Swift twin of tools/reference/gscreen.py (route source "google_screen").
// Works on a plain RGBA pixel buffer so it is testable without UIKit; the broadcast extension feeds it frames of
// the screen recording. Text (distance, street, ETA) comes from Apple Vision; the parsers are at the end.

public struct RGBAImage: Sendable {
    public let width: Int
    public let height: Int
    /// 4 bytes per pixel, R G B A, rows top to bottom.
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        (self.width, self.height, self.pixels) = (width, height, pixels)
    }

    public init(width: Int, height: Int, fill: (UInt8, UInt8, UInt8)) {
        self.init(width: width, height: height,
                  pixels: [UInt8](repeating: 0, count: width * height * 4))
        for i in 0..<(width * height) {
            pixels[i * 4] = fill.0
            pixels[i * 4 + 1] = fill.1
            pixels[i * 4 + 2] = fill.2
            pixels[i * 4 + 3] = 255
        }
    }

    @inline(__always) public func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let i = (y * width + x) * 4
        return (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
    }

    public mutating func set(_ x: Int, _ y: Int, _ c: (UInt8, UInt8, UInt8)) {
        guard x >= 0, y >= 0, x < width, y < height else { return }
        let i = (y * width + x) * 4
        (pixels[i], pixels[i + 1], pixels[i + 2]) = c
    }
}

public struct PixelBox: Equatable, Sendable {
    public var x0, y0, x1, y1: Int
    public var w: Int { x1 - x0 + 1 }
    public var h: Int { y1 - y0 + 1 }
}

public struct ScreenReading: Sendable {
    public var banner: PixelBox?
    public var chip: PixelBox?
    public var arrow: ManeuverKind?
    public var thenArrow: ManeuverKind?
    public var puck: (x: Double, y: Double)?
    /// Route line from the marker forward, screen pixels.
    public var route: [(x: Int, y: Int)] = []
    /// Other roads around it, pixel polylines (faint lines on the watch's mini map).
    public var roads: [[(x: Int, y: Int)]] = []
}

public enum GScreen {
    static let refW = 1170.0
    /// Measured 800 m before a turn; Google zooms in near turns, so estimateScale measures each frame.
    public static let defaultMetresPerPx = 1.0
    static let puckAt = (x: 0.5, y: 0.772)

    static func teal(_ c: (Int, Int, Int)) -> Bool {
        c.0 < 40 && c.1 > 60 && c.1 < 125 && c.2 > 60 && c.2 < 130 && abs(c.1 - c.2) < 15
    }

    static func route(_ c: (Int, Int, Int)) -> Bool {
        let violet = c.2 > 200 && c.0 < 130 && c.1 < 70 && c.2 - c.0 > 120
        // (40,200,230) VN night; (106,228,251) RU night, but not the (101,216,255) street-name bubble
        let cyan = (c.0 < 90 && c.1 > 190 && c.2 > 210)
            || (c.0 >= 95 && c.0 <= 120 && c.1 >= 224 && c.1 <= 236 && c.2 >= 242)
        return violet || cyan
    }

    static func puck(_ c: (Int, Int, Int)) -> Bool { c.0 < 50 && c.1 > 60 && c.1 < 120 && c.2 > 235 }
    /// The blue disc around the night marker (gscreen.py halo_mask).
    static func halo(_ c: (Int, Int, Int)) -> Bool {
        c.2 > 150 && c.2 - c.0 > 90 && c.1 < 125 && c.0 < 100 && c.2 - c.1 > 60
    }
    static let haloMin = 8000.0, haloSpread = 0.09
    static func white(_ c: (Int, Int, Int)) -> Bool { c.0 > 200 && c.1 > 200 && c.2 > 200 }

    static func scaled(_ v: Double, _ img: RGBAImage) -> Int { Int((v * Double(img.width) / refW).rounded()) }

    public static func read(_ img: RGBAImage) -> ScreenReading {
        var s = ScreenReading()
        (s.banner, s.chip) = findBanner(img)
        if let b = s.banner { s.arrow = classifyArrow(glyph(img, b, from: 0, to: 0.18)) }
        if let c = s.chip { s.thenArrow = classifyArrow(chipIcon(img, c)) }
        let top = (s.chip ?? s.banner).map { $0.y1 + 1 } ?? 0
        let bottom = Int(Double(img.height) * 0.86)
        let p = findPuck(img, top: top)
        s.puck = p
        s.route = routePoints(img, puck: p, top: top, bottom: bottom)
        s.roads = roadLines(img, puck: p, top: top, bottom: bottom)
        return s
    }

    /// Main banner: teal rows wider than 60 % of the screen; chip ("Sau đó"): narrower teal rows right below.
    public static func findBanner(_ img: RGBAImage) -> (PixelBox?, PixelBox?) {
        let W = img.width, H = img.height / 2
        var rows = [Int](repeating: 0, count: H)
        for y in 0..<H { for x in 0..<W where teal(img.rgb(x, y)) { rows[y] += 1 } }
        let wide = Double(W) * 0.6
        guard let y0 = rows.firstIndex(where: { Double($0) > wide }) else { return (nil, nil) }
        var y1 = y0
        while y1 + 1 < H, Double(rows[y1 + 1]) > wide { y1 += 1 }
        func cols(_ a: Int, _ b: Int) -> (Int, Int)? {
            var first: Int?, last = 0
            for x in 0..<W {
                var n = 0
                for y in a...b where teal(img.rgb(x, y)) { n += 1 }
                if Double(n) > Double(b - a) * 0.5 { if first == nil { first = x }; last = x }
            }
            return first.map { ($0, last) }
        }
        guard let (bx0, bx1) = cols(y0, y1) else { return (nil, nil) }
        let banner = PixelBox(x0: bx0, y0: y0, x1: bx1, y1: y1)
        var y = y1 + 1
        var narrow: [Int] = []
        while y < H, Double(rows[y]) > Double(W) * 0.1, Double(rows[y]) <= wide { narrow.append(y); y += 1 }
        var chip: PixelBox?
        if narrow.count > scaled(20, img), let (cx0, cx1) = cols(narrow[0], narrow[narrow.count - 1]) {
            chip = PixelBox(x0: cx0, y0: narrow[0], x1: cx1, y1: narrow[narrow.count - 1])
        }
        return (banner, chip)
    }

    /// White pixels as a bitmap [row][col].
    typealias Mask = [[Bool]]

    static func crop(_ m: Mask) -> Mask? {
        let ys = m.indices.filter { m[$0].contains(true) }
        guard let ya = ys.first, let yb = ys.last else { return nil }
        let w = m[0].count
        let xs = (0..<w).filter { x in m[ya...yb].contains { $0[x] } }
        guard let xa = xs.first, let xb = xs.last else { return nil }
        return m[ya...yb].map { Array($0[xa...xb]) }
    }

    static func whiteMask(_ img: RGBAImage, x0: Int, y0: Int, x1: Int, y1: Int) -> Mask {
        guard x1 > x0, y1 > y0 else { return [] }
        return (y0..<y1).map { y in (x0..<x1).map { x in white(img.rgb(x, y)) } }
    }

    static func glyph(_ img: RGBAImage, _ b: PixelBox, from: Double, to: Double) -> Mask? {
        let r = scaled(36, img)
        let m = whiteMask(img, x0: max(b.x0 + r, b.x0 + Int(Double(b.w) * from)), y0: b.y0 + r,
                          x1: b.x0 + Int(Double(b.w) * to), y1: b.y1 + 1 - r)
        guard m.reduce(0, { $0 + $1.filter { $0 }.count }) >= 30, var sub = crop(m) else { return nil }
        // the arrow is the top block of rows; the distance ("200m") may sit under it after a clear gap
        let gap = scaled(18, img)
        var end = 0, blank = 0
        for (y, row) in sub.enumerated() {
            if row.contains(true) { (end, blank) = (y, 0) } else { blank += 1; if blank >= gap { break } }
        }
        sub = Array(sub[0...end])
        return crop(sub)
    }

    static func chipIcon(_ img: RGBAImage, _ c: PixelBox) -> Mask? {
        let r = scaled(36, img)
        let m = whiteMask(img, x0: c.x0 + r, y0: c.y0 + r, x1: c.x1 + 1 - r, y1: c.y1 + 1 - r)
        guard let w = m.first?.count else { return nil }
        let cols = (0..<w).map { x in m.contains { $0[x] } }
        var runs: [(Int, Int)] = []
        var start: Int?
        for (x, on) in cols.enumerated() {
            if on, start == nil { start = x }
            if !on, let s = start { runs.append((s, x - 1)); start = nil }
        }
        if let s = start { runs.append((s, w - 1)) }
        guard var last = runs.first else { return nil }
        for run in runs.dropFirst() {
            if run.0 - last.1 <= 6 { last.1 = run.1 } else { last = run }
        }
        return crop(m.map { Array($0[last.0...last.1]) })
    }

    /// Where the head of a white arrow icon is compared with its stem.
    static func classifyArrow(_ m: Mask?) -> ManeuverKind? {
        guard let m, let w0 = m.first?.count, w0 > 0 else { return nil }
        let h = Double(m.count), w = Double(w0)
        var top: [Double] = [], bottom: [Double] = []
        for (y, row) in m.enumerated() {
            for (x, on) in row.enumerated() where on {
                if Double(y) < h / 2 { top.append(Double(x)) } else { bottom.append(Double(x)) }
            }
        }
        guard !top.isEmpty, !bottom.isEmpty else { return nil }
        let lean = (top.reduce(0, +) / Double(top.count) - bottom.reduce(0, +) / Double(bottom.count)) / w
        if h > 1.4 * w && abs(lean) < 0.12 { return .straight }
        if lean > 0.12 { return .right }
        if lean < -0.12 { return .left }
        return abs(lean) < 0.05 ? .straight : nil
    }

    /// The blue arrow by day; at night Google draws a car, which sits at a fixed spot.
    static func findPuck(_ img: RGBAImage, top: Int) -> (x: Double, y: Double) {
        let W = img.width, H = img.height
        var sx = 0.0, sy = 0.0, n = 0
        for y in top..<Int(Double(H) * 0.86) {
            for x in Int(Double(W) * 0.25)..<Int(Double(W) * 0.75) where puck(img.rgb(x, y)) {
                sx += Double(x); sy += Double(y); n += 1
            }
        }
        let k = Double(W) / refW
        if Double(n) >= 200 * k * k { return (sx / Double(n), sy / Double(n)) }
        // night: the blue disc around the marker, where it is
        sx = 0; sy = 0; n = 0
        var sxx = 0.0, syy = 0.0
        for y in top..<Int(Double(H) * 0.86) {
            for x in Int(Double(W) * 0.15)..<Int(Double(W) * 0.85) where halo(img.rgb(x, y)) {
                let fx = Double(x), fy = Double(y)
                sx += fx; sy += fy; sxx += fx * fx; syy += fy * fy; n += 1
            }
        }
        if Double(n) >= haloMin * k * k {
            let c = Double(n), mx = sx / c, my = sy / c
            let sd = ((sxx / c - mx * mx + syy / c - my * my) / 2).squareRoot()
            if sd < haloSpread * Double(W) { return (mx, my) }
            // other blue on the map too (Google's tip bubble, a far route line): the round blob among them
            if let b = haloBlob(img, top: top) {
                let fx = Double(W) * puckAt.x, fy = Double(H) * puckAt.y
                // the blob may hold the street label under the marker too: Google's own spot when it is inside
                let inside = b.box.x0 <= fx && fx <= b.box.x1 && b.box.y0 <= fy && fy <= b.box.y1
                return inside ? (fx, fy) : b.centre
            }
        }
        return (Double(W) * puckAt.x, Double(H) * puckAt.y)
    }

    /// Centre and box of the biggest round, filled blob of halo pixels, looked at in 2x2 cells (gscreen.py halo_blob).
    static func haloBlob(_ img: RGBAImage, top: Int)
        -> (centre: (x: Double, y: Double), box: (x0: Double, y0: Double, x1: Double, y1: Double))? {
        let W = img.width, H = img.height
        let h2 = H / 2, w2 = W / 2
        let yEnd = Int(Double(H) * 0.86), xBeg = Int(Double(W) * 0.15), xEnd = Int(Double(W) * 0.85)
        var g = [Bool](repeating: false, count: h2 * w2)
        for y in max(0, top)..<min(yEnd, h2 * 2) {
            for x in xBeg..<min(xEnd, w2 * 2) where halo(img.rgb(x, y)) { g[(y / 2) * w2 + x / 2] = true }
        }
        var seen = [Bool](repeating: false, count: h2 * w2)
        let k = Double(W) / refW
        let minCells = haloMin * k * k / 16
        var best: (n: Int, c: (x: Double, y: Double), b: (x0: Double, y0: Double, x1: Double, y1: Double))?
        for i in 0..<(h2 * w2) where g[i] && !seen[i] {
            var stack = [i]
            seen[i] = true
            var n = 0, sx = 0, sy = 0, x0 = Int.max, y0 = Int.max, x1 = Int.min, y1 = Int.min
            while let j = stack.popLast() {
                let y = j / w2, x = j % w2
                n += 1; sx += x; sy += y
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                for (yy, xx) in [(y - 1, x), (y + 1, x), (y, x - 1), (y, x + 1)]
                where yy >= 0 && yy < h2 && xx >= 0 && xx < w2 {
                    let q = yy * w2 + xx
                    if g[q] && !seen[q] { seen[q] = true; stack.append(q) }
                }
            }
            guard Double(n) >= minCells else { continue }
            let bw = Double(x1 - x0 + 1), bh = Double(y1 - y0 + 1)
            guard bw / bh >= 0.6, bw / bh <= 1.6, Double(n) >= 0.45 * bw * bh else { continue }
            if best == nil || n > best!.n {
                best = (n, (2 * Double(sx) / Double(n) + 1, 2 * Double(sy) / Double(n) + 1),
                        (Double(2 * x0), Double(2 * y0), Double(2 * x1 + 2), Double(2 * y1 + 2)))
            }
        }
        return best.map { ($0.c, $0.b) }
    }

    /// Follows the route line from the marker forward (see gscreen.py route_points).
    static func routePoints(_ img: RGBAImage, puck p: (x: Double, y: Double), top: Int, bottom: Int,
                            maxPoints: Int = 30, isRoute: ((Int, Int, Int)) -> Bool = GScreen.route,
                            belowOK: Bool = false) -> [(x: Int, y: Int)] {
        let route = isRoute
        let W = img.width, H = img.height
        func on(_ x: Double, _ y: Double) -> Bool {
            let xi = Int(x.rounded()), yi = Int(y.rounded())
            return xi >= 0 && xi < W && yi >= top && yi < bottom && yi < H && route(img.rgb(xi, yi))
        }
        let R = 45 * Double(W) / refW
        // nearest route pixel to the marker, sampled every 2 px
        var best: (Double, Double, Double)?
        var count = 0
        for y in stride(from: top, to: min(bottom, H), by: 2) {
            for x in stride(from: 0, to: W, by: 2) where route(img.rgb(x, y)) {
                count += 1
                // not below the marker: the street-name bubble there has cyan edges (the route goes up)
                if !belowOK, Double(y) > p.y + R { continue }
                let d = (Double(x) - p.x) * (Double(x) - p.x) + (Double(y) - p.y) * (Double(y) - p.y)
                if best == nil || d < best!.2 { best = (Double(x), Double(y), d) }
            }
        }
        let k = Double(W) / refW
        guard let start = best, Double(count * 4) >= 50 * k * k, start.2 <= (16 * R) * (16 * R) else { return [] }
        var cur = (x: start.0, y: start.1)
        func point(_ ang: Double, _ r: Double) -> (Double, Double) {
            (cur.x + r * sin(ang * .pi / 180), cur.y - r * cos(ang * .pi / 180))
        }
        func runs(_ angles: [Double], _ r: Double) -> [[Double]] {
            var out: [[Double]] = [], run: [Double] = []
            for a in angles {
                let q = point(a, r)
                if on(q.0, q.1) { run.append(a) } else if !run.isEmpty { out.append(run); run = [] }
            }
            if !run.isEmpty { out.append(run) }
            return out
        }
        func mean(_ v: [Double]) -> Double { v.reduce(0, +) / Double(v.count) }
        var heading: Double?
        for r in [R, 2 * R] {
            let all = stride(from: -180.0, to: 180.0, by: 5.0).map { $0 }
            var rs = runs(all, r)
            if rs.count > 1, let f = rs.first, let l = rs.last, f.first == -180, l.last == 175 {
                rs[0] = l.map { $0 - 360 } + f
                rs.removeLast()
            }
            if !rs.isEmpty {
                heading = rs.map(mean).min { abs(pymod($0 + 180, 360) - 180) < abs(pymod($1 + 180, 360) - 180) }
                break
            }
        }
        var pts = [(x: Int(cur.x), y: Int(cur.y))]
        guard var h = heading else { return pts }
        for _ in 0..<200 {
            var moved = false
            for r in (1...7).map({ Double($0) * R }) {
                let rs = runs(stride(from: h - 100, through: h + 100, by: 5.0).map { $0 }, r)
                if let pick = rs.min(by: { abs(mean($0) - h) < abs(mean($1) - h) }) {
                    let a = mean(pick)
                    let q = point(a, r)
                    cur = (q.0, q.1)
                    h = a
                    moved = true
                    break
                }
            }
            guard moved, cur.y >= Double(top), cur.y < Double(bottom), cur.x >= 0, cur.x < Double(W) else { break }
            pts.append((Int(cur.x), Int(cur.y)))
        }
        let step = max(1, (pts.count + maxPoints - 1) / maxPoints)
        var out = stride(from: 0, to: pts.count, by: step).map { pts[$0] }
        if let l = pts.last, out.last! != l, out.count < maxPoints { out.append(l) }
        return Array(out.prefix(maxPoints))
    }

    static func bendIndex(_ px: [(x: Double, y: Double)], minTurn: Double = 35) -> Int? {
        guard px.count >= 3 else { return nil }
        for i in 1..<(px.count - 1) {
            let a = px[i - 1], b = px[i], c = px[i + 1]
            let h1 = atan2(b.x - a.x, a.y - b.y) * radToDeg
            let h2 = atan2(c.x - b.x, b.y - c.y) * radToDeg
            if abs(pymod(h2 - h1 + 180, 360) - 180) > minTurn { return i }
        }
        return nil
    }

    /// Metres per reference pixel from the banner distance and where the route bends on screen; nil when the
    /// turn is not on screen or right under the marker.
    public static func estimateScale(_ s: ScreenReading, width: Int, dist: Int?) -> Double? {
        guard let dist, dist > 0, let p = s.puck, s.route.count >= 5 else { return nil }
        let lead: [(x: Double, y: Double)] = [(p.x, p.y + 60 * Double(width) / refW), (p.x, p.y)]
        let pts = lead + s.route.map { (Double($0.x), Double($0.y)) }
        guard let i = bendIndex(pts) else { return nil }
        let path = Array(pts[1...i])
        var len = 0.0
        for j in 1..<max(1, path.count) { len += hypot(path[j].x - path[j - 1].x, path[j].y - path[j - 1].y) }
        len *= refW / Double(width)
        return len < 60 ? nil : Double(dist) / len
    }

    /// Route pixels -> contract metres (x right, y forward), turned so the first ~40 m point straight up.
    /// Pixel -> contract metres around the puck, turned so the first ~40 m of route point up (gscreen._frame).
    /// angle (radians, clockwise from up) turns by that instead: with Google north-up, the rider's course.
    static func frame(_ s: ScreenReading, width: Int, metresPerPx: Double, align: Bool,
                      angle: Double? = nil) -> ((Int, Int) -> (Int, Int))? {
        guard let p = s.puck else { return nil }
        let k = metresPerPx * refW / Double(width)
        var c = 1.0, sn = 0.0
        if let angle {
            c = cos(angle)
            sn = sin(angle)
        } else if align, !s.route.isEmpty {
            let pts = s.route.map { ((Double($0.x) - p.x) * k, (p.y - Double($0.y)) * k) }
            let ref = pts.first { hypot($0.0, $0.1) >= 40 } ?? pts[pts.count - 1]
            let ang = atan2(ref.0, ref.1)
            c = cos(ang)
            sn = sin(ang)
        }
        return { x, y in
            let mx = (Double(x) - p.x) * k, my = (p.y - Double(y)) * k
            return (pyRound(mx * c - my * sn), pyRound(mx * sn + my * c))
        }
    }

    public static func mapMetres(_ s: ScreenReading, width: Int, metresPerPx: Double = defaultMetresPerPx,
                                 align: Bool = true, angle: Double? = nil) -> [(Int, Int)] {
        guard !s.route.isEmpty,
              let f = frame(s, width: width, metresPerPx: metresPerPx, align: align, angle: angle) else { return [] }
        var pts = s.route.map { f($0.x, $0.y) }
        // Google's marker halo hides the first metres of the route: start the line at the rider
        if pts[0] != (0, 0) && hypot(Double(pts[0].0), Double(pts[0].1)) <= routeGapM { pts.insert((0, 0), at: 0) }
        return pts
    }

    /// Other roads in the route's frame: cut to reachM around the rider, nearest first, maxPoints in all.
    public static func roadMetres(_ s: ScreenReading, width: Int, metresPerPx: Double = defaultMetresPerPx,
                                  scaleM: Int = 300, maxPoints: Int = roadPoints,
                                  angle: Double? = nil) -> [[(Int, Int)]] {
        let reachM = roadReachM * scaleM / 300, aheadM = roadAheadM * scaleM / 300
        guard !s.roads.isEmpty,
              let f = frame(s, width: width, metresPerPx: metresPerPx, align: true, angle: angle) else { return [] }
        var out: [[(Int, Int)]] = []
        for ln in s.roads {
            var cur: [(Int, Int)] = []
            for q in ln {
                let p = f(q.x, q.y)
                if p.0 * p.0 + (p.1 - aheadM) * (p.1 - aheadM) <= reachM * reachM { cur.append(p); continue }
                if cur.count >= 2 { out.append(cur) }
                cur = []
            }
            if cur.count >= 2 { out.append(cur) }
        }
        var res: [[(Int, Int)]] = [], budget = maxPoints
        for ln in out {
            if budget < 2 { break }
            let cut = Array(ln.prefix(budget))
            res.append(cut)
            budget -= cut.count
        }
        return res
    }

    // MARK: other roads

    /// Day theme: most of the map near-white; night: dark navy.
    static func isDay(_ img: RGBAImage, top: Int, bottom: Int) -> Bool {
        var n = 0, w = 0
        for y in stride(from: top, to: bottom, by: 8) {
            for x in stride(from: 0, to: img.width, by: 8) {
                n += 1
                if white(img.rgb(x, y)) { w += 1 }
            }
        }
        return n > 0 && Double(w) / Double(n) > 0.3
    }

    /// Other roads, blue-grey (gscreen.road_mask).
    static func road(_ c: (Int, Int, Int), day: Bool) -> Bool {
        let (r, g, b) = c
        if day { return r >= 120 && r <= 190 && b - r >= 12 && b - r <= 50 && g >= r && g <= b + 4 }
        // b up to 185, b - r up to 80: the screen recorder gives (102,121,175) where a screenshot has (104,120,168)
        let grey = r >= 50 && r <= 125 && g >= 75 && g <= 140 && b >= 100 && b <= 185 && b - r >= 25 && b - r <= 80
        let alt = r >= 60 && r <= 110 && g >= 115 && g <= 160 && b >= 160 && b <= 210 && b - r >= 80 && b - r <= 125
        return grey || alt // alt: an alternative route, (84,136,185) at night; it is a road too
    }

    /// Douglas-Peucker: keeps the points that bend the line by more than tol pixels.
    static func simplify(_ pts: [(x: Int, y: Int)], _ tol: Double) -> [(x: Int, y: Int)] {
        guard pts.count >= 3 else { return pts }
        let a = pts[0], z = pts[pts.count - 1]
        let dx = Double(z.x - a.x), dy = Double(z.y - a.y), n = hypot(dx, dy)
        var best = -1.0, bi = 0
        for i in 1..<(pts.count - 1) {
            let x = Double(pts[i].x - a.x), y = Double(pts[i].y - a.y)
            let d = n > 0 ? abs(dy * x - dx * y) / n : hypot(x, y)
            if d > best { best = d; bi = i }
        }
        if best <= tol { return [a, z] }
        return Array(simplify(Array(pts[...bi]), tol).dropLast()) + simplify(Array(pts[bi...]), tol)
    }

    struct Cell: Hashable { let i: Int, j: Int }

    /// The roads around the route as pixel polylines (gscreen.road_lines): cells with a little road colour get a
    /// node, neighbouring nodes are joined where the colour runs between them, chains are straightened.
    /// Zhang-Suen thinning on a w x h grid (row-major, 1 = set): a road of any width becomes its centre line.
    /// Same as gscreen.thin; rows outside lo..<hi are empty and are skipped.
    static func thin(_ m: inout [UInt8], w: Int, h: Int, lo: Int, hi: Int) {
        func at(_ x: Int, _ y: Int) -> Int { x < 0 || y < 0 || x >= w || y >= h ? 0 : Int(m[y * w + x]) }
        var kill: [Int] = []
        var changed = true
        while changed {
            changed = false
            for step in 0..<2 {
                kill.removeAll(keepingCapacity: true)
                for y in max(0, lo)..<min(h, hi) {
                    for x in 0..<w where m[y * w + x] == 1 {
                        let p2 = at(x, y - 1), p3 = at(x + 1, y - 1), p4 = at(x + 1, y), p5 = at(x + 1, y + 1)
                        let p6 = at(x, y + 1), p7 = at(x - 1, y + 1), p8 = at(x - 1, y), p9 = at(x - 1, y - 1)
                        let nb = [p2, p3, p4, p5, p6, p7, p8, p9]
                        let b = nb.reduce(0, +)
                        if b < 2 || b > 6 { continue }
                        var a = 0
                        for k in 0..<8 where nb[k] == 0 && nb[(k + 1) % 8] == 1 { a += 1 }
                        if a != 1 { continue }
                        let c = step == 0 ? (p2 * p4 * p6 == 0 && p4 * p6 * p8 == 0)
                                          : (p2 * p4 * p8 == 0 && p2 * p6 * p8 == 0)
                        if c { kill.append(y * w + x) }
                    }
                }
                if !kill.isEmpty {
                    for i in kill { m[i] = 0 }
                    changed = true
                }
            }
        }
    }

    static let roadCell = 30.0, roadMaxLines = 80, puckGap = 1.2
    /// The watch's map: 300 m = 200 px, a 205 px circle whose centre is 67 px (100 m) in front of the rider.
    public static let roadReachM = 320, roadAheadM = 100, roadPoints = 200
    /// A route that starts this close to the rider is joined to it.
    static let routeGapM = 150.0

    static func roadLines(_ img: RGBAImage, puck p: (x: Double, y: Double), top top0: Int, bottom: Int,
                          maxLines: Int = roadMaxLines, cell: Double = roadCell,
                          isRoad: (((Int, Int, Int)) -> Bool)? = nil, nearFirst: Bool = true) -> [[(x: Int, y: Int)]] {
        let W = img.width, H = img.height
        let C = 2 * max(4, pyRound(cell * Double(W) / refW / 2))
        let top = top0 + (top0 & 1)
        let day = isRoad == nil ? isDay(img, top: top, bottom: bottom) : false
        func on(_ x: Int, _ y: Int) -> Bool {
            guard y >= top, y < bottom, x >= 0, x < W else { return false }
            let c = img.rgb(x, y)
            if let isRoad { return isRoad(c) }
            return road(c, day: day) && !route(c)
        }
        // the half-size grid (every 2nd pixel), thinned
        let w2 = (W + 1) / 2, h2 = (H + 1) / 2
        var sk = [UInt8](repeating: 0, count: w2 * h2)
        for y in stride(from: top, to: min(bottom, H), by: 2) {
            for x in stride(from: 0, to: W, by: 2) where on(x, y) { sk[(y / 2) * w2 + x / 2] = 1 }
        }
        thin(&sk, w: w2, h: h2, lo: top / 2, hi: (bottom + 1) / 2)
        let cols = W / C, rows = max(0, (bottom - top) / C)
        let side = C / 2
        var node: [Cell: (x: Int, y: Int)] = [:]
        var order: [Cell] = []
        for j in 0..<rows {
            for i in 0..<cols {
                let y0 = top + j * C, x0 = i * C
                var n = 0, sx = 0, sy = 0
                for jj in 0..<side where (y0 / 2 + jj) < h2 {
                    for ii in 0..<side where (x0 / 2 + ii) < w2 && sk[(y0 / 2 + jj) * w2 + x0 / 2 + ii] == 1 {
                        n += 1; sx += ii; sy += jj
                    }
                }
                if n < 2 { continue }
                let cx = x0 + 2 * pyRound(Double(sx) / Double(n)), cy = y0 + 2 * pyRound(Double(sy) / Double(n))
                let ddx = Double(cx) - p.x, ddy = Double(cy) - p.y
                if nearFirst && ddx * ddx + ddy * ddy < (puckGap * Double(C)) * (puckGap * Double(C)) { continue }
                node[Cell(i: i, j: j)] = (cx, cy)
                order.append(Cell(i: i, j: j))
            }
        }
        func near(_ x: Int, _ y: Int) -> Bool {
            for yy in stride(from: max(0, y - 2), to: min(H, y + 3), by: 2) {
                for xx in stride(from: max(0, x - 2), to: min(W, x + 3), by: 2) where on(xx, yy) { return true }
            }
            return false
        }
        func joined(_ a: (x: Int, y: Int), _ b: (x: Int, y: Int)) -> Bool {
            var k = 0
            for t in 1...8 {
                let x = pyRound(Double(a.x) + Double(b.x - a.x) * Double(t) / 9)
                let y = pyRound(Double(a.y) + Double(b.y - a.y) * Double(t) / 9)
                if near(x, y) { k += 1 }
            }
            return k >= 7
        }
        var adj: [Cell: [Cell]] = [:]
        for c in order { adj[c] = [] }
        func link(_ u: Cell, _ v: Cell) { adj[u]!.append(v); adj[v]!.append(u) }
        for c in order {
            for d in [(1, 0), (0, 1)] {
                let v = Cell(i: c.i + d.0, j: c.j + d.1)
                if let q = node[v], joined(node[c]!, q) { link(c, v) }
            }
        }
        for c in order {
            for di in [1, -1] {
                let v = Cell(i: c.i + di, j: c.j + 1)
                guard let q = node[v], joined(node[c]!, q) else { continue }
                let via = [Cell(i: c.i + di, j: c.j), Cell(i: c.i, j: c.j + 1)]
                if via.contains(where: { w in adj[w].map { $0.contains(c) && $0.contains(v) } ?? false }) { continue }
                link(c, v)
            }
        }
        func key(_ a: Cell, _ b: Cell) -> [Cell] { (a.j, a.i) < (b.j, b.i) ? [a, b] : [b, a] }
        var seen = Set<[Cell]>()
        var chains: [[Cell]] = []
        let starts = order.filter { adj[$0]!.count != 2 } + order
        for start in starts {
            for nxt in adj[start]!.sorted(by: { ($0.j, $0.i) < ($1.j, $1.i) }) {
                if seen.contains(key(start, nxt)) { continue }
                var chain = [start], prev = start, cur = nxt
                seen.insert(key(prev, cur))
                while true {
                    chain.append(cur)
                    let a = adj[cur]!
                    if a.count != 2 { break }
                    let n2 = a[1] == prev ? a[0] : a[1]
                    if seen.contains(key(cur, n2)) { break }
                    seen.insert(key(cur, n2))
                    prev = cur
                    cur = n2
                }
                chains.append(chain)
            }
        }
        // a thick road gives a ladder of small squares: drop the small loops, keep one of two parallel chains,
        // then join chains end to end where exactly two meet
        func smallLoop(_ c: [Cell]) -> Bool {
            let xs = c.map { node[$0]!.x }, ys = c.map { node[$0]!.y }
            return c[0] == c[c.count - 1]
                && Double(max(xs.max()! - xs.min()!, ys.max()! - ys.min()!)) < 2.5 * Double(C)
        }
        chains = chains.filter { !smallLoop($0) }
        var kept: [[Cell]] = []
        var pairs = Set<Set<Cell>>()
        for c in chains {
            let k: Set<Cell> = [c[0], c[c.count - 1]]
            if c[0] != c[c.count - 1], pairs.contains(k) { continue }
            pairs.insert(k)
            kept.append(c)
        }
        chains = kept
        var merged = true
        while merged {
            merged = false
            for k in order {
                let ends = chains.indices.filter { chains[$0][0] != chains[$0].last! && (chains[$0][0] == k || chains[$0].last! == k) }
                if ends.count != 2 { continue }
                var a = chains[ends[0]], b = chains[ends[1]]
                if a[0] == k { a.reverse() }
                if b.last! == k { b.reverse() }
                if a[0] == b.last! { continue }
                chains = chains.indices.filter { !ends.contains($0) }.map { chains[$0] } + [a + b.dropFirst()]
                merged = true
                break
            }
        }
        var lines: [[(x: Int, y: Int)]] = []
        for chain in chains {
            let ch = chain.map { node[$0]! }
            var len = 0.0
            for i in 1..<ch.count { len += hypot(Double(ch[i].x - ch[i - 1].x), Double(ch[i].y - ch[i - 1].y)) }
            if len < 1.5 * Double(C) { continue }
            let ln = simplify(ch, 0.35 * Double(C))
            let z = ln[ln.count - 1]
            if ln.count <= 3, hypot(Double(z.x - ln[0].x), Double(z.y - ln[0].y)) < Double(C) { continue }
            lines.append(ln)
        }
        if !nearFirst { return Array(lines.prefix(maxLines)) } // no marker (Apple pictures): picture order
        func d2(_ ln: [(x: Int, y: Int)]) -> Double {
            ln.map { (Double($0.x) - p.x) * (Double($0.x) - p.x) + (Double($0.y) - p.y) * (Double($0.y) - p.y) }.min()!
        }
        let ranked = lines.enumerated().map { ($0.offset, d2($0.element)) }
            .sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 < $1.0 }
        return ranked.prefix(maxLines).map { lines[$0.0] }
    }
}

// MARK: text from Vision

public struct BannerText: Equatable, Sendable {
    public var dist: Int?
    public var road: String
    public var instruction: String
}

public struct FooterText: Equatable, Sendable {
    public var etaMin: Int?
    public var remain: Int?
    public var arriveClock: String?
}

public enum ScreenText {
    private static func re(_ p: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: [.caseInsensitive])
    }

    private static let distRe = re("(\\d+(?:[.,]\\d+)?)\\s*(km|m)\\b")
    private static let distOnly = re("^[\\d.,]+\\s*(?:km|m)$")
    private static let towardRe = re("^(?:về phía|hướng về|toward|towards)\\s+(.+)$")
    private static let verbRe = re("^(?:đi thẳng|đi tiếp|tiếp tục|rẽ|quay đầu|chếch|giữ|nhập|đi theo|đến|head|continue|"
        + "turn|keep|make|merge|take|slight|go straight|arrive)")
    private static let minRe = re("(\\d+)\\s*(?:phút|min)")
    private static let hoursRe = re("(\\d+)\\s*(?:giờ|h|hr)\\b(?:\\s*(\\d+)\\b(?!\\s*(?:km|m)\\b))?")
    private static let clockRe = re("\\b(\\d{1,2}):(\\d{2})\\b")

    private static func first(_ r: NSRegularExpression, _ s: String) -> [String?]? {
        guard let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } }
    }

    /// "200 m" -> 200, "1,6 km" -> 1600.
    public static func metres(_ s: String) -> Int? {
        guard let g = first(distRe, s), let v = Double(g[1]!.replacingOccurrences(of: ",", with: ".")) else {
            return nil
        }
        return g[2]!.lowercased() == "km" ? pyRound(v * 1000) : pyRound(v)
    }

    public static func banner(_ lines: [String]) -> BannerText {
        var dist: Int?
        var rest: [String] = []
        for ln in joinUnits(lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }) {
            if dist == nil, first(distOnly, ln) != nil, let d = metres(ln) { dist = d } else { rest.append(ln) }
        }
        let text = rest.joined(separator: " ")
        let road: String
        if let g = first(towardRe, text), let r = g[1] {
            road = r.trimmingCharacters(in: .whitespaces)
        } else {
            let r = roadFrom(text)
            road = !r.isEmpty ? r : (first(verbRe, text) != nil ? "" : text)
        }
        return BannerText(dist: dist, road: road, instruction: text)
    }

    private static let numRe = re("^\\d+(?:[.,]\\d+)?$")
    private static let unitRe = re("^k?m$")
    private static let leadRe = re("^(\\d+(?:[.,]\\d+)?\\s*(?:km|m))\\s+(.+)$")

    /// OCR may split Google's "800m" (small grey unit) into "800" and "m", or merge it with the street.
    static func joinUnits(_ lines: [String]) -> [String] {
        let unit = lines.first { first(unitRe, $0) != nil }
        var out: [String] = []
        for l in lines {
            if first(unitRe, l) != nil { continue }
            if first(numRe, l) != nil {
                out.append("\(l) \(unit ?? (l.contains(",") || l.contains(".") ? "km" : "m"))")
            } else if let g = first(leadRe, l), let a = g[1], let b = g[2] {
                out += [a, b]
            } else {
                out.append(l)
            }
        }
        return out
    }

    public static func footer(_ lines: [String]) -> FooterText {
        let text = lines.joined(separator: " ")
        let mins = first(minRe, text), hours = first(hoursRe, text)
        var eta = (hours.flatMap { Int($0[1]!) } ?? 0) * 60 + (mins.flatMap { Int($0[1]!) } ?? 0)
        if let h = hours, mins == nil, let e = h[2], let extra = Int(e) { eta += extra }
        return FooterText(etaMin: mins != nil || hours != nil ? eta : nil, remain: metres(text),
                          arriveClock: first(clockRe, text).flatMap { $0[0] })
    }
}
