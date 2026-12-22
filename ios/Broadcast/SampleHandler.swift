import CoreImage
import Network
import NavCore
import ReplayKit
import Vision

/// ReplayKit broadcast extension: while the user "broadcasts" the screen to Nether Nav, reads Google Maps' (or
/// Yandex Maps') banner,
/// footer and route line twice a second and hands a small report to the app over UDP on 127.0.0.1. Nothing leaves
/// the phone; frames are never stored. Memory is tight here (about 50 MB), so frames are scaled down to 390 px wide
/// for the pixel work and Vision reads text only inside the banner and the footer.
final class SampleHandler: RPBroadcastSampleHandler {
    private let ci = CIContext(options: [.cacheIntermediates: false])
    private let queue = DispatchQueue(label: "nethernav.screen")
    private var busy = false
    private var last = Date.distantPast
    private var conn: NWConnection?
    private var frameConn: NWConnection?
    private var lastFrame = Date.distantPast
    private var frameId: UInt32 = 0
    private static let workWidth = 390

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: ScreenReport.port)!, using: .udp)
        c.start(queue: queue)
        conn = c
        let f = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: ScreenReport.framePort)!, using: .udp)
        f.start(queue: queue)
        frameConn = f
    }

    override func broadcastFinished() {
        conn?.cancel()
        conn = nil
        frameConn?.cancel()
        frameConn = nil
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with type: RPSampleBufferType) {
        guard type == .video, !busy, Date().timeIntervalSince(last) >= 0.5,
              let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        busy = true
        last = Date()
        // keep the buffer alive while the queue works on it
        let buffer = pb
        queue.async { [weak self] in
            defer { self?.busy = false }
            autoreleasepool { self?.handle(buffer) }
        }
    }

    private func handle(_ pb: CVPixelBuffer) {
        let full = CIImage(cvPixelBuffer: pb)
        let W = full.extent.width, H = full.extent.height
        guard W > 0, H > W else { return } // portrait only
        let k = CGFloat(Self.workWidth) / W
        let small = full.transformed(by: CGAffineTransform(scaleX: k, y: k))
        let w = Self.workWidth, h = Int((H * k).rounded(.down))
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { buf in
            ci.render(small, toBitmap: buf.baseAddress!, rowBytes: w * 4,
                      bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8,
                      colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        }
        let img = RGBAImage(width: w, height: h, pixels: px)
        var r = GScreen.read(img)
        var bannerLines: [String] = [], footerLines: [String] = []
        // not Google: Yandex Maps (Master, 2026-12-22). For now only its banner (turn arrow + metres) and footer
        // are used; its route line is left out (the watch draws the OSM route), so north-up Yandex is fine too
        var yandex = false
        if r.banner == nil {
            var y = YScreen.read(img)
            if let b = y.banner {
                yandex = true
                y.route = []
                y.puck = nil
                r = y
                let roi = CGRect(x: Double(b.x0) / Double(w), y: 1 - Double(b.y1 + 1) / Double(h),
                                 width: Double(b.w) / Double(w), height: Double(b.h) / Double(h))
                bannerLines = observations(pb, roi, ["ru-RU", "en-US"]).map { YScreen.latinUnits($0.0) }
                let foot = CGRect(x: 0.15, y: 0.03, width: 0.6, height: 0.11)
                footerLines = observations(pb, foot, ["ru-RU", "en-US"]).map { YScreen.latinUnits($0.0) }
            }
        }
        if !yandex, let b = r.banner {
            // banner + its distance; image rows are top-down, Vision's region is bottom-up and normalised
            let roi = CGRect(x: Double(b.x0) / Double(w), y: 1 - Double(b.y1 + 1) / Double(h),
                             width: Double(b.w) / Double(w), height: Double(b.h) / Double(h))
            bannerLines = bannerText(pb, roi)
            let foot = CGRect(x: 0.15, y: 0.02, width: 0.55, height: 0.12)
            footerLines = text(pb, foot)
        }
        // Google's map shrunk for the watch: a few KB, used when the app's map style asks for it
        let pic = r.banner != nil && !yandex ? Raster.frame(img, reading: r) : nil
        let rep = ScreenReport(t: Date().timeIntervalSince1970, width: w, height: h, reading: r,
                               bannerLines: bannerLines, footerLines: footerLines, raster: pic)
        if let data = try? JSONEncoder().encode(rep) {
            conn?.send(content: data, completion: .idempotent)
        }
        // every 10 s while navigating: the picture as this extension sees it, so the app can export it (debugging
        // colours: the recorder's pixels are not a screenshot's)
        if r.banner != nil, Date().timeIntervalSince(lastFrame) >= 10, let f = frameConn,
           let png = ci.pngRepresentation(of: small.cropped(to: CGRect(x: 0, y: 0, width: w, height: h)),
                                          format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, options: [:]) {
            lastFrame = Date()
            frameId &+= 1
            let size = ScreenReport.framePart
            let parts = (png.count + size - 1) / size
            for i in 0..<parts {
                var d = Data("NNF1".utf8)
                withUnsafeBytes(of: frameId.littleEndian) { d.append(contentsOf: $0) }
                withUnsafeBytes(of: UInt16(i).littleEndian) { d.append(contentsOf: $0) }
                withUnsafeBytes(of: UInt16(parts).littleEndian) { d.append(contentsOf: $0) }
                d.append(png.subdata(in: (i * size)..<min(png.count, (i + 1) * size)))
                f.send(content: d, completion: .idempotent)
            }
        }
    }

    /// Text lines inside a region, top to bottom.
    private func text(_ pb: CVPixelBuffer, _ roi: CGRect) -> [String] {
        observations(pb, roi, ["vi-VN", "en-US"]).map(\.0)
    }

    /// The banner read twice: Vietnamese, and Russian letters for street names abroad ("về phía ул. Кольская");
    /// each line keeps its Vietnamese words and takes the Russian reading's all-Russian tail (ViGuide.mergeOcr).
    private func bannerText(_ pb: CVPixelBuffer, _ roi: CGRect) -> [String] {
        let vi = observations(pb, roi, ["vi-VN", "en-US"])
        let ru = observations(pb, roi, ["ru-RU", "en-US"])
        return vi.map { v in
            let best = ru.max { overlap($0.1, v.1) < overlap($1.1, v.1) }
            guard let r = best, overlap(r.1, v.1) > 0.3 else { return v.0 }
            return ViGuide.mergeOcr(vi: v.0, ru: r.0)
        }
    }

    private func overlap(_ a: CGRect, _ b: CGRect) -> Double {
        let i = a.intersection(b)
        guard !i.isNull, !i.isEmpty else { return 0 }
        return Double(i.width * i.height) / Double(max(1e-9, min(a.width * a.height, b.width * b.height)))
    }

    /// Vision's own names for the wanted languages (Vietnamese is "vi-VT" there, not "vi-VN"), matched by the
    /// language part; languages this iOS cannot read are left out.
    private static var supportedCache: [String: [String]] = [:]
    private static func supported(_ want: [String], _ req: VNRecognizeTextRequest) -> [String] {
        let key = want.joined(separator: ",")
        if let c = supportedCache[key] { return c }
        let have = (try? req.supportedRecognitionLanguages()) ?? []
        let lang = { (s: String) in s.split(separator: "-").first.map { String($0).lowercased() } ?? s.lowercased() }
        let out = want.compactMap { w in have.first { $0 == w } ?? have.first { lang($0) == lang(w) } }
        let use = out.isEmpty ? ["en-US"] : out
        supportedCache[key] = use
        return use
    }

    private func observations(_ pb: CVPixelBuffer, _ roi: CGRect, _ langs: [String]) -> [(String, CGRect)] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = Self.supported(langs, req)
        req.usesLanguageCorrection = false
        req.regionOfInterest = roi
        do {
            try VNImageRequestHandler(cvPixelBuffer: pb, options: [:]).perform([req])
        } catch {
            // a language this iOS does not read makes Vision refuse the whole request: try once more in English
            req.recognitionLanguages = ["en-US"]
            try? VNImageRequestHandler(cvPixelBuffer: pb, options: [:]).perform([req])
        }
        let obs = (req.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        return obs.compactMap { o in o.topCandidates(1).first.map { ($0.string, o.boundingBox) } }
    }
}
