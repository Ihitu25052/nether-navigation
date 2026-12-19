import XCTest
@testable import NavCore

/// blend.py vs Blend.swift (tools/reference/make_blend_golden.py): world map from a synthetic Apple picture and OSM
/// lines, then the watch picture through a fixed fit. Floating point may move a cell on an edge: at most 0.5 %.
final class BlendTests: XCTestCase {
    func unzip(_ s: String) throws -> [UInt8] {
        let z = Data(base64Encoded: s)!
        return [UInt8](try (z.subdata(in: 2..<(z.count - 4)) as NSData).decompressed(using: .zlib) as Data)
    }

    func differ(_ a: [UInt8], _ b: [UInt8]) -> Int { zip(a, b).filter { $0 != $1 }.count + abs(a.count - b.count) }

    func testComposeLikePython() throws {
        let url = Bundle.module.url(forResource: "blend-golden", withExtension: "json")!
        let d = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let tile = RGBAImage(width: d["tile_w"] as! Int, height: d["tile_h"] as! Int, pixels: try unzip(d["tile"] as! String))
        let at = d["tile_at"] as! [Double]
        let w = Blend.WorldMap(lat0: d["lat0"] as! Double, lon0: d["lon0"] as! Double, size: d["size"] as! Int,
                               res: d["res"] as! Double)
        w.addApple(tile, lat: at[0], lon: at[1])
        w.addWays((d["ways"] as! [[[Double]]]).map { $0.map { (lat: $0[0], lon: $0[1]) } })
        let want = try unzip(d["world"] as! String)
        XCTAssertLessThanOrEqual(differ(w.c, want), want.count / 200)
        let s = d["sim"] as! [Double], a = d["anchor"] as! [Double]
        let out = Blend.compose(google: [UInt8](Data(base64Encoded: d["google"] as! String)!), world: w,
                                sim: Osm.Sim(s: s[0], theta: s[1], tx: s[2], ty: s[3]), anchor: (a[0], a[1]),
                                metresPerPx: d["mpp"] as! Double)
        let pyOut = Blend.decode([UInt8](Data(base64Encoded: d["out"] as! String)!))
        XCTAssertNotNil(out)
        let mine = Blend.decode(out ?? [])
        XCTAssertEqual(mine.count, pyOut.count)
        XCTAssertLessThanOrEqual(differ(mine, pyOut), pyOut.count / 200)
        XCTAssertGreaterThan(mine.filter { $0 == 2 }.count, 300) // roads made it through
    }
}
