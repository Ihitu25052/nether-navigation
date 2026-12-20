import Foundation
import XCTest
@testable import NavCore
@testable import WatchWire

/// golden.json is written by tools/reference/make_golden.py: the Swift port must give the Python reference's bytes.
final class GoldenTests: XCTestCase {
    static let golden: [String: Any] = {
        let url = Bundle.module.url(forResource: "golden", withExtension: "json")!
        return try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }()

    func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

    func testContractVectors() throws {
        let c = Self.golden["contract"] as! [String: Any]
        var e = Encoder(start: 0x1234)
        var got: [(String, Data)] = [
            ("maneuver", try e.maneuver(.left, dist: 250, road: "Nguyễn Huệ", exit: 0, stepTotal: 400, newStep: true)),
            ("maneuver_long_road", try e.maneuver(.roundabout, dist: 1500, road: "Đường Cách Mạng Tháng Tám Quận 3",
                                                  exit: 2)),
            ("alert", try e.alert(.turnNow)),
            ("status", try e.status(.enroute, etaMin: 7, remain: 3200, source: .appleMapKit)),
            ("settings", try e.settings(vibrate: false, units: 0, preM: 200, nowM: 30)),
            ("query", try e.query()),
        ]
        let pts = (c["map_points"] as! [[Int]]).map { ($0[0], $0[1]) }
        for (i, m) in try e.mapSegments(pts, scale: 300).enumerated() { got.append(("map_\(i)", m)) }
        let lines = (c["road_lines"] as! [[[Int]]]).map { $0.map { ($0[0], $0[1]) } }
        for (i, m) in try e.roads(lines, scale: 300).enumerated() { got.append(("roads_\(i)", m)) }
        got.append(("roads_clear", try e.roads([], scale: 300)[0]))
        got.append(("motion", try e.motion(turnDdeg: -1234, zoom16: 24, centred: true, speedCms: 1150, ageMs: 420,
                                           ppm256: 98)))
        got.append(("junction", try e.junction(id: 7, dist: 180, angles: [-92, 0, 88, 145], exit: 2)))
        got.append(("junction_clear", try e.junction(id: 0, dist: 0, angles: [], exit: 0)))
        let want = (c["vectors"] as! [[String]]).map { ($0[0], $0[1]) }
        XCTAssertEqual(got.map(\.0), want.map(\.0))
        for (g, w) in zip(got, want) { XCTAssertEqual(hex(g.1), w.1, g.0) }

        let ack = c["ack"] as! [String: Any]
        let a = try Ack(Data(hexString: ack["hex"] as! String)!)
        let f = (ack["fields"] as! [Any]).map { ($0 as? Bool).map { $0 ? 1 : 0 } ?? ($0 as! Int) }
        XCTAssertEqual([Int(a.seq), a.stale ? 1 : 0, a.vibrateOn ? 1 : 0, Int(a.played), Int(a.suppressed),
                        Int(a.msgs), a.mapView ? 1 : 0, Int(a.kind), Int(a.dist), Int(a.state), Int(a.mapPoints),
                        Int(a.failed)], f)
        for pair in c["ascii"] as! [[String]] {
            XCTAssertEqual(String(decoding: Contract.asciiRoad(pair[0]), as: UTF8.self), pair[1], pair[0])
        }
    }

    func testTextHints() {
        let rows = (Self.golden["text"] as! [String: Any])["rt"] as! [[Any]]
        for r in rows {
            let s = r[0] as! String, kind = r[1] as! [Any], road = r[2] as! String
            let (k, n) = textKind(s)
            XCTAssertEqual(k?.rawValue, kind[0] as? String, s)
            XCTAssertEqual(n, kind[1] as! Int, s)
            XCTAssertEqual(roadFrom(s), road, s)
        }
    }

    func testClassify() {
        let cases: [(Double, ManeuverKind)] = [(0, .straight), (15, .straight), (30, .keepRight), (-30, .keepLeft),
                                               (90, .right), (-90, .left), (150, .sharpRight), (-150, .sharpLeft),
                                               (178, .uturn), (-179, .uturn)]
        for (a, k) in cases { XCTAssertEqual(classify(a), k, "\(a)") }
        XCTAssertEqual(turnAngle(350, 80), 90)
        XCTAssertEqual(turnAngle(10, 280), -90)
    }

    /// Same route, same fixes: same messages as Python. Distances may differ by 1 m where a float lands on .5.
    func testTrips() throws {
        for t in Self.golden["trips"] as! [[String: Any]] {
            let name = t["name"] as! String
            let json = try JSONSerialization.data(withJSONObject: t["route"]!)
            let route = try routeFromMapKitJSON(json)
            let (_, line, mans) = try build(route)
            XCTAssertEqual(line.length, t["length"] as! Double, accuracy: 1e-6, name)
            let wantMans = t["maneuvers"] as! [[Any]]
            XCTAssertEqual(mans.map(\.kind.rawValue), wantMans.map { $0[1] as! String }, name)
            XCTAssertEqual(mans.map(\.road), wantMans.map { $0[2] as! String }, name)
            var g = try Guidance(route: route)
            var exact = 0, close = 0
            for (i, st) in (t["steps"] as! [[String: Any]]).enumerated() {
                let f = st["fix"] as! [Double]
                let got = try g.update(Fix(lat: f[0], lon: f[1], accuracy: f[2], speed: f[3]))
                let want = (st["msgs"] as! [String]).map { Data(hexString: $0)! }
                XCTAssertEqual(got.count, want.count, "\(name) fix \(i)")
                for (a, b) in zip(got, want) {
                    if a == b { exact += 1; continue }
                    close += 1
                    XCTAssertTrue(nearlyEqual(a, b), "\(name) fix \(i): \(hex(a)) vs \(hex(b))")
                }
                XCTAssertEqual(g.needsReroute, st["needs_reroute"] as! Bool, "\(name) fix \(i)")
            }
            XCTAssertLessThan(close, max(3, exact / 50), "\(name): too many inexact messages")
        }
    }

    /// Same type and length, and every differing byte belongs to a number off by one.
    func nearlyEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count, a.first == b.first, a.prefix(4) == b.prefix(4) else { return false }
        let x = [UInt8](a), y = [UInt8](b)
        func i16(_ v: [UInt8], _ i: Int) -> Int { Int(Int16(bitPattern: UInt16(v[i]) | UInt16(v[i + 1]) << 8)) }
        func u32(_ v: [UInt8], _ i: Int) -> Int { (0..<4).reduce(0) { $0 | Int(v[i + $1]) << (8 * $1) } }
        switch MsgType(rawValue: x[0]) {
        case .maneuver?:
            return abs(u32(x, 6) - u32(y, 6)) <= 1 && x[14...] == y[14...] && x[4...5] == y[4...5]
        case .mapSeg?:
            guard x[4..<8] == y[4..<8] else { return false }
            return stride(from: 8, to: x.count, by: 2).allSatisfy { abs(i16(x, $0) - i16(y, $0)) <= 1 }
        case .status?:
            return x[4] == y[4] && x[11] == y[11] && abs(i16(x, 5) - i16(y, 5)) <= 1 && abs(u32(x, 7) - u32(y, 7)) <= 1
        default:
            return false
        }
    }

    func testFrameRoundTrip() {
        let key = channelKey(secretHex: "00112233445566778899aabbccddeeff")!
        let msg = Data([1, 2, 3, 4])
        XCTAssertEqual(WatchWire.open(key, seal(key, msg)), msg)
        let f = frame(c2: 0x90A5, payload: Data([0xFF]) + msg, key: key)
        var p = FrameParser()
        let got = p.feed(f.prefix(5)) + p.feed(f.dropFirst(5))
        XCTAssertEqual(got.count, 1)
        XCTAssertEqual(got.first?.c2, 0x90A5)
        XCTAssertEqual(got.first.flatMap { WatchWire.open(key, $0.body) }, Data([0xFF]) + msg)
    }
}

/// The Google-screen trip of tools/reference/screen_guidance.py: same reports, same bytes.
final class ScreenGoldenTests: XCTestCase {
    func testScreenTrip() throws {
        let rows = GoldenTests.golden["screen"] as! [[String: Any]]
        var g = ScreenGuidance()
        for (i, row) in rows.enumerated() {
            var r = ScreenReading()
            r.banner = PixelBox(x0: 0, y0: 0, x1: 389, y1: 90)
            r.arrow = (row["arrow"] as? String).flatMap(ManeuverKind.init(rawValue:))
            let p = row["puck"] as! [Double]
            r.puck = (p[0], p[1])
            r.route = (row["route"] as! [[Int]]).map { ($0[0], $0[1]) }
            r.roads = (row["roads"] as! [[[Int]]]).map { $0.map { ($0[0], $0[1]) } }
            let rep = ScreenReport(t: 0, width: 390, height: 844, reading: r,
                                   bannerLines: row["banner_lines"] as! [String],
                                   footerLines: row["footer_lines"] as! [String])
            let got = try g.update(rep).map { $0.map { String(format: "%02x", $0) }.joined() }
            XCTAssertEqual(got, row["msgs"] as! [String], "frame \(i)")
        }
    }
}
