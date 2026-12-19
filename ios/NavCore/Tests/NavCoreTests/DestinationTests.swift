import XCTest
@testable import NavCore

final class DestinationTests: XCTestCase {
    func testGoogleShareTextWithShortLink() {
        let text = "Chợ Bến Thành\nLê Lợi, Phường Bến Thành, Quận 1\nhttps://maps.app.goo.gl/AbCdEf123"
        XCTAssertEqual(Destination.parse(text), .shortLink(URL(string: "https://maps.app.goo.gl/AbCdEf123")!,
                                                            name: "Chợ Bến Thành"))
    }

    func testFullPlaceLinkUsesPin() {
        let url = "https://www.google.com/maps/place/Ben+Thanh+Market/@10.7725,106.6980,17z/data=!3m1!4b1!4m6!3m5"
            + "!1s0x0:0x0!8m2!3d10.772461!4d106.698055!16s"
        guard case let .coordinate(lat, lon, name)? = Destination.parse(url) else { return XCTFail() }
        XCTAssertEqual(lat, 10.772461, accuracy: 1e-9)
        XCTAssertEqual(lon, 106.698055, accuracy: 1e-9)
        XCTAssertEqual(name, "Ben Thanh Market")
    }

    func testQueryAndDirLinks() {
        XCTAssertEqual(Destination.parse("https://maps.google.com/?q=10.7769,106.7009"),
                       .coordinate(lat: 10.7769, lon: 106.7009, name: nil))
        XCTAssertEqual(Destination.parse("https://www.google.com/maps/dir/?api=1&destination=10.1,106.2"),
                       .coordinate(lat: 10.1, lon: 106.2, name: nil))
        XCTAssertEqual(Destination.parse("https://www.google.com/maps/search/?api=1&query=Nh%C3%A0+th%E1%BB%9D+%C4%90%E1%BB%A9c+B%C3%A0"),
                       .search("Nhà thờ Đức Bà"))
    }

    func testPlainText() {
        XCTAssertEqual(Destination.parse("10.8231, 106.6297"), .coordinate(lat: 10.8231, lon: 106.6297, name: nil))
        XCTAssertEqual(Destination.parse("  Dinh Độc Lập  "), .search("Dinh Độc Lập"))
        XCTAssertNil(Destination.parse("   "))
    }
}
