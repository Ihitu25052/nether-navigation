import XCTest
@testable import NavCore

/// Junction.swift against tools/reference/junction.py (junction-golden.json, make_junction_golden.py).
final class JunctionTests: XCTestCase {
    static let golden: [String: Any] = {
        let url = Bundle.module.url(forResource: "junction-golden", withExtension: "json")!
        return try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }()

    func pts(_ a: Any) -> [Junction.P] { (a as! [[Double]]).map { ($0[0], $0[1]) } }

    func testGoldenCrossings() {
        let lines = (Self.golden["lines"] as! [Any]).map(pts)
        let g = Junction.Graph(lines)
        let cases = Self.golden["cases"] as! [[String: Any]]
        XCTAssertEqual(cases.count, 8)
        for c in cases {
            let r = c["rider"] as! [Double]
            let kind = ManeuverKind(rawValue: c["kind"] as! String)!
            let got = Junction.find(g, rider: (r[0], r[1]), courseDeg: c["course"] as! Double, kind: kind,
                                    distM: Double(c["dist"] as! Int))
            let name = "\(kind) \(c["dist"]!)"
            guard let want = c["want"] as? [String: Any] else { XCTAssertNil(got, name); continue }
            guard let got else { XCTFail(name); continue }
            let node = want["node"] as! [Double]
            XCTAssertEqual(got.node.x, node[0], accuracy: 1e-9, name)
            XCTAssertEqual(got.node.y, node[1], accuracy: 1e-9, name)
            XCTAssertEqual(got.dist, want["dist"] as! Double, accuracy: 1e-6, name)
            XCTAssertEqual(got.angles, want["angles"] as! [Int], name)
            XCTAssertEqual(got.exit, want["exit"] as! Int, name)
            let path = pts(want["path"]!), exitLine = pts(want["exit_line"]!)
            XCTAssertEqual(got.path.count, path.count, name)
            XCTAssertEqual(got.exitLine.count, exitLine.count, name)
            for (a, b) in zip(got.path + got.exitLine, path + exitLine) {
                XCTAssertEqual(a.x, b.x, accuracy: 1e-6, name)
                XCTAssertEqual(a.y, b.y, accuracy: 1e-6, name)
            }
        }
    }

    func testAngles() {
        XCTAssertEqual(Junction.cwAngle((0, 1), (1, 0)), 90, accuracy: 1e-9)
        XCTAssertEqual(Junction.cwAngle((0, 1), (-1, 0)), -90, accuracy: 1e-9)
    }
}
