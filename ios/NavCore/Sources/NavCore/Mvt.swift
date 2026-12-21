import Foundation

/// Roads from OpenFreeMap vector tiles (OpenMapTiles schema, Mapbox Vector Tile protobuf): no key, the same base map
/// G Navigation uses; Overpass stays as the fallback. Swift twin of tools/reference/mvt.py (mvt-golden.json).
public enum Mvt {
    public static let zoom = 14
    public static let tileJson = URL(string: "https://tiles.openfreemap.org/planet")!
    public static let radiusM = 1200.0

    static let major: Set<String> = ["motorway", "trunk", "primary", "secondary", "motorway_construction",
                                     "trunk_construction", "primary_construction", "secondary_construction"]
    static let street: Set<String> = ["tertiary", "minor", "tertiary_construction", "minor_construction", "busway",
                                      "bus_guideway"]
    static let alley: Set<String> = ["service", "track", "service_construction", "track_construction", "raceway"]

    public enum MvtError: Error { case bad }

    public static func classify(_ cls: String?) -> Int? {
        guard let c = cls else { return nil }
        if major.contains(c) { return 0 }
        if street.contains(c) { return 1 }
        if alley.contains(c) { return 2 }
        return nil
    }

    // MARK: protobuf

    static func varint(_ b: [UInt8], _ i: inout Int) throws -> UInt64 {
        var v: UInt64 = 0, s: UInt64 = 0
        while true {
            guard i < b.count, s < 64 else { throw MvtError.bad }
            let c = b[i]
            i += 1
            v |= UInt64(c & 0x7F) << s
            if c < 0x80 { return v }
            s += 7
        }
    }

    enum Val { case int(UInt64), bytes(ArraySlice<UInt8>) }

    static func fields(_ b: [UInt8]) throws -> [(Int, Val)] {
        var out: [(Int, Val)] = []
        var i = 0
        while i < b.count {
            let key = try varint(b, &i)
            let f = Int(key >> 3), wt = key & 7
            switch wt {
            case 0: out.append((f, .int(try varint(b, &i))))
            case 1: guard i + 8 <= b.count else { throw MvtError.bad }; out.append((f, .bytes(b[i..<i + 8]))); i += 8
            case 2:
                let n = Int(try varint(b, &i))
                guard n >= 0, i + n <= b.count else { throw MvtError.bad }
                out.append((f, .bytes(b[i..<i + n])))
                i += n
            case 5: guard i + 4 <= b.count else { throw MvtError.bad }; out.append((f, .bytes(b[i..<i + 4]))); i += 4
            default: throw MvtError.bad
            }
        }
        return out
    }

    static func packed(_ b: ArraySlice<UInt8>) throws -> [UInt64] {
        let a = Array(b)
        var out: [UInt64] = []
        var i = 0
        while i < a.count { out.append(try varint(a, &i)) }
        return out
    }

    static func stringValue(_ b: ArraySlice<UInt8>) throws -> String? {
        for (f, v) in try fields(Array(b)) where f == 1 {
            if case .bytes(let s) = v { return String(decoding: s, as: UTF8.self) }
        }
        return nil
    }

    // MARK: geometry

    static func lines(_ geom: [UInt64]) -> [[(Double, Double)]] {
        var out: [[(Double, Double)]] = []
        var x: Int64 = 0, y: Int64 = 0
        var i = 0
        var cur: [(Double, Double)] = []
        while i < geom.count {
            let cmd = geom[i] & 7, n = Int(geom[i] >> 3)
            i += 1
            if cmd == 7 { continue }
            for _ in 0..<n {
                guard i + 1 < geom.count else { break }
                let dx = Int64(bitPattern: geom[i]), dy = Int64(bitPattern: geom[i + 1])
                i += 2
                x += (dx >> 1) ^ -(dx & 1)
                y += (dy >> 1) ^ -(dy & 1)
                if cmd == 1 {
                    if cur.count >= 2 { out.append(cur) }
                    cur = [(Double(x), Double(y))]
                } else {
                    cur.append((Double(x), Double(y)))
                }
            }
        }
        if cur.count >= 2 { out.append(cur) }
        return out
    }

    static func clip(_ a: (Double, Double), _ b: (Double, Double), _ lo: Double, _ hi: Double)
        -> ((Double, Double), (Double, Double), Bool, Bool)? {
        let dx = b.0 - a.0, dy = b.1 - a.1
        var t0 = 0.0, t1 = 1.0
        for (p, q) in [(-dx, a.0 - lo), (dx, hi - a.0), (-dy, a.1 - lo), (dy, hi - a.1)] {
            if p == 0 {
                if q < 0 { return nil }
                continue
            }
            let r = q / p
            if p < 0 {
                if r > t1 { return nil }
                t0 = max(t0, r)
            } else {
                if r < t0 { return nil }
                t1 = min(t1, r)
            }
        }
        return ((a.0 + t0 * dx, a.1 + t0 * dy), (a.0 + t1 * dx, a.1 + t1 * dy), t0 > 0, t1 < 1)
    }

    static func inside(_ line: [(Double, Double)], _ extent: Double) -> [[(Double, Double)]] {
        var out: [[(Double, Double)]] = []
        var cur: [(Double, Double)] = []
        for k in 1..<line.count {
            guard let (p, q, cutIn, cutOut) = clip(line[k - 1], line[k], 0, extent) else {
                if cur.count >= 2 { out.append(cur) }
                cur = []
                continue
            }
            if cur.isEmpty || cutIn {
                if cur.count >= 2 { out.append(cur) }
                cur = [p]
            }
            cur.append(q)
            if cutOut {
                out.append(cur)
                cur = []
            }
        }
        if cur.count >= 2 { out.append(cur) }
        return out.filter { l in l.dropFirst().contains { $0 != l[0] } }
    }

    public static func latlon(_ z: Int, _ tx: Int, _ ty: Int, _ extent: Double, _ px: Double, _ py: Double)
        -> (lat: Double, lon: Double) {
        let n = pow(2.0, Double(z))
        let lon = (Double(tx) + px / extent) / n * 360.0 - 180.0
        let lat = atan(sinh(Double.pi * (1 - 2 * (Double(ty) + py / extent) / n))) * 180 / Double.pi
        return (lat, lon)
    }

    /// A gzip member's data (tiles may come gzipped without Content-Encoding, so URLSession leaves them so).
    public static func gunzip(_ data: Data) throws -> Data {
        let b = [UInt8](data)
        guard b.count > 18, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else { return data }
        let flg = b[3]
        var i = 10
        if flg & 4 != 0 { guard i + 2 <= b.count else { throw MvtError.bad }; i += 2 + Int(b[i]) + Int(b[i + 1]) << 8 }
        if flg & 8 != 0 { while i < b.count && b[i] != 0 { i += 1 }; i += 1 }
        if flg & 16 != 0 { while i < b.count && b[i] != 0 { i += 1 }; i += 1 }
        if flg & 2 != 0 { i += 2 }
        guard i < b.count - 8 else { throw MvtError.bad }
        let raw = Data(b[i..<(b.count - 8)]) as NSData
        return try raw.decompressed(using: .zlib) as Data // Apple's "zlib" is raw DEFLATE, what gzip wraps
    }

    /// The roads of one tile (gzipped or not): (watch class, [(lat, lon)]), cut to the tile.
    public static func decodeRoads(_ data: Data, z: Int, x tx: Int, y ty: Int) throws -> [Vector.Way] {
        var out: [Vector.Way] = []
        for (f, v) in try fields([UInt8](try gunzip(data))) where f == 3 {
            guard case .bytes(let layer) = v else { continue }
            var name = "", keys: [String] = [], values: [String?] = [], feats: [ArraySlice<UInt8>] = []
            var extent = 4096.0
            for (g, w) in try fields(Array(layer)) {
                switch (g, w) {
                case (1, .bytes(let s)): name = String(decoding: s, as: UTF8.self)
                case (2, .bytes(let s)): feats.append(s)
                case (3, .bytes(let s)): keys.append(String(decoding: s, as: UTF8.self))
                case (4, .bytes(let s)): values.append(try stringValue(s))
                case (5, .int(let e)): extent = Double(e)
                default: break
                }
            }
            guard name == "transportation", let ci = keys.firstIndex(of: "class") else { continue }
            for fb in feats {
                var tags: [UInt64] = [], gtype: UInt64 = 0, geom: [UInt64] = []
                for (g, w) in try fields(Array(fb)) {
                    switch (g, w) {
                    case (2, .bytes(let s)): tags = try packed(s)
                    case (3, .int(let t)): gtype = t
                    case (4, .bytes(let s)): geom = try packed(s)
                    default: break
                    }
                }
                guard gtype == 2 else { continue }
                var cls: Int?
                var k = 0
                while k + 1 < tags.count {
                    if Int(tags[k]) == ci, Int(tags[k + 1]) < values.count { cls = classify(values[Int(tags[k + 1])]) }
                    k += 2
                }
                guard let c = cls else { continue }
                for line in lines(geom) {
                    for piece in inside(line, extent) {
                        out.append((cls: c, pts: piece.map { latlon(z, tx, ty, extent, $0.0, $0.1) }))
                    }
                }
            }
        }
        return out
    }

    /// The keys a street's names are under in the transportation_name layer (mvt.NAME_KEYS).
    public static let nameKeys = ["name", "name:latin", "name_en", "name_int"]

    /// Street names of one tile (transportation_name layer): (distinct names in nameKeys order, [(lat, lon)]),
    /// cut to the tile; to find the street Google's banner names (RoadNames) (mvt.decode_names).
    public static func decodeNames(_ data: Data, z: Int, x tx: Int, y ty: Int) throws
        -> [(names: [String], pts: [(lat: Double, lon: Double)])] {
        var out: [(names: [String], pts: [(lat: Double, lon: Double)])] = []
        for (f, v) in try fields([UInt8](try gunzip(data))) where f == 3 {
            guard case .bytes(let layer) = v else { continue }
            var name = "", keys: [String] = [], values: [String?] = [], feats: [ArraySlice<UInt8>] = []
            var extent = 4096.0
            for (g, w) in try fields(Array(layer)) {
                switch (g, w) {
                case (1, .bytes(let s)): name = String(decoding: s, as: UTF8.self)
                case (2, .bytes(let s)): feats.append(s)
                case (3, .bytes(let s)): keys.append(String(decoding: s, as: UTF8.self))
                case (4, .bytes(let s)): values.append(try stringValue(s))
                case (5, .int(let e)): extent = Double(e)
                default: break
                }
            }
            guard name == "transportation_name" else { continue }
            for fb in feats {
                var tags: [UInt64] = [], gtype: UInt64 = 0, geom: [UInt64] = []
                for (g, w) in try fields(Array(fb)) {
                    switch (g, w) {
                    case (2, .bytes(let s)): tags = try packed(s)
                    case (3, .int(let t)): gtype = t
                    case (4, .bytes(let s)): geom = try packed(s)
                    default: break
                    }
                }
                guard gtype == 2 else { continue }
                var got: [String: String] = [:]
                var k = 0
                while k + 1 < tags.count {
                    let ki = Int(tags[k]), vi = Int(tags[k + 1])
                    if ki < keys.count, vi < values.count, nameKeys.contains(keys[ki]), let val = values[vi], !val.isEmpty {
                        got[keys[ki]] = val
                    }
                    k += 2
                }
                var names: [String] = []
                for key in nameKeys { if let v = got[key], !names.contains(v) { names.append(v) } }
                guard !names.isEmpty else { continue }
                for line in lines(geom) {
                    for piece in inside(line, extent) {
                        out.append((names: names, pts: piece.map { latlon(z, tx, ty, extent, $0.0, $0.1) }))
                    }
                }
            }
        }
        return out
    }

    public static func tileXY(lat: Double, lon: Double, z: Int = zoom) -> (x: Double, y: Double) {
        let n = pow(2.0, Double(z))
        let x = (lon + 180.0) / 360.0 * n
        let y = (1 - asinh(tan(lat * Double.pi / 180)) / Double.pi) / 2 * n
        return (x, y)
    }

    /// Tiles touching the square of radiusM around (lat, lon), the rider's own first, then by distance.
    public static func tilesAround(lat: Double, lon: Double, radiusM: Double = radiusM, z: Int = zoom) -> [(x: Int, y: Int)] {
        let dlat = radiusM / 6371008.8 * 180 / Double.pi
        let dlon = dlat / max(0.01, cos(lat * Double.pi / 180))
        let a = tileXY(lat: lat + dlat, lon: lon - dlon, z: z), b = tileXY(lat: lat - dlat, lon: lon + dlon, z: z)
        let c = tileXY(lat: lat, lon: lon, z: z)
        var keys: [(x: Int, y: Int)] = []
        for x in Int(floor(a.x))...Int(floor(b.x)) { for y in Int(floor(a.y))...Int(floor(b.y)) { keys.append((x, y)) } }
        func d(_ k: (x: Int, y: Int)) -> Double {
            (Double(k.x) + 0.5 - c.x) * (Double(k.x) + 0.5 - c.x) + (Double(k.y) + 0.5 - c.y) * (Double(k.y) + 0.5 - c.y)
        }
        return keys.sorted { d($0) != d($1) ? d($0) < d($1) : ($0.x != $1.x ? $0.x < $1.x : $0.y < $1.y) }
    }

    /// TileJSON's "tiles"[0] with {z}/{x}/{y} filled in.
    public static func tileURL(_ template: String, z: Int, x: Int, y: Int) -> String {
        template.replacingOccurrences(of: "{z}", with: "\(z)").replacingOccurrences(of: "{x}", with: "\(x)")
            .replacingOccurrences(of: "{y}", with: "\(y)")
    }

    /// The tile URL template from OpenFreeMap's TileJSON ({"tiles": ["https://.../{z}/{x}/{y}.pbf"]}).
    public static func template(fromTileJson data: Data) -> String? {
        guard let js = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let t = (js["tiles"] as? [String])?.first else { return nil }
        return t
    }
}
