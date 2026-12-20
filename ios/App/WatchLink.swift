import Foundation
import NavCore
import WatchWire

/// Sends contract messages to nav-dyn on the watch over the ABI 1.4 K-session (needs the SDK loader on the watch)
/// and reads its ACKs. Messages go up to 3 at a time, turns and metres first; if the watch falls behind, old map
/// frames are dropped.
@MainActor final class WatchLink: ObservableObject {
    enum State: Equatable { case off, connecting, ready, failed(String) }

    @Published private(set) var state: State = .off
    @Published private(set) var lastAck: Ack?
    @Published private(set) var sent = 0
    /// Google pictures (SCREEN) sent whole.
    @Published private(set) var pictures = 0
    /// 0…1 while the bundled nav-dyn package goes onto the watch.
    @Published private(set) var installing: Double?
    @Published private(set) var installResult: String?
    /// False while Nav is closed on the watch (messages are dropped); the next send tries again.
    @Published private(set) var appOpen = true
    /// Nav came back on the watch: send it everything it needs again (settings, the OSM base).
    var onAppReturned: (() -> Void)?
    /// The link came up (also after an automatic reconnect): send settings and the map base again.
    var onConnected: (() -> Void)?
    /// When the next automatic reconnect runs (nil: none planned).
    @Published private(set) var retryAt: Date?

    /// The user wants the watch: set by connect(), cleared only by the "Ngắt kết nối" button.
    private var wanted = false
    private var retryTask: Task<Void, Never>?
    private var attempt = 0
    private static let retryDelays: [Double] = [2, 5, 10, 20, 30] // seconds, then every 30 s

    private var ble: BLELink?
    private var session: KSession?
    private var queue: [Data] = []
    /// v0.5: the watch's TILES_HELD (after each tile it stored, and when asked with QUERY).
    var onTilesHeld: ((TilesHeld) -> Void)?
    private var pumping = false
    private var reader: Task<Void, Never>?

    /// Connects now; while it fails or the link drops later, tries again on its own (2, 5, 10, 20, then every
    /// 30 s) until the user taps "Ngắt kết nối".
    func connect() async {
        guard state != .connecting, state != .ready else { return }
        wanted = true
        retryTask?.cancel()
        retryTask = nil
        retryAt = nil
        state = .connecting
        do {
            let link = ble ?? BLELink()
            ble = link
            link.onDisconnect = { [weak self] in
                Task { @MainActor in self?.linkLost("Đồng hồ đã ngắt kết nối.") }
            }
            try await link.connect(scan: true)
            let (s, _) = try await KSession.open(link: link)
            session = s
            state = .ready
            attempt = 0
            appOpen = true
            startReading(s)
            onConnected?()
        } catch {
            state = .failed(error.localizedDescription)
            scheduleRetry()
        }
    }

    /// The app came to the front: if the watch should be connected and is not, try now instead of waiting.
    func wake() {
        guard wanted, state != .ready, state != .connecting else { return }
        Task { await connect() }
    }

    func disconnect() {
        wanted = false
        retryTask?.cancel()
        retryTask = nil
        retryAt = nil
        reader?.cancel()
        reader = nil
        session = nil
        ble?.disconnect()
        queue.removeAll()
        state = .off
    }

    /// The link broke under a working session (watch out of range, Bluetooth off, a write failed).
    private func linkLost(_ why: String) {
        guard state == .ready else { return }
        reader?.cancel()
        reader = nil
        session = nil
        queue.removeAll()
        state = .failed(why)
        ble?.disconnect()
        scheduleRetry()
    }

    private func scheduleRetry() {
        guard wanted, retryTask == nil else { return }
        let delay = Self.retryDelays[min(attempt, Self.retryDelays.count - 1)]
        attempt += 1
        retryAt = Date().addingTimeInterval(delay)
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.retryTask = nil
            self.retryAt = nil
            await self.connect()
        }
    }

    func send(_ msgs: [Data]) {
        guard state == .ready, installing == nil, !msgs.isEmpty else { return }
        // a Google picture on its way is finished first: a newer one is skipped meanwhile (replacing it would cut
        // every picture short on a slow link, and the watch would never show one)
        let isScreen: (Data) -> Bool = { $0.first == MsgType.screen.rawValue }
        var msgs = msgs
        if queue.contains(where: isScreen) {
            msgs.removeAll(where: isScreen)
            msgs.removeAll { $0.first == MsgType.motion.rawValue } // it goes with the picture that is skipped
        }
        guard !msgs.isEmpty else { return }
        // v0.5: only the newest pose waits (it carries how old the fix is when made, not when sent)
        if msgs.contains(where: { $0.first == MsgType.pose.rawValue }) {
            queue.removeAll { $0.first == MsgType.pose.rawValue }
        }
        // turns, metres, alerts, status and the crossing jump the queue: a picture on its way must not hold back
        // the distance (0.9; the watch keeps each kind's parts apart, so they may come between a picture's parts)
        let urgent = msgs.filter(Self.isUrgent)
        let rest = msgs.filter { !Self.isUrgent($0) }
        let at = queue.firstIndex { !Self.isUrgent($0) } ?? queue.endIndex
        queue.insert(contentsOf: urgent, at: at)
        queue += rest
        // a backlog only happens when the link is slow: keep turns, alerts, status and the picture, drop stale map
        // and road frames
        let isMap: (Data) -> Bool = { $0.first == MsgType.mapSeg.rawValue || $0.first == MsgType.roads.rawValue }
        if queue.filter({ !isScreen($0) }).count > 12 {
            queue = queue.filter { !isMap($0) } + rest.filter(isMap)
        }
        pump()
    }

    static func isUrgent(_ m: Data) -> Bool {
        guard let t = m.first else { return false }
        return [MsgType.maneuver, .alert, .status, .settings, .junction, .pose, .query].map(\.rawValue).contains(t)
    }

    /// Up to this many messages go back to back before their replies (the watch's inbox holds 4).
    static let burst = 3
    /// After the watch said FULL or PAUSED: one at a time until then.
    private var singleUntil = Date.distantPast

    private func pump() {
        guard !pumping, let s = session else { return }
        pumping = true
        Task {
            while !queue.isEmpty {
                let n = Date() < singleUntil ? 1 : min(Self.burst, queue.count)
                let batch = Array(queue.prefix(n))
                queue.removeFirst(n)
                do {
                    if n == 1 {
                        try await s.send(batch[0])
                        delivered(batch[0])
                    } else {
                        let st = try await s.sendBurst(batch)
                        for (m, r) in zip(batch, st) {
                            switch r {
                            case .ok:
                                delivered(m)
                            case .noApp:
                                throw WireError.noApp
                            default:
                                // the watch's inbox was full: this one again, alone, and slower for a while
                                singleUntil = Date().addingTimeInterval(3)
                                try await s.send(m)
                                delivered(m)
                            }
                        }
                    }
                } catch WireError.noApp {
                    // Nav closed on the watch: keep the link, drop this backlog, try again with the next message
                    appOpen = false
                    queue.removeAll()
                } catch {
                    linkLost(error.localizedDescription)
                }
            }
            pumping = false
        }
    }

    private func delivered(_ m: Data) {
        sent += 1
        if m.count >= 7, m[0] == MsgType.screen.rawValue, m[5] + 1 == m[6] { pictures += 1 }
        if !appOpen {
            appOpen = true
            onAppReturned?()
        }
    }

    /// The nav-dyn version inside this app (App/Resources/nav-dyn.wp2app).
    static var bundledNav: PackageHeader? {
        Bundle.main.url(forResource: "nav-dyn", withExtension: "wp2app")
            .flatMap { try? Data(contentsOf: $0) }.flatMap(parseHeader)
    }

    /// Installs (or updates) nav-dyn from this app over the K session, as FMC Companion's "install from a file"
    /// does: the stub refuses (BUSY) while nav-dyn is open on the watch.
    func installNav() async {
        guard installing == nil else { return }
        installResult = nil
        guard let url = Bundle.main.url(forResource: "nav-dyn", withExtension: "wp2app"),
              let pkg = try? Data(contentsOf: url) else {
            installResult = "Thiếu file nav-dyn trong app."
            return
        }
        if state != .ready { await connect() }
        guard state == .ready, let s = session else {
            installResult = "Không kết nối được đồng hồ. Để đồng hồ gần iPhone rồi thử lại."
            return
        }
        installing = 0
        queue.removeAll()
        while pumping { try? await Task.sleep(for: .milliseconds(50)) }
        defer { installing = nil }
        do {
            let slot = try await WatchWire.install(s, package: pkg) { p in
                Task { @MainActor [weak self] in self?.installing = p }
            }
            installResult = "Đã cài nav-dyn (ô \(slot + 1)). Mở Nav trên đồng hồ để dùng."
        } catch InstallError.busy {
            installResult = "Nav đang mở trên đồng hồ. Bấm nút bên cạnh để thoát về mặt đồng hồ, rồi bấm cài lại."
        } catch InstallError.noFreeSlot(let n) {
            installResult = "Cả \(n) ô ứng dụng trên đồng hồ đã đầy. Xoá bớt một app rồi thử lại."
        } catch InstallError.wrongModel {
            installResult = "Gói này không dành cho đồng hồ này."
        } catch WireError.timeout {
            installResult = "Đồng hồ không trả lời. Cần firmware FMC và App Loader (như khi cài qua Companion)."
        } catch {
            installResult = "Cài không được: \(error.localizedDescription)"
        }
    }

    private func startReading(_ s: KSession) {
        reader?.cancel()
        reader = Task { [weak self] in
            while !Task.isCancelled {
                guard let data = try? await s.recv(timeout: .seconds(5)) else { continue }
                if let ack = try? Ack(data) { self?.lastAck = ack }
                // v0.5: the watch says what its vector-map tile slots hold
                if data.first == MsgType.tilesHeld.rawValue, let h = try? TilesHeld(data) { self?.onTilesHeld?(h) }
            }
        }
    }
}
