import XCTest
@testable import NavCore
@testable import WatchWire

/// Vector.swift against tools/reference/vector.py (vector-golden.json, make_vector_golden.py).
final class VectorTests: XCTestCase {
    static let golden: [String: Any] = {
        let url = Bundle.module.url(forResource: "vector-golden", withExtension: "json")!
        return try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }()

    func lines(_ a: Any) -> [Vector.Line] {
        (a as! [[Any]]).map { l in
            (cls: l[0] as! Int, pts: (l[1] as! [[Double]]).map { (x: $0[0], y: $0[1]) })
        }
    }

    func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
    func hexD(_ d: Data) -> String { hex([UInt8](d)) }

    func testTiles() {
        let ls = lines(Self.golden["lines"]!)
        for t in Self.golden["tiles"] as! [[String: Any]] {
            let k = t["key"] as! [Int]
            let d = Vector.tileData(ls, k[0], k[1])
            XCTAssertEqual(hex(d), t["hex"] as! String, "tile \(k)")
            XCTAssertEqual(Int(Vector.fnv8(d)), t["ver"] as! Int, "ver \(k)")
            XCTAssertEqual(Vector.pack(d).map { hex($0) }, t["parts"] as! [String], "parts \(k)")
            XCTAssertEqual(hex(Vector.tileData(ls, k[0], k[1], budget: 500)), t["small"] as! String, "small \(k)")
        }
    }

    func testSpecialTiles() {
        let ls = lines(Self.golden["special"]!)
        for t in Self.golden["special_tiles"] as! [[String: Any]] {
            let k = t["key"] as! [Int]
            XCTAssertEqual(hex(Vector.tileData(ls, k[0], k[1])), t["hex"] as! String, "special \(k)")
        }
    }

    func testWanted() {
        for c in Self.golden["wanted"] as! [[String: Any]] {
            let got = Vector.wanted(x: c["x"] as! Double, y: c["y"] as! Double, courseDeg: c["course"] as? Double,
                                    slots: c["slots"] as! Int)
            XCTAssertEqual(got.map { [$0.tx, $0.ty] }, c["want"] as! [[Int]], "\(c)")
        }
    }

    func testMessages() throws {
        let m = Self.golden["msgs"] as! [String: Any]
        var enc = Encoder(start: 7)
        let t0 = (Self.golden["tiles"] as! [[String: Any]])[0]
        let data = [UInt8](Data(hexString: t0["hex"] as! String)!)
        XCTAssertEqual(try enc.tile(tx: -1, ty: 2, org: 3, ver: Vector.fnv8(data), slot: 1, data).map { hexD($0) },
                       m["tile"] as! [String])
        XCTAssertEqual(hexD(try enc.pose(org: 3, xDm: -12345, yDm: 67890, headDdeg: 3605, speedCms: 812, ageMs: 120,
                                        scaleM: 300)), m["pose"] as! String)
        let pts = (0..<60).map { (1000 + $0 * 10, -500 + $0 * 3) }
        XCTAssertEqual(try enc.route(org: 3, id: 9, pts).map { hexD($0) }, m["route"] as! [String])
        XCTAssertEqual(try enc.route(org: 3, id: 10, []).map { hexD($0) }, m["route_clear"] as! [String])
    }

    func testFnvClassesRoute() {
        for (h, v) in Self.golden["fnv8"] as! [String: Int] {
            XCTAssertEqual(Int(Vector.fnv8([UInt8](Data(hexString: h)!))), v, h)
        }
        for (h, c) in Self.golden["classes"] as! [String: Int] { XCTAssertEqual(Vector.classify(h), c, h) }
        let rin = (Self.golden["route_in"] as! [[Double]]).map { (x: $0[0], y: $0[1]) }
        let want = (Self.golden["route_out"] as! [[Int]])
        XCTAssertEqual(Vector.routePoints(rin).map { [$0.0, $0.1] }, want)
    }

    func testTilesHeldAndSession() throws {
        var s = Vector.Session()
        s.world.addWays([(cls: 1, pts: [(lat: 10.772, lon: 106.698), (lat: 10.776, lon: 106.698)]),
                         (cls: 2, pts: [(lat: 10.773, lon: 106.698), (lat: 10.773, lon: 106.699)])],
                        lat: 10.772, lon: 106.698)
        var enc = Encoder()
        var msgs = try s.messages(&enc, x: 10, y: 10, course: 0, speed: 8, scale: 300, t: 0)
        XCTAssertFalse(msgs.contains { $0.first == MsgType.tile.rawValue }) // the watch has not said yet
        XCTAssertTrue(msgs.contains { $0.first == MsgType.pose.rawValue })
        let held = try TilesHeld(Data([0x82, s.world.org, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]))
        XCTAssertEqual(held.slots.count, 2)
        s.held(held)
        msgs = try s.messages(&enc, x: 10, y: 10, course: 0, speed: 8, scale: 300, t: 1)
        let tiles = msgs.filter { $0.first == MsgType.tile.rawValue }
        XCTAssertFalse(tiles.isEmpty)
        XCTAssertEqual(tiles[0][4], 0) // tile (0, 0)
        XCTAssertEqual(tiles[0][10], 0) // slot 0
        // in flight: no other tile until TILES_HELD
        msgs = try s.messages(&enc, x: 10, y: 10, course: 0, speed: 8, scale: 300, t: 2)
        XCTAssertFalse(msgs.contains { $0.first == MsgType.tile.rawValue })
        let decoded = Vector.decode([UInt8](tiles[0].dropFirst(13)), 0, 0)
        XCTAssertFalse(decoded.isEmpty)
        XCTAssertThrowsError(try TilesHeld(Data([0x81, 1, 1])))
    }

    func testChooseRoute() {
        let osm: [Vector.P] = [(0, 0), (0, 100), (100, 100)]
        let near: [Vector.P] = [(2, 0), (3, 101), (100, 103)]
        let other: [Vector.P] = [(0, 0), (0, 50), (-80, 60)]
        let a = Vector.chooseRoute(osm: osm, google: near)
        XCTAssertFalse(a.google)
        XCTAssertEqual(a.route.map { $0.x }, osm.map { $0.x })
        let b = Vector.chooseRoute(osm: osm, google: other)
        XCTAssertTrue(b.google)
        XCTAssertEqual(b.route.map { $0.y }, other.map { $0.y })
        XCTAssertTrue(Vector.chooseRoute(osm: [], google: near).google)
        XCTAssertFalse(Vector.chooseRoute(osm: osm, google: []).google)
    }

    func testAutoScale() {
        XCTAssertEqual([nil, 10, 49, 50, 99, 100, 149, 200, 260].map { Vector.autoScale(dist: $0) },
                       [300, 60, 60, 100, 100, 200, 200, 300, 300])
        XCTAssertEqual([nil, 49, 149, 150, 400].map { Vector.autoScale(dist: $0, speedKmh: 70) }, [500, 60, 200, 500, 500])
        XCTAssertEqual(Vector.autoScale(dist: nil, speedKmh: 60), 300)
    }

    func testSnapPose() {
        let roads: [Vector.Line] = [(1, [(0, -200), (0, 200)]), (1, [(-200, 50), (200, 50)])]
        func eq(_ a: (x: Double, y: Double, course: Double?), _ b: (Double, Double, Double), line: UInt = #line) {
            XCTAssertEqual(a.x, b.0, line: line); XCTAssertEqual(a.y, b.1, line: line); XCTAssertEqual(a.course, b.2, line: line)
        }
        eq(Vector.snapPose(x: 8, y: 0, course: 10, moving: true, lines: roads), (0, 0, 0))
        eq(Vector.snapPose(x: 8, y: 0, course: 175, moving: true, lines: roads), (0, 0, 180))
        eq(Vector.snapPose(x: 3, y: 42, course: 85, moving: true, lines: roads), (3, 50, 90))
        eq(Vector.snapPose(x: 30, y: 0, course: 0, moving: true, lines: roads), (30, 0, 0))
        eq(Vector.snapPose(x: 5, y: 0, course: 123, moving: false, lines: roads), (0, 0, 123))
        eq(Vector.snapPose(x: 4, y: 0, course: 0, moving: true, lines: roads, route: [(12, -100), (12, 100)]), (12, 0, 0))
    }

    func testRouteAgreesWithTheChip() {
        let osm: [Vector.P] = [(0, 0), (0, 200)]
        let google: [Vector.P] = [(0, 0), (0, 40), (150, 45)]
        XCTAssertEqual(Vector.firstTurn(google), 1)
        XCTAssertEqual(Vector.firstTurn([(0, 0), (0, 40), (-150, 45)]), -1)
        XCTAssertEqual(Vector.firstTurn(osm), 0)
        XCTAssertTrue(Vector.chooseRoute(osm: osm, google: google, turn: 1).google)
        let r = Vector.chooseRoute(osm: google, google: osm, turn: 1)
        XCTAssertFalse(r.google)
        XCTAssertEqual(r.route.count, 3)
        XCTAssertEqual(Vector.turnSide(banner: .straight, then: .right), 1)
        XCTAssertEqual(Vector.turnSide(banner: .left, then: .right), -1)
        XCTAssertEqual(Vector.turnSide(banner: .straight, then: nil), 0)
    }

    func testCleanTraced() {
        typealias LL = (lat: Double, lon: Double)
        let lat0 = 21.03, lon0 = 105.85
        let m: Double = 1 / 111195.0
        let k: Double = m / cos(lat0 * Double.pi / 180)
        var zig: [LL] = []
        for i in 0...10 {
            let wob: Double = i % 2 == 1 ? 2 : -2
            zig.append((lat: lat0 + wob * m, lon: lon0 + 10 * Double(i) * k))
        }
        let stub: [LL] = [(lat: lat0, lon: lon0), (lat: lat0 + 20 * m, lon: lon0)]
        let bend: [LL] = [(lat: lat0, lon: lon0), (lat: lat0 + 50 * m, lon: lon0), (lat: lat0 + 50 * m, lon: lon0 + 50 * k)]
        let out: [[LL]] = Vector.cleanTraced([zig, stub, bend])
        XCTAssertEqual(out.count, 2)
        let lats0: [Double] = out[0].map { $0.lat }
        let lons0: [Double] = out[0].map { $0.lon }
        let lats1: [Double] = out[1].map { $0.lat }
        XCTAssertEqual(lats0, [zig[0].lat, zig[10].lat])
        XCTAssertEqual(lons0, [zig[0].lon, zig[10].lon])
        XCTAssertEqual(lats1, bend.map { $0.lat })
    }
}
