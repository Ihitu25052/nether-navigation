import Foundation
import Network
import NavCore

/// Receives the broadcast extension's reports (UDP on 127.0.0.1 only; nothing from the network).
final class ScreenListener: @unchecked Sendable {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "nethernav.listener")
    var onReport: (@Sendable (ScreenReport) -> Void)?
    /// A whole work picture (PNG) from the extension.
    var onFrame: (@Sendable (Data) -> Void)?
    private var frameListener: NWListener?
    private var frameParts: [Int: Data] = [:]
    private var frameId: UInt32 = 0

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
        if let f = try? NWListener(using: params, on: NWEndpoint.Port(rawValue: ScreenReport.framePort)!) {
            f.newConnectionHandler = { [weak self] c in
                c.start(queue: self?.queue ?? .main)
                self?.receiveFrame(c)
            }
            f.start(queue: queue)
            frameListener = f
        }
    }

    private func receiveFrame(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            if let data { self?.framePart(data) }
            if error == nil { self?.receiveFrame(c) }
        }
    }

    private func framePart(_ d: Data) {
        let b = [UInt8](d)
        guard b.count > 12, b[0..<4] == [0x4e, 0x4e, 0x46, 0x31] else { return }
        let id = UInt32(b[4]) | UInt32(b[5]) << 8 | UInt32(b[6]) << 16 | UInt32(b[7]) << 24
        let part = Int(b[8]) | Int(b[9]) << 8, parts = Int(b[10]) | Int(b[11]) << 8
        if id != frameId { frameId = id; frameParts = [:] }
        frameParts[part] = Data(b[12...])
        if frameParts.count == parts {
            let png = (0..<parts).compactMap { frameParts[$0] }.reduce(Data(), +)
            frameParts = [:]
            onFrame?(png)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        frameListener?.cancel()
        frameListener = nil
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            if let data, let rep = try? JSONDecoder().decode(ScreenReport.self, from: data) { self?.onReport?(rep) }
            if error == nil { self?.receive(c) }
        }
    }
}
