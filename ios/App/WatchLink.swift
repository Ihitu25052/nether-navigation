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
        guard state == .ready, !msgs.isEmpty else { return }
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
                } catch WireError.noApp {
                    state = .failed("Chưa mở app Nav trên đồng hồ.")
                    queue.removeAll()
                } catch {
                    state = .failed(error.localizedDescription)
                    queue.removeAll()
                }
            }
            pumping = false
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
