import XCTest
@testable import NavCore

/// raster.py vs Raster.swift on the synthetic Google frames of gscreen-golden.json (make_gscreen_golden.py).
final class RasterTests: XCTestCase {
    func testShrunkScreenLikePython() throws {
        let url = Bundle.module.url(forResource: "gscreen-golden", withExtension: "json")!
        let arr = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [[String: Any]]
        for c in arr {
            let z = Data(base64Encoded: c["zlib"] as! String)!
            let raw = try (z.subdata(in: 2..<(z.count - 4)) as NSData).decompressed(using: .zlib) as Data
            let img = RGBAImage(width: c["w"] as! Int, height: c["h"] as! Int, pixels: [UInt8](raw))
            let py = c["py"] as! [String: Any]
            let s = GScreen.read(img)
            let name = c["name"] as! String
            XCTAssertEqual(Raster.frame(img, reading: s), [UInt8](Data(base64Encoded: py["raster"] as! String)!), name)
            XCTAssertEqual(Raster.frame(img, reading: s, zoom: 1.3),
                           [UInt8](Data(base64Encoded: py["raster_zoom"] as! String)!), name)
            XCTAssertEqual(Raster.frame(img, reading: s, centre: true),
                           [UInt8](Data(base64Encoded: py["raster_centred"] as! String)!), name)
            XCTAssertFalse(Raster.centred(puckY: s.puck!.y, height: img.height), name) // heading-up: marker low
        }
        XCTAssertTrue(Raster.centred(puckY: 1080, height: 2000)) // IMG_5730, north-up
    }

    func testScreenMessages() throws {
        var e = Encoder()
        let data = [UInt8](repeating: 0x7f, count: 250)
        let m = try e.screen(frame: 9, data)
        XCTAssertEqual(m.count, 3)
        XCTAssertEqual(m[0][0], MsgType.screen.rawValue)
        XCTAssertEqual([UInt8](m[0][4..<8]), [9, 0, 3, 120])
        XCTAssertEqual([UInt8](m[2][4..<8]), [9, 2, 3, 10])
        XCTAssertTrue(m.allSatisfy { $0.count <= 128 })
    }
}
