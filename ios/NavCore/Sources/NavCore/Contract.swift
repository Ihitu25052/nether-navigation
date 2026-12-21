import Foundation

// Nether Navigation data contract v0 (phone -> watch), the Swift twin of tools/reference/navcontract.py.
// Every message: type u8, seq u16 LE, flags u8, payload; at most 128 bytes (ABI 1.1 channel limit).
// The watch app (watch/nav_dyn.rs) answers each message with an ACK (0x81).

/// MANEUVER without a distance (Google's "toward ..." banner): the watch hides the metres.
public let noDist = UInt32.max

public enum MsgType: UInt8 {
    case maneuver = 0x01, mapSeg = 0x02, alert = 0x03, status = 0x04, settings = 0x05, query = 0x06, roads = 0x07
    /// v0.2: OpenStreetMap roads in an anchor frame (once per anchor) and the anchor -> map transform.
    case osmBase = 0x08, view = 0x09
    /// v0.3: Google's map shrunk onto the watch, run-length coded classes (Raster.swift).
    case screen = 0x0A
    /// v0.4
    case motion = 0x0B, junction = 0x0C
    /// v0.5 (app 1.0): the watch's own vector map: tiles of roads, the rider's pose, the route ahead (Vector.swift).
    case tile = 0x0D, pose = 0x0E, route = 0x0F
    /// v0.6 (app 1.1): the instruction in Vietnamese, UTF-8, at most 120 bytes (ViGuide.swift).
    case guide = 0x10
    case ack = 0x81
    /// v0.5, watch -> phone: what each tile slot holds.
    case tilesHeld = 0x82
}

public enum ManeuverKind: String, CaseIterable, Sendable {
    case straight, left, right, keepLeft = "keep_left", keepRight = "keep_right", sharpLeft = "sharp_left"
    case sharpRight = "sharp_right", uturn, roundabout, arrive
    /// v0.7 (app 1.2, nav-dyn v15): more of Google's maneuvers; keep* are drawn as a fork from v15
    case slightLeft = "slight_left", slightRight = "slight_right", merge, rampLeft = "ramp_left",
         rampRight = "ramp_right", ferry, destLeft = "dest_left", destRight = "dest_right"

    public var code: UInt8 {
        switch self {
        case .straight: 0
        case .left: 1
        case .right: 2
        case .keepLeft: 3
        case .keepRight: 4
        case .sharpLeft: 5
        case .sharpRight: 6
        case .uturn: 7
        case .roundabout: 8
        case .arrive: 9
        case .slightLeft: 10
        case .slightRight: 11
        case .merge: 12
        case .rampLeft: 13
        case .rampRight: 14
        case .ferry: 15
        case .destLeft: 16
        case .destRight: 17
        }
    }
}

public enum AlertPattern: String, Sendable {
    case preTurn = "pre_turn", turnNow = "turn_now", reroute, arrive, gpsLost = "gps_lost"

    public var code: UInt8 {
        switch self {
        case .preTurn: 1
        case .turnNow: 2
        case .reroute: 3
        case .arrive: 4
        case .gpsLost: 5
        }
    }
}

public enum NavState: String, Sendable {
    case enroute, rerouting, stopped, arrived, noGps = "no_gps"

    public var code: UInt8 {
        switch self {
        case .enroute: 0
        case .rerouting: 1
        case .stopped: 2
        case .arrived: 3
        case .noGps: 4
        }
    }
}

public enum SourceID: String, Sendable {
    case unknown, appleMapKit = "apple_mapkit", googleScreen = "google_screen", googleNavSDK = "google_navsdk"
    case replay

    public var code: UInt8 {
        switch self {
        case .unknown: 0
        case .appleMapKit: 1
        case .googleScreen: 2
        case .googleNavSDK: 3
        case .replay: 9
        }
    }
}

public enum ContractError: Error, Equatable {
    case tooLong(Int)
    case tooFewPoints
    case notAck
}

public enum Contract {
    public static let msgMax = 128
    /// The watch shows at most 26 characters (16 px each, built-in ASCII font).
    public static let roadMax = 26
    /// (128 - 4 header - 4 map header) / 4
    public static let pointsPerSeg = 30
    /// The watch's route buffer.
    public static let maxPoints = 64
    /// Watch buffer for other roads (ROADS, v0.1), separators included.
    public static let maxRoadPoints = 240
    /// Watch buffer for the OSM base (v0.2), separators included.
    public static let maxOsmPoints = 1500
    /// (128 - 4 header - 4 base header) / 4
    public static let osmPerMsg = 30
    /// 128 - 4 header - 4 screen header
    public static let screenPerMsg = 120
    public static let maxBranches = 8
    /// Between two road lines.
    public static let penUp: (Int16, Int16) = (-32768, -32768)

    private static let viFrom = Array("àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ"
        + "ÀÁẠẢÃÂẦẤẬẨẪĂẰẮẶẲẴÈÉẸẺẼÊỀẾỆỂỄÌÍỊỈĨÒÓỌỎÕÔỒỐỘỔỖƠỜỚỢỞỠÙÚỤỦŨƯỪỨỰỬỮỲÝỴỶỸĐ")
    private static let viTo = Array("aaaaaaaaaaaaaaaaaeeeeeeeeeeeiiiiiooooooooooooooooouuuuuuuuuuuyyyyyd"
        + "AAAAAAAAAAAAAAAAAEEEEEEEEEEEIIIIIOOOOOOOOOOOOOOOOOUUUUUUUUUUUYYYYYD")
    private static let viMap: [Character: Character] = Dictionary(uniqueKeysWithValues: zip(viFrom, viTo))

    /// Vietnamese street name -> watch-safe ASCII (diacritics dropped, anything else -> "?"), at most roadMax bytes.
    public static func asciiRoad(_ name: String) -> [UInt8] {
        var out: [UInt8] = []
        // unicodeScalars of a precomposed string: the Python reference works on code points too
        for scalar in name.precomposedStringWithCanonicalMapping.unicodeScalars {
            let mapped = viMap[Character(scalar)].map { $0.unicodeScalars.first! } ?? scalar
            out.append(mapped.value >= 0x20 && mapped.value < 0x7F ? UInt8(mapped.value) : 0x3F)
            if out.count == roadMax { break }
        }
        return out
    }
}

extension Array where Element == UInt8 {
    mutating func le16(_ v: UInt16) { append(UInt8(v & 0xFF)); append(UInt8(v >> 8)) }
    mutating func le32(_ v: UInt32) { for i in 0..<4 { append(UInt8((v >> (8 * UInt32(i))) & 0xFF)) } }
}

/// Encodes contract messages with a running sequence number.
public struct Encoder: Sendable {
    public private(set) var seq: UInt16

    public init(start: UInt16 = 0) { seq = start }

    private mutating func msg(_ type: MsgType, _ payload: [UInt8], flags: UInt8 = 0) throws -> Data {
        var m: [UInt8] = [type.rawValue]
        m.le16(seq)
        m.append(flags)
        m += payload
        seq &+= 1
        guard m.count <= Contract.msgMax else { throw ContractError.tooLong(m.count) }
        return Data(m)
    }

    public mutating func maneuver(_ kind: ManeuverKind, dist: UInt32, road: String = "", exit: UInt8 = 0,
                                  stepTotal: UInt32 = 0, newStep: Bool = false) throws -> Data {
        let r = Contract.asciiRoad(road)
        var p: [UInt8] = [kind.code, exit]
        p.le32(dist)
        p.le32(stepTotal)
        p.append(UInt8(r.count))
        p += r
        return try msg(.maneuver, p, flags: newStep ? 1 : 0)
    }

    /// Route ahead in metres (x right, y forward) relative to the rider, already heading-up.
    public mutating func mapSegments(_ points: [(Int, Int)], scale: UInt16) throws -> [Data] {
        let pts = points.prefix(Contract.maxPoints).map { (Int16(clamping: $0.0), Int16(clamping: $0.1)) }
        guard pts.count >= 2 else { throw ContractError.tooFewPoints }
        let chunks = stride(from: 0, to: pts.count, by: Contract.pointsPerSeg).map {
            Array(pts[$0..<Swift.min($0 + Contract.pointsPerSeg, pts.count)])
        }
        var out: [Data] = []
        for (part, chunk) in chunks.enumerated() {
            var p: [UInt8] = [UInt8(part << 4 | chunks.count)]
            p.le16(scale)
            p.append(UInt8(chunk.count))
            for (x, y) in chunk {
                p.le16(UInt16(bitPattern: x))
                p.le16(UInt16(bitPattern: y))
            }
            out.append(try msg(.mapSeg, p))
        }
        return out
    }

    /// OSM roads in metres east/north of the anchor; body anchor u8, part u8, parts u8, n u8, points.
    public mutating func osmBase(anchor: UInt8, _ lines: [[(Int, Int)]]) throws -> [Data] {
        var pts: [(Int16, Int16)] = []
        for line in lines {
            let ln = line.map { (Int16(clamping: Swift.max(-32767, $0.0)), Int16(clamping: Swift.max(-32767, $0.1))) }
            if ln.count < 2 || pts.count + ln.count + (pts.isEmpty ? 0 : 1) > Contract.maxOsmPoints { continue }
            if !pts.isEmpty { pts.append(Contract.penUp) }
            pts += ln
        }
        var chunks = stride(from: 0, to: pts.count, by: Contract.osmPerMsg).map {
            Array(pts[$0..<Swift.min($0 + Contract.osmPerMsg, pts.count)])
        }
        if chunks.isEmpty { chunks = [[]] }
        guard chunks.count <= 255 else { throw ContractError.tooLong(chunks.count) }
        var out: [Data] = []
        for (part, chunk) in chunks.enumerated() {
            var p: [UInt8] = [anchor, UInt8(part), UInt8(chunks.count), UInt8(chunk.count)]
            for (x, y) in chunk {
                p.le16(UInt16(bitPattern: x))
                p.le16(UInt16(bitPattern: y))
            }
            out.append(try msg(.osmBase, p))
        }
        return out
    }

    /// Google's shrunk map (Raster.swift); body frame u8, part u8, parts u8, n u8, n bytes.
    public mutating func screen(frame: UInt8, _ data: [UInt8]) throws -> [Data] {
        var chunks = stride(from: 0, to: data.count, by: Contract.screenPerMsg).map {
            Array(data[$0..<Swift.min($0 + Contract.screenPerMsg, data.count)])
        }
        if chunks.isEmpty { chunks = [[]] }
        guard chunks.count <= 255 else { throw ContractError.tooLong(chunks.count) }
        return try chunks.enumerated().map { part, c in
            try msg(.screen, [frame, UInt8(part), UInt8(chunks.count), UInt8(c.count)] + c)
        }
    }

    /// Anchor -> map metres for the OSM roads: ((a x - b y) / 4096 + ux, (b x + a y) / 4096 + uy); show false hides them.
    public mutating func view(anchor: UInt8, show: Bool, a: Int16 = 0, b: Int16 = 0, ux: Int16 = 0,
                              uy: Int16 = 0) throws -> Data {
        var p: [UInt8] = [anchor, show ? 1 : 0]
        for v in [a, b, ux, uy] { p.le16(UInt16(bitPattern: v)) }
        return try msg(.view, p)
    }

    /// Other roads (metres, the route's frame), drawn faintly under it; pen-up between lines. Empty clears them.
    public mutating func roads(_ lines: [[(Int, Int)]], scale: UInt16) throws -> [Data] {
        var pts: [(Int16, Int16)] = []
        for line in lines {
            let ln = line.map { (Int16(clamping: Swift.max(-32767, $0.0)), Int16(clamping: Swift.max(-32767, $0.1))) }
            if ln.count < 2 || pts.count + ln.count + (pts.isEmpty ? 0 : 1) > Contract.maxRoadPoints { continue }
            if !pts.isEmpty { pts.append(Contract.penUp) }
            pts += ln
        }
        var chunks = stride(from: 0, to: pts.count, by: Contract.pointsPerSeg).map {
            Array(pts[$0..<Swift.min($0 + Contract.pointsPerSeg, pts.count)])
        }
        if chunks.isEmpty { chunks = [[]] }
        var out: [Data] = []
        for (part, chunk) in chunks.enumerated() {
            var p: [UInt8] = [UInt8(part << 4 | chunks.count)]
            p.le16(scale)
            p.append(UInt8(chunk.count))
            for (x, y) in chunk {
                p.le16(UInt16(bitPattern: x))
                p.le16(UInt16(bitPattern: y))
            }
            out.append(try msg(.roads, p))
        }
        return out
    }

    /// v0.4 (navcontract.motion): turn i16 (1/10 degree, clockwise: the picture's direction shown up), zoom u8 (1/16),
    /// centred u8, speed u16 (cm/s), age u16 (ms), ppm u16 (picture pixels per metre, 1/256).
    public mutating func motion(turnDdeg: Int, zoom16: Int, centred: Bool, speedCms: Int, ageMs: Int,
                                ppm256: Int) throws -> Data {
        var p: [UInt8] = []
        p.le16(UInt16(bitPattern: Int16(clamping: turnDdeg)))
        p.append(UInt8(Swift.max(1, Swift.min(255, zoom16))))
        p.append(centred ? 1 : 0)
        for v in [speedCms, ageMs, ppm256] { p.le16(UInt16(Swift.max(0, Swift.min(65535, v)))) }
        return try msg(.motion, p)
    }

    /// v0.4 (navcontract.junction): id u8 (0 hides the junction view), dist u16, n u8, exit u8, n x i16 angles
    /// (degrees clockwise from straight ahead).
    public mutating func junction(id: UInt8, dist: Int, angles: [Int], exit: Int) throws -> Data {
        let a = angles.prefix(Contract.maxBranches)
        var p: [UInt8] = [id]
        p.le16(UInt16(Swift.max(0, Swift.min(65535, dist))))
        p.append(UInt8(a.count))
        p.append(UInt8(clamping: exit))
        for v in a { p.le16(UInt16(bitPattern: Int16(clamping: v))) }
        return try msg(.junction, p)
    }

    public mutating func alert(_ pattern: AlertPattern) throws -> Data {
        try msg(.alert, [pattern.code])
    }

    public mutating func status(_ state: NavState, etaMin: UInt16 = 0, remain: UInt32 = 0,
                                source: SourceID = .unknown) throws -> Data {
        var p: [UInt8] = [state.code]
        p.le16(etaMin)
        p.le32(remain)
        p.append(source.code)
        return try msg(.status, p)
    }

    /// sound (v0.3): turn beeps from the watch's speaker; nil leaves it out (6-byte body, as v0.2).
    public mutating func settings(vibrate: Bool, units: UInt8 = 0, preM: UInt16 = 200, nowM: UInt16 = 30,
                                  sound: Bool? = nil) throws -> Data {
        var p: [UInt8] = [vibrate ? 1 : 0, units]
        p.le16(preM)
        p.le16(nowM)
        if let sound { p.append(sound ? 1 : 0) }
        return try msg(.settings, p)
    }

    public mutating func query() throws -> Data { try msg(.query, []) }

    /// body: UTF-8, at most 120 bytes, cut at a whole letter; empty = no instruction.
    public mutating func guide(_ text: String) throws -> Data { try msg(.guide, Array(ViGuide.cut(text).utf8)) }

    /// v0.5 (navcontract.tile): tx i16, ty i16, org u8, ver u8, slot u8, part u8, parts u8, then whole records.
    public mutating func tile(tx: Int, ty: Int, org: UInt8, ver: UInt8, slot: Int, _ data: [UInt8]) throws -> [Data] {
        let bodies = Vector.pack(data)
        guard bodies.count <= 255 else { throw ContractError.tooLong(bodies.count) }
        return try bodies.enumerated().map { part, b in
            var p: [UInt8] = []
            p.le16(UInt16(bitPattern: Int16(clamping: tx)))
            p.le16(UInt16(bitPattern: Int16(clamping: ty)))
            p += [org, ver, UInt8(clamping: slot), UInt8(part), UInt8(bodies.count)]
            return try msg(.tile, p + b)
        }
    }

    /// v0.5 (navcontract.pose): org u8, x i32, y i32 (dm, trip frame), heading u16 (1/10 degree from north), speed
    /// u16 (cm/s), age u16 (ms), scale u16 (metres across 200 px), flags u8.
    public mutating func pose(org: UInt8, xDm: Int, yDm: Int, headDdeg: Int, speedCms: Int, ageMs: Int, scaleM: Int,
                              flags: UInt8 = 0) throws -> Data {
        var p: [UInt8] = [org]
        p.le32(UInt32(bitPattern: Int32(clamping: xDm)))
        p.le32(UInt32(bitPattern: Int32(clamping: yDm)))
        p.le16(UInt16(((headDdeg % 3600) + 3600) % 3600))
        p.le16(UInt16(Swift.max(0, Swift.min(65535, speedCms))))
        p.le16(UInt16(Swift.max(0, Swift.min(65535, ageMs))))
        p.le16(UInt16(Swift.max(1, Swift.min(65535, scaleM))))
        p.append(flags)
        return try msg(.pose, p)
    }

    /// v0.5 (navcontract.route): org u8, id u8, part u8, parts u8, n u8, bx i32, by i32, n x (i16, i16) from (bx, by).
    public mutating func route(org: UInt8, id: UInt8, _ points: [(Int, Int)]) throws -> [Data] {
        let pts = Array(points.prefix(Vector.routeMax))
        var chunks = stride(from: 0, to: pts.count, by: Vector.routePerMsg).map {
            Array(pts[$0..<Swift.min($0 + Vector.routePerMsg, pts.count)])
        }
        if chunks.isEmpty { chunks = [[]] }
        let (bx, by) = pts.first ?? (0, 0)
        return try chunks.enumerated().map { part, c in
            var p: [UInt8] = [org, id, UInt8(part), UInt8(chunks.count), UInt8(c.count)]
            p.le32(UInt32(bitPattern: Int32(clamping: bx)))
            p.le32(UInt32(bitPattern: Int32(clamping: by)))
            for (x, y) in c {
                p.le16(UInt16(bitPattern: Int16(clamping: x - bx)))
                p.le16(UInt16(bitPattern: Int16(clamping: y - by)))
            }
            return try msg(.route, p)
        }
    }
}

/// v0.5 TILES_HELD (watch -> phone): 0x82, org u8, slots u8, per slot tx i16, ty i16, ver u8 (0 = empty).
public struct TilesHeld: Equatable, Sendable {
    public var org: UInt8
    public var slots: [Vector.Slot]

    public init(_ data: Data) throws {
        let b = [UInt8](data)
        guard b.count >= 3, b[0] == MsgType.tilesHeld.rawValue, b.count == 3 + 5 * Int(b[2]) else {
            throw ContractError.notAck
        }
        org = b[1]
        slots = (0..<Int(b[2])).map { i in
            let o = 3 + 5 * i
            return Vector.Slot(tx: Int(Int16(bitPattern: UInt16(b[o]) | UInt16(b[o + 1]) << 8)),
                               ty: Int(Int16(bitPattern: UInt16(b[o + 2]) | UInt16(b[o + 3]) << 8)), ver: b[o + 4])
        }
    }
}

/// The watch's answer to every message: what it shows and how its alerts went.
public struct Ack: Equatable, Sendable {
    public var seq: UInt16
    public var stale: Bool
    public var vibrateOn: Bool
    public var played: UInt16
    public var suppressed: UInt16
    public var msgs: UInt16
    public var mapView: Bool
    public var kind: UInt8
    public var dist: UInt32
    public var state: UInt8
    public var mapPoints: UInt8
    public var failed: UInt16

    public init(_ data: Data) throws {
        let b = [UInt8](data)
        guard b.count == 21, b[0] == MsgType.ack.rawValue else { throw ContractError.notAck }
        func u16(_ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
        func u32(_ i: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(b[i + $1]) << (8 * UInt32($1)) } }
        seq = u16(1)
        stale = b[3] != 0
        vibrateOn = b[4] != 0
        played = u16(5)
        suppressed = u16(7)
        msgs = u16(9)
        mapView = b[11] != 0
        kind = b[12]
        dist = u32(13)
        state = b[17]
        mapPoints = b[18]
        failed = u16(19)
    }
}

/// Phone-side rule for wrist alerts: one pre-turn pulse below preM, one turn-now pulse below nowM, per step.
public struct Alerter: Sendable {
    public var preM: Int
    public var nowM: Int
    private var step: Int?
    private var sent: Set<AlertPattern> = []

    public init(preM: Int = 200, nowM: Int = 30) { (self.preM, self.nowM) = (preM, nowM) }

    public mutating func update(step id: Int, dist: Int) -> AlertPattern? {
        if id != step { (step, sent) = (id, []) }
        for (name, limit) in [(AlertPattern.turnNow, nowM), (.preTurn, preM)] where dist <= limit {
            if sent.contains(name) { return nil }
            sent.formUnion([name, .preTurn])
            return name
        }
        return nil
    }
}
