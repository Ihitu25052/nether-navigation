import XCTest
@testable import NavCore

final class YScreenTests: XCTestCase {
    /// Same picture as test_yscreen.synthetic: 390x844, blue banner + white up arrow, red marker in a white ring,
    /// lilac dashes up, bending right by dx at the top.
    static func synthetic(_ dx: Int) -> RGBAImage {
        let W = 390, H = 844
        var img = RGBAImage(width: W, height: H, fill: (43, 80, 77))
        for y in 48..<110 { for x in 12..<150 { img.set(x, y, (23, 103, 255)) } }
        for y in 60..<100 { for x in 30..<36 { img.set(x, y, (255, 255, 255)) } }
        for i in 0..<10 { for x in (33 - i)..<(36 + i) { img.set(x, 60 + i, (255, 255, 255)) } }
        let cx = 195, cy = 600
        for y in 0..<H {
            for x in 0..<W {
                let d = hypot(Double(x - cx), Double(y - cy))
                if d <= 9 { img.set(x, y, (255, 68, 53)) } else if d <= 13 { img.set(x, y, (255, 255, 255)) }
            }
        }
        for y in 200..<585 where (y / 8) % 3 != 2 { for x in (cx - 3)..<(cx + 4) { img.set(x, y, (166, 166, 248)) } }
        for x in cx..<(cx + dx) where (x / 8) % 3 != 2 { for y in 197..<204 { img.set(x, y, (166, 166, 248)) } }
        return img
    }

    func testSynthetic() {
        let s = YScreen.read(Self.synthetic(80))
        XCTAssertEqual(s.banner, PixelBox(x0: 12, y0: 48, x1: 149, y1: 109))
        XCTAssertEqual(s.arrow, .straight)
        XCTAssertEqual(s.puck?.x ?? 0, 195, accuracy: 2)
        XCTAssertEqual(s.puck?.y ?? 0, 600, accuracy: 2)
        XCTAssertGreaterThanOrEqual(s.route.count, 5)
        XCTAssertLessThan(s.route.first?.y ?? 999, 600)
        XCTAssertGreaterThan(s.route.last?.x ?? 0, 230)
        // a Google frame is not taken for Yandex
        XCTAssertNil(YScreen.findBanner(RGBAImage(width: 390, height: 844, fill: (0, 90, 100))))
    }

    func testUnits() {
        XCTAssertEqual(YScreen.latinUnits("230 м"), "230 m")
        XCTAssertEqual(YScreen.latinUnits("1,2 км"), "1,2 km")
        XCTAssertEqual(YScreen.latinUnits("Ещё 1 ч 5 мин • 12 км"), "Ещё 1 h 5 min • 12 km")
        XCTAssertEqual(YScreen.latinUnits("улица Мира 5"), "улица Мира 5")
        let f = ScreenText.footer([YScreen.latinUnits("Ещё 5 мин • 420 м")])
        XCTAssertEqual(f.etaMin, 5)
        XCTAssertEqual(f.remain, 420)
        XCTAssertEqual(ScreenText.banner([YScreen.latinUnits("230 м")]).dist, 230)
    }
}
