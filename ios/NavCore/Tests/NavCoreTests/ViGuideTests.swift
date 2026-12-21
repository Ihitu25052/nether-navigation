import XCTest
@testable import NavCore

/// ViGuide.swift against tools/reference/vi_guide.py (vi-guide-golden.json, make_vi_guide_golden.py).
final class ViGuideTests: XCTestCase {
    static let golden: [String: Any] = {
        let url = Bundle.module.url(forResource: "vi-guide-golden", withExtension: "json")!
        return try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }()

    func testCases() throws {
        var enc = Encoder()
        for c in Self.golden["cases"] as! [[String: Any]] {
            let text = ViGuide.guide(instruction: c["instruction"] as! String, road: c["road"] as! String,
                                     kind: c["kind"] as! Int, exit: c["exit"] as! Int)
            XCTAssertEqual(text, c["text"] as! String)
            let m = try enc.guide(text)
            XCTAssertEqual(m.map { String(format: "%02x", $0) }.joined(), c["msg"] as! String)
        }
    }

    func testMerges() {
        for c in Self.golden["merges"] as! [[String: Any]] {
            XCTAssertEqual(ViGuide.mergeOcr(vi: c["vi"] as! String, ru: c["ru"] as! String), c["out"] as! String)
        }
    }

    func testKinds() {
        for c in Self.golden["kinds"] as! [[String: Any]] {
            let arrow = (c["arrow"] as? String).flatMap { ManeuverKind(rawValue: $0) }
            let (k, ex) = ViGuide.bannerKind(c["text"] as! String, arrow: arrow)
            XCTAssertEqual(k?.rawValue, c["kind"] as? String, c["text"] as! String)
            XCTAssertEqual(ex, c["exit"] as! Int)
        }
    }

    func testCut() {
        let t = ViGuide.cut(String(repeating: "ệ", count: 100))
        XCTAssertEqual(t, String(repeating: "ệ", count: 40))
    }
}
