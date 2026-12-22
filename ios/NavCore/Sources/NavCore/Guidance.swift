import Foundation

// Provider-agnostic guidance engine, the Swift twin of tools/reference/guidance.py (golden.json checks they agree).
// Input: a Route (steps with geometry and text, from any provider: Apple MapKit now, a Google-screen reader later)
// and GPS fixes. Output: contract v0 messages for the watch. The engine owns everything a provider does not give:
// progress along the route, distance to the next manoeuvre, manoeuvre kind from geometry, off-route detection
// (-> reroute request), wrist alerts and the heading-up mini map.

public typealias LatLon = (lat: Double, lon: Double)
public typealias XY = (x: Double, y: Double)

public struct Step: Sendable {
    public var points: [LatLon]
    public var instruction: String
    public var road: String

    public init(points: [LatLon], instruction: String = "", road: String = "") {
        (self.points, self.instruction, self.road) = (points, instruction, road)
    }
}

public struct Route: Sendable {
    public var steps: [Step]
    public var source: SourceID
    public var transport: String

    public init(steps: [Step], source: SourceID = .unknown, transport: String = "automobile") {
        (self.steps, self.source, self.transport) = (steps, source, transport)
    }
}

public struct Fix: Sendable {
    public var lat: Double
    public var lon: Double
    public var accuracy: Double
    public var speed: Double?

    public init(lat: Double, lon: Double, accuracy: Double = 10, speed: Double? = nil) {
        (self.lat, self.lon, self.accuracy, self.speed) = (lat, lon, accuracy, speed)
    }
}

public struct Maneuver: Sendable {
    public var s: Double
    public var kind: ManeuverKind
    public var road: String
    public var exit: Int
    /// MapKit's own text for this step (phone language), for the watch's instruction line (ViGuide).
    public var instruction: String = ""
}

public enum GuidanceError: Error {
    case noGeometry
    case noSteps
}

let rEarth = 6371008.8
let degToRad = Double.pi / 180
let radToDeg = 180 / Double.pi

/// Python's float %: the result has the sign of the divisor.
func pymod(_ a: Double, _ b: Double) -> Double {
    let r = fmod(a, b)
    return r != 0 && (r < 0) != (b < 0) ? r + b : r
}

func dist(_ a: XY, _ b: XY) -> Double { hypot(a.x - b.x, a.y - b.y) }

/// Python's round(): halves go to the even neighbour.
func pyRound(_ v: Double) -> Int { Int(v.rounded(.toNearestOrEven)) }

/// Local equirectangular metres around an origin; fine for city-scale trips.
public struct Projection: Sendable {
    public let lat0: Double, lon0: Double
    let kx: Double, ky: Double

    public init(lat0: Double, lon0: Double) {
        (self.lat0, self.lon0) = (lat0, lon0)
        kx = cos(lat0 * degToRad) * Double.pi / 180 * rEarth
        ky = Double.pi / 180 * rEarth
    }

    public func xy(_ lat: Double, _ lon: Double) -> XY { ((lon - lon0) * kx, (lat - lat0) * ky) }
    public func latlon(_ x: Double, _ y: Double) -> LatLon { (lat0 + y / ky, lon0 + x / kx) }
}

/// Degrees clockwise from north, from point a to b (metres).
public func heading(_ a: XY, _ b: XY) -> Double { pymod(atan2(b.x - a.x, b.y - a.y) * radToDeg, 360) }

/// Signed change of heading in (-180, 180]; positive = to the right.
public func turnAngle(_ hIn: Double, _ hOut: Double) -> Double {
    let d = pymod(hOut - hIn + 180, 360) - 180
    return d == -180 ? 180 : d
}

public func classify(_ angle: Double) -> ManeuverKind {
    let a = abs(angle)
    let right = angle > 0
    if a < 20 { return .straight }
    if a < 45 { return right ? .keepRight : .keepLeft }
    if a < 135 { return right ? .right : .left }
    if a < 170 { return right ? .sharpRight : .sharpLeft }
    return .uturn
}

private func regex(_ p: String) -> NSRegularExpression {
    try! NSRegularExpression(pattern: p, options: [.caseInsensitive])
}

private let roundaboutRe = regex("roundabout|vòng xuyến|bùng binh|vòng xoay|giao lộ vòng")
private let exitRe = regex("(\\d+)\\s*(?:st|nd|rd|th)?\\s*exit|lối ra (?:thứ )?(\\d+)|(\\d+)(?:st|nd|rd|th) exit")
private let ontoRe = regex("\\b(?:onto|on to|on|toward|towards|vào|sang|theo|lên|trên)\\s+(?:đường\\s+)?(.+)$")
private let notRoadRe = regex("^(?:lối ra|the \\d|\\d|exit|hướng)")

private func firstMatch(_ re: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
    re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
}

private func group(_ m: NSTextCheckingResult, _ i: Int, _ s: String) -> String? {
    Range(m.range(at: i), in: s).map { String(s[$0]) }
}

/// Street name in a MapKit instruction ("Rẽ phải vào Nguyễn Huệ" -> "Nguyễn Huệ"); "" when there is none.
public func roadFrom(_ instruction: String) -> String {
    var t = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
    while t.hasSuffix(".") { t.removeLast() }
    guard let m = firstMatch(ontoRe, t), let g = group(m, 1, t) else { return "" }
    let road = g.trimmingCharacters(in: .whitespacesAndNewlines)
    if let n = firstMatch(notRoadRe, road), n.range.location == 0 { return "" }
    return road
}

/// A roundabout (and its exit number) named in the instruction text; nil when the geometry decides.
public func textKind(_ instruction: String) -> (ManeuverKind?, Int) {
    guard firstMatch(roundaboutRe, instruction) != nil else { return (nil, 0) }
    var n = 0
    if let m = firstMatch(exitRe, instruction) {
        for i in 1...3 { if let g = group(m, i, instruction), let v = Int(g) { n = v; break } }
    }
    return (.roundabout, n)
}

public struct Polyline: Sendable {
    public private(set) var p: [XY] = []
    public private(set) var s: [Double] = [0]
    public var length: Double { s[s.count - 1] }

    public init(_ pts: [XY]) throws {
        guard let first = pts.first else { throw GuidanceError.noGeometry }
        p = [first]
        for q in pts.dropFirst() where dist(q, p[p.count - 1]) > 0.5 { p.append(q) }
        guard p.count >= 2 else { throw GuidanceError.noGeometry }
        for i in 1..<p.count { s.append(s[i - 1] + dist(p[i - 1], p[i])) }
    }

    public func at(_ s0: Double) -> XY {
        let sv = max(0, min(length, s0))
        let i = seg(sv)
        let a = p[i], b = p[i + 1]
        let t = (sv - s[i]) / max(1e-9, s[i + 1] - s[i])
        return (a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
    }

    func seg(_ sv: Double) -> Int {
        var lo = 0, hi = p.count - 2
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if s[mid] <= sv { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    public func headingAt(_ sv: Double, span: Double = 15) -> Double {
        length > 0 ? heading(at(sv - span), at(sv + span)) : 0
    }

    /// Nearest point to q on the part [from, to]: (s, distance).
    public func project(_ q: XY, from: Double, to: Double) -> (s: Double, d: Double) {
        var best = (s: from, d: Double.infinity)
        let i0 = seg(max(0, from)), i1 = seg(min(length, to))
        for i in i0...max(i0, i1) {
            let a = p[i], b = p[i + 1]
            let ab = (x: b.x - a.x, y: b.y - a.y)
            let l2 = ab.x * ab.x + ab.y * ab.y
            let t = l2 == 0 ? 0 : max(0, min(1, ((q.x - a.x) * ab.x + (q.y - a.y) * ab.y) / l2))
            let c = (x: a.x + ab.x * t, y: a.y + ab.y * t)
            let d = dist(q, c)
            if d < best.d { best = (s[i] + l2.squareRoot() * t, d) }
        }
        return best
    }
}

/// Route -> (projection, polyline, manoeuvres). A manoeuvre sits where each step after the first starts.
public func build(_ route: Route) throws -> (Projection, Polyline, [Maneuver]) {
    let all = route.steps.flatMap(\.points)
    guard all.count >= 2 else { throw GuidanceError.noGeometry }
    let proj = Projection(lat0: all[0].lat, lon0: all[0].lon)
    var linePts: [XY] = []
    var starts: [(Int, Step)] = []
    for st in route.steps {
        var xy = st.points.map { proj.xy($0.lat, $0.lon) }
        if xy.isEmpty { continue }
        if let last = linePts.last, dist(last, xy[0]) < 0.5 {
            starts.append((linePts.count - 1, st)) // the step starts on the previous step's last point
            xy.removeFirst()
        } else {
            starts.append((linePts.count, st))
        }
        linePts += xy
    }
    let line = try Polyline(linePts)
    var rawS: [Double] = [0]
    for i in 1..<linePts.count { rawS.append(rawS[i - 1] + dist(linePts[i - 1], linePts[i])) }
    var mans: [Maneuver] = []
    for (k, (idx, st)) in starts.enumerated() where k > 0 {
        let s = rawS[min(idx, rawS.count - 1)]
        var (kind, exitNo): (ManeuverKind?, Int) = textKind(st.instruction)
        if kind == nil {
            let hIn = heading(line.at(s - 20), line.at(s))
            let hOut = heading(line.at(s), line.at(s + 20))
            kind = classify(turnAngle(hIn, hOut))
        }
        mans.append(Maneuver(s: s, kind: kind!, road: st.road.isEmpty ? roadFrom(st.instruction) : st.road,
                             exit: exitNo, instruction: st.instruction))
    }
    mans = mans.filter { 1 < $0.s && $0.s < line.length - 1 }
    let lastStep = route.steps[route.steps.count - 1]
    let lastRoad = mans.last?.road ?? (lastStep.road.isEmpty ? roadFrom(lastStep.instruction) : lastStep.road)
    mans.append(Maneuver(s: line.length, kind: .arrive, road: lastRoad, exit: 0))
    return (proj, line, mans)
}

/// Turns GPS fixes into watch messages for one route; `setRoute` after a reroute keeps the sequence numbers.
public struct Guidance: Sendable {
    public static let offRouteM = 35.0
    public static let offRouteFixes = 3
    public static let arriveM = 20.0
    public static let mapAheadM = 400.0
    public static let mapBehindM = 40.0
    public static let mapScaleM: UInt16 = 300
    /// Fixes between mini-map refreshes.
    public static let mapEvery = 3
    public static let statusEvery = 5
    /// m/s (~29 km/h) for the ETA when GPS gives no speed.
    public static let defaultSpeed = 8.0

    public var enc: Encoder
    public var alerter: Alerter
    public private(set) var needsReroute = false
    public private(set) var state: NavState = .enroute
    public private(set) var route: Route
    public private(set) var line: Polyline
    public private(set) var mans: [Maneuver]
    public private(set) var s = 0.0
    public private(set) var proj: Projection
    var n = 0
    var offCount = 0
    var stepIndex = 0
    var forceMap = true

    public init(route: Route, encoder: Encoder = Encoder(), preM: Int = 200, nowM: Int = 30) throws {
        enc = encoder
        alerter = Alerter(preM: preM, nowM: nowM)
        self.route = route
        let b = try build(route)
        proj = b.0
        line = b.1
        mans = b.2
    }

    public mutating func setRoute(_ r: Route) throws {
        let b = try build(r)
        route = r
        proj = b.0
        line = b.1
        mans = b.2
        s = 0
        offCount = 0
        stepIndex = 0
        needsReroute = false
        forceMap = true
        if state == .rerouting { state = .enroute }
    }

    /// The next manoeuvre ahead and its index.
    public func next() -> (Int, Maneuver) {
        for (i, m) in mans.enumerated() where m.s > s + 3 { return (i, m) }
        return (mans.count - 1, mans[mans.count - 1])
    }

    /// Distance to the destination along the route, in metres.
    public var remaining: Double { max(0, line.length - s) }

    public func mapPoints() -> [(Int, Int)] {
        let h = line.headingAt(s) * degToRad
        let me = line.at(s)
        let start = max(0, s - Self.mapBehindM), end = min(line.length, s + Self.mapAheadM)
        // route vertices in range plus both ends, at most 30 points (one MAP_SEG message)
        var ss = Array(Set([start, end] + line.s.filter { start < $0 && $0 < end })).sorted()
        while ss.count > 30 {
            var half = stride(from: 0, to: ss.count, by: 2).map { ss[$0] }
            if half[half.count - 1] != end { half.append(end) } // keep the far end of the line
            ss = half
        }
        return ss.map { sv in
            let q = line.at(sv)
            let dx = q.x - me.x, dy = q.y - me.y
            return (pyRound(dx * cos(h) - dy * sin(h)), pyRound(dx * sin(h) + dy * cos(h)))
        }
    }

    public mutating func update(_ fix: Fix) throws -> [Data] {
        n += 1
        var out: [Data] = []
        let q = proj.xy(fix.lat, fix.lon)
        let (ps, d) = line.project(q, from: max(0, s - 30), to: min(line.length, s + 300))
        if d > max(Self.offRouteM, 2 * fix.accuracy) {
            offCount += 1
        } else {
            offCount = 0
            s = ps >= s - 10 ? max(s, ps) : ps // no backward jitter
        }
        let prevState = state
        if offCount >= Self.offRouteFixes && state != .rerouting {
            (state, needsReroute) = (.rerouting, true)
            out.append(try enc.alert(.reroute))
        }
        if state != .rerouting {
            let (idx, m) = next()
            let distM = max(0, pyRound(m.s - s))
            if m.kind == .arrive && Double(distM) <= Self.arriveM {
                if state != .arrived {
                    state = .arrived
                    out.append(try enc.maneuver(.arrive, dist: 0, road: m.road, newStep: true))
                    out.append(try enc.alert(.arrive))
                }
            } else {
                let isNew = idx != stepIndex
                stepIndex = idx
                out.append(try enc.maneuver(m.kind, dist: UInt32(distM), road: m.road, exit: UInt8(clamping: m.exit),
                                            newStep: isNew))
                if m.kind != .arrive, let a = alerter.update(step: idx, dist: distM) {
                    out.append(try enc.alert(a))
                }
                if forceMap || n % Self.mapEvery == 0 {
                    out += try enc.mapSegments(mapPoints(), scale: Self.mapScaleM)
                    forceMap = false
                }
            }
        }
        if state != prevState || n % Self.statusEvery == 1 {
            let remain = max(0, pyRound(line.length - s))
            let speed = (fix.speed ?? 0) > 1 ? fix.speed! : Self.defaultSpeed
            out.append(try enc.status(state, etaMin: UInt16(clamping: pyRound(Double(remain) / speed / 60)),
                                      remain: UInt32(remain), source: route.source))
        }
        return out
    }
}

/// The JSON the app writes for an MKRoute (and the Python reference reads): {"transportType", "steps":
/// [{"instructions", "distance", "polyline": [[lat, lon], ...]}]}. MapKit's first step is the start (empty text,
/// ~0 m): kept as geometry only.
public func routeFromMapKitJSON(_ data: Data) throws -> Route {
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let steps = obj["steps"] as? [[String: Any]] else { throw GuidanceError.noSteps }
    let out: [Step] = steps.compactMap { st in
        let pts = (st["polyline"] as? [[Double]] ?? []).compactMap { $0.count == 2 ? LatLon($0[0], $0[1]) : nil }
        if pts.isEmpty { return nil }
        return Step(points: pts, instruction: st["instructions"] as? String ?? "", road: st["road"] as? String ?? "")
    }
    guard !out.isEmpty else { throw GuidanceError.noSteps }
    return Route(steps: out, source: .appleMapKit, transport: obj["transportType"] as? String ?? "automobile")
}
