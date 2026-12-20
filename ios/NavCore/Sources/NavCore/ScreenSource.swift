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
    /// Metres across 200 px of the watch's map: 500 is about what Google shows on the phone.
    public var mapScale: UInt16 = 500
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
        return Osm.guess(rider: p, courseDeg: deg)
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
        let v = Osm.view(sim, alignAngle: Osm.alignAngle(r, width: width, metresPerPx: metresPerPx))
        out.append(try enc.view(anchor: layer.anchorId, show: true, a: v.0, b: v.1, ux: v.2, uy: v.3))
        return (out, true)
    }

    /// Fits the layer's roads to this Google frame (anchor metres -> screen metres); nil when the fit is poor.
    mutating func fitNow(_ r: ScreenReading, width: Int) -> Osm.Sim? {
        guard let rider, let grid = layer.grid, let anchor = layer.anchor else { return nil }
        let samples = Osm.screenSamples(r, width: width, metresPerPx: metresPerPx)
        var f = layer.last.map { Osm.fit(samples, grid, start: $0) }
        let p = Osm.enu(rider.lat, rider.lon, anchor.lat, anchor.lon)
        let start = Osm.guess(rider: p, courseDeg: rider.course, s: layer.last?.s ?? 1)
        if f == nil || !f!.ok { f = Osm.fitBest(samples, grid, start: start) }
        // still nothing: every 4th frame (2 s) a wide search over turns and Google's zoom
        if !f!.ok, n - wideAt >= 4 {
            wideAt = n
            f = Osm.fitBest(samples, grid, start: start, turns: Osm.wideTurns, scales: Osm.wideScales)
        }
        fit = f
        guard let f, f.ok else { layer.last = nil; return nil }
        layer.last = f.sim
        return f.sim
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
        return Blend.compose(google: google, world: world, sim: sim, anchor: anchor, metresPerPx: metresPerPx)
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
        let text = ScreenText.banner(rep.bannerLines)
        footer = ScreenText.footer(rep.footerLines)
        let newKind = reading.arrow ?? kind
        let prevState = state
        // a new step: another street or arrow, or the distance grew (Google moved on to the next instruction)
        var isNew = n == 1 || text.road != road || newKind != kind
        if let d = text.dist, let old = dist, d > old + 50 { isNew = true }
        if isNew { step += 1 }
        kind = newKind
        road = text.road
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
            out.append(try enc.maneuver(kind, dist: dist.map { UInt32(max(0, $0)) } ?? noDist, road: road, newStep: isNew))
            if let d = dist, kind != .straight, let a = alerter.update(step: step, dist: d) {
                out.append(try enc.alert(a))
            }
            if let k = GScreen.estimateScale(reading, width: rep.width, dist: dist) {
                metresPerPx = 0.5 * metresPerPx + 0.5 * k
            }
            let pts = GScreen.mapMetres(reading, width: rep.width, metresPerPx: metresPerPx)
            if useScreen, let pic = rep.raster, !pic.isEmpty {
                // Google's own picture: no roads or OSM base needed (the route line still goes, for the turn view)
                if pts.count >= 2 { out += try enc.mapSegments(pts, scale: mapScale) }
                screenFrame &+= 1
                let mix = blendPicture(reading, width: rep.width, google: [UInt8](pic))
                blended = mix != nil
                out += try enc.screen(frame: screenFrame, mix ?? [UInt8](pic))
            } else if pts.count >= 2 {
                let (osmMsgs, shown) = try osmMessages(reading, width: rep.width)
                out += osmMsgs // VIEW before the map: the map's last part redraws with it
                out += try enc.mapSegments(pts, scale: mapScale)
                maps += 1
                if !placeByGps, maps % Self.roadsEvery == 1 {
                    var src = reading
                    if shown, let grid = layer.grid, let sim = layer.last { // only Google's roads that OSM lacks
                        src.roads = Osm.extras(reading, width: rep.width, metresPerPx: metresPerPx, grid: grid, sim: sim)
                    }
                    let roads = GScreen.roadMetres(src, width: rep.width, metresPerPx: metresPerPx, scaleM: Int(mapScale))
                    out += try enc.roads(roads, scale: mapScale)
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
