import Foundation

/// Is the street Google's banner names this street on the map? ("ул. Кольская" ~ "Кольская улица") (roadnames.py).
public enum RoadNames {
    /// Street kinds (Russian full and short, Vietnamese, English): not part of the name.
    static let kindWords: Set<String> = Set("""
    улица ул проезд пр пр-д проспект просп пр-т переулок пер шоссе ш бульвар б-р бул площадь пл набережная наб
    тупик туп аллея ал линия мост мкр микрорайон
    duong pho ngo ngach hem kiet quoc lo ql tinh tl dai lo
    street st road rd avenue ave lane ln boulevard blvd highway hwy drive dr way
    """.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))

    /// Lower case without accents (đ -> d, ё -> е).
    public static func fold(_ s: String) -> String {
        let t = s.lowercased().replacingOccurrences(of: "đ", with: "d").replacingOccurrences(of: "ё", with: "е")
        var out = String.UnicodeScalarView()
        for u in t.decomposedStringWithCanonicalMapping.unicodeScalars
        where u.properties.generalCategory != .nonspacingMark {
            out.append(u)
        }
        return String(out)
    }

    static func isWord(_ u: Unicode.Scalar) -> Bool {
        u.properties.isAlphabetic || u.properties.numericType != nil || u == "_" || u == "-"
            || u.properties.generalCategory == .decimalNumber
    }

    public static func core(_ name: String) -> Set<String> {
        var words: [String] = [], cur = String.UnicodeScalarView()
        for u in fold(name).unicodeScalars {
            if isWord(u) { cur.append(u) } else if !cur.isEmpty { words.append(String(cur)); cur = String.UnicodeScalarView() }
        }
        if !cur.isEmpty { words.append(String(cur)) }
        return Set(words.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "-")) }
            .filter { !$0.isEmpty && !kindWords.contains($0) })
    }

    public static func same(_ a: String, _ b: String) -> Bool {
        let ca = core(a), cb = core(b)
        if ca.isEmpty || cb.isEmpty { return false }
        if ca == cb { return true }
        let (small, big) = ca.count <= cb.count ? (ca, cb) : (cb, ca)
        return small.isSubset(of: big) && small.contains { $0.count >= 4 }
    }

    public static func matches(_ road: String, _ names: [String]) -> Bool { names.contains { same(road, $0) } }

    public typealias P = (x: Double, y: Double)
    public static let nearM = 12.0
    public static let checkAt: [Double] = [15, 30, 50]

    static func segDist(_ p: P, _ a: P, _ b: P) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let n = dx * dx + dy * dy
        let t = n == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / n))
        let ex = p.x - a.x - t * dx, ey = p.y - a.y - t * dy
        return (ex * ex + ey * ey).squareRoot()
    }

    static func pointAt(_ line: [P], _ m0: Double) -> P? {
        var m = m0
        for i in 0..<max(0, line.count - 1) {
            let a = line[i], b = line[i + 1]
            let L = ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)).squareRoot()
            if L >= m && L > 0 {
                let t = m / L
                return (a.x + t * (b.x - a.x), a.y + t * (b.y - a.y))
            }
            m -= L
        }
        return nil
    }

    /// For Junction.find: how far an exit line runs from a street named `road` (nil: not along it); nil when the
    /// banner names no street or the map has none of that name. named: (names, line in the same metres).
    public static func onStreet(_ road: String, _ named: [(names: [String], line: [P])],
                                nearM: Double = nearM) -> (([P]) -> Double?)? {
        let lines: [[P]] = road.isEmpty ? [] : named.filter { $0.line.count >= 2 && matches(road, $0.names) }.map { $0.line }
        if lines.isEmpty { return nil }
        return { exitLine in
            let pts = checkAt.compactMap { pointAt(exitLine, $0) }
            if pts.isEmpty { return nil }
            let d = pts.map { p in
                lines.flatMap { ln in zip(ln, ln.dropFirst()).map { segDist(p, $0.0, $0.1) } }.min() ?? .infinity
            }
            if d.filter({ $0 <= nearM }).count * 3 < 2 * d.count { return nil }
            return (d.reduce(0, +) / Double(d.count) * 1e6).rounded() / 1e6
        }
    }
}
