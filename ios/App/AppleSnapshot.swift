import MapKit
import UIKit

/// Apple Maps pictures of the roads around the phone, for the watch's map background (Google stays the route
/// source). Step 1: export them, to tune the road reader on real pictures.
enum AppleSnapshot {
    static let spanM = 1200.0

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
