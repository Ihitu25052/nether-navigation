import Foundation

/// What the user shared or typed as the destination: coordinates when a link carries them, else a search text.
public enum DestinationInput: Equatable, Sendable {
    case coordinate(lat: Double, lon: Double, name: String?)
    /// A short link (maps.app.goo.gl, goo.gl/maps) to open first: its redirect carries the place.
    case shortLink(URL, name: String?)
    case search(String)
}

public enum Destination {
    /// Reads the text Google Maps (or Apple Maps) puts on the share sheet: usually "Name\nAddress\nhttps://...".
    public static func parse(_ text: String) -> DestinationInput? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let urls = links(in: trimmed)
        let name = trimmed.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.lowercased().hasPrefix("http") }
        for url in urls {
            if let c = coordinate(in: url) { return .coordinate(lat: c.0, lon: c.1, name: name ?? placeName(in: url)) }
        }
        for url in urls where isShortLink(url) { return .shortLink(url, name: name) }
        for url in urls {
            if let q = query(in: url) { return .search(q) }
        }
        if let c = latLon(trimmed) { return .coordinate(lat: c.0, lon: c.1, name: nil) }
        return name.map { .search($0) }
    }

    static func links(in text: String) -> [URL] {
        guard let det = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        return det.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap(\.url)
    }

    public static func isShortLink(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return host == "maps.app.goo.gl" || (host == "goo.gl" && url.path.hasPrefix("/maps"))
            || host == "g.co" || host == "maps.apple"
    }

    /// Coordinates in a full Google Maps or Apple Maps URL. The place pin (!3d…!4d…) wins over the camera (@…).
    public static func coordinate(in url: URL) -> (Double, Double)? {
        let s = url.absoluteString.removingPercentEncoding ?? url.absoluteString
        if let m = match(#"!3d(-?\d+(?:\.\d+)?)!4d(-?\d+(?:\.\d+)?)"#, s) { return checked(m) }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        for key in ["destination", "daddr", "ll", "q", "query", "sll", "coordinate"] {
            if let v = items.first(where: { $0.name == key })?.value, let c = latLon(v) { return c }
        }
        if let m = match(#"/dir/[^/]*/(-?\d+\.\d+),\s*(-?\d+\.\d+)"#, s) { return checked(m) }
        if s.contains("/place/") || s.contains("/search/"), let m = match(#"@(-?\d+\.\d+),(-?\d+\.\d+)"#, s) {
            return checked(m)
        }
        return nil
    }

    /// "/maps/place/Ben+Thanh+Market/..." -> "Ben Thanh Market".
    public static func placeName(in url: URL) -> String? {
        let parts = url.path.split(separator: "/")
        guard let i = parts.firstIndex(of: "place"), i + 1 < parts.count else { return nil }
        return String(parts[i + 1]).replacingOccurrences(of: "+", with: " ")
    }

    static func query(in url: URL) -> String? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        for key in ["destination", "daddr", "q", "query"] {
            if let v = items.first(where: { $0.name == key })?.value, !v.isEmpty {
                return v.replacingOccurrences(of: "+", with: " ")
            }
        }
        return placeName(in: url)
    }

    public static func latLon(_ s: String) -> (Double, Double)? {
        match(#"^\s*(-?\d{1,2}(?:\.\d+)?)\s*,\s*(-?\d{1,3}(?:\.\d+)?)\s*$"#, s).flatMap(checked)
    }

    private static func match(_ pattern: String, _ s: String) -> (String, String)? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let a = Range(m.range(at: 1), in: s), let b = Range(m.range(at: 2), in: s) else { return nil }
        return (String(s[a]), String(s[b]))
    }

    private static func checked(_ m: (String, String)) -> (Double, Double)? {
        guard let lat = Double(m.0), let lon = Double(m.1), abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        return (lat, lon)
    }
}
