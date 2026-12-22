import Foundation

/// What the broadcast extension sends the app for one frame of Google Maps (JSON over UDP on 127.0.0.1).
public struct ScreenReport: Codable, Sendable, Equatable {
    public static let port: UInt16 = 47999
    /// The extension's work picture (PNG) every few seconds, for "Xuất khung hình": datagrams of
    /// "NNF1", id u32 LE, part u16 LE, parts u16 LE, then up to framePart bytes.
    public static let framePort: UInt16 = 47998
    public static let framePart = 8000

    public var t: Double
    public var width: Int
    public var height: Int
    public var banner: Bool
    public var arrow: String?
    public var thenArrow: String?
    public var bannerLines: [String]
    public var footerLines: [String]
    public var puck: [Double]?
    public var route: [[Int]]
    /// Other roads, pixel polylines (absent from older reports).
    public var roads: [[[Int]]]?
    /// Google's map shrunk for the watch (Raster.frame), when the extension made one.
    public var raster: Data?

    public init(t: Double, width: Int, height: Int, reading r: ScreenReading, bannerLines: [String],
                footerLines: [String], raster: [UInt8]? = nil) {
        self.raster = raster.map { Data($0) }
        self.t = t
        self.width = width
        self.height = height
        banner = r.banner != nil
        arrow = r.arrow?.rawValue
        thenArrow = r.thenArrow?.rawValue
        self.bannerLines = bannerLines
        self.footerLines = footerLines
        puck = r.puck.map { [$0.x, $0.y] }
        route = r.route.map { [$0.x, $0.y] }
        roads = r.roads.map { $0.map { [$0.x, $0.y] } }
    }

    public var reading: ScreenReading {
        var r = ScreenReading()
        r.arrow = arrow.flatMap(ManeuverKind.init(rawValue:))
        r.thenArrow = thenArrow.flatMap(ManeuverKind.init(rawValue:))
        r.puck = puck.flatMap { $0.count == 2 ? (x: $0[0], y: $0[1]) : nil }
        r.route = route.compactMap { $0.count == 2 ? (x: $0[0], y: $0[1]) : nil }
        r.roads = (roads ?? []).map { $0.compactMap { $0.count == 2 ? (x: $0[0], y: $0[1]) : nil } }
        return r
    }
}

/// Turns screen reports into contract messages: the "google_screen" twin of Guidance. Google computes the route;
/// this only tracks steps (a new street, arrow or a jump in distance), wrist alerts, the mini map and status.
public struct ScreenGuidance: Sendable {
    public static let statusEvery = 5
    /// Roads change slowly: every 2nd map (1 s at 2 fps) keeps the link free.
    public static let roadsEvery = 2
    /// Metres across 200 px of the watch's map: 500 is about what Google shows on the phone. 0 = auto (autoScale:
    /// by the distance to the next turn).
    public var mapScale: UInt16 = 500
    /// Google Maps keeps its map north-up (its setting "Keep map north up"): the route, roads, OSM base and picture
    /// are turned by the rider's course so the watch stays heading-up.
    public var northUp = false
    /// Contract v0.4: MOTION with every map (picture turn/zoom/centre, speed for the watch to move the map on) and
    /// JUNCTION (the next turn's crossing). Off: the v0.3 messages only.
    public var v04 = false
    /// With v04: look for the next turn's crossing on the downloaded roads (junction view, route under the marker).
    public var junctions = false
    /// The scale (metres per 200 px) sent with the last map.
    public private(set) var scaleUsed: UInt16 = 500
    /// The crossing of the next turn on the downloaded roads (Junction.find), when found.
    public private(set) var junction: Junction.Found?
    var junctionGraph: (origin: (lat: Double, lon: Double), count: Int, graph: Junction.Graph)?
    /// The downloaded roads in metres around layer.fetchedAt (built with the graph): Google's route is put onto them.
    var roadLines: [[Junction.P]] = []
    /// Street names of the downloaded map (OpenFreeMap transportation_name), set by the app with the roads: the
    /// banner's street picks the crossing's branch (Master, 2026-12-21).
    public var namedRoads: [(names: [String], pts: [(lat: Double, lon: Double)])] = [] {
        didSet { namedENU = nil }
    }
    var namedENU: (origin: (lat: Double, lon: Double), lines: [(names: [String], line: [RoadNames.P])])?
    /// Share of Google's route on map roads after fuseRoute (for the app's info line); nil without a fused route.
    public private(set) var fusedShare: Double?
    var lastArrow: ManeuverKind?
    var junctionSent: (id: UInt8, angles: [Int], exit: Int)?
    var junctionId: UInt8 = 0
    /// Send Google's shrunk map (SCREEN) instead of drawn roads: the watch shows the picture under the route.
    public var useScreen = false
    var screenFrame: UInt8 = 0
    /// With useScreen: Apple/OSM (world) as the picture, placed by the fit to Google; Google's picture when it fails.
    public var useBlend = false
    public var world: Blend.WorldMap?
    /// The last picture was the blended one.
    public private(set) var blended = false
    /// ...placed by the fit to Google (true) or by GPS and course only (false).
    public private(set) var blendFitted = false
    var wideAt = Int.min / 2

    public var enc: Encoder
    public var alerter: Alerter
    public private(set) var kind: ManeuverKind = .straight
    public private(set) var dist: Int?
    public private(set) var road = ""
    /// Roundabout exit named on the banner (0 = none).
    public private(set) var exitNo = 0
    /// The banner's whole text (OCR), for the watch's instruction line (ViGuide).
    public private(set) var instruction = ""
    public private(set) var thenKind: ManeuverKind?
    public private(set) var footer = FooterText(etaMin: nil, remain: nil, arriveClock: nil)
    public private(set) var state: NavState = .enroute
    /// Metres per reference pixel of Google's map, measured when the next turn is on screen.
    public private(set) var metresPerPx = GScreen.defaultMetresPerPx
    var step = 0
    var n = 0
    var maps = 0
    /// OpenStreetMap roads (the app downloads them, see Osm.Layer.needsFetch).
    public var layer = Osm.Layer()
    public private(set) var rider: (lat: Double, lon: Double, course: Double)?
    /// Speed (m/s) and time of the last fix, to move the rider on between GPS fixes.
    var riderSpeed = 0.0
    var riderAt = Date.distantPast
    /// The GPS course of the last fix while riding: standing, Google keeps its map turned that way (the compass
    /// only turns the marker), so the GPS-placed map keeps it too.
    var movingCourse: Double?
    /// Place the downloaded map by GPS and course only (no fit to Google): the watch gets the base once and
    /// then only VIEW, and no Google roads.
    public var placeByGps = false
    var baseAt = Int.min / 2
    public private(set) var fit: Osm.Fit?
    /// Frames (30 s at 2 fps): the base again, in case the watch lost a part or restarted.
    public static let baseEvery = 60

    /// Sends the OSM base with the next map (the watch app restarted).
    public mutating func resendBase() { baseAt = Int.min / 2 }

    /// The phone's GPS fix; course nil when standing (the last one is kept).
    public mutating func setRider(lat: Double, lon: Double, course: Double?, speed: Double? = nil, at: Date = Date()) {
        rider = (lat, lon, course ?? rider?.course ?? 0)
        riderSpeed = max(0, speed ?? 0)
        if riderSpeed >= 1.5, let course { movingCourse = course }
        riderAt = at
    }

    /// Anchor metres -> screen metres from GPS and course alone, the rider moved on by speed since the fix.
    func gpsSim(now: Date = Date()) -> Osm.Sim? {
        guard let rider, let anchor = layer.anchor else { return nil }
        var p = Osm.enu(rider.lat, rider.lon, anchor.lat, anchor.lon)
        let dt = min(2, max(0, now.timeIntervalSince(riderAt)))
        let deg = movingCourse ?? rider.course
        let c = deg * .pi / 180
        p.x += riderSpeed * dt * sin(c); p.y += riderSpeed * dt * cos(c)
        return Osm.guess(rider: p, courseDeg: northUp ? 0 : deg)
    }

    /// With Google north-up: the turn (radians, clockwise from up) that puts the way ahead up on the watch: the
    /// riding course, else (never ridden yet) the route's first 40 m. nil while Google is heading-up.
    func turnAngle(_ r: ScreenReading, width: Int) -> Double? {
        guard northUp else { return nil }
        if let c = movingCourse { return c * .pi / 180 }
        return Osm.alignAngle(r, width: width, metresPerPx: metresPerPx)
    }

    /// Auto zoom: closer to the turn, closer in (metres across 200 px of the watch).
    public static func autoScale(dist: Int?) -> UInt16 {
        guard let d = dist else { return 500 }
        return d < 80 ? 120 : d < 150 ? 200 : d < 250 ? 300 : 500 // at most 500 m (Master, 2026-12-20)
    }

    /// Base (when due) and VIEW for this frame; true when the OSM layer shows (Google then sends only extras).
    mutating func osmMessages(_ r: ScreenReading, width: Int) throws -> ([Data], Bool) {
        guard let rider, !layer.ways.isEmpty, r.puck != nil else { return ([], false) }
        var out: [Data] = []
        let moved = placeByGps ? layer.reanchor(lat: rider.lat, lon: rider.lon, courseDeg: rider.course,
                                                standing: riderSpeed < 1.5)
                               : layer.reanchor(lat: rider.lat, lon: rider.lon)
        if moved || n - baseAt >= Self.baseEvery {
            out += try enc.osmBase(anchor: layer.anchorId, layer.base)
            baseAt = n
        }
        guard let sim = placeByGps ? gpsSim() : fitNow(r, width: width) else {
            out.append(try enc.view(anchor: layer.anchorId, show: false))
            return (out, false)
        }
        let v = Osm.view(sim, alignAngle: turnAngle(r, width: width)
                         ?? Osm.alignAngle(r, width: width, metresPerPx: metresPerPx))
        out.append(try enc.view(anchor: layer.anchorId, show: true, a: v.0, b: v.1, ux: v.2, uy: v.3))
        return (out, true)
    }

    /// Fits the layer's roads to this Google frame (anchor metres -> screen metres); nil when the fit is poor.
    mutating func fitNow(_ r: ScreenReading, width: Int) -> Osm.Sim? {
        guard let rider, let grid = layer.grid, let anchor = layer.anchor else { return nil }
        let samples = Osm.screenSamples(r, width: width, metresPerPx: metresPerPx)
        var f = layer.last.map { Osm.fit(samples, grid, start: $0) }
        let p = Osm.enu(rider.lat, rider.lon, anchor.lat, anchor.lon)
        // Google north-up: the map is never turned, only shifted and zoomed
        let start = Osm.guess(rider: p, courseDeg: northUp ? 0 : rider.course, s: layer.last?.s ?? 1)
        if f == nil || !f!.ok {
            f = Osm.fitBest(samples, grid, start: start, turns: northUp ? Self.northTurns : Osm.startTurns)
        }
        // still nothing: every 4th frame (2 s) a wide search over turns and Google's zoom
        if !f!.ok, n - wideAt >= 4 {
            wideAt = n
            f = Osm.fitBest(samples, grid, start: start, turns: northUp ? Self.northTurns : Osm.wideTurns,
                            scales: Osm.wideScales)
        }
        fit = f
        guard let f, f.ok else { layer.last = nil; held = nil; return nil }
        let sim = steady(f.sim)
        layer.last = sim
        return sim
    }

    static let northTurns: [Double] = [0, -3, 3]
    /// A fit that jumps (turn or zoom) is taken only when the next frame agrees; turn and zoom are smoothed.
    static let jumpTurn = 8 * Double.pi / 180, jumpZoom = 0.15
    var held: Osm.Sim?

    /// Temporal filter for the fit (doc A3): Google's map turns and zooms smoothly, a single frame that fits
    /// elsewhere is noise. The shift is the new fit's own (the rider moves between frames).
    mutating func steady(_ new: Osm.Sim) -> Osm.Sim {
        guard let prev = layer.last else { held = nil; return new }
        var dt = new.theta - prev.theta
        dt = atan2(sin(dt), cos(dt))
        if abs(dt) > Self.jumpTurn || abs(new.s / prev.s - 1) > Self.jumpZoom {
            if let h = held, abs(atan2(sin(new.theta - h.theta), cos(new.theta - h.theta))) < Self.jumpTurn,
               abs(new.s / h.s - 1) < Self.jumpZoom {
                held = nil
                return new // two frames agree: Google really turned or zoomed
            }
            held = new
            return prev
        }
        held = nil
        // smoothed turn and zoom about the rider: the rider's anchor point stays at the screen origin
        let r = new.inverse.apply(0, 0)
        let th = prev.theta + dt * 0.5, sc = (prev.s + new.s) * 0.5
        let c = sc * cos(th), sn = sc * sin(th)
        return Osm.Sim(s: sc, theta: th, tx: -(c * r.x - sn * r.y), ty: -(sn * r.x + c * r.y))
    }

    /// The road graph of the downloaded roads (metres around layer.fetchedAt), rebuilt when the roads change.
    mutating func roadGraph() -> Junction.Graph? {
        guard let origin = layer.fetchedAt, !layer.ways.isEmpty else { return nil }
        if junctionGraph == nil || junctionGraph!.origin != origin || junctionGraph!.count != layer.ways.count {
            let lines = layer.ways.map { $0.map { Osm.enu($0.lat, $0.lon, origin.lat, origin.lon) } }
            roadLines = lines
            junctionGraph = (origin, layer.ways.count, Junction.Graph(lines))
        }
        return junctionGraph!.graph
    }

    /// The crossing of Google's next turn on the downloaded roads (doc A2), rebuilt graph when the roads change.
    mutating func findJunction() -> Junction.Found? {
        guard let rider, let origin = layer.fetchedAt, !layer.ways.isEmpty, let d = dist, d <= Self.junctionReachM,
              roadGraph() != nil
        else { return nil }
        let p = Osm.enu(rider.lat, rider.lon, origin.lat, origin.lon)
        if namedENU == nil || namedENU!.origin != origin {
            namedENU = (origin, namedRoads.map { r -> (names: [String], line: [RoadNames.P]) in
                (names: r.names, line: r.pts.map { q -> RoadNames.P in let e = Osm.enu(q.lat, q.lon, origin.lat, origin.lon); return (x: e.x, y: e.y) })
            })
        }
        return Junction.find(junctionGraph!.graph, rider: (p.x, p.y), courseDeg: movingCourse ?? rider.course,
                             kind: kind, distM: Double(d), onStreet: RoadNames.onStreet(road, namedENU!.lines))
    }

    /// Google's zoom from the map itself (Vector.fitScale): the scale at which Google's route lies on the downloaded
    /// roads. Needed when the banner has no metres (standing, "về phía ..."): the old guess drew the route 3x too
    /// long (2026-12-21 photos). With metres on the banner, only near that estimate.
    mutating func fitScaleToMap(_ r: ScreenReading, width: Int) {
        guard let rider, let origin = layer.fetchedAt, roadGraph() != nil, !roadLines.isEmpty, r.puck != nil,
              r.route.count >= 3 else { return }
        let me = Osm.enu(rider.lat, rider.lon, origin.lat, origin.lon)
        let h = (movingCourse ?? rider.course) * .pi / 180
        let steps = dist == nil ? Vector.scaleSteps
            : Vector.scaleSteps.filter { $0 >= metresPerPx * 0.7 && $0 <= metresPerPx * 1.4 }
        guard steps.count >= 2 else { return }
        let k = Vector.fitScale(lineAt: { k in
            GScreen.mapMetres(r, width: width, metresPerPx: k, angle: northUp ? 0 : -h)
                .map { (x: me.x + Double($0.0), y: me.y + Double($0.1)) }
        }, roads: roadLines, steps: steps)
        if let k { metresPerPx = exp(0.5 * log(metresPerPx) + 0.5 * log(k)) }
        scaleFromMap = k
    }

    /// The last zoom fitScaleToMap found (metres per pixel at 1170 px), nil when the map did not tell.
    public private(set) var scaleFromMap: Double?

    /// Google's route (lat, lon) put onto the downloaded roads (Vector.fuseRoute): on a map road it follows that road,
    /// where the map has none it keeps its place to the anchors around it. As read when there are no roads.
    mutating func fusedRoute(_ line: [(lat: Double, lon: Double)]) -> [(lat: Double, lon: Double)] {
        guard line.count >= 2, let origin = layer.fetchedAt, roadGraph() != nil, !roadLines.isEmpty else {
            fusedShare = nil
            return line
        }
        let kx = Osm.earthR * cos(origin.lat * .pi / 180) * .pi / 180, ky = Osm.earthR * .pi / 180
        let g = line.map { q -> Vector.P in let e = Osm.enu(q.lat, q.lon, origin.lat, origin.lon); return (x: e.x, y: e.y) }
        let f = Vector.fuseRoute(google: g, roads: roadLines)
        fusedShare = f.share
        return f.line.map { (lat: origin.lat + $0.y / ky, lon: origin.lon + $0.x / kx) }
    }

    static let junctionReachM = 400

    /// 1.0 vector map: the watch draws the downloaded roads itself; no picture, Google roads, OSM base or VIEW from
    /// here, only the turn, metres and street name, and the route ahead on the downloaded roads (routeAhead).
    public var vectorOnly = false
    /// The route ahead for the vector map, (lat, lon): rider -> the crossing -> its exit when the crossing is found,
    /// else straight on along the rider's road towards the turn. Empty when the rider is on no known road.
    public private(set) var routeAhead: [(lat: Double, lon: Double)] = []
    /// Google's own route line read off the screen, in (lat, lon) around the rider (vector map: drawn where OSM
    /// lacks the road Google leads along; Vector.chooseRoute picks).
    public private(set) var googleRouteAhead: [(lat: Double, lon: Double)] = []

    mutating func aheadRoute() -> [(lat: Double, lon: Double)] {
        guard let rider, let origin = layer.fetchedAt, let g = roadGraph() else { return [] }
        let kx = Osm.earthR * cos(origin.lat * .pi / 180) * .pi / 180, ky = Osm.earthR * .pi / 180
        let ll = { (p: Junction.P) -> (lat: Double, lon: Double) in (origin.lat + p.y / ky, origin.lon + p.x / kx) }
        if let j = junction { return (j.path + j.exitLine.dropFirst()).map(ll) }
        let p = Osm.enu(rider.lat, rider.lon, origin.lat, origin.lon)
        guard let sn = Junction.snap(g, (p.x, p.y), movingCourse ?? rider.course) else { return [] }
        let (q, ahead, behind) = sn
        let walk = g.walk(ahead, behind, min(600, Double(max(100, dist ?? 400))))
        return ([q] + walk.dropFirst()).map(ll)
    }
    /// Google's route pixels -> (lat, lon): the screen is north-up (Google "keep north up") or turned by Google's
    /// heading, taken as the rider's course; metres per pixel as estimated from the banner's distance.
    func screenRoute(_ r: ScreenReading, width: Int) -> [(lat: Double, lon: Double)] {
        guard let rider else { return [] }
        let h = (movingCourse ?? rider.course) * .pi / 180
        let pts = GScreen.mapMetres(r, width: width, metresPerPx: metresPerPx, angle: northUp ? 0 : -h)
        guard pts.count >= 2 else { return [] }
        let kx = Osm.earthR * cos(rider.lat * .pi / 180) * .pi / 180, ky = Osm.earthR * .pi / 180
        return pts.map { (lat: rider.lat + Double($0.1) / ky, lon: rider.lon + Double($0.0) / kx) }
    }

    /// Google's own route starts this far from the rider (lost under the marker): the crossing's road is drawn.
    static let routeLostM = 30.0

    /// The crossing's road (rider -> crossing -> exit) in the watch's map metres, or nil.
    func junctionRoute(_ j: Junction.Found, angle: Double) -> [(Int, Int)]? {
        guard let origin = layer.fetchedAt, let anchor = layer.anchor,
              let sim = placeByGps ? gpsSim() : (layer.last ?? gpsSim()) else { return nil }
        let off = Osm.enu(origin.lat, origin.lon, anchor.lat, anchor.lon)
        let c = cos(angle), sn = sin(angle)
        var out: [(Int, Int)] = []
        for q in j.path + j.exitLine.dropFirst() {
            let sp = sim.apply(q.x + off.x, q.y + off.y)
            let pt = (pyRound(sp.x * c - sp.y * sn), pyRound(sp.x * sn + sp.y * c))
            if out.last.map({ $0 != pt }) ?? true { out.append(pt) }
        }
        return out.count >= 2 ? out : nil
    }

    /// Apple/OSM through the fit with Google's route on top, or nil (no world, no fit).
    mutating func blendPicture(_ r: ScreenReading, width: Int, google: [UInt8]) -> [UInt8]? {
        guard useBlend, let world, let rider, !layer.ways.isEmpty, r.puck != nil else { return nil }
        _ = layer.reanchor(lat: rider.lat, lon: rider.lon)
        guard let anchor = layer.anchor else { return nil }
        // the fit to Google's roads when it holds; else GPS and course alone (Google is heading-up): rougher, but the
        // route, turn and metres still come from Google, so only the background can be off
        // only a fit to Google's own roads places the map well enough: GPS and course alone put it off by tens of
        // metres and degrees (a jumble on the watch, 2026-12-20), so without a fit the watch gets Google's picture
        guard let sim = placeByGps ? gpsSim() : fitNow(r, width: width) else { blendFitted = false; return nil }
        blendFitted = true
        return Blend.compose(google: google, world: world, sim: sim, anchor: anchor, metresPerPx: metresPerPx,
                             me: centred ? Raster.centre : Raster.me)
    }
    /// The picture of this frame is centred on the rider (Raster.centred: Google north-up).
    var centred = false

    /// MOTION for this frame: the picture's turn (north-up: the course), zoom (auto scale: Google's zoom brought to
    /// the scale), centre, and the rider's speed so the watch moves the map on until the next frame.
    mutating func motion(_ rep: ScreenReport, angle: Double?, scale: UInt16) throws -> Data {
        let refW = GScreen.refW
        let ppm = Double(Raster.fitPx) / (metresPerPx * refW) // picture pixels per metre at zoom 1
        let zoom = min(4, max(0.5, 200 / Double(scale) / ppm)) // the picture at the watch map's scale
        let turn = angle.map { Int(($0 * 1800 / .pi).rounded()) } ?? 0
        let age = Int(max(0, Date().timeIntervalSince1970 - rep.t) * 1000)
        return try enc.motion(turnDdeg: ((turn % 3600) + 5400) % 3600 - 1800, zoom16: Int((zoom * 16).rounded()),
                              centred: centred, speedCms: Int(riderSpeed * 100), ageMs: age,
                              ppm256: Int((ppm * 256).rounded()))
    }

    /// JUNCTION when the crossing changes (a new id), and an empty one when it is gone.
    mutating func junctionMessages() throws -> [Data] {
        guard let j = junction else {
            if junctionSent != nil {
                junctionSent = nil
                return [try enc.junction(id: 0, dist: 0, angles: [], exit: 0)]
            }
            return []
        }
        if let s = junctionSent, s.angles == j.angles, s.exit == j.exit, n % 4 != 0 { return [] }
        if junctionSent.map({ $0.angles != j.angles || $0.exit != j.exit }) ?? true { junctionId = junctionId % 255 + 1 }
        junctionSent = (junctionId, j.angles, j.exit)
        return [try enc.junction(id: junctionId, dist: Int(j.dist.rounded()), angles: j.angles, exit: j.exit)]
    }

    public init(encoder: Encoder = Encoder(), preM: Int = 200, nowM: Int = 30) {
        enc = encoder
        alerter = Alerter(preM: preM, nowM: nowM)
    }

    public mutating func update(_ rep: ScreenReport) throws -> [Data] {
        guard rep.banner else { return [] } // not navigating (or Google is not on screen): the watch goes stale
        n += 1
        var out: [Data] = []
        let reading = rep.reading
        var text = ScreenText.banner(rep.bannerLines)
        // a frame where OCR read nothing on the banner (but the same arrow): keep what the last frame read, so the
        // watch's line and the step do not flap between "Đi thẳng" and the full instruction
        if text.instruction.isEmpty, text.dist == nil, n > 1, reading.arrow == lastArrow {
            text = BannerText(dist: nil, road: road, instruction: instruction)
        }
        lastArrow = reading.arrow
        footer = ScreenText.footer(rep.footerLines)
        // the banner's words name the maneuver finer than the arrow icon does (slight, sharp, roundabout exit ...)
        let (named, exitNo) = ViGuide.bannerKind(text.instruction, arrow: reading.arrow)
        let newKind = named ?? kind
        self.exitNo = exitNo
        let prevState = state
        // a new step: another street or arrow, or the distance grew (Google moved on to the next instruction)
        var isNew = n == 1 || text.road != road || newKind != kind
        if let d = text.dist, let old = dist, d > old + 50 { isNew = true }
        if isNew { step += 1 }
        kind = newKind
        road = text.road
        instruction = text.instruction
        thenKind = reading.thenArrow
        // no distance on the banner: Google drops it while the turn is happening, or on the first instruction
        dist = text.dist ?? (isNew ? nil : (dist.map { $0 <= 60 ? 0 : $0 }))
        if let r = footer.remain, r <= 30 {
            state = .arrived
        } else if state == .arrived {
            state = .enroute
        }
        if state == .arrived {
            if prevState != .arrived {
                out.append(try enc.maneuver(.arrive, dist: 0, road: road, newStep: true))
                out.append(try enc.alert(.arrive))
            }
        } else {
            out.append(try enc.maneuver(kind, dist: dist.map { UInt32(max(0, $0)) } ?? noDist, road: road,
                                        exit: UInt8(clamping: exitNo), newStep: isNew))
            if let d = dist, kind != .straight, let a = alerter.update(step: step, dist: d) {
                out.append(try enc.alert(a))
            }
            if let k = GScreen.estimateScale(reading, width: rep.width, dist: dist) {
                metresPerPx = 0.5 * metresPerPx + 0.5 * k
            }
            let scale = mapScale == 0 ? Self.autoScale(dist: dist) : mapScale
            scaleUsed = scale
            let angle = turnAngle(reading, width: rep.width)
            var pts = GScreen.mapMetres(reading, width: rep.width, metresPerPx: metresPerPx, angle: angle)
            if vectorOnly {
                // the watch draws the map: only where the route goes on the downloaded roads (NavModel sends it)
                junction = findJunction()
                routeAhead = aheadRoute()
                if n % 3 == 1 { fitScaleToMap(reading, width: rep.width) }
                googleRouteAhead = fusedRoute(screenRoute(reading, width: rep.width))
            } else {
            if v04 && junctions {
                junction = findJunction()
                out += try junctionMessages()
                // Google's route lost right in front of its marker: the crossing's own road instead
                let firstM = pts.dropFirst().first.map { hypot(Double($0.0), Double($0.1)) } ?? .infinity
                if firstM > Self.routeLostM, let j = junction,
                   let jr = junctionRoute(j, angle: angle ?? Osm.alignAngle(reading, width: rep.width,
                                                                            metresPerPx: metresPerPx)) {
                    pts = jr
                }
            }
            if useScreen, let pic = rep.raster, !pic.isEmpty {
                // Google's own picture: no roads or OSM base needed (the route line still goes, for the turn view)
                centred = reading.puck.map { Raster.centred(puckY: $0.y, height: rep.height) } ?? false
                if pts.count >= 2 { out += try enc.mapSegments(pts, scale: scale) }
                screenFrame &+= 1
                let mix = blendPicture(reading, width: rep.width, google: [UInt8](pic))
                blended = mix != nil
                if v04 { out.append(try motion(rep, angle: angle, scale: scale)) }
                out += try enc.screen(frame: screenFrame, mix ?? [UInt8](pic))
            } else if pts.count >= 2 {
                let (osmMsgs, shown) = try osmMessages(reading, width: rep.width)
                out += osmMsgs // VIEW before the map: the map's last part redraws with it
                if v04 { out.append(try motion(rep, angle: nil, scale: scale)) }
                out += try enc.mapSegments(pts, scale: scale)
                maps += 1
                if !placeByGps, maps % Self.roadsEvery == 1 {
                    var src = reading
                    if shown, let grid = layer.grid, let sim = layer.last { // only Google's roads that OSM lacks
                        src.roads = Osm.extras(reading, width: rep.width, metresPerPx: metresPerPx, grid: grid, sim: sim)
                    }
                    let roads = GScreen.roadMetres(src, width: rep.width, metresPerPx: metresPerPx, scaleM: Int(scale),
                                                   angle: angle)
                    out += try enc.roads(roads, scale: scale)
                }
            }
            }
        }
        if state != prevState || n % Self.statusEvery == 1 {
            out.append(try enc.status(state, etaMin: UInt16(clamping: footer.etaMin ?? 0),
                                      remain: UInt32(clamping: footer.remain ?? 0), source: .googleScreen))
        }
        return out
    }
}
