import CoreLocation
import MapKit
import NavCore
import SwiftUI
import UIKit

/// The trip: destination -> MapKit route -> guidance on every GPS fix -> watch messages. Also drives the phone's
/// own turn card, so the app is useful before the watch side works.
@MainActor final class NavModel: NSObject, ObservableObject, CLLocationManagerDelegate {
    // settings, kept between launches
    @AppStorage("vibrate") var vibrate = true { didSet { sendSettings() } }
    @AppStorage("watchSound") var watchSound = true { didSet { sendSettings() } }
    /// "roads": roads drawn from Google + Apple/OSM; "screen": Google's map shrunk onto the watch.
    @AppStorage("mapStyle") var mapStyle = "screen" {
        didSet { applyMapStyle() }
    }
    @AppStorage("keepAwake") var keepAwake = true { didSet { applyKeepAwake() } }
    /// Connect to the watch when the app opens (it then reconnects on its own whenever the link drops).
    @AppStorage("autoWatch") var autoWatch = true
    @AppStorage("mode") var modeRaw = MapKitProvider.Mode.motorbike.rawValue
    @AppStorage("preM") var preM = 200
    @AppStorage("nowM") var nowM = 30
    /// "apple": Apple Maps route in this app; "google": read Google Maps' screen (broadcast extension).
    @AppStorage("source") var source = "apple" { didSet { sourceChanged() } }
    /// Google-screen source: lay OpenStreetMap roads (downloaded around the phone) under Google's.
    /// Google-screen source: metres across 200 px of the watch's map (smaller = more zoomed in).
    @AppStorage("mapScale09") var mapScale = 0 // 0.9: a new key, so auto zoom is on after the update
    /// Google Maps keeps its map north-up (Google's own setting): the phone turns the watch's map by the course.
    @AppStorage("googleNorthUp") var googleNorthUp = true
    /// The watch's junction view near a turn (needs the Apple/OSM roads around the rider, also in picture mode).
    @AppStorage("junctionView") var junctionView = true
    /// Where the watch's map background comes from: "apple" (Apple Maps pictures drawn on the phone) or "osm".
    @AppStorage("mapSource") var mapSource = "apple" {
        didSet { screenGuidance.layer = Osm.Layer(); osmWays = 0; osmFit = nil }
    }
    /// Apple source: the watch draws the OpenStreetMap roads itself (1.0 vector map) under the route.
    @AppStorage("appleVector") var appleVector = true
    /// 1.1: the instruction in Vietnamese at the top of the watch (needs nav-dyn v14)
    @AppStorage("guideOn") var guideOn = true
    @AppStorage("osmRoads") var osmRoads = true {
        didSet { if !osmRoads { screenGuidance.layer = Osm.Layer(); osmWays = 0; osmFit = nil } }
    }

    @Published var destinationText = ""
    @Published private(set) var destination: MKMapItem?
    @Published private(set) var mkRoute: MKRoute?
    /// OSM route of the whole trip (Valhalla), only to draw on the watch; Google's screen still guides (Master).
    @Published private(set) var planInfo: String?
    private var plan: [(lat: Double, lon: Double)] = []
    private var planSeg = 0
    private var planAsked = Date.distantPast
    private var planTask: Task<Void, Never>?
    @Published private(set) var running = false
    @Published private(set) var demo = false
    @Published private(set) var busy = false
    @Published var error: String?
    // what the watch would show
    @Published private(set) var kind: ManeuverKind = .straight
    @Published private(set) var distM = 0
    @Published private(set) var road = ""
    @Published private(set) var remainM = 0
    @Published private(set) var state: NavState = .enroute
    @Published private(set) var location: CLLocation?
    /// Google-screen source: time of the last report, and Google's next-next turn ("Sau đó").
    @Published private(set) var lastScreen: Date?
    @Published private(set) var thenKind: ManeuverKind?
    /// OSM layer: downloaded ways, and how well the last screen frame fitted them.
    @Published private(set) var osmWays = 0
    @Published private(set) var osmFit: String?
    private var osmFetching = false
    /// Apple Maps pictures around the phone, to send to the developer (Settings > Gỡ lỗi).
    @Published private(set) var appleSnapshots: [URL] = []
    @Published private(set) var snapshotNote: String?
    /// The last picture the screen reader saw (PNG in the temporary folder), for "Xuất khung hình".
    @Published private(set) var lastFrame: URL?
    /// What the fit knew for that picture (GPS, compass, Google's zoom, the fit), JSON beside it.
    @Published private(set) var lastFrameInfo: URL?
    /// The watch shows the Apple/OSM picture (true) or Google's (false) in the blend style.
    @Published private(set) var blendOn = false
    @Published private(set) var blendFitted = false
    private var osmFailedAt = Date.distantPast
    /// vector map: the trip's roads came from OSM / from Apple's picture (fallback), when the last download ran
    private var vectorHasOsm = false
    private var vectorRoadsFromApple = false
    private var lastVectorFetch = Date.distantPast
    /// OpenFreeMap: the tile URL template (from its TileJSON) and the roads of the z14 tiles already downloaded
    private var ofmTemplate: String?
    private var ofmTiles: [String: [Vector.Way]] = [:]
    /// Street names per OpenFreeMap tile (transportation_name), for the banner's street (RoadNames).
    private var ofmNames: [String: [(names: [String], pts: [(lat: Double, lon: Double)])]] = [:]
    private var routeFromGoogle = false
    private var lastGuide = ""
    private var lastGuideAt = Date.distantPast
    /// The instruction line last sent to the watch (shown in the app too).
    @Published private(set) var guideShown = ""
    /// Google source: the route ahead as sent to the watch (Google's line matched to the map), for the phone's map.
    @Published private(set) var shownRoute: [CLLocationCoordinate2D] = []
    /// Google source: the banner shows metres (it has none on "về phía ...").
    @Published private(set) var distKnown = true
    /// 1.0 vector map: the trip frame, the tiles and what the watch holds.
    private var vector = Vector.Session()
    private var lastPose = Date.distantPast
    private var lastQuery = Date.distantPast
    private var vectorCourse: Double?
    /// "3/4 ô trên đồng hồ" for Settings.
    @Published private(set) var vectorInfo = "chưa có"

    let watch = WatchLink()
    var mode: MapKitProvider.Mode { MapKitProvider.Mode(rawValue: modeRaw) ?? .motorbike }

    private let lm = CLLocationManager()
    private var guidance: Guidance?
    private var enc = Encoder()
    private var lastReroute = Date.distantPast
    private var demoTask: Task<Void, Never>?
    private var lastFix = Date.distantPast
    private var watchdog: Timer?
    private let screen = ScreenListener()
    private var screenGuidance = ScreenGuidance()

    override init() {
        super.init()
        if mapScale > 500 { mapScale = 500 } // 1.3.1: the watch map zooms 60–500 m (500 m only above 60 km/h in auto)
        lm.delegate = self
        lm.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        lm.activityType = .otherNavigation
        lm.distanceFilter = kCLDistanceFilterNone
        lm.requestWhenInUseAuthorization()
        lm.startUpdatingLocation()
        lm.startUpdatingHeading() // Google turns its map by the compass while standing
        watch.onAppReturned = { [weak self] in
            guard let self else { return }
            sendSettings()
            screenGuidance.resendBase()
            vector.forget()
        }
        watch.onConnected = { [weak self] in
            guard let self else { return }
            sendSettings()
            screenGuidance.resendBase()
            vector.forget()
        }
        watch.onTilesHeld = { [weak self] h in
            guard let self else { return }
            vector.held(h)
            updateVectorInfo()
        }
        if autoWatch { connectWatch() }
        screen.onFrame = { [weak self] png in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("khung_google_dang_doc.png")
            try? png.write(to: url)
            Task { @MainActor in
                guard let self else { return }
                self.lastFrame = url
                self.lastFrameInfo = self.frameInfo()
            }
        }
        screen.onReport = { [weak self] rep in
            Task { @MainActor in self?.feedScreen(rep) }
        }
        sourceChanged()
    }

    var usesGoogleScreen: Bool { source == "google" }

    private var screenPaused = false

    private func sourceChanged() {
        if usesGoogleScreen {
            screen.start()
            // stay alive in the background while Google Maps is in front: location updates keep the app running
            lm.allowsBackgroundLocationUpdates = true
            lm.showsBackgroundLocationIndicator = true
        } else {
            screen.stop()
            if !running { lm.allowsBackgroundLocationUpdates = false }
        }
    }

    /// Start/stop for the Google-screen source (the broadcast itself is started with Apple's button).
    func resumeScreen() {
        screenPaused = false
    }

    // MARK: Google Maps screen source

    /// One frame read by the broadcast extension. Google computes the route; we only relay it.
    private func feedScreen(_ rep: ScreenReport) {
        guard usesGoogleScreen, !screenPaused else { return }
        lastScreen = Date()
        if !running {
            running = true
            state = .enroute
            applyKeepAwake()
            sendSettings()
        }
        screenGuidance.enc = enc
        screenGuidance.alerter.preM = preM
        screenGuidance.alerter.nowM = nowM
        screenGuidance.mapScale = UInt16(clamping: mapScale)
        screenGuidance.northUp = googleNorthUp
        screenGuidance.v04 = true
        screenGuidance.junctions = junctionView
        applyMapStyle()
        var msgs = (try? screenGuidance.update(rep)) ?? []
        enc = screenGuidance.enc
        if blendOn != screenGuidance.blended { blendOn = screenGuidance.blended }
        if blendFitted != screenGuidance.blendFitted { blendFitted = screenGuidance.blendFitted }
        if let f = screenGuidance.fit {
            osmFit = f.ok ? "khớp \(Int(f.share * 100))% · lệch \(String(format: "%.1f", f.rms)) m" : "chưa khớp"
        }
        guard !msgs.isEmpty else { return }
        if usesVector, let loc = location {
            // OSM's route ahead follows the drawn roads; Google's own line when it leads where OSM has no road
            let w = vector.world
            // the OSM route of the whole trip (from the shared link) when the rider is on it: only drawn,
            // and Google's own line still wins where the two differ
            var osmAhead = screenGuidance.routeAhead
            if usesGoogleScreen, !plan.isEmpty {
                if let a = Plan.aheadLatLon(plan, at: (loc.coordinate.latitude, loc.coordinate.longitude), hint: planSeg) {
                    planSeg = a.seg
                    osmAhead = a.route
                } else if running {
                    fetchPlan(from: loc.coordinate) // left the planned route: a new one from here
                }
            }
            let pick = Vector.chooseRoute(osm: osmAhead.map { w.xy($0.lat, $0.lon) },
                                          google: screenGuidance.googleRouteAhead.map { w.xy($0.lat, $0.lon) },
                                          turn: Vector.turnSide(banner: screenGuidance.kind,
                                                                then: screenGuidance.thenKind))
            routeFromGoogle = pick.google
            let route = pick.google ? screenGuidance.googleRouteAhead : osmAhead
            shownRoute = route.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
            msgs += vectorMessages(at: loc, route: route,
                                   scale: mapScale == 0 ? Vector.autoScale(dist: screenGuidance.dist, speedKmh: max(0, loc.speed) * 3.6)
                                                        : min(mapScale, 500))
        }
        if !usesVector, !shownRoute.isEmpty { shownRoute = [] }
        msgs += guideMessages(instruction: screenGuidance.instruction, road: screenGuidance.road,
                              kind: screenGuidance.kind, exit: screenGuidance.exitNo)
        kind = screenGuidance.kind
        distM = screenGuidance.dist ?? 0
        distKnown = screenGuidance.dist != nil
        road = screenGuidance.road
        thenKind = screenGuidance.thenKind
        remainM = screenGuidance.footer.remain ?? remainM
        state = screenGuidance.state
        watch.send(msgs)
        if msgs.contains(where: { $0.first == MsgType.alert.rawValue }) { phoneHaptic() }
    }

    // MARK: destination

    /// nethernav://go?text=… (Shortcuts share sheet), ?url=…, ?q=…, ?ll=lat,lon
    func handle(url: URL) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = ["text", "url", "q", "ll"].lazy.compactMap { k in items.first { $0.name == k }?.value }.first
        guard let value, !value.isEmpty else { return }
        destinationText = value
        Task { await findRoute(start: items.contains { $0.name == "start" && $0.value == "1" }) }
    }

    func pasteDestination() {
        if let s = UIPasteboard.general.string ?? UIPasteboard.general.url?.absoluteString {
            destinationText = s
            Task { await findRoute(start: false) }
        }
    }

    func findRoute(start: Bool) async {
        guard let input = Destination.parse(destinationText) else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            let here = location?.coordinate
            let item = try await MapKitProvider.resolve(input, near: here)
            destination = item
            plan = []
            guard let here else { throw NavError.noGPS }
            fetchPlan(from: here)
            try await route(from: here, to: item)
            if start { self.start() }
        } catch {
            self.error = message(error)
        }
    }

    /// Asks Valhalla (free, OSM, motor_scooter) for the whole trip to the destination; at most every 20 s.
    func fetchPlan(from: CLLocationCoordinate2D) {
        guard let to = destination?.placemark.coordinate, planTask == nil,
              Date().timeIntervalSince(planAsked) > 20,
              let url = Plan.requestURL(from: (from.latitude, from.longitude), to: (to.latitude, to.longitude))
        else { return }
        planAsked = Date()
        planTask = Task { [weak self] in
            var req = URLRequest(url: url)
            req.timeoutInterval = 15
            var pts: [(lat: Double, lon: Double)] = []
            if let res = try? await URLSession.shared.data(for: req), (res.1 as? HTTPURLResponse)?.statusCode == 200 {
                pts = Plan.parseResponse(res.0)
            }
            guard let self else { return }
            self.planTask = nil
            if pts.count >= 2 {
                self.plan = pts
                self.planSeg = 0
                self.planInfo = "Tuyến OSM vẽ sẵn: \(pts.count) điểm"
            } else {
                self.planInfo = "Không tải được tuyến OSM (ở Nga thử bật VPN)"
            }
        }
    }

    private func route(from: CLLocationCoordinate2D, to item: MKMapItem) async throws {
        let (r, mk) = try await MapKitProvider.route(from: from, to: item, mode: mode)
        mkRoute = mk
        if var g = guidance {
            g.enc = enc
            try g.setRoute(r)
            guidance = g
        } else {
            guidance = try Guidance(route: r, encoder: enc, preM: preM, nowM: nowM)
        }
        remainM = Int(mk.distance)
    }

    // MARK: trip

    func start() {
        guard guidance != nil else { return }
        running = true
        state = .enroute
        applyKeepAwake()
        lm.allowsBackgroundLocationUpdates = true
        lm.showsBackgroundLocationIndicator = true
        sendSettings()
        watchdog?.invalidate()
        lastFix = Date()
        watchdog = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkGPS() }
        }
    }

    func stop() {
        running = false
        shownRoute = []
        if usesGoogleScreen { screenPaused = true }
        let layer = screenGuidance.layer // keep the downloaded roads
        screenGuidance = ScreenGuidance()
        screenGuidance.layer = layer
        demoTask?.cancel()
        demo = false
        watchdog?.invalidate()
        lm.allowsBackgroundLocationUpdates = usesGoogleScreen
        if let msg = try? enc.status(.stopped, source: guidance?.route.source ?? .unknown) { watch.send([msg]) }
        applyKeepAwake()
    }

    /// Forgets the planned route and destination (after Stop, or before choosing another place).
    func clearRoute() {
        if running { stop() }
        destination = nil
        plan = []
        planInfo = nil
        mkRoute = nil
        guidance = nil
        destinationText = ""
        error = nil
    }

    /// Rides the route at 30 km/h without GPS: to try the watch and the turn alerts at home.
    func startDemo() {
        guard let g = guidance else { return }
        stop()
        guard let sim = try? Guidance(route: g.route, encoder: enc, preM: preM, nowM: nowM) else { return }
        guidance = sim
        demo = true
        start()
        let line = sim.line, proj = sim.proj
        demoTask = Task { [weak self] in
            var s = 0.0
            while !Task.isCancelled, s <= line.length + 10 {
                let p = line.at(s)
                let ll = proj.latlon(p.x, p.y)
                self?.feed(Fix(lat: ll.lat, lon: ll.lon, accuracy: 5, speed: 8.3))
                s += 8.3
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        location = loc
        // the course is needed in every style (Google north-up turns the watch's map by it), the roads for the
        // junction view too
        if usesGoogleScreen, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy < 80 {
            screenGuidance.setRider(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude,
                                    course: loc.course >= 0 && loc.speed > 1.5 ? loc.course
                                        : (lm.heading.map { $0.trueHeading >= 0 ? $0.trueHeading : $0.magneticHeading }),
                                    speed: loc.speed > 1.5 ? loc.speed : 0, at: loc.timestamp)
            // placed by GPS: download where the rider is going (the base ahead must be covered)
            if mapStyle == "gps" || mapStyle == "vector", loc.course >= 0, loc.speed > 1.5 {
                let p = Osm.ahead(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude, courseDeg: loc.course,
                                  m: Osm.leadM + 300)
                fetchOsmIfNeeded(CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon))
            } else {
                fetchOsmIfNeeded(loc.coordinate)
            }
        }
        // Apple source with the vector map: the roads around the phone are ready before a trip starts
        if !usesGoogleScreen, usesVector, !demo, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy < 80 {
            fetchOsmIfNeeded(loc.coordinate)
        }
        guard running, !demo, !usesGoogleScreen, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy < 80 else { return }
        feed(Fix(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude, accuracy: loc.horizontalAccuracy,
                 speed: loc.speed >= 0 ? loc.speed : nil))
    }

    private func feed(_ fix: Fix) {
        guard running, var g = guidance else { return }
        lastFix = Date()
        g.enc = enc
        g.alerter.preM = preM
        g.alerter.nowM = nowM
        var msgs = (try? g.update(fix)) ?? []
        enc = g.enc
        guidance = g
        if usesVector {
            fetchOsmIfNeeded(CLLocationCoordinate2D(latitude: fix.lat, longitude: fix.lon))
            msgs += appleVectorMessages(g, fix: fix)
        }
        let (_, next) = g.next()
        if !msgs.isEmpty {
            msgs += guideMessages(instruction: next.instruction, road: next.road, kind: next.kind, exit: next.exit)
        }
        kind = next.kind
        distM = Int(max(0, next.s - g.s))
        road = next.road
        remainM = Int(g.remaining)
        state = g.state
        watch.send(msgs)
        if msgs.contains(where: { $0.first == MsgType.alert.rawValue }) { phoneHaptic() }
        if g.state == .arrived { stop() }
        if g.needsReroute, !demo, Date().timeIntervalSince(lastReroute) > 15, let dest = destination {
            lastReroute = Date()
            Task {
                try? await route(from: CLLocationCoordinate2D(latitude: fix.lat, longitude: fix.lon), to: dest)
            }
        }
    }

    /// Roads around the phone, from Apple Maps pictures or OpenStreetMap (Overpass API, free): once per ~600 m,
    /// retried after 30 s.
    private func frameInfo() -> URL? {
        let g = screenGuidance
        var d: [String: Any] = ["metresPerPx": g.metresPerPx, "mapStyle": mapStyle, "ways": osmWays]
        if let r = g.rider { d["rider"] = ["lat": r.lat, "lon": r.lon, "course": r.course] }
        if let l = location { d["gps"] = ["lat": l.coordinate.latitude, "lon": l.coordinate.longitude,
                                          "accuracy": l.horizontalAccuracy, "speed": l.speed, "course": l.course] }
        if let h = lm.heading { d["heading"] = ["true": h.trueHeading, "magnetic": h.magneticHeading] }
        if let f = g.fit { d["fit"] = ["ok": f.ok, "share": f.share, "inliers": f.inliers, "rms": f.rms,
                                       "s": f.sim.s, "theta": f.sim.theta, "tx": f.sim.tx, "ty": f.sim.ty] }
        if let a = g.layer.anchor { d["anchor"] = ["lat": a.lat, "lon": a.lon] }
        guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys])
        else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("khung_google_dang_doc.json")
        try? data.write(to: url)
        return url
    }

    // MARK: 1.0 vector map

    /// The watch draws the roads itself: Google source with style "vector", or the Apple source with appleVector.
    var usesVector: Bool { usesGoogleScreen ? mapStyle == "vector" : appleVector }

    /// Tile (when due), pose (about once a second) and route for the rider at loc; QUERY while the watch has not
    /// said what its tile slots hold (an older Nav on the watch never says: it then shows the route line only).
    private func vectorMessages(at loc: CLLocation, route: [(lat: Double, lon: Double)], scale: Int,
                                course: Double? = nil, speed: Double? = nil) -> [Data] {
        guard vector.world.origin != nil, Date().timeIntervalSince(lastPose) >= 0.9 else { return [] }
        lastPose = Date()
        var out: [Data] = []
        if !vector.knowsWatch, Date().timeIntervalSince(lastQuery) > 5, let q = try? enc.query() {
            lastQuery = Date()
            out.append(q)
        }
        let v = speed ?? max(0, loc.speed)
        // moving: the GPS course; standing: the compass (GPS course is -1 or stale then, which turned the map round)
        if let c = course {
            vectorCourse = c
        } else if loc.course >= 0, v > 1.5 {
            vectorCourse = loc.course
        } else if let h = lm.heading, h.headingAccuracy >= 0 {
            let c = h.trueHeading >= 0 ? h.trueHeading : h.magneticHeading
            // small compass wobble is not passed on, so the standing map stays still
            let d = abs(((c - (vectorCourse ?? c + 180)) + 540).truncatingRemainder(dividingBy: 360) - 180)
            if d >= 4 { vectorCourse = c }
        }
        let w = vector.world
        let raw = w.xy(loc.coordinate.latitude, loc.coordinate.longitude)
        let age = Int(max(0, min(5, Date().timeIntervalSince(loc.timestamp))) * 1000)
        let r = route.map { w.xy($0.lat, $0.lon) }
        // the rider put on the road the map shows (GPS is often 5-30 m off): arrow and route line meet on the road
        let snapped = Vector.snapPose(x: raw.x, y: raw.y, course: vectorCourse ?? (loc.course >= 0 ? loc.course : nil),
                                      moving: v > 1.5, lines: w.lines, route: r)
        let p = (x: snapped.x, y: snapped.y)
        if v > 1.5, let c = snapped.course { vectorCourse = c }
        if let m = try? vector.messages(&enc, x: p.x, y: p.y, course: vectorCourse ?? loc.course, speed: v > 1.5 ? v : 0,
                                        scale: scale, t: Date().timeIntervalSinceReferenceDate, route: r, ageMs: age) {
            out += m
        }
        updateVectorInfo()
        return out
    }

    /// The instruction line at the top of the watch (nav-dyn v14): when it changes, and again every 10 s.
    private func guideMessages(instruction: String, road: String, kind: ManeuverKind, exit: Int) -> [Data] {
        guard guideOn else { return [] }
        let text = ViGuide.guide(instruction: instruction, road: road, kind: Int(kind.code), exit: exit)
        guard text != lastGuide || Date().timeIntervalSince(lastGuideAt) > 10, let m = try? enc.guide(text) else {
            return []
        }
        lastGuide = text
        lastGuideAt = Date()
        if text != guideShown { guideShown = text }
        return [m]
    }

    /// Apple source (and Chạy thử): the course and route ahead come from Apple's route line.
    private func appleVectorMessages(_ g: Guidance, fix: Fix) -> [Data] {
        let a = g.line.at(g.s), b = g.line.at(g.s + 8)
        let course = heading(a, b)
        var route: [(lat: Double, lon: Double)] = []
        var s = g.s
        while s <= g.s + 900, s <= g.line.length {
            let q = g.line.at(s)
            route.append(g.proj.latlon(q.x, q.y))
            s += 10
        }
        let loc = CLLocation(coordinate: CLLocationCoordinate2D(latitude: fix.lat, longitude: fix.lon), altitude: 0,
                             horizontalAccuracy: fix.accuracy, verticalAccuracy: -1, course: course,
                             speed: fix.speed ?? 0, timestamp: Date())
        return vectorMessages(at: loc, route: route, scale: mapScale == 0 ? Vector.autoScale(dist: distM, speedKmh: (fix.speed ?? 0) * 3.6) : min(mapScale, 500), course: course,
                              speed: fix.speed)
    }

    private func updateVectorInfo() {
        let held = vector.slots.map { s in "\(s.filter { $0.ver != 0 }.count)/\(s.count) ô trên đồng hồ" }
            ?? (vector.world.origin == nil ? "đang tải bản đồ" : "đồng hồ chưa trả lời (cần Nav v13)")
        let src = (vectorRoadsFromApple ? " (Apple)" : vectorHasOsm ? " (OSM)" : "")
            + (routeFromGoogle ? " · tuyến theo Google" + (screenGuidance.fusedShare.map { " (bám bản đồ \(Int($0 * 100))%)" } ?? "") : "")
        let info = "\(held) · đã gửi \(vector.tilesSent) ô · \(vector.world.lines.count) đường\(src)"
        if info != vectorInfo { vectorInfo = info }
    }

    /// "gps": Apple + OSM downloaded around the rider, sent to the watch once and moved by GPS.
    private func applyMapStyle() {
        screenGuidance.useScreen = mapStyle == "screen" || mapStyle == "blend"
        screenGuidance.useBlend = mapStyle == "blend"
        screenGuidance.placeByGps = mapStyle == "gps"
        screenGuidance.vectorOnly = mapStyle == "vector"
    }

    private func fetchOsmIfNeeded(_ c: CLLocationCoordinate2D) {
        let wanted = mapStyle == "blend" || mapStyle == "gps" || (mapStyle == "roads" && osmRoads) || junctionView
            || usesVector
        guard wanted, !osmFetching, Date().timeIntervalSince(osmFailedAt) > 30,
              screenGuidance.layer.needsFetch(lat: c.latitude, lon: c.longitude)
                || (mapStyle == "blend" && screenGuidance.world == nil)
                || (usesVector && vectorRoadsFromApple && Date().timeIntervalSince(lastVectorFetch) > 60) else { return }
        osmFetching = true
        let blend = mapStyle == "blend"
        let both = blend || mapStyle == "gps"
        let source = mapSource
        if usesVector {
            Task {
                defer { osmFetching = false }
                await fetchVector(c)
            }
            return
        }
        Task {
            defer { osmFetching = false }
            var ways: [[(lat: Double, lon: Double)]] = []
            var notes: [String] = []
            // blend: Apple's picture plus OSM roads into one world map; roads: the chosen source only
            let world = blend ? Blend.WorldMap(lat0: c.latitude, lon0: c.longitude) : nil
            if both || source == "apple" {
                do {
                    ways += try await AppleSnapshot.roads(around: c, world: world)
                    notes.append("đã vẽ bản đồ Apple")
                } catch {
                    notes.append("Apple: \(error.localizedDescription)")
                }
            }
            if both || source == "osm" {
                let (w, note) = await overpass(c)
                ways += w
                world?.addWays(w)
                notes.append(note)
            }
            guard !ways.isEmpty else {
                osmFailedAt = Date()
                osmFit = "không có bản đồ: " + notes.joined(separator: "; ")
                return
            }
            screenGuidance.layer.setWays(ways, lat: c.latitude, lon: c.longitude)
            screenGuidance.world = world
            osmWays = ways.count
            osmFit = notes.joined(separator: "; ")
        }
    }

    /// 1.0 vector map: OpenStreetMap roads with their kind (major road, street, alley) into the trip frame; Apple's
    /// roads (all as streets) only when OSM cannot be reached. The same roads serve the crossing and route ahead.
    private func fetchVector(_ c: CLLocationCoordinate2D) async {
        lastVectorFetch = Date()
        // OpenFreeMap tiles first (what G Navigation draws from; no key), Overpass when they fail, Apple last
        var (ways, note, ofmOk) = await openFreeMapWays(c)
        if !ofmOk {
            let (data, note1) = await overpassData(c)
            note += "; " + note1
            ways = data.flatMap { try? Vector.parseOverpassClassed($0) } ?? []
        }
        var fromApple = false
        if !ways.isEmpty {
            // OSM after an Apple fallback: Apple's traced roads would lie on top of the real ones (bundles of
            // lines at 100 m), so the trip keeps OSM only
            if vectorRoadsFromApple {
                vector.world.clearRoads()
                vectorRoadsFromApple = false
            }
            vectorHasOsm = true
        } else if vectorHasOsm {
            // OSM failed this time but the trip already has OSM roads: no Apple roads on top of them
            note += "; giữ đường OSM đã có"
        } else if let a = try? await AppleSnapshot.roads(around: c, world: nil), !a.isEmpty {
            ways = Vector.cleanTraced(a).map { (cls: 1, pts: $0) }
            fromApple = true
            note += "; dùng đường Apple (kém chính xác, sẽ thử lại OSM)"
        }
        if ofmOk { vectorHasOsm = true }
        guard !ways.isEmpty || vectorHasOsm else {
            osmFailedAt = Date()
            osmFit = "không có bản đồ: " + note
            return
        }
        // a new trip frame far from the old one (the flat-earth frame is good for ~20 km)
        if vector.world.origin != nil, vector.world.distance(lat: c.latitude, lon: c.longitude) > 20000 {
            vector.world.setOrigin(lat: c.latitude, lon: c.longitude)
            vector.forget()
            vectorHasOsm = !fromApple && !ways.isEmpty
        }
        if fromApple { vectorRoadsFromApple = true }
        if !ways.isEmpty {
            vector.world.addWays(ways, lat: c.latitude, lon: c.longitude)
            screenGuidance.layer.setWays(ways.map(\.pts), lat: c.latitude, lon: c.longitude)
            osmWays = ways.count
        }
        osmFit = note
        updateVectorInfo()
    }

    /// OpenFreeMap vector tiles (OpenMapTiles schema, z14) around c, from memory or the server; ok = every tile came.
    private func openFreeMapWays(_ c: CLLocationCoordinate2D) async -> ([Vector.Way], String, Bool) {
        do {
            if ofmTemplate == nil {
                var req = URLRequest(url: Mvt.tileJson)
                req.timeoutInterval = 20
                let (d, r) = try await URLSession.shared.data(for: req)
                guard (r as? HTTPURLResponse)?.statusCode == 200, let t = Mvt.template(fromTileJson: d) else {
                    return ([], "OpenFreeMap: không đọc được danh mục ô", false)
                }
                ofmTemplate = t
            }
            guard let t = ofmTemplate else { return ([], "OpenFreeMap: không có", false) }
            var ways: [Vector.Way] = []
            var n = 0, kb = 0
            // tiles far behind are forgotten (memory), the ones around come from memory or the server
            ofmTiles = ofmTiles.filter { key, _ in
                let p = key.split(separator: "/").compactMap { Int($0) }
                guard p.count == 2 else { return false }
                let m = Mvt.latlon(Mvt.zoom, p[0], p[1], 1, 0.5, 0.5)
                let d = Osm.enu(m.lat, m.lon, c.latitude, c.longitude)
                return hypot(d.x, d.y) < 6000
            }
            ofmNames = ofmNames.filter { key, _ in ofmTiles[key] != nil }
            var named: [(names: [String], pts: [(lat: Double, lon: Double)])] = []
            defer { if !named.isEmpty { screenGuidance.namedRoads = named } }
            for k in Mvt.tilesAround(lat: c.latitude, lon: c.longitude) {
                let key = "\(k.x)/\(k.y)"
                if let w = ofmTiles[key] { ways += w; named += ofmNames[key] ?? []; continue }
                guard let url = URL(string: Mvt.tileURL(t, z: Mvt.zoom, x: k.x, y: k.y)) else { continue }
                var req = URLRequest(url: url)
                req.timeoutInterval = 30
                let (d, r) = try await URLSession.shared.data(for: req)
                let code = (r as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else {
                    if code == 404 { ofmTemplate = nil } // a new planet version: read the TileJSON again next time
                    return ([], "OpenFreeMap: HTTP \(code)", false)
                }
                let w = try Mvt.decodeRoads(d, z: Mvt.zoom, x: k.x, y: k.y)
                ofmTiles[key] = w
                ways += w
                let nm = (try? Mvt.decodeNames(d, z: Mvt.zoom, x: k.x, y: k.y)) ?? []
                ofmNames[key] = nm
                named += nm
                n += 1
                kb += d.count / 1024
            }
            return (ways, "OpenFreeMap \(ofmTiles.count) ô (mới \(n), \(kb) KB)", true)
        } catch {
            return ([], "OpenFreeMap: \(error.localizedDescription)", false)
        }
    }

    /// The Overpass answer (JSON) for the roads around c, or nil and the reason when no server answers.
    private func overpassData(_ c: CLLocationCoordinate2D) async -> (Data?, String) {
        let q = Osm.overpassQuery(lat: c.latitude, lon: c.longitude)
        let body = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? ""
        var problems: [String] = []
        for host in ["overpass-api.de", "overpass.private.coffee", "maps.mail.ru/osm/tools/overpass"] {
            do {
                var req = URLRequest(url: URL(string: "https://\(host)/api/interpreter")!)
                req.httpMethod = "POST"
                req.timeoutInterval = 60
                req.setValue("NetherNav/1.0 (personal navigation, iOS)", forHTTPHeaderField: "User-Agent")
                req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                req.httpBody = Data(("data=" + body).utf8)
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else { problems.append("\(host.prefix(14)): HTTP \(code)"); continue }
                return (data, "OSM \(data.count / 1024) KB từ \(host.prefix(14))")
            } catch {
                problems.append("\(host.prefix(14)): \(error.localizedDescription)")
            }
        }
        return (nil, "OSM không tải được: " + problems.joined(separator: "; "))
    }

    /// OpenStreetMap roads around c from the public Overpass servers (free); empty and the reason when none answers.
    private func overpass(_ c: CLLocationCoordinate2D) async -> ([[(lat: Double, lon: Double)]], String) {
        let q = Osm.overpassQuery(lat: c.latitude, lon: c.longitude)
        // a strict encoding for the form body: only letters, digits and -._~ stay as they are
        let body = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? ""
        var problems: [String] = []
        for host in ["overpass-api.de", "overpass.private.coffee", "maps.mail.ru/osm/tools/overpass"] {
            do {
                var req = URLRequest(url: URL(string: "https://\(host)/api/interpreter")!)
                req.httpMethod = "POST"
                req.timeoutInterval = 60
                req.setValue("NetherNav/0.4 (personal navigation, iOS)", forHTTPHeaderField: "User-Agent")
                req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                req.httpBody = Data(("data=" + body).utf8)
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else { problems.append("\(host.prefix(14)): HTTP \(code)"); continue }
                let ways = try Osm.parseOverpass(data)
                return (ways, "OSM \(data.count / 1024) KB từ \(host.prefix(14))")
            } catch {
                problems.append("\(host.prefix(14)): \(error.localizedDescription)")
            }
        }
        return ([], "OSM không tải được: " + problems.joined(separator: "; "))
    }

    private func checkGPS() {
        guard running, !demo, Date().timeIntervalSince(lastFix) > 10, state != .noGps else { return }
        state = .noGps
        let msgs = [try? enc.alert(.gpsLost), try? enc.status(.noGps, source: .appleMapKit)].compactMap { $0 }
        watch.send(msgs)
    }

    func sendSettings() {
        guard let m = try? enc.settings(vibrate: vibrate, preM: UInt16(clamping: preM), nowM: UInt16(clamping: nowM),
                                       sound: watchSound)
        else { return }
        watch.send([m])
    }

    func connectWatch() {
        Task { await watch.connect() } // settings go out from onConnected
    }

    private func applyKeepAwake() {
        UIApplication.shared.isIdleTimerDisabled = keepAwake && running
    }

    private func phoneHaptic() {
        // only when the watch is not connected: the wrist does the job otherwise
        guard watch.state != .ready, vibrate else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }

    func exportAppleSnapshots() {
        guard let c = location?.coordinate else { snapshotNote = "Chưa có vị trí GPS."; return }
        snapshotNote = "Đang vẽ…"
        Task {
            do {
                appleSnapshots = try await AppleSnapshot.export(center: c)
                snapshotNote = "Xong \(appleSnapshots.count) ảnh. Bấm Chia sẻ để gửi."
            } catch {
                snapshotNote = "Không vẽ được: \(error.localizedDescription)"
            }
        }
    }

    var routeJSON: Data? { mkRoute.map { MapKitProvider.json($0, mode: mode) } }

    private func message(_ e: Error) -> String {
        if let e = e as? NavError { return e.text }
        if let e = e as? MKError {
            switch e.code {
            case .placemarkNotFound: return "Không tìm thấy địa điểm."
            case .directionsNotFound: return "Apple Maps không tìm được đường tới đây."
            case .loadingThrottled: return "Apple tạm giới hạn số lần tìm đường, thử lại sau ít phút."
            default: break
            }
        }
        return e.localizedDescription
    }
}

enum NavError: Error {
    case noGPS
    var text: String {
        switch self {
        case .noGPS: "Chưa có vị trí GPS. Cho phép vị trí và thử lại."
        }
    }
}
