import Foundation
import XCTest
@testable import NavCore

/// Synthetic frames from tools/reference/make_gscreen_golden.py: the Swift reader must agree with the Python one.
final class GScreenTests: XCTestCase {
    struct Case {
        let name: String
        let image: RGBAImage
        let want: (arrow: String, then: String?)
        let puck: (Double, Double)
        let route: [[Int]]
        let roads: [[[Int]]]
    }

    static func cases() throws -> [Case] {
        let url = Bundle.module.url(forResource: "gscreen-golden", withExtension: "json")!
        let arr = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [[String: Any]]
        return try arr.map { c in
            let z = Data(base64Encoded: c["zlib"] as! String)!
            // zlib stream: 2-byte header and 4-byte checksum around raw deflate
            let raw = try (z.subdata(in: 2..<(z.count - 4)) as NSData).decompressed(using: .zlib) as Data
            let w = c["w"] as! Int, h = c["h"] as! Int
            XCTAssertEqual(raw.count, w * h * 4)
            let want = c["want"] as! [String: Any], py = c["py"] as! [String: Any]
            let puck = py["puck"] as! [Double]
            return Case(name: c["name"] as! String, image: RGBAImage(width: w, height: h, pixels: [UInt8](raw)),
                        want: (want["arrow"] as! String, want["then"] as? String), puck: (puck[0], puck[1]),
                        route: py["route"] as! [[Int]], roads: py["roads"] as! [[[Int]]])
        }
    }

    func testSyntheticFrames() throws {
        for c in try Self.cases() {
            let s = GScreen.read(c.image)
            XCTAssertNotNil(s.banner, c.name)
            XCTAssertEqual(s.arrow?.rawValue, c.want.arrow, c.name)
            XCTAssertEqual(s.thenArrow?.rawValue, c.want.then, c.name)
            let p = try XCTUnwrap(s.puck, c.name)
            XCTAssertEqual(p.x, c.puck.0, accuracy: 3, c.name)
            XCTAssertEqual(p.y, c.puck.1, accuracy: 3, c.name)
            XCTAssertEqual(Double(s.route.count), Double(c.route.count), accuracy: 3, c.name)
            let last = try XCTUnwrap(s.route.last), pyLast = try XCTUnwrap(c.route.last)
            XCTAssertLessThan(hypot(Double(last.x - pyLast[0]), Double(last.y - pyLast[1])), 25, c.name)
            let m = GScreen.mapMetres(s, width: c.image.width)
            XCTAssertGreaterThan(m.last!.1, 50, c.name) // ahead of the rider
            // Google north-up: turned by the course instead (east course: what was right of the rider is ahead)
            let flat = GScreen.mapMetres(s, width: c.image.width, align: false)
            let east = GScreen.mapMetres(s, width: c.image.width, angle: .pi / 2)
            XCTAssertEqual(flat.count, east.count, c.name)
            for (f, t) in zip(flat, east) where f != (0, 0) {
                XCTAssertEqual(t.0, -f.1, c.name)
                XCTAssertEqual(t.1, f.0, c.name)
            }
            // other roads: the same pixel lines as the Python reader
            XCTAssertEqual(s.roads.map { $0.map { [$0.x, $0.y] } }, c.roads, c.name)
        }
    }

    func testBannerText() {
        XCTAssertEqual(ScreenText.banner(["về phía ул. Кольская"]),
                       BannerText(dist: nil, road: "ул. Кольская", instruction: "về phía ул. Кольская"))
        XCTAssertEqual(ScreenText.banner(["200 m", "Rẽ phải vào Nguyễn Huệ"]).road, "Nguyễn Huệ")
        XCTAssertEqual(ScreenText.banner(["200 m", "Rẽ phải vào Nguyễn Huệ"]).dist, 200)
        XCTAssertEqual(ScreenText.banner(["200m", "Đi thẳng"]), BannerText(dist: 200, road: "", instruction: "Đi thẳng"))
        XCTAssertEqual(ScreenText.banner(["800m", "Liên Hà"]), BannerText(dist: 800, road: "Liên Hà", instruction: "Liên Hà"))
        XCTAssertEqual(ScreenText.banner(["1,2 km", "Điện Biên Phủ"]).dist, 1200)
        XCTAssertEqual(ScreenText.banner(["Liên Hà", "800", "m"]).dist, 800)
        XCTAssertEqual(ScreenText.banner(["800m Liên Hà"]), BannerText(dist: 800, road: "Liên Hà", instruction: "Liên Hà"))
        XCTAssertEqual(ScreenText.banner(["1,2", "Điện Biên Phủ"]).dist, 1200)
    }

    func testFooterText() {
        XCTAssertEqual(ScreenText.footer(["5 phút", "1,6 km · 14:22"]),
                       FooterText(etaMin: 5, remain: 1600, arriveClock: "14:22"))
        XCTAssertEqual(ScreenText.footer(["1 giờ 5 phút", "42 km · 15:30"]).etaMin, 65)
        XCTAssertEqual(ScreenText.footer(["1 giờ 3", "27 km · 19:25"]),
                       FooterText(etaMin: 63, remain: 27000, arriveClock: "19:25"))
        XCTAssertEqual(ScreenText.footer(["47 phút", "30 km · 21:44"]).remain, 30000)
    }
}

final class ScreenGuidanceTests: XCTestCase {
    func report(_ arrow: String, _ lines: [String], remain: String = "29 km · 21:44") -> ScreenReport {
        var r = ScreenReading()
        r.banner = PixelBox(x0: 8, y0: 44, x1: 380, y1: 140)
        r.arrow = ManeuverKind(rawValue: arrow)
        r.puck = (195, 650)
        r.route = [(195, 640), (195, 560), (195, 480), (260, 470), (330, 460)]
        return ScreenReport(t: 0, width: 390, height: 844, reading: r, bannerLines: lines,
                            footerLines: ["45 phút", remain])
    }

    func types(_ msgs: [Data]) -> [UInt8] { msgs.map { $0[0] } }

    func testTurnSequence() throws {
        var g = ScreenGuidance()
        var alerts: [UInt8] = []
        var all: [[Data]] = []
        for (a, l) in [("right", ["800m", "Liên Hà"]), ("right", ["180m", "Liên Hà"]), ("right", ["25m", "Liên Hà"]),
                       ("right", ["Liên Hà"]), ("straight", ["1,2 km", "Đi thẳng"])] {
            let m = try g.update(report(a, l))
            all.append(m)
            alerts += m.filter { $0[0] == MsgType.alert.rawValue }.map { $0[4] }
        }
        XCTAssertEqual(alerts, [AlertPattern.preTurn.code, AlertPattern.turnNow.code])
        // every frame: a manoeuvre and a mini map (roads every 2nd map); status on the first
        XCTAssertEqual(types(all[0]), [0x01, 0x02, 0x07, 0x04]) // + roads on the first map
        // turning: no distance on the banner, keeps the step, shows 0 m
        let turning = all[3][0]
        XCTAssertEqual(turning[3], 0) // not a new step
        XCTAssertEqual(turning.subdata(in: 6..<10), Data([0, 0, 0, 0]))
        // next instruction is a new step
        XCTAssertEqual(all[4][0][3], 1)
        XCTAssertEqual(g.kind, .straight)
        XCTAssertEqual(g.dist, 1200)
    }

    func testArrivalAndNoBanner() throws {
        var g = ScreenGuidance()
        _ = try g.update(report("right", ["100m", "Liên Hà"]))
        let m = try g.update(report("right", ["20m", "Liên Hà"], remain: "20 m · 21:44"))
        XCTAssertEqual(g.state, .arrived)
        XCTAssertTrue(m.contains { $0[0] == MsgType.alert.rawValue && $0[4] == AlertPattern.arrive.code })
        var off = report("right", [])
        off.banner = false
        XCTAssertEqual(try g.update(off), [])
    }

    func testReportJSONRoundTrip() throws {
        let r = report("left", ["200m", "Đi thẳng"])
        let back = try JSONDecoder().decode(ScreenReport.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(back, r)
        XCTAssertEqual(back.reading.arrow, .left)
        XCTAssertEqual(back.reading.route.count, 5)
    }
}
