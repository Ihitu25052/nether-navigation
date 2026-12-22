import Foundation

/// Yandex Maps navigation screen reader, the Swift twin of tools/reference/yscreen.py (Master, 2026-12-22).
/// Gives the same ScreenReading as GScreen.read, so the rest of the screen pipeline is shared: the blue banner box
/// (arrow + "230 м"), the red marker in a white ring, the lilac dashed route (traffic colours ignored).
/// The broadcast extension tries Google first, then Yandex.
public enum YScreen {
    static let footerAt = 0.875
    static let puckMin = 1200.0, puckMax = 4500.0

    static func banner(_ c: (Int, Int, Int)) -> Bool { c.0 < 70 && c.1 > 75 && c.1 < 135 && c.2 > 230 }
    static func route(_ c: (Int, Int, Int)) -> Bool {
        c.2 > 225 && c.0 > 140 && c.0 < 200 && c.1 > 135 && c.1 < 195 && abs(c.0 - c.1) < 20
    }
    static func red(_ c: (Int, Int, Int)) -> Bool { c.0 > 225 && c.1 < 105 && c.2 < 95 }
    static func ringWhite(_ c: (Int, Int, Int)) -> Bool { c.0 > 235 && c.1 > 235 && c.2 > 235 }

    public static func read(_ img: RGBAImage) -> ScreenReading {
        var s = ScreenReading()
        s.banner = findBanner(img)
        if let b = s.banner { s.arrow = GScreen.classifyArrow(GScreen.glyph(img, b, from: 0, to: 0.3)) }
        let top = Int(Double(img.height) * 0.04)
        let bottom = Int(Double(img.height) * footerAt)
        if let p = findPuck(img, top: top, bottom: bottom) {
            s.puck = p
            s.route = GScreen.routePoints(img, puck: p, top: top, bottom: bottom, isRoute: route, belowOK: true)
        }
        return s
    }

    /// The blue box at the top left: rows of banner blue wider than a fifth of the screen, in the top 20 %.
    public static func findBanner(_ img: RGBAImage) -> PixelBox? {
        let W = img.width, H = Int(Double(img.height) * 0.2)
        var rows = [Int](repeating: 0, count: H)
        for y in 0..<H { for x in 0..<W where banner(img.rgb(x, y)) { rows[y] += 1 } }
        guard let y0 = rows.firstIndex(where: { Double($0) > Double(W) * 0.2 }) else { return nil }
        var y1 = y0
        while y1 + 1 < H, Double(rows[y1 + 1]) > Double(W) * 0.1 { y1 += 1 }
        if Double(y1 - y0) < 40 * Double(W) / GScreen.refW { return nil }
        var first: Int?, last = 0
        for x in 0..<W {
            var n = 0
            for y in y0...y1 where banner(img.rgb(x, y)) { n += 1 }
            if Double(n) > Double(y1 - y0) * 0.5 { if first == nil { first = x }; last = x }
        }
        guard let x0 = first else { return nil }
        return PixelBox(x0: x0, y0: y0, x1: last, y1: y1)
    }

    /// The red disc with a white ring round it (see yscreen.py find_puck), looked at in 2x2 cells.
    static func findPuck(_ img: RGBAImage, top: Int, bottom: Int) -> (x: Double, y: Double)? {
        let W = img.width, H = img.height
        let w2 = W / 2, h2 = H / 2
        var g = [Bool](repeating: false, count: w2 * h2)
        for cy in 0..<h2 {
            for cx in 0..<w2 {
                var hit = false
                for dy in 0..<2 where !hit {
                    let y = cy * 2 + dy
                    if y < top || y >= bottom { continue }
                    for dx in 0..<2 where red(img.rgb(cx * 2 + dx, y)) { hit = true; break }
                }
                g[cy * w2 + cx] = hit
            }
        }
        let k2 = (Double(W) / GScreen.refW) * (Double(W) / GScreen.refW)
        var seen = [Bool](repeating: false, count: w2 * h2)
        var best: (share: Double, p: (x: Double, y: Double))?
        for start in 0..<(w2 * h2) where g[start] && !seen[start] {
            var stack = [start], n = 0, sx = 0, sy = 0
            var x0 = Int.max, y0 = Int.max, x1 = 0, y1 = 0
            seen[start] = true
            while let c = stack.popLast() {
                let x = c % w2, y = c / w2
                n += 1; sx += x; sy += y
                x0 = min(x0, x); y0 = min(y0, y); x1 = max(x1, x); y1 = max(y1, y)
                for (xx, yy) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
                where xx >= 0 && yy >= 0 && xx < w2 && yy < h2 && g[yy * w2 + xx] && !seen[yy * w2 + xx] {
                    seen[yy * w2 + xx] = true
                    stack.append(yy * w2 + xx)
                }
            }
            let area = Double(n * 4)
            let bw = Double((x1 + 1 - x0) * 2), bh = Double((y1 + 1 - y0) * 2)
            guard area >= puckMin * k2, area <= puckMax * k2, bw / max(1, bh) >= 0.75, bw / max(1, bh) <= 1.33
            else { continue }
            let cx = 2 * Double(sx) / Double(n) + 1, cy = 2 * Double(sy) / Double(n) + 1
            let r = (bw + bh) / 4
            var on = 0, all = 0
            for i in 0..<24 {
                let t = Double(i) * 2 * .pi / 24
                let x = Int(cx + 1.3 * r * cos(t)), y = Int(cy + 1.3 * r * sin(t))
                guard x >= 0, y >= 0, x < W, y < H else { continue }
                all += 1
                if ringWhite(img.rgb(x, y)) { on += 1 }
            }
            let share = Double(on) / Double(max(1, all))
            if share >= 0.6, best == nil || share > best!.share { best = (share, (cx, cy)) }
        }
        return best?.p
    }

    /// Yandex's Russian units turned into the ones GScreen's parsers read: "230 м" -> "230 m",
    /// "Ещё 1 ч 5 мин • 12 км" -> "Ещё 1 h 5 min • 12 km" (yscreen.latin_units).
    public static func latinUnits(_ line: String) -> String {
        var out = line.replacingOccurrences(of: "\u{00a0}", with: " ")
        for (p, u) in units {
            out = p.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: u)
        }
        return out
    }

    private static let units: [(NSRegularExpression, String)] = [
        ("(?<=\\d)\\s*км(?![а-яё])", " km"), ("(?<=\\d)\\s*мин(?![а-яё])", " min"),
        ("(?<=\\d)\\s*ч(?![а-яё])\\.?", " h"), ("(?<=\\d)\\s*м(?![а-яё])", " m"),
    ].map { (try! NSRegularExpression(pattern: $0.0, options: [.caseInsensitive]), $0.1) }
}
