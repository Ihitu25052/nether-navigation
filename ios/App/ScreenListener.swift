import Foundation
import Network
import NavCore

/// Receives the broadcast extension's reports (UDP on 127.0.0.1 only; nothing from the network).
final class ScreenListener: @unchecked Sendable {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "nethernav.listener")
    var onReport: (@Sendable (ScreenReport) -> Void)?

    func start() {
        guard listener == nil else { return }
        let params = NWParameters.udp
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params, on: NWEndpoint.Port(rawValue: ScreenReport.port)!) else { return }
        l.newConnectionHandler = { [weak self] c in
            c.start(queue: self?.queue ?? .main)
            self?.receive(c)
        }
        l.start(queue: queue)
        listener = l
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            if let data, let rep = try? JSONDecoder().decode(ScreenReport.self, from: data) { self?.onReport?(rep) }
            if error == nil { self?.receive(c) }
        }
    }
}
