import XCTest
@testable import NavCore

/// RoadNames, Junction.find(onStreet:) and Vector.fuseRoute against tools/reference (fuse-golden.json,
/// make_fuse_golden.py).
final class FuseTests: XCTestCase {
    typealias P = (x: Double, y: Double)

    static let golden: [String: Any] = {
        let url = Bundle.module.url(forResource: "fuse-golden", withExtension: "json")!
        return try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }()

    static func pts(_ a: Any) -> [P] {
        (a as! [[Double]]).map { (x: $0[0], y: $0[1]) }
    }

    func testNames() {
        for row in Self.golden["pairs"] as! [[Any]] {
            let a = row[0] as! String, b = row[1] as! String, want = row[2] as! Bool
            XCTAssertEqual(RoadNames.same(a, b), want, "\(a) | \(b)")
        }
        for (name, words) in Self.golden["core"] as! [String: [String]] {
            XCTAssertEqual(RoadNames.core(name).sorted(), words, name)
        }
    }

    func testCrossingByName() {
        let j = Self.golden["junction"] as! [String: Any]
        let lines: [[Junction.P]] = (j["lines"] as! [[[Double]]]).map { ln in ln.map { (x: $0[0], y: $0[1]) } }
        var named: [(names: [String], line: [RoadNames.P])] = []
        for row in j["named"] as! [[Any]] {
            named.append((names: row[0] as! [String], line: Self.pts(row[1])))
        }
        let g = Junction.Graph(lines)
        for c in j["cases"] as! [[String: Any]] {
            let road = c["road"] as! String
            let kind: ManeuverKind = (c["kind"] as! String) == "left" ? .left : .right
            let found = Junction.find(g, rider: (0, 0), courseDeg: 0, kind: kind, distM: Double(c["dist"] as! Int),
                                      onStreet: RoadNames.onStreet(road, named))
            if let node = c["node"] as? [Double] {
                XCTAssertEqual(found?.node.x ?? .nan, node[0], accuracy: 1e-9, road)
                XCTAssertEqual(found?.node.y ?? .nan, node[1], accuracy: 1e-9, road)
                XCTAssertEqual(found?.exit, c["exit"] as? Int, road)
            } else {
                XCTAssertNil(found, road)
            }
        }
    }

    func testFuse() {
        let f = Self.golden["fuse"] as! [String: Any]
        let roads = (f["roads"] as! [Any]).map { Self.pts($0) }
        for c in f["cases"] as! [[String: Any]] {
            let got = Vector.fuseRoute(google: Self.pts(c["google"]!), roads: roads)
            let want = Self.pts(c["out"]!)
            XCTAssertEqual(got.line.count, want.count)
            for (p, q) in zip(got.line, want) {
                XCTAssertEqual(p.x, q.x, accuracy: 2e-3)
                XCTAssertEqual(p.y, q.y, accuracy: 2e-3)
            }
            XCTAssertEqual(got.share, c["share"] as! Double, accuracy: 1e-6)
        }
    }

    func testScale() {
        let c = Self.golden["scale"] as! [String: Any]
        let px = Self.pts(c["px"]!)
        let roads = (c["roads"] as! [Any]).map { Self.pts($0) }
        XCTAssertEqual(Vector.scaleSteps, c["steps"] as! [Double])
        let k = Vector.fitScale(lineAt: { k in px.map { (x: $0.x * k, y: $0.y * k) } }, roads: roads)
        XCTAssertEqual(k, c["k"] as? Double)
        XCTAssertNil(Vector.fitScale(lineAt: { k in [(x: 0, y: 0), (x: 0, y: 30 * k)] }, roads: roads))
        XCTAssertNil(c["short_k"] as? Double)
    }
}
