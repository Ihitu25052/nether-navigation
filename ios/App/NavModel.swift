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
    @AppStorage("osmRoads") var osmRoads = true {
        didSet { if !osmRoads { screenGuidance.layer = Osm.Layer(); osmWays = 0; osmFit = nil } }
    }

    @Published var destinationText = ""
    @Published private(set) var destination: MKMapItem?
    @Published private(set) var mkRoute: MKRoute?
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
        }
        watch.onConnected = { [weak self] in
            guard let self else { return }
            sendSettings()
            screenGuidance.resendBase()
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
        let msgs = (try? screenGuidance.update(rep)) ?? []
        enc = screenGuidance.enc
        if blendOn != screenGuidance.blended { blendOn = screenGuidance.blended }
        if blendFitted != screenGuidance.blendFitted { blendFitted = screenGuidance.blendFitted }
        if let f = screenGuidance.fit {
            osmFit = f.ok ? "khớp \(Int(f.share * 100))% · lệch \(String(format: "%.1f", f.rms)) m" : "chưa khớp"
        }
        guard !msgs.isEmpty else { return }
        kind = screenGuidance.kind
        distM = screenGuidance.dist ?? 0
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
            guard let here else { throw NavError.noGPS }
            try await route(from: here, to: item)
            if start { self.start() }
        } catch {
            self.error = message(error)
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
            if mapStyle == "gps", loc.course >= 0, loc.speed > 1.5 {
                let p = Osm.ahead(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude, courseDeg: loc.course,
                                  m: Osm.leadM + 300)
                fetchOsmIfNeeded(CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon))
            } else {
                fetchOsmIfNeeded(loc.coordinate)
            }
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
        let msgs = (try? g.update(fix)) ?? []
        enc = g.enc
        guidance = g
        let (_, next) = g.next()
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

    /// "gps": Apple + OSM downloaded around the rider, sent to the watch once and moved by GPS.
    private func applyMapStyle() {
        screenGuidance.useScreen = mapStyle == "screen" || mapStyle == "blend"
        screenGuidance.useBlend = mapStyle == "blend"
        screenGuidance.placeByGps = mapStyle == "gps"
    }

    private func fetchOsmIfNeeded(_ c: CLLocationCoordinate2D) {
        let wanted = mapStyle == "blend" || mapStyle == "gps" || (mapStyle == "roads" && osmRoads) || junctionView
        guard wanted, !osmFetching, Date().timeIntervalSince(osmFailedAt) > 30,
              screenGuidance.layer.needsFetch(lat: c.latitude, lon: c.longitude)
                || (mapStyle == "blend" && screenGuidance.world == nil) else { return }
        osmFetching = true
        let blend = mapStyle == "blend"
        let both = blend || mapStyle == "gps"
        let source = mapSource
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
