import Foundation
import NavCore
import WatchWire

/// Sends contract messages to nav-dyn on the watch over the ABI 1.4 K-session (needs the SDK loader on the watch)
/// and reads its ACKs. Messages go one at a time, in order; if the watch falls behind, old map frames are dropped.
@MainActor final class WatchLink: ObservableObject {
    enum State: Equatable { case off, connecting, ready, failed(String) }

    @Published private(set) var state: State = .off
    @Published private(set) var lastAck: Ack?
    @Published private(set) var sent = 0
    /// 0…1 while the bundled nav-dyn package goes onto the watch.
    @Published private(set) var installing: Double?
    @Published private(set) var installResult: String?
    /// False while Nav is closed on the watch (messages are dropped); the next send tries again.
    @Published private(set) var appOpen = true
    /// Nav came back on the watch: send it everything it needs again (settings, the OSM base).
    var onAppReturned: (() -> Void)?

    private var ble: BLELink?
    private var session: KSession?
    private var queue: [Data] = []
    private var pumping = false
    private var reader: Task<Void, Never>?

    func connect() async {
        guard state != .connecting else { return }
        state = .connecting
        do {
            let link = ble ?? BLELink()
            ble = link
            try await link.connect(scan: true)
            let (s, _) = try await KSession.open(link: link)
            session = s
            state = .ready
            startReading(s)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func disconnect() {
        reader?.cancel()
        reader = nil
        session = nil
        ble?.disconnect()
        queue.removeAll()
        state = .off
    }

    func send(_ msgs: [Data]) {
        guard state == .ready, installing == nil, !msgs.isEmpty else { return }
        queue += msgs
        // a backlog only happens when the link is slow: keep turns, alerts and status, drop stale map and road frames
        if queue.count > 12 {
            let isMap: (Data) -> Bool = { $0.first == MsgType.mapSeg.rawValue || $0.first == MsgType.roads.rawValue }
            queue = queue.filter { !isMap($0) } + msgs.filter(isMap)
        }
        pump()
    }

    private func pump() {
        guard !pumping, let s = session else { return }
        pumping = true
        Task {
            while let m = queue.first {
                queue.removeFirst()
                do {
                    try await s.send(m)
                    sent += 1
                    if !appOpen {
                        appOpen = true
                        onAppReturned?()
                    }
                } catch WireError.noApp {
                    // Nav closed on the watch: keep the link, drop this backlog, try again with the next message
                    appOpen = false
                    queue.removeAll()
                } catch {
                    state = .failed(error.localizedDescription)
                    queue.removeAll()
                }
            }
            pumping = false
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
            }
        }
    }
}
