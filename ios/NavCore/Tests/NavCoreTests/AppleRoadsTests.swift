import XCTest
@testable import NavCore

/// apple.py vs AppleRoads.swift on a synthetic dark Apple picture (tools/reference/make_apple_golden.py).
final class AppleRoadsTests: XCTestCase {
    func testReadsRoadsLikePython() throws {
        let url = Bundle.module.url(forResource: "apple-golden", withExtension: "json")!
        let d = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let z = Data(base64Encoded: d["zlib"] as! String)!
        let raw = try (z.subdata(in: 2..<(z.count - 4)) as NSData).decompressed(using: .zlib) as Data
        let img = RGBAImage(width: d["w"] as! Int, height: d["h"] as! Int, pixels: [UInt8](raw))
        let lines = AppleRoads.linesPx(img).map { $0.map { [$0.x, $0.y] } }
        XCTAssertEqual(lines, d["lines"] as! [[[Int]]])
        let lat0 = d["lat0"] as! Double, lon0 = d["lon0"] as! Double
        let ways = AppleRoads.ways(img, lat0: lat0, lon0: lon0)
        let want = d["ways"] as! [[[Double]]]
        XCTAssertEqual(ways.count, want.count)
        for (w, v) in zip(ways, want) {
            for (p, q) in zip(w, v) {
                XCTAssertEqual(p.lat, q[0], accuracy: 1e-9)
                XCTAssertEqual(p.lon, q[1], accuracy: 1e-9)
            }
        }
        let tiles = AppleRoads.tileCentres(lat: lat0, lon: lon0)
        for (p, q) in zip(tiles, d["tiles"] as! [[Double]]) {
            XCTAssertEqual(p.lat, q[0], accuracy: 1e-9)
            XCTAssertEqual(p.lon, q[1], accuracy: 1e-9)
        }
    }
}
