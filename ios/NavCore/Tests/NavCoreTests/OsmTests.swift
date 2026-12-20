import XCTest
@testable import NavCore

/// osm.py vs Osm.swift on the synthetic city (tools/reference/make_osm_golden.py).
final class OsmTests: XCTestCase {
    struct Case: Decodable {
        var puck: [Double], route: [[Int]], roads: [[[Int]]], width: Int, mpp: Double
        var start: [Double], samples: Int, fit: [Double], fitInliers: Int, best: [Double], ok: Bool, inliers: Int
        var angle: Double, view: [Int], extras: [[[Int]]]
    }
    struct Doc: Decodable {
        var lat0: Double, lon0: Double, ways: [[[Double]]], base: [[[Int]]], query: String, cases: [Case]
    }

    func doc() throws -> Doc {
        let url = Bundle.module.url(forResource: "osm-golden", withExtension: "json")!
        return try JSONDecoder().decode(Doc.self, from: Data(contentsOf: url))
    }

    func sim(_ v: [Double]) -> Osm.Sim { Osm.Sim(s: v[0], theta: v[1], tx: v[2], ty: v[3]) }

    func close(_ a: Osm.Sim, _ b: [Double], _ tol: Double, _ msg: String) {
        XCTAssertEqual(a.s, b[0], accuracy: tol, msg)
        XCTAssertEqual(a.theta, b[1], accuracy: tol, msg)
        XCTAssertEqual(a.tx, b[2], accuracy: tol * 100, msg)
        XCTAssertEqual(a.ty, b[3], accuracy: tol * 100, msg)
    }

    func testBaseAndQuery() throws {
        let d = try doc()
        XCTAssertEqual(Osm.overpassQuery(lat: d.lat0, lon: d.lon0), d.query)
        let ways = d.ways.map { $0.map { (lat: $0[0], lon: $0[1]) } }
        let base = Osm.baseLines(ways, lat0: d.lat0, lon0: d.lon0)
        XCTAssertEqual(base.count, d.base.count)
        XCTAssertEqual(base.map { $0.map { [$0.0, $0.1] } }, d.base)
    }

    func testFitsLikePython() throws {
        let d = try doc()
        let grid = Osm.Grid(d.base.map { $0.map { (Double($0[0]), Double($0[1])) } })
        for (i, c) in d.cases.enumerated() {
            var r = ScreenReading()
            r.puck = (c.puck[0], c.puck[1])
            r.route = c.route.map { (x: $0[0], y: $0[1]) }
            r.roads = c.roads.map { $0.map { (x: $0[0], y: $0[1]) } }
            let samples = Osm.screenSamples(r, width: c.width, metresPerPx: c.mpp)
            XCTAssertEqual(samples.count, c.samples, "case \(i)")
            let one = Osm.fit(samples, grid, start: sim(c.start))
            XCTAssertEqual(one.inliers, c.fitInliers, "case \(i)")
            close(one.sim, c.fit, 1e-6, "case \(i) fit")
            let best = Osm.fitBest(samples, grid, start: sim(c.start))
            XCTAssertEqual(best.ok, c.ok, "case \(i)")
            XCTAssertEqual(best.inliers, c.inliers, "case \(i)")
            close(best.sim, c.best, 1e-6, "case \(i) best")
            XCTAssertEqual(Osm.alignAngle(r, width: c.width, metresPerPx: c.mpp), c.angle, accuracy: 1e-9)
            let v = Osm.view(best.sim, alignAngle: c.angle)
            for (got, want) in zip([v.0, v.1, v.2, v.3], c.view) { XCTAssertEqual(Int(got), want, accuracy: 1) }
            if c.ok {
                let ex = Osm.extras(r, width: c.width, metresPerPx: c.mpp, grid: grid, sim: best.sim)
                XCTAssertEqual(ex.map { $0.map { [$0.x, $0.y] } }, c.extras, "case \(i)")
            }
        }
    }

    func testParsesOverpass() throws {
        let js = #"{"elements":[{"type":"way","id":1,"geometry":[{"lat":21.0,"lon":105.8},{"lat":21.001,"lon":105.8}]},"#
            + #"{"type":"way","id":2,"geometry":[{"lat":21.0,"lon":105.8}]},{"type":"node","id":3}]}"#
        let w = try Osm.parseOverpass(Data(js.utf8))
        XCTAssertEqual(w.count, 1)
        XCTAssertEqual(w[0][1].lat, 21.001)
    }

    func testMessages() throws {
        var e = Encoder()
        let base = try e.osmBase(anchor: 3, [Array(repeating: (0, 0), count: 40), [(1, 2), (3, 4)]])
        XCTAssertEqual(base.count, 2) // 40 + 1 + 2 = 43 points
        XCTAssertEqual(base.map { $0[0] }, [0x08, 0x08])
        XCTAssertEqual(Array(base[1][4...7]), [3, 1, 2, 13])
        let v = try e.view(anchor: 3, show: true, a: 4096, b: -1, ux: 5, uy: -5)
        XCTAssertEqual(Array(v[4...]), [3, 1, 0x00, 0x10, 0xff, 0xff, 5, 0, 0xfb, 0xff])
    }

    func testGuidanceSendsBaseThenViewBeforeMap() throws {
        let d = try doc()
        let c = d.cases[0]
        var g = ScreenGuidance()
        let ways = d.ways.map { $0.map { (lat: $0[0], lon: $0[1]) } }
        g.layer.setWays(ways, lat: d.lat0, lon: d.lon0)
        g.setRider(lat: d.lat0, lon: d.lon0, course: 0)
        var r = ScreenReading()
        r.puck = (c.puck[0], c.puck[1])
        r.route = c.route.map { (x: $0[0], y: $0[1]) }
        r.roads = c.roads.map { $0.map { (x: $0[0], y: $0[1]) } }
        r.arrow = .right
        r.banner = PixelBox(x0: 0, y0: 0, x1: 389, y1: 90)
        let rep = ScreenReport(t: 0, width: 390, height: 844, reading: r, bannerLines: ["120 m", "Ngõ 12"],
                               footerLines: ["5 phút", "1,2 km · 21:00"])
        let first = try g.update(rep).map { $0[0] }
        XCTAssertTrue(first.contains(0x08))
        XCTAssertLessThan(first.firstIndex(of: 0x09)!, first.firstIndex(of: 0x02)!)
        let second = try g.update(rep).map { $0[0] }
        XCTAssertFalse(second.contains(0x08))
        XCTAssertTrue(second.contains(0x09))
    }

    /// Map placed by GPS: the road ahead (course east) goes up the watch, moved on by speed.
    func testGpsPlacement() {
        var g = ScreenGuidance()
        g.layer.setWays([[(55.0, 37.0), (55.0, 37.01)]], lat: 55.0, lon: 37.0)
        _ = g.layer.reanchor(lat: 55.0, lon: 37.0)
        let t = Date()
        g.setRider(lat: 55.0, lon: 37.0, course: 90, speed: 10, at: t)
        let sim = g.gpsSim(now: t.addingTimeInterval(1))!
        let ahead = sim.apply(100, 0) // 100 m east of the anchor
        XCTAssertEqual(ahead.x, 0, accuracy: 0.5)
        XCTAssertEqual(ahead.y, 90, accuracy: 0.5) // the rider moved 10 m on
    }

    /// Placed by GPS: the base is centred ahead; standing sends the next one early, moving waits for reanchorM.
    func testBaseAhead() {
        var l = Osm.Layer()
        l.setWays([[(55.0, 37.0), (55.0, 37.02)]], lat: 55.0, lon: 37.0)
        XCTAssertTrue(l.reanchor(lat: 55.0, lon: 37.0, courseDeg: 90))
        let a = Osm.enu(l.anchor!.lat, l.anchor!.lon, 55.0, 37.0)
        XCTAssertEqual(a.x, Osm.leadM, accuracy: 1)
        let p = Osm.ahead(lat: 55.0, lon: 37.0, courseDeg: 90, m: 150)
        XCTAssertFalse(l.reanchor(lat: p.lat, lon: p.lon, courseDeg: 90))
        XCTAssertTrue(l.reanchor(lat: p.lat, lon: p.lon, courseDeg: 90, standing: true))
    }
}
