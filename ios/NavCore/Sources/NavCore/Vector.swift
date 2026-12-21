import Foundation

/// Vector map 1.0 (contract v0.5), the Swift twin of tools/reference/vector.py (golden: make_vector_golden.py).
///
/// The phone keeps a trip frame (metres east/north of the first position) and cuts the downloaded OpenStreetMap
/// roads into 1024 m tiles. Each tile goes to the watch once, into a slot the phone picks from the watch's
/// TILES_HELD; then only the pose (about once a second) and the route ahead. The watch draws the roads itself.
public enum Vector {
    public typealias P = (x: Double, y: Double)

    public static let tileM = 1024
    public static let tileBytes = 8192
    static let recMax = 115
    static let recPoints = (recMax - 6) / 2 + 1
    static let simplifyM = 1.0 // the watch zooms in to 60 m across 200 px (4 px a metre)
    static let keepM = 5000.0
    static let leadM = 300.0
    public static let routeMax = 108
    public static let routePerMsg = 27
    static let routeAheadM = 900.0
    public static let defaultSlots = 4
    static let pendingS = 15.0

    static let major: Set<String> = ["motorway", "trunk", "primary", "secondary", "motorway_link", "trunk_link",
                                     "primary_link", "secondary_link"]
    static let street: Set<String> = ["tertiary", "tertiary_link", "unclassified", "residential", "living_street", "road"]

    public struct Slot: Equatable, Sendable {
        public var tx: Int, ty: Int, ver: UInt8
        public init(tx: Int, ty: Int, ver: UInt8) { self.tx = tx; self.ty = ty; self.ver = ver }
    }

    public struct Key: Hashable, Comparable, Sendable {
        public var tx: Int, ty: Int
        public init(_ tx: Int, _ ty: Int) { self.tx = tx; self.ty = ty }
        public static func < (a: Key, b: Key) -> Bool { (a.tx, a.ty) < (b.tx, b.ty) }
    }

    public typealias Way = (cls: Int, pts: [(lat: Double, lon: Double)])
    public typealias Line = (cls: Int, pts: [P])

    /// floor(v + 0.5), as vector.rnd (not Python's round()).
    static func rnd(_ v: Double) -> Int { Int((v + 0.5).rounded(.down)) }

    public static func classify(_ highway: String?) -> Int {
        guard let h = highway else { return 2 }
        if major.contains(h) { return 0 }
        if street.contains(h) { return 1 }
        return 2
    }

    /// Overpass JSON (out geom, with tags) -> (class, polyline) ways.
    public static func parseOverpassClassed(_ data: Data) throws -> [Way] {
        struct Pt: Decodable { var lat: Double; var lon: Double }
        struct El: Decodable { var type: String; var geometry: [Pt?]?; var tags: [String: String]? }
        struct Doc: Decodable { var elements: [El] }
        return try JSONDecoder().decode(Doc.self, from: data).elements.compactMap { el in
            let pts = (el.geometry ?? []).compactMap { $0 }.map { (lat: $0.lat, lon: $0.lon) }
            guard el.type == "way", pts.count >= 2 else { return nil }
            return (classify(el.tags?["highway"]), pts)
        }
    }

    /// FNV-1a 32 folded to 1...255 (0 = an empty slot).
    public static let tracedMinM = 40.0
    public static let tracedTolM = 6.0

    /// Roads traced from a map picture (Apple fallback): stubs shorter than minM (the tracer's spurs) dropped,
    /// zigzags of the 20 m tracing cells straightened; the points kept are original ones.
    public static func cleanTraced(_ ways: [[(lat: Double, lon: Double)]], minM: Double = tracedMinM,
                                   tolM: Double = tracedTolM) -> [[(lat: Double, lon: Double)]] {
        var out: [[(lat: Double, lon: Double)]] = []
        for w in ways where w.count >= 2 {
            let xy = w.map { Osm.enu($0.lat, $0.lon, w[0].lat, w[0].lon) }
            var len = 0.0
            for i in 1..<xy.count { len += hypot(xy[i].x - xy[i - 1].x, xy[i].y - xy[i - 1].y) }
            if len < minM { continue }
            var kept: [(lat: Double, lon: Double)] = []
            var i = 0
            for p in Osm.dp(xy, tolM) {
                while xy[i].x != p.x || xy[i].y != p.y { i += 1 }
                kept.append(w[i])
            }
            out.append(kept)
        }
        return out
    }

    /// Vector map auto zoom (metres across 200 px): close in at the turn, where crossings are dense.
    public static let fastKmh = 60.0

    /// Master (2026-12-21): 300 m at most, 500 m only above 60 km/h (twin of vector.auto_scale).
    public static func autoScale(dist: Int?, speedKmh: Double? = nil) -> Int {
        if let v = speedKmh, v > fastKmh, dist == nil || dist! >= 150 { return 500 }
        guard let d = dist else { return 300 }
        // Master (2026-12-21): 300 m at most, 60 m at the turn
        return d < 50 ? 60 : d < 100 ? 100 : d < 150 ? 200 : 300
    }

    public static let routeMatchM = 12.0
    public static let routeCheckM = 150.0

    static func segDist(_ p: P, _ a: P, _ b: P) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y, n = dx * dx + dy * dy
        let t = n == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / n))
        return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
    }

    static func samples(_ line: [P], step: Double, upto: Double) -> [P] {
        var out: [P] = [line[0]]
        var done = 0.0
        for i in 1..<line.count {
            let a = line[i - 1], b = line[i]
            let L = hypot(b.x - a.x, b.y - a.y)
            var k = 1.0
            while k * step <= L && Double(out.count) * step <= upto {
                let t = k * step / L
                out.append((a.x + t * (b.x - a.x), a.y + t * (b.y - a.y)))
                k += 1
            }
            done += L
            if done >= upto { break }
        }
        return out
    }

    public static let fuseStepM = 10.0, fuseSnapM = 10.0, fuseHeadTol = 35.0

    /// Points every step metres along the line (its first and last point kept) (vector._resample).
    static func resample(_ line: [P], step: Double) -> [P] {
        guard line.count >= 2 else { return line }
        var out: [P] = [line[0]]
        var left = step
        for i in 0..<(line.count - 1) {
            let a = line[i], b = line[i + 1]
            let L = hypot(b.x - a.x, b.y - a.y)
            var pos = 0.0
            while L - pos >= left {
                pos += left
                let t = pos / L
                out.append((a.x + t * (b.x - a.x), a.y + t * (b.y - a.y)))
                left = step
            }
            left -= L - pos
        }
        if hypot(out[out.count - 1].x - line[line.count - 1].x, out[out.count - 1].y - line[line.count - 1].y) > 0.5 {
            out.append(line[line.count - 1])
        }
        return out
    }

    /// Google's route line put onto the map (Master, 2026-12-21; vector.fuse_route): along a map road it moves onto
    /// that road; where the map has no road it keeps its place relative to the anchors before and after it (moved by
    /// shares of their moves, by distance along the line). Returns the line and the share of points on map roads.
    public static func fuseRoute(google: [P], roads: [[P]], snapM: Double = fuseSnapM, headTol: Double = fuseHeadTol,
                                 step: Double = fuseStepM) -> (line: [P], share: Double) {
        let pts = resample(google, step: step)
        guard pts.count >= 2 else { return (google, 0) }
        let reach = 4 * snapM   // roads this far out may still be reached with the anchors' moves
        let x0 = pts.map(\.x).min()! - reach, x1 = pts.map(\.x).max()! + reach
        let y0 = pts.map(\.y).min()! - reach, y1 = pts.map(\.y).max()! + reach
        var segs: [(a: P, b: P, sx: Double, sy: Double)] = []
        for ln in roads where ln.count >= 2 {
            for i in 0..<(ln.count - 1) {
                let a = ln[i], b = ln[i + 1]
                if max(a.x, b.x) < x0 || min(a.x, b.x) > x1 || max(a.y, b.y) < y0 || min(a.y, b.y) > y1 { continue }
                let L = hypot(b.x - a.x, b.y - a.y)
                if L > 0 { segs.append((a, b, (b.x - a.x) / L, (b.y - a.y) / L)) }
            }
        }
        let cosTol = cos(headTol * .pi / 180)
        var corr: [P?] = []
        var last: P = (x: 0, y: 0)   // the newest anchor's move: Google's error grows slowly along the line
        for (i, p) in pts.enumerated() {
            let q0 = pts[max(0, i - 1)], q1 = pts[min(pts.count - 1, i + 1)]
            let L = hypot(q1.x - q0.x, q1.y - q0.y)
            let ux = L > 0 ? (q1.x - q0.x) / L : 0, uy = L > 0 ? (q1.y - q0.y) / L : 0
            // looked for from where Google draws it and from there moved as the newest anchor was
            let probes: [P] = last.x == 0 && last.y == 0 ? [p] : [p, (x: p.x + last.x, y: p.y + last.y)]
            var best: P?
            var bestD = snapM
            for s in segs {
                if abs(ux * s.sx + uy * s.sy) < cosTol { continue }
                let dx = s.b.x - s.a.x, dy = s.b.y - s.a.y
                let n = dx * dx + dy * dy
                let len = n.squareRoot()
                for e in probes {
                    // only beside the piece (2 m past its ends): a road's dead end is no anchor for what goes on past it
                    let along = (e.x - s.a.x) * s.sx + (e.y - s.a.y) * s.sy
                    if along < -2 || along > len + 2 { continue }
                    let t = n == 0 ? 0 : max(0, min(1, ((e.x - s.a.x) * dx + (e.y - s.a.y) * dy) / n))
                    let q = (x: s.a.x + t * dx, y: s.a.y + t * dy)
                    let d = hypot(q.x - e.x, q.y - e.y)
                    if d < bestD || (d == bestD && best == nil) { best = q; bestD = d }
                }
            }
            if let b = best {
                last = (x: b.x - p.x, y: b.y - p.y)
                corr.append(last)
            } else {
                corr.append(nil)
            }
        }
        let on = corr.indices.filter { corr[$0] != nil }
        var out: [P] = []
        for (i, p) in pts.enumerated() {
            var c: P
            if let ci = corr[i] {
                c = ci
            } else {
                let before = on.last { $0 < i }, after = on.first { $0 > i }
                if let j = before, let k = after {
                    let f = Double(i - j) / Double(k - j)
                    c = (x: corr[j]!.x + f * (corr[k]!.x - corr[j]!.x), y: corr[j]!.y + f * (corr[k]!.y - corr[j]!.y))
                } else if let j = before {
                    c = corr[j]!
                } else if let k = after {
                    c = corr[k]!
                } else {
                    c = (x: 0, y: 0)
                }
            }
            let q = (x: ((p.x + c.x) * 1000).rounded() / 1000, y: ((p.y + c.y) * 1000).rounded() / 1000)
            if let l = out.last, l.x == q.x, l.y == q.y { continue }
            out.append(q)
        }
        return (out, Double(on.count) / Double(pts.count))
    }

    /// Metres per screen pixel (at 1170 px) tried by fitScale: 0.15 x 1.2^i (vector.SCALE_STEPS).
    public static let scaleSteps: [Double] = (0..<13).map { (0.15 * pow(1.2, Double($0)) * 10000).rounded() / 10000 }
    public static let scaleMinShare = 0.7, scaleMinM = 60.0

    static func length(_ line: [P]) -> Double {
        zip(line, line.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }

    /// Google's zoom read off the map itself (OSM as the anchor; vector.fit_scale): lineAt(k) is Google's route in
    /// metres at k metres a pixel; the middle of the k that lay it best on the map roads, or nil (none lays it well,
    /// or every k does).
    public static func fitScale(lineAt: (Double) -> [P], roads: [[P]], steps: [Double] = scaleSteps) -> Double? {
        var shares: [Double] = []
        for k in steps {
            let line = lineAt(k)
            if line.count < 2 || length(line) < scaleMinM { shares.append(0); continue }
            shares.append(fuseRoute(google: line, roads: roads).share)
        }
        let best = shares.max() ?? 0
        if best < scaleMinShare { return nil }
        let good = zip(steps, shares).filter { $0.1 >= best - 0.05 }.map(\.0)
        if good.count == steps.count { return nil }
        return good[good.count / 2]
    }

    public static let turnMinDeg = 50.0

    /// The side of the route's first turn: +1 right, -1 left, 0 none (twin of vector.first_turn).
    public static func firstTurn(_ line: [P], step: Double = 10) -> Int {
        let pts = resample(line, step: step)
        guard pts.count >= 5 else { return 0 }
        for i in 2..<(pts.count - 2) {
            let a = pts[i - 2], b = pts[i], c = pts[i + 2]
            let u = (x: b.x - a.x, y: b.y - a.y), v = (x: c.x - b.x, y: c.y - b.y)
            if hypot(u.x, u.y) < 1 || hypot(v.x, v.y) < 1 { continue }
            let ang = atan2(u.x * v.y - u.y * v.x, u.x * v.x + u.y * v.y) * 180 / .pi
            if abs(ang) >= turnMinDeg { return ang < 0 ? 1 : -1 }
        }
        return 0
    }

    /// The side Google says the next turn goes: the banner's turn, or the "Sau đó" chip's while the banner says
    /// straight on (Master, 2026-12-21). +1 right, -1 left, 0 unknown.
    public static func turnSide(banner: ManeuverKind, then: ManeuverKind?) -> Int {
        func side(_ k: ManeuverKind?) -> Int {
            switch k {
            case .right?, .sharpRight?: return 1
            case .left?, .sharpLeft?: return -1
            default: return 0
            }
        }
        if banner == .straight { return side(then) }
        return side(banner)
    }

    /// The route to draw (trip-frame metres) and whether it is Google's: the OSM route ahead follows the roads
    /// exactly, but where Google leads along a road OSM lacks (or the OSM guess went another way), Google's own line,
    /// read off the screen, is drawn instead (Master, 2026-12-21). A route turning against Google's banner/chip side
    /// (turn) loses to the other one when that one agrees. Twin of vector.choose_route.
    public static func chooseRoute(osm: [P], google: [P], matchM: Double = routeMatchM,
                                   checkM: Double = routeCheckM, turn: Int = 0) -> (route: [P], google: Bool) {
        if google.count < 2 { return (osm, false) }
        if osm.count < 2 { return (google, true) }
        if turn != 0 {
            let osmOk = firstTurn(osm) == turn, googleOk = firstTurn(google) == turn
            if osmOk != googleOk { return googleOk ? (google, true) : (osm, false) }
        }
        let d = samples(google, step: 10, upto: checkM).map { p in
            (1..<osm.count).map { segDist(p, osm[$0 - 1], osm[$0]) }.min()!
        }
        if d.max()! > 2 * matchM || d.reduce(0, +) / Double(d.count) > matchM { return (google, true) }
        return (osm, false)
    }

    public static let snapRouteM = 20.0, snapRoadM = 15.0, snapHeadTol = 40.0, snapHeadKeep = 25.0

    static func bearing(_ a: P, _ b: P) -> Double {
        let d = atan2(b.x - a.x, b.y - a.y) * 180 / .pi
        return (d.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }

    static func hdiff(_ a: Double, _ b: Double) -> Double {
        abs(((a - b + 540).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) - 180)
    }

    /// The rider put on the road the map shows (map matching, on the phone): GPS is often 5-30 m off, which put the
    /// watch's arrow beside the road and the route line away from it. Route first, then roads going the same way;
    /// standing, only the nearest within the distance. Twin of vector.snap_pose.
    public static func snapPose(x: Double, y: Double, course: Double?, moving: Bool, lines: [Line],
                                route: [P] = []) -> (x: Double, y: Double, course: Double?) {
        let useDir = moving && course != nil
        func bestOn(_ ls: [[P]], _ limit: Double) -> (d: Double, q: P, brg: Double)? {
            var best: (d: Double, q: P, brg: Double)?
            for pts in ls where pts.count >= 2 {
                for i in 1..<pts.count {
                    let a = pts[i - 1], b = pts[i]
                    let dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
                    if l2 < 1e-6 { continue }
                    let t = max(0, min(1, ((x - a.x) * dx + (y - a.y) * dy) / l2))
                    let q: P = (a.x + t * dx, a.y + t * dy)
                    let d = hypot(x - q.x, y - q.y)
                    if d > limit { continue }
                    if let b0 = best, d >= b0.d { continue }
                    var brg = bearing(a, b)
                    if useDir, let c = course {
                        if min(hdiff(brg, c), hdiff((brg + 180).truncatingRemainder(dividingBy: 360), c)) > snapHeadTol {
                            continue
                        }
                        if hdiff(brg, c) > 90 { brg = (brg + 180).truncatingRemainder(dividingBy: 360) }
                    }
                    best = (d, q, brg)
                }
            }
            return best
        }
        var hit = route.count >= 2 ? bestOn([route], snapRouteM) : nil
        if hit == nil { hit = bestOn(lines.map(\.pts), snapRoadM) }
        guard let h = hit else { return (x, y, course) }
        var c = course
        if useDir, let c0 = course, hdiff(h.brg, c0) <= snapHeadKeep { c = h.brg }
        func r(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        return (r(h.q.x), r(h.q.y), c.map(r))
    }

    public static func fnv8(_ data: [UInt8]) -> UInt8 {
        var h: UInt32 = 0x811C_9DC5
        for b in data { h = (h ^ UInt32(b)) &* 0x0100_0193 }
        let v = UInt8((h ^ (h >> 8) ^ (h >> 16) ^ (h >> 24)) & 0xFF)
        return v == 0 ? 1 : v
    }

    static func clip(_ a: P, _ b: P, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double)
        -> (P, P, Bool, Bool)? {
        let dx = b.x - a.x, dy = b.y - a.y
        var t0 = 0.0, t1 = 1.0
        for (p, q) in [(-dx, a.x - x0), (dx, x1 - a.x), (-dy, a.y - y0), (dy, y1 - a.y)] {
            if p == 0 {
                if q < 0 { return nil }
                continue
            }
            let r = q / p
            if p < 0 {
                if r > t1 { return nil }
                if r > t0 { t0 = r }
            } else {
                if r < t0 { return nil }
                if r < t1 { t1 = r }
            }
        }
        return ((a.x + t0 * dx, a.y + t0 * dy), (a.x + t1 * dx, a.y + t1 * dy), t0 > 0, t1 < 1)
    }

    public static func tileOf(_ x: Double, _ y: Double) -> Key {
        Key(Int((x / Double(tileM)).rounded(.down)), Int((y / Double(tileM)).rounded(.down)))
    }

    static func tilePieces(_ lines: [Line], _ tx: Int, _ ty: Int) -> [(cls: Int, pts: [(Int, Int)])] {
        let x0 = Double(tx * tileM), y0 = Double(ty * tileM)
        let x1 = x0 + Double(tileM), y1 = y0 + Double(tileM)
        var out: [(Int, [P])] = []
        for (cls, pts) in lines {
            var cur: [P] = []
            for i in 0..<max(0, pts.count - 1) {
                guard let c = clip(pts[i], pts[i + 1], x0, y0, x1, y1) else {
                    if cur.count >= 2 { out.append((cls, cur)) }
                    cur = []
                    continue
                }
                let (p, q, cutIn, cutOut) = c
                if cur.isEmpty || cutIn {
                    if cur.count >= 2 { out.append((cls, cur)) }
                    cur = [p]
                }
                cur.append(q)
                if cutOut {
                    out.append((cls, cur))
                    cur = []
                }
            }
            if cur.count >= 2 { out.append((cls, cur)) }
        }
        var res: [(cls: Int, pts: [(Int, Int)])] = []
        for (cls, pc) in out {
            var loc: [(Int, Int)] = []
            for p in pc {
                let q = (rnd(p.x - x0), rnd(p.y - y0))
                if let l = loc.last, l == q { continue }
                loc.append(q)
            }
            if loc.count >= 2 { res.append((cls, loc)) }
        }
        return res
    }

    /// No step longer than 127 m on either axis.
    static func steps(_ loc: [(Int, Int)]) -> [(Int, Int)] {
        var out = [loc[0]]
        for i in 0..<(loc.count - 1) {
            let (ax, ay) = loc[i], (bx, by) = loc[i + 1]
            let n = max(1, (max(abs(bx - ax), abs(by - ay)) + 126) / 127)
            for k in 1...n {
                out.append((bx >= ax ? ax + (bx - ax) * k / n : ax - (ax - bx) * k / n,
                            by >= ay ? ay + (by - ay) * k / n : ay - (ay - by) * k / n))
            }
        }
        return out
    }

    static func records(_ cls: Int, _ loc: [(Int, Int)]) -> [[UInt8]] {
        let pts = steps(loc)
        var out: [[UInt8]] = []
        var i = 0
        while i < pts.count - 1 {
            let chunk = Array(pts[i..<min(i + recPoints, pts.count)])
            var b: [UInt8] = [UInt8(cls & 3), UInt8(chunk.count)]
            b.le16(UInt16(bitPattern: Int16(chunk[0].0)))
            b.le16(UInt16(bitPattern: Int16(chunk[0].1)))
            for j in 1..<chunk.count {
                b.append(UInt8(bitPattern: Int8(chunk[j].0 - chunk[j - 1].0)))
                b.append(UInt8(bitPattern: Int8(chunk[j].1 - chunk[j - 1].1)))
            }
            out.append(b)
            i += chunk.count - 1
        }
        return out
    }

    /// Major roads first, then streets, then alleys, as many records as fit the budget.
    public static func tileData(_ lines: [Line], _ tx: Int, _ ty: Int, budget: Int = tileBytes) -> [UInt8] {
        let pieces = tilePieces(lines, tx, ty)
        var data: [UInt8] = []
        for want in 0...2 {
            for (cls, loc) in pieces where cls == want {
                for r in records(cls, loc) where data.count + r.count <= budget { data += r }
            }
        }
        return data
    }

    /// Records into message bodies of at most recMax bytes (a record never spans two).
    public static func pack(_ data: [UInt8]) -> [[UInt8]] {
        var out: [[UInt8]] = [], cur: [UInt8] = []
        var i = 0
        while i < data.count {
            let n = 6 + 2 * (Int(data[i + 1]) - 1)
            if cur.count + n > recMax {
                out.append(cur)
                cur = []
            }
            cur += data[i..<i + n]
            i += n
        }
        if !cur.isEmpty || out.isEmpty { out.append(cur) }
        return out
    }

    /// Back to (class, trip-frame points), as the watch reads them (tests).
    public static func decode(_ data: [UInt8], _ tx: Int, _ ty: Int) -> [(cls: Int, pts: [(Int, Int)])] {
        var out: [(cls: Int, pts: [(Int, Int)])] = []
        var i = 0
        func i16(_ k: Int) -> Int { Int(Int16(bitPattern: UInt16(data[k]) | UInt16(data[k + 1]) << 8)) }
        while i + 6 <= data.count {
            let cls = Int(data[i] & 3), n = Int(data[i + 1])
            var x = i16(i + 2), y = i16(i + 4)
            var pts = [(tx * tileM + x, ty * tileM + y)]
            for k in 0..<max(0, n - 1) {
                x += Int(Int8(bitPattern: data[i + 6 + 2 * k]))
                y += Int(Int8(bitPattern: data[i + 7 + 2 * k]))
                pts.append((tx * tileM + x, ty * tileM + y))
            }
            out.append((cls, pts))
            i += 6 + 2 * (n - 1)
        }
        return out
    }

    /// The tiles the watch should hold, best first: the rider's own, then the nearest to the point leadM ahead.
    public static func wanted(x: Double, y: Double, courseDeg: Double?, slots: Int) -> [Key] {
        var px = x, py = y
        if let c = courseDeg {
            let t = c * .pi / 180
            px = x + leadM * sin(t)
            py = y + leadM * cos(t)
        }
        let me = tileOf(x, y), ahead = tileOf(px, py)
        var cands = Set<Key>()
        for i in -1...1 {
            for j in -1...1 {
                cands.insert(Key(me.tx + i, me.ty + j))
                cands.insert(Key(ahead.tx + i, ahead.ty + j))
            }
        }
        cands.remove(me)
        let T = Double(tileM)
        func score(_ k: Key) -> (Int, Int, Key) {
            let cx = (Double(k.tx) + 0.5) * T, cy = (Double(k.ty) + 0.5) * T
            let dx = max(Double(k.tx) * T - px, 0.0, px - Double(k.tx + 1) * T)
            let dy = max(Double(k.ty) * T - py, 0.0, py - Double(k.ty + 1) * T)
            return (rnd(hypot(dx, dy)), rnd(hypot(cx - px, cy - py)), k)
        }
        let sorted = cands.sorted { score($0) < score($1) }
        return Array(([me] + sorted).prefix(max(1, slots)))
    }

    /// The route ahead (trip metres) simplified, whole metres, at most routeMax points.
    public static func routePoints(_ route: [P]) -> [(Int, Int)] {
        guard route.count >= 2 else { return [] }
        var out: [(Int, Int)] = []
        var done = 0.0
        let pts = Osm.dp(route, simplifyM)
        for (i, p) in pts.enumerated() {
            if i > 0 { done += hypot(p.x - pts[i - 1].x, p.y - pts[i - 1].y) }
            let q = (rnd(p.x), rnd(p.y))
            if out.last.map({ $0 != q }) ?? true { out.append(q) }
            if done > routeAheadM || out.count == routeMax { break }
        }
        return out.count >= 2 ? out : []
    }

    /// Downloaded roads in the trip frame (union of downloads, duplicates dropped).
    public struct World: Sendable {
        public private(set) var origin: (lat: Double, lon: Double)?
        public private(set) var org: UInt8 = 0
        public private(set) var lines: [Line] = []
        var keys = Set<[Int]>()
        var cache: [Key: ([UInt8], UInt8)] = [:]

        public init() {}

        public func xy(_ lat: Double, _ lon: Double) -> P {
            guard let o = origin else { return (0, 0) }
            return Osm.enu(lat, lon, o.lat, o.lon)
        }

        public mutating func setOrigin(lat: Double, lon: Double) {
            origin = (lat, lon)
            org = org % 255 + 1
            lines = []
            keys = []
            cache = [:]
        }

        /// Forget every road but keep the trip frame (tiles get new versions, so the watch is sent them again).
        public mutating func clearRoads() {
            lines = []
            keys = []
            cache = [:]
        }

        static func key(_ cls: Int, _ pts: [P]) -> [Int] {
            [cls, pts.count, Vector.rnd(pts[0].x), Vector.rnd(pts[0].y), Vector.rnd(pts[pts.count - 1].x),
             Vector.rnd(pts[pts.count - 1].y)]
        }

        /// Ways from one download centred at (lat, lon); roads farther than keepM from it are forgotten.
        public mutating func addWays(_ ways: [Way], lat: Double, lon: Double) {
            if origin == nil { setOrigin(lat: lat, lon: lon) }
            let c = xy(lat, lon)
            let kept = lines.filter { l in
                l.pts.map { ($0.x - c.x) * ($0.x - c.x) + ($0.y - c.y) * ($0.y - c.y) }.min()! <= Vector.keepM * Vector.keepM
            }
            if kept.count != lines.count {
                lines = kept
                keys = Set(kept.map { Self.key($0.cls, $0.pts) })
            }
            for w in ways {
                let pts = Osm.dp(w.pts.map { xy($0.lat, $0.lon) }, Vector.simplifyM)
                let k = Self.key(w.cls, pts)
                if keys.contains(k) { continue }
                keys.insert(k)
                lines.append((w.cls, pts))
            }
            cache = [:]
        }

        public mutating func tile(_ k: Key) -> (data: [UInt8], ver: UInt8) {
            if let c = cache[k] { return c }
            let d = Vector.tileData(lines, k.tx, k.ty)
            let v = (d, Vector.fnv8(d))
            cache[k] = v
            return v
        }

        /// The trip frame is this far from (lat, lon): a new one is due past ~20 km (the flat-earth error grows).
        public func distance(lat: Double, lon: Double) -> Double {
            let p = xy(lat, lon)
            return hypot(p.x, p.y)
        }
    }

    /// What goes to the watch: tiles into slots (one at a time), the pose, the route.
    public struct Session: Sendable {
        public var world = World()
        /// From TILES_HELD; nil until the watch has said (old watch apps never do: no tiles then).
        public private(set) var slots: [Slot]?
        var pending: (key: Key, t: Double)?
        var routeId: UInt8 = 0
        var routeSent: (pts: [(Int, Int)], t: Double)?
        public private(set) var tilesSent = 0

        public init() {}

        public mutating func held(_ h: TilesHeld) {
            slots = h.org == world.org ? h.slots : h.slots.map { _ in Slot(tx: 0, ty: 0, ver: 0) }
            pending = nil
        }

        /// The watch app restarted or the link came back: wait for its TILES_HELD again.
        public mutating func forget() {
            slots = nil
            pending = nil
            routeSent = nil
        }

        public var knowsWatch: Bool { slots != nil }

        mutating func nextTile(x: Double, y: Double, course: Double?, t: Double) -> (Key, Int, [UInt8], UInt8)? {
            guard let slots, world.origin != nil else { return nil }
            if let p = pending, t - p.t < Vector.pendingS { return nil }
            let want = Vector.wanted(x: x, y: y, courseDeg: course, slots: slots.count)
            for k in want {
                let (data, ver) = world.tile(k)
                if data.isEmpty { continue }
                let here = slots.indices.filter { slots[$0].tx == k.tx && slots[$0].ty == k.ty && slots[$0].ver != 0 }
                if let h = here.first, slots[h].ver == ver { continue }
                let slot: Int
                if let h = here.first {
                    slot = h
                } else if let f = slots.indices.first(where: { slots[$0].ver == 0 }) {
                    slot = f
                } else if let s = slots.indices.first(where: { !want.contains(Key(slots[$0].tx, slots[$0].ty)) }) {
                    slot = s
                } else {
                    return nil
                }
                return (k, slot, data, ver)
            }
            return nil
        }

        /// Tile (when one is due), pose, route (when it changed or every 10 s) for the rider at (x, y) trip metres.
        public mutating func messages(_ enc: inout Encoder, x: Double, y: Double, course: Double?, speed: Double,
                                      scale: Int, t: Double, route: [P] = [], ageMs: Int = 0) throws -> [Data] {
            var out: [Data] = []
            if let (k, slot, data, ver) = nextTile(x: x, y: y, course: course, t: t) {
                out += try enc.tile(tx: k.tx, ty: k.ty, org: world.org, ver: ver, slot: slot, data)
                pending = (k, t)
                slots?[slot] = Slot(tx: k.tx, ty: k.ty, ver: ver) // TILES_HELD corrects it
                tilesSent += 1
            }
            guard world.origin != nil else { return out }
            let head = ((Vector.rnd((course ?? 0) * 10) % 3600) + 3600) % 3600
            out.append(try enc.pose(org: world.org, xDm: Vector.rnd(x * 10), yDm: Vector.rnd(y * 10), headDdeg: head,
                                    speedCms: Vector.rnd(speed * 100), ageMs: ageMs, scaleM: scale))
            let pts = Vector.routePoints(route)
            let same = routeSent.map { $0.pts.elementsEqual(pts, by: ==) } ?? false
            if routeSent == nil || !same || t - routeSent!.t >= 10 {
                if !same { routeId = routeId % 255 + 1 }
                out += try enc.route(org: world.org, id: routeId, pts)
                routeSent = (pts, t)
            }
            return out
        }
    }
}
