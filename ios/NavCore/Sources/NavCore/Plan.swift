import Foundation

/// OSM route drawn ahead of time from Google's share link (Master, 2026-12-21): the phone asks a free OSM router
/// (Valhalla, motor_scooter) for the whole trip, ONLY to draw it on the watch map. Every instruction (turn, metres,
/// text, which way) still comes from Google's screen; where Google's line leaves this route, Google's line is drawn
/// (Vector.chooseRoute), and a rider off this route gets a new one. Twin of tools/reference/plan.py.
public enum Plan {
    public typealias P = (x: Double, y: Double)
    public static let valhalla = "https://valhalla1.openstreetmap.de/route"
    public static let offM = 40.0
    public static let aheadM = 900.0
    static let backSegs = 2

    public static func requestURL(from: (lat: Double, lon: Double), to: (lat: Double, lon: Double)) -> URL? {
        func r(_ v: Double) -> Double { (v * 1e6).rounded() / 1e6 }
        let body: [String: Any] = [
            "locations": [["lat": r(from.lat), "lon": r(from.lon)], ["lat": r(to.lat), "lon": r(to.lon)]],
            "costing": "motor_scooter", "directions_type": "none",
        ]
        guard let d = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]),
              let s = String(data: d, encoding: .utf8), var c = URLComponents(string: valhalla) else { return nil }
        c.queryItems = [URLQueryItem(name: "json", value: s)]
        return c.url
    }

    /// Google's encoded polyline (Valhalla uses 6 digits) -> [(lat, lon)].
    public static func decodePolyline(_ s: String, precision: Int = 6) -> [(lat: Double, lon: Double)] {
        let b = Array(s.utf8)
        var out: [(lat: Double, lon: Double)] = []
        var i = 0, lat = 0, lon = 0
        let f = pow(10.0, Double(precision))
        func round(_ v: Double) -> Double { (v * f).rounded() / f }
        while i < b.count {
            var vals: [Int] = []
            for _ in 0..<2 {
                var shift = 0, res = 0
                while i < b.count {
                    let c = Int(b[i]) - 63
                    i += 1
                    res |= (c & 0x1F) << shift
                    shift += 5
                    if c < 0x20 { break }
                }
                vals.append(res & 1 != 0 ? ~(res >> 1) : res >> 1)
            }
            lat += vals[0]
            lon += vals[1]
            out.append((round(Double(lat) / f), round(Double(lon) / f)))
        }
        return out
    }

    public static func parseResponse(_ data: Data) -> [(lat: Double, lon: Double)] {
        guard let js = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let trip = js["trip"] as? [String: Any], let legs = trip["legs"] as? [[String: Any]] else { return [] }
        var pts: [(lat: Double, lon: Double)] = []
        for leg in legs {
            for p in decodePolyline(leg["shape"] as? String ?? "") {
                if let l = pts.last, l.lat == p.lat, l.lon == p.lon { continue }
                pts.append(p)
            }
        }
        return pts
    }

    /// The planned route from the rider's place on it, m metres on, and the segment it starts on; nil when the
    /// rider is more than offM from it.
    public static func ahead(_ plan: [P], at p: P, hint: Int = 0, m: Double = aheadM,
                             offM: Double = offM) -> (route: [P], seg: Int)? {
        guard plan.count >= 2 else { return nil }
        var best: (d: Double, i: Int, q: P)?
        for i in max(0, hint - backSegs)..<(plan.count - 1) {
            let a = plan[i], b = plan[i + 1]
            let dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy
            let t = l2 == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2))
            let q: P = (a.x + t * dx, a.y + t * dy)
            let d = hypot(p.x - q.x, p.y - q.y)
            if best == nil || d < best!.d - 1e-9 { best = (d, i, q) }
        }
        guard let b = best, b.d <= offM else { return nil }
        var out: [P] = [b.q]
        var left = m
        for j in (b.i + 1)..<plan.count {
            let a = out[out.count - 1], c = plan[j]
            let l = hypot(c.x - a.x, c.y - a.y)
            if l >= left {
                let t = l > 0 ? left / l : 0
                out.append((a.x + t * (c.x - a.x), a.y + t * (c.y - a.y)))
                break
            }
            out.append(c)
            left -= l
        }
        return (out.map { (($0.x * 1000).rounded() / 1000, ($0.y * 1000).rounded() / 1000) }, b.i)
    }

    /// ahead in degrees: the plan and the rider in lat/lon, worked in metres around the rider.
    public static func aheadLatLon(_ plan: [(lat: Double, lon: Double)], at here: (lat: Double, lon: Double),
                                   hint: Int = 0) -> (route: [(lat: Double, lon: Double)], seg: Int)? {
        let xy = plan.map { Osm.enu($0.lat, $0.lon, here.lat, here.lon) }
        guard let a = ahead(xy, at: (0, 0), hint: hint) else { return nil }
        return (a.route.map { AppleRoads.latlon($0.x, $0.y, here.lat, here.lon) }, a.seg)
    }
}
