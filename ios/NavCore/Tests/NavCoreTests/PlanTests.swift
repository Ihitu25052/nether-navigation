import XCTest
@testable import NavCore

final class PlanTests: XCTestCase {
    func testPolyline() {
        let g = Plan.decodePolyline("_p~iF~ps|U_ulLnnqC_mqNvxq`@", precision: 5)
        XCTAssertEqual(g.map(\.lat), [38.5, 40.7, 43.252])
        XCTAssertEqual(g.map(\.lon), [-120.2, -120.95, -126.453])
        // plan.encode_polyline([(21.028511, 105.854167), (21.0301, 105.8512), (20.99, 105.9)])
        let h = Plan.decodePolyline("}hnbg@mly{hEibBlxDfimA_i~A")
        XCTAssertEqual(h.map(\.lat), [21.028511, 21.0301, 20.99])
        XCTAssertEqual(h.map(\.lon), [105.854167, 105.8512, 105.9])
    }

    func testURL() {
        let u = Plan.requestURL(from: (21.0285, 105.8542), to: (21.03, 105.85))!
        let q = URLComponents(url: u, resolvingAgainstBaseURL: false)!.queryItems!.first!.value!
        XCTAssertTrue(q.hasPrefix(#"{"costing":"motor_scooter""#))
        XCTAssertTrue(q.contains(#""lat":21.0285"#))
    }

    func testAhead() {
        let plan: [Plan.P] = [(0, 0), (0, 500), (600, 500), (600, 1500)]
        let r = Plan.ahead(plan, at: (5, 100))!
        XCTAssertEqual(r.seg, 0)
        XCTAssertEqual(r.route.map(\.x), [0, 0, 500])
        XCTAssertEqual(r.route.map(\.y), [100, 500, 500])
        XCTAssertNil(Plan.ahead(plan, at: (60, 100)))
        let loop: [Plan.P] = [(0, 0), (0, 100), (10, 100), (10, 0), (10, -100)]
        XCTAssertEqual(Plan.ahead(loop, at: (8, -5), hint: 3)?.seg, 3)
        XCTAssertEqual(Plan.ahead(loop, at: (4, 2), hint: 4)?.seg, 2)
    }
}
