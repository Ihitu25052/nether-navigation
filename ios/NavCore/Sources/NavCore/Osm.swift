import Foundation

/// OpenStreetMap roads for the watch's mini map, laid onto what Google Maps shows: Swift twin of
/// tools/reference/osm.py (see there for the frames). Anchor A = metres east/north of a fixed point; screen S = metres
/// right/up from Google's marker; view = the contract's map metres.
public enum Osm {
    public static let earthR = 6371008.8
    static let highways = ["motorway", "trunk", "primary", "secondary", "tertiary", "unclassified", "residential",
                           "living_street", "service", "pedestrian", "track", "road", "motorway_link", "trunk_link",
                           "primary_link", "secondary_link", "tertiary_link"]
    public static let fetchRadiusM = 1500.0
    public static let refetchM = 600.0
    public static let baseRadiusM = 850.0
    static let reanchorM = 300.0
    /// Placed by GPS: the base is centred this far ahead along the course, and while standing (red light) the
    /// next base goes early once the point ahead is earlyM from the anchor.
    public static let leadM = 300.0
    static let earlyM = 120.0
    public static let basePoints = 1400
    static let simplifyM = 2.0
    static let sampleM = 6.0
    static let fitGates: [Double] = [30, 22, 16, 12, 9, 7, 6, 5, 5, 5, 5, 5]
    static let inlierM = 8.0
    static let minInliers = 25
    static let minInlierShare = 0.6
    static let cosTurn = cos(30 * Double.pi / 180)
    static let extraM = 12.0
    public static let startTurns: [Double] = [0, -5, 5, -10, 10]
    public static let startScales: [Double] = [1.0, 0.88, 1.13]
    /// Google's zoom estimate can be off by a lot when the next turn is far (Google zooms out): fit scales this wide.
    static let minS = 0.5, maxS = 2.0
    /// The wide search when nothing fits: every 20 degrees (Google may be turned by the compass), five scales.
    public static let wideTurns: [Double] = stride(from: 0.0, to: 360.0, by: 20.0).map { $0 }
    public static let wideScales: [Double] = [1.0, 0.8, 1.25, 0.6, 1.6]
    static let goodShare = 0.9

    public typealias P = (x: Double, y: Double)

    public static func overpassQuery(lat: Double, lon: Double, radiusM: Double = fetchRadiusM) -> String {
        let dlat = radiusM / earthR * 180 / .pi
        let dlon = dlat / max(0.01, cos(lat * .pi / 180))
        let f = { (v: Double) in String(format: "%.6f", v) }
        return "[out:json][timeout:20];way[\"highway\"~\"^(\(highways.joined(separator: "|")))$\"]"
            + "(\(f(lat - dlat)),\(f(lon - dlon)),\(f(lat + dlat)),\(f(lon + dlon)));out geom;"
    }

    /// Overpass JSON (out geom) -> (lat, lon) polylines.
    public static func parseOverpass(_ data: Data) throws -> [[(lat: Double, lon: Double)]] {
        struct Pt: Decodable { var lat: Double; var lon: Double }
        struct El: Decodable { var type: String; var geometry: [Pt?]? }
        struct Doc: Decodable { var elements: [El] }
        return try JSONDecoder().decode(Doc.self, from: data).elements.compactMap { el in
            let pts = (el.geometry ?? []).compactMap { $0 }.map { (lat: $0.lat, lon: $0.lon) }
            return el.type == "way" && pts.count >= 2 ? pts : nil
        }
    }

    /// The point m metres from (lat, lon) along courseDeg (0 = north).
    public static func ahead(lat: Double, lon: Double, courseDeg: Double, m: Double) -> (lat: Double, lon: Double) {
        let t = courseDeg * .pi / 180
        return (lat + m * cos(t) / earthR * 180 / .pi,
                lon + m * sin(t) / (earthR * cos(lat * .pi / 180)) * 180 / .pi)
    }

    public static func enu(_ lat: Double, _ lon: Double, _ lat0: Double, _ lon0: Double) -> P {
        ((lon - lon0) * .pi / 180 * earthR * cos(lat0 * .pi / 180), (lat - lat0) * .pi / 180 * earthR)
    }

    static func dp(_ pts: [P], _ tol: Double) -> [P] {
        guard pts.count >= 3 else { return pts }
        let (a, z) = (pts[0], pts[pts.count - 1])
        let dx = z.x - a.x, dy = z.y - a.y, n = hypot(dx, dy)
        var best = -1.0, bi = 0
        for i in 1..<(pts.count - 1) {
            let p = pts[i]
            let d = n > 0 ? abs(dy * (p.x - a.x) - dx * (p.y - a.y)) / n : hypot(p.x - a.x, p.y - a.y)
            if d > best { best = d; bi = i }
        }
        if best <= tol { return [a, z] }
        return Array(dp(Array(pts[...bi]), tol).dropLast()) + dp(Array(pts[bi...]), tol)
    }

    /// OSM ways -> anchor-frame polylines (whole metres) cut to radiusM, simplified, nearest first, maxPoints with
    /// the separators.
    public static func baseLines(_ ways: [[(lat: Double, lon: Double)]], lat0: Double, lon0: Double,
                                 radiusM: Double = baseRadiusM, maxPoints: Int = basePoints) -> [[(Int, Int)]] {
        var pieces: [[P]] = []
        for w in ways {
            var cur: [P] = []
            for q in w {
                let p = enu(q.lat, q.lon, lat0, lon0)
                if p.x * p.x + p.y * p.y <= radiusM * radiusM { cur.append(p); continue }
                if cur.count >= 2 { pieces.append(cur) }
                cur = []
            }
            if cur.count >= 2 { pieces.append(cur) }
        }
        var lines: [[(Int, Int)]] = []
        for pc in pieces {
            var ln: [(Int, Int)] = []
            for p in dp(pc, simplifyM) {
                let q = (pyRound(p.x), pyRound(p.y))
                if let l = ln.last, l == q { continue }
                ln.append(q)
            }
            if ln.count >= 2 { lines.append(ln) }
        }
        let keyed = lines.map { ln in (ln.map { $0.0 * $0.0 + $0.1 * $0.1 }.min()!, ln) }
        // stable, as Python's sort
        let sorted = keyed.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map(\.element.1)
        var out: [[(Int, Int)]] = []
        var used = 0
        for ln in sorted {
            let need = ln.count + (out.isEmpty ? 0 : 1)
            if used + need > maxPoints { continue }
            out.append(ln)
            used += need
        }
        return out
    }

    /// S = s R(theta) A + (tx, ty); theta counter-clockwise.
    public struct Sim: Equatable, Sendable {
        public var s = 1.0, theta = 0.0, tx = 0.0, ty = 0.0

        public init(s: Double = 1, theta: Double = 0, tx: Double = 0, ty: Double = 0) {
            (self.s, self.theta, self.tx, self.ty) = (s, theta, tx, ty)
        }

        public func apply(_ x: Double, _ y: Double) -> P {
            let c = s * cos(theta), sn = s * sin(theta)
            return (c * x - sn * y + tx, sn * x + c * y + ty)
        }

        var inverse: Sim {
            let c = cos(-theta) / s, sn = sin(-theta) / s
            return Sim(s: 1 / s, theta: -theta, tx: -(c * tx - sn * ty), ty: -(sn * tx + c * ty))
        }

        func turn(_ ux: Double, _ uy: Double) -> P {
            let c = cos(theta), sn = sin(theta)
            return (c * ux - sn * uy, sn * ux + c * uy)
        }

        /// Then a turn by dt and a scale by ds about the screen origin (the rider).
        func turned(_ dt: Double, _ ds: Double = 1) -> Sim {
            let c = ds * cos(dt), sn = ds * sin(dt)
            return Sim(s: s * ds, theta: theta + dt, tx: c * tx - sn * ty, ty: sn * tx + c * ty)
        }
    }

    /// Google's view is heading-up: the course (clockwise from north) points up the screen, the rider at the marker.
    public static func guess(rider: P, courseDeg: Double, s: Double = 1) -> Sim {
        let t = courseDeg * .pi / 180
        let c = s * cos(t), sn = s * sin(t)
        return Sim(s: s, theta: t, tx: -(c * rider.x - sn * rider.y), ty: -(sn * rider.x + c * rider.y))
    }

    public struct Sample: Sendable { var x, y, ux, uy: Double }

    /// Google's grey roads and cyan route in screen metres, one point every sampleM, with the line's direction.
    public static func screenSamples(_ r: ScreenReading, width: Int, metresPerPx: Double) -> [Sample] {
        guard let puck = r.puck else { return [] }
        let k = metresPerPx * GScreen.refW / Double(width)
        var lines = r.roads
        if r.route.count >= 2 { lines.append(r.route) }
        var out: [Sample] = []
        for ln in lines {
            let pts = ln.map { (x: (Double($0.x) - puck.x) * k, y: (puck.y - Double($0.y)) * k) }
            for j in 0..<max(0, pts.count - 1) {
                let a = pts[j], b = pts[j + 1]
                let L = hypot(b.x - a.x, b.y - a.y)
                if L == 0 { continue }
                let ux = (b.x - a.x) / L, uy = (b.y - a.y) / L
                let n = max(1, Int((L / sampleM).rounded(.down)))
                for i in (j == 0 ? 0 : 1)...n {
                    out.append(Sample(x: a.x + (b.x - a.x) * Double(i) / Double(n),
                                      y: a.y + (b.y - a.y) * Double(i) / Double(n), ux: ux, uy: uy))
                }
            }
        }
        return out
    }

    /// Segments in a bucket grid, for the nearest point on any of them.
    public final class Grid: @unchecked Sendable {
        struct Key: Hashable { var i, j: Int }
        let cell: Double
        var b: [Key: [(Double, Double, Double, Double)]] = [:]

        public init(_ lines: [[P]], cell: Double = 20) {
            self.cell = cell
            for ln in lines where ln.count >= 2 {
                for k in 0..<(ln.count - 1) {
                    let (p, q) = (ln[k], ln[k + 1])
                    let seg = (p.x, p.y, q.x, q.y)
                    for i in Int(floor(min(p.x, q.x) / cell))...Int(floor(max(p.x, q.x) / cell)) {
                        for j in Int(floor(min(p.y, q.y) / cell))...Int(floor(max(p.y, q.y) / cell)) {
                            b[Key(i: i, j: j), default: []].append(seg)
                        }
                    }
                }
            }
        }

        /// (qx, qy, distance) of the nearest point within gate on a segment within 30 degrees of (ux, uy) (any
        /// segment when that is zero).
        func nearest(_ x: Double, _ y: Double, _ gate: Double, _ ux: Double = 0, _ uy: Double = 0) -> (Double, Double, Double)? {
            var best: (Double, Double, Double)?
            let r = Int(ceil(gate / cell))
            let ci = Int(floor(x / cell)), cj = Int(floor(y / cell))
            for i in (ci - r)...(ci + r) {
                for j in (cj - r)...(cj + r) {
                    guard let segs = b[Key(i: i, j: j)] else { continue }
                    for (x0, y0, x1, y1) in segs {
                        let dx = x1 - x0, dy = y1 - y0
                        let L = dx * dx + dy * dy
                        if (ux != 0 || uy != 0) && L > 0 && abs(dx * ux + dy * uy) < Osm.cosTurn * L.squareRoot() {
                            continue
                        }
                        let t = L == 0 ? 0 : max(0, min(1, ((x - x0) * dx + (y - y0) * dy) / L))
                        let qx = x0 + t * dx, qy = y0 + t * dy
                        let d = hypot(x - qx, y - qy)
                        if d <= gate, best == nil || d < best!.2 { best = (qx, qy, d) }
                    }
                }
            }
            return best
        }
    }

    static func umeyama(_ src: [P], _ dst: [P]) -> Sim {
        let n = Double(src.count)
        let mx = src.reduce(0) { $0 + $1.x } / n, my = src.reduce(0) { $0 + $1.y } / n
        let nx = dst.reduce(0) { $0 + $1.x } / n, ny = dst.reduce(0) { $0 + $1.y } / n
        var a = 0.0, b = 0.0, v = 0.0
        for (p, q) in zip(src, dst) {
            let x = p.x - mx, y = p.y - my, u = q.x - nx, w = q.y - ny
            a += x * u + y * w
            b += x * w - y * u
            v += x * x + y * y
        }
        let theta = atan2(b, a)
        let s = v > 0 ? hypot(a, b) / v : 1
        let c = s * cos(theta), sn = s * sin(theta)
        return Sim(s: s, theta: theta, tx: nx - (c * mx - sn * my), ty: ny - (sn * mx + c * my))
    }

    public struct Fit: Sendable {
        public var sim: Sim
        public var ok: Bool
        public var inliers: Int
        public var share: Double
        public var rms: Double
    }

    /// ICP: Google's points (screen metres) against the OSM segments (anchor frame), from start (anchor -> screen).
    public static func fit(_ samples: [Sample], _ grid: Grid, start: Sim) -> Fit {
        guard samples.count >= minInliers else { return Fit(sim: start, ok: false, inliers: 0, share: 0, rms: 0) }
        var cur = start
        for gate in fitGates {
            let inv = cur.inverse
            var src: [P] = [], dst: [P] = []
            for p in samples {
                let a = inv.apply(p.x, p.y), d = inv.turn(p.ux, p.uy)
                if let q = grid.nearest(a.x, a.y, gate / cur.s, d.x, d.y) {
                    src.append((q.0, q.1))
                    dst.append((p.x, p.y))
                }
            }
            if src.count < minInliers {
                return Fit(sim: cur, ok: false, inliers: src.count, share: Double(src.count) / Double(samples.count), rms: 0)
            }
            cur = umeyama(src, dst)
        }
        let inv = cur.inverse
        var ds: [Double] = []
        for p in samples {
            let a = inv.apply(p.x, p.y), d = inv.turn(p.ux, p.uy)
            if let q = grid.nearest(a.x, a.y, inlierM / cur.s, d.x, d.y) { ds.append(q.2 * cur.s) }
        }
        let share = Double(ds.count) / Double(samples.count)
        let rms = ds.isEmpty ? 0 : (ds.reduce(0) { $0 + $1 * $1 } / Double(ds.count)).squareRoot()
        let ok = ds.count >= minInliers && share >= minInlierShare && cur.s >= minS && cur.s <= maxS
        return Fit(sim: cur, ok: ok, inliers: ds.count, share: share, rms: rms)
    }

    /// fit() from the guess turned and scaled about the rider; the best one (stops at one that lays goodShare).
    public static func fitBest(_ samples: [Sample], _ grid: Grid, start: Sim, turns: [Double] = startTurns,
                               scales: [Double] = startScales) -> Fit {
        var best: Fit?
        for ds in scales {
            for dt in turns {
                let f = fit(samples, grid, start: start.turned(dt * .pi / 180, ds))
                if let b = best {
                    if f.inliers > b.inliers || (f.inliers == b.inliers && f.rms < b.rms) { best = f }
                } else {
                    best = f
                }
                if f.ok && f.share >= goodShare { return best! }
            }
        }
        return best!
    }

    /// The turn GScreen.frame gives the picture (0 without a route).
    public static func alignAngle(_ r: ScreenReading, width: Int, metresPerPx: Double) -> Double {
        guard let puck = r.puck, !r.route.isEmpty else { return 0 }
        let k = metresPerPx * GScreen.refW / Double(width)
        let pts = r.route.map { (x: (Double($0.x) - puck.x) * k, y: (puck.y - Double($0.y)) * k) }
        let ref = pts.first { hypot($0.x, $0.y) >= 40 } ?? pts[pts.count - 1]
        return atan2(ref.x, ref.y)
    }

    /// Anchor -> view for the watch: (a, b, ux, uy), a and b in 1/4096.
    public static func view(_ m: Sim, alignAngle: Double) -> (Int16, Int16, Int16, Int16) {
        let th = m.theta + alignAngle
        let a = m.s * cos(th), b = m.s * sin(th)
        let ca = cos(alignAngle), sa = sin(alignAngle)
        let ux = ca * m.tx - sa * m.ty, uy = sa * m.tx + ca * m.ty
        let clamp = { (v: Double) in Int16(max(-32767, min(32767, pyRound(v)))) }
        return (clamp(a * 4096), clamp(b * 4096), clamp(ux), clamp(uy))
    }

    static func dense(_ ln: [(x: Int, y: Int)], _ step: Double) -> [P] {
        guard let f = ln.first else { return [] }
        var out: [P] = [(Double(f.x), Double(f.y))]
        for j in 0..<max(0, ln.count - 1) {
            let a = (x: Double(ln[j].x), y: Double(ln[j].y)), b = (x: Double(ln[j + 1].x), y: Double(ln[j + 1].y))
            let n = max(1, Int((hypot(b.x - a.x, b.y - a.y) / max(1, step)).rounded(.down)))
            for i in 1...n { out.append((a.x + (b.x - a.x) * Double(i) / Double(n), a.y + (b.y - a.y) * Double(i) / Double(n))) }
        }
        return out
    }

    /// Google's grey roads where OSM has none (pixel polylines, cut where they run along an OSM road).
    public static func extras(_ r: ScreenReading, width: Int, metresPerPx: Double, grid: Grid, sim m: Sim) -> [[(x: Int, y: Int)]] {
        guard let puck = r.puck else { return [] }
        let k = metresPerPx * GScreen.refW / Double(width)
        let inv = m.inverse
        var out: [[P]] = []
        for ln in r.roads {
            var cur: [P] = []
            for p in dense(ln, sampleM / k) {
                let a = inv.apply((p.x - puck.x) * k, (puck.y - p.y) * k)
                if grid.nearest(a.x, a.y, extraM / m.s) == nil {
                    cur.append((Double(pyRound(p.x)), Double(pyRound(p.y))))
                    continue
                }
                if cur.count >= 2 { out.append(cur) }
                cur = []
            }
            if cur.count >= 2 { out.append(cur) }
        }
        return out.map { dp($0, 2).map { (x: Int($0.x), y: Int($0.y)) } }
    }

    /// The phone's OSM state for one trip.
    public struct Layer: Sendable {
        public private(set) var ways: [[(lat: Double, lon: Double)]] = []
        public private(set) var fetchedAt: (lat: Double, lon: Double)?
        public private(set) var anchor: (lat: Double, lon: Double)?
        public private(set) var anchorId: UInt8 = 0
        public private(set) var base: [[(Int, Int)]] = []
        public private(set) var grid: Grid?
        public var last: Sim?

        public init() {}

        public func needsFetch(lat: Double, lon: Double) -> Bool {
            guard let f = fetchedAt else { return true }
            let p = Osm.enu(lat, lon, f.lat, f.lon)
            return hypot(p.x, p.y) > Osm.refetchM
        }

        public mutating func setWays(_ w: [[(lat: Double, lon: Double)]], lat: Double, lon: Double) {
            ways = w
            fetchedAt = (lat, lon)
            anchor = nil
        }

        /// True when the watch needs a new base. With a course the base is centred leadM ahead of the rider
        /// (the way the rider goes), and standing sends the next one early.
        mutating func reanchor(lat: Double, lon: Double, courseDeg: Double? = nil, standing: Bool = false) -> Bool {
            guard !ways.isEmpty else { return false }
            let c: (lat: Double, lon: Double) = courseDeg.map { Osm.ahead(lat: lat, lon: lon, courseDeg: $0, m: Osm.leadM) } ?? (lat: lat, lon: lon)
            if let a = anchor {
                let p = Osm.enu(lat, lon, a.lat, a.lon), t = Osm.enu(c.lat, c.lon, a.lat, a.lon)
                let due = courseDeg == nil ? hypot(p.x, p.y) > Osm.reanchorM
                    : hypot(t.x, t.y) > (standing ? Osm.earlyM : Osm.reanchorM) || hypot(p.x, p.y) > Osm.baseRadiusM - 250
                if !due { return false }
            }
            let (lat, lon) = c
            anchor = (lat, lon)
            anchorId = anchorId % 255 + 1
            base = Osm.baseLines(ways, lat0: lat, lon0: lon)
            grid = Grid(base.map { $0.map { (Double($0.0), Double($0.1)) } })
            last = nil
            return true
        }
    }
}
