import XCTest
@testable import NavCore

/// Mvt.swift against tools/reference/mvt.py (mvt-golden.json, make_mvt_golden.py).
final class MvtTests: XCTestCase {
    static let golden: [String: Any] = {
        let url = Bundle.module.url(forResource: "mvt-golden", withExtension: "json")!
        return try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }()

    func bytes(_ hex: String) -> Data {
        var out: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            out.append(UInt8(hex[i..<j], radix: 16)!)
            i = j
        }
        return Data(out)
    }

    func testNames() throws {
        let g = Self.golden
        let names = try Mvt.decodeNames(bytes(g["tile"] as! String), z: g["z"] as! Int, x: g["x"] as! Int,
                                        y: g["y"] as! Int)
        let want = g["names"] as! [[Any]]
        XCTAssertEqual(names.count, want.count)
        for (r, w) in zip(names, want) {
            XCTAssertEqual(r.names, w[0] as! [String])
            let pts = w[1] as! [[Double]]
            XCTAssertEqual(r.pts.count, pts.count)
            for (p, q) in zip(r.pts, pts) {
                XCTAssertEqual(p.lat, q[0], accuracy: 1e-8)
                XCTAssertEqual(p.lon, q[1], accuracy: 1e-8)
            }
        }
    }

    func testGzip() throws {
        let g = Self.golden
        XCTAssertEqual(try Mvt.gunzip(bytes(g["tile_gz"] as! String)), bytes(g["tile"] as! String))
    }

    func testRoads() throws {
        let g = Self.golden
        let roads = try Mvt.decodeRoads(bytes(g["tile"] as! String), z: g["z"] as! Int, x: g["x"] as! Int,
                                        y: g["y"] as! Int)
        let want = g["roads"] as! [[Any]]
        XCTAssertEqual(roads.count, want.count)
        for (r, w) in zip(roads, want) {
            XCTAssertEqual(r.cls, w[0] as! Int)
            let pts = w[1] as! [[Double]]
            XCTAssertEqual(r.pts.count, pts.count)
            for (p, q) in zip(r.pts, pts) {
                XCTAssertEqual(p.lat, q[0], accuracy: 1e-8)
                XCTAssertEqual(p.lon, q[1], accuracy: 1e-8)
            }
        }
    }

    func testAround() {
        let want = (Self.golden["around"] as! [[Int]])
        let got = Mvt.tilesAround(lat: 21.0285, lon: 105.8542)
        XCTAssertEqual(got.map { [$0.x, $0.y] }, want)
        let xy = Self.golden["xy"] as! [Double]
        let c = Mvt.tileXY(lat: 21.0285, lon: 105.8542)
        XCTAssertEqual(c.x, xy[0], accuracy: 1e-9)
        XCTAssertEqual(c.y, xy[1], accuracy: 1e-9)
        XCTAssertEqual(Mvt.tileURL("https://t/p/v1/{z}/{x}/{y}.pbf", z: 14, x: 1, y: 2), "https://t/p/v1/14/1/2.pbf")
        XCTAssertEqual(Mvt.template(fromTileJson: Data(#"{"tiles":["https://a/{z}/{x}/{y}.pbf"]}"#.utf8)),
                       "https://a/{z}/{x}/{y}.pbf")
    }

    func testBadData() {
        XCTAssertThrowsError(try Mvt.decodeRoads(Data([0x1a, 0xff]), z: 14, x: 0, y: 0))
    }
}
