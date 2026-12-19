import MapKit
import NavCore
import UIKit

/// Apple Maps pictures of the roads around the phone, for the watch's map background (Google stays the route
/// source). Step 1: export them, to tune the road reader on real pictures.
enum AppleSnapshot {
    static let spanM = 1200.0

    /// The roads of Apple's map around the phone, as (lat, lon) lines: 3 x 3 dark pictures, 1200 m each, 1 m a pixel.
    /// world: also fills this class map (Blend) with each picture.
    static func roads(around c: CLLocationCoordinate2D, world: Blend.WorldMap? = nil) async throws
        -> [[(lat: Double, lon: Double)]] {
        var out: [[(lat: Double, lon: Double)]] = []
        for t in AppleRoads.tileCentres(lat: c.latitude, lon: c.longitude) {
            let center = CLLocationCoordinate2D(latitude: t.lat, longitude: t.lon)
            let o = MKMapSnapshotter.Options()
            o.region = MKCoordinateRegion(center: center, latitudinalMeters: AppleRoads.tileM,
                                          longitudinalMeters: AppleRoads.tileM)
            o.size = CGSize(width: 600, height: 600)
            let cfg = MKStandardMapConfiguration(emphasisStyle: .muted)
            cfg.pointOfInterestFilter = .excludingAll
            cfg.showsTraffic = false
            o.preferredConfiguration = cfg
            o.traitCollection = UITraitCollection(traitsFrom: [UITraitCollection(userInterfaceStyle: .dark),
                                                               UITraitCollection(displayScale: 2)])
            let snap = try await MKMapSnapshotter(options: o).start()
            guard let img = rgba(snap.image) else { continue }
            out += await Task.detached(priority: .utility) {
                world?.addApple(img, lat: t.lat, lon: t.lon)
                return AppleRoads.ways(img, lat0: t.lat, lon0: t.lon)
            }.value
        }
        return out
    }

    /// RGBA pixels of a picture (top row first).
    static func rgba(_ image: UIImage) -> RGBAImage? {
        guard let cg = image.cgImage else { return nil }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? RGBAImage(width: w, height: h, pixels: px) : nil
    }

    /// PNGs around `center`, north up, `spanM` across: muted light and muted dark, no places or traffic.
    static func export(center: CLLocationCoordinate2D) async throws -> [URL] {
        var out: [URL] = []
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("apple-snapshots", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            let o = MKMapSnapshotter.Options()
            o.region = MKCoordinateRegion(center: center, latitudinalMeters: spanM, longitudinalMeters: spanM)
            o.size = CGSize(width: 600, height: 600)
            o.scale = 2
            let cfg = MKStandardMapConfiguration(emphasisStyle: .muted)
            cfg.pointOfInterestFilter = .excludingAll
            cfg.showsTraffic = false
            o.preferredConfiguration = cfg
            o.traitCollection = UITraitCollection(userInterfaceStyle: style)
            let snap = try await MKMapSnapshotter(options: o).start()
            guard let png = snap.image.pngData() else { continue }
            let tag = String(format: "%.5f_%.5f_%dm", center.latitude, center.longitude, Int(spanM))
            let url = dir.appendingPathComponent("apple_\(name)_\(tag).png")
            try png.write(to: url)
            out.append(url)
        }
        return out
    }
}
