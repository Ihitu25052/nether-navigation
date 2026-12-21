import Foundation

/// The instruction line for the top of the watch (contract v0.6 GUIDE), in Vietnamese. Swift twin of
/// tools/reference/vi_guide.py (byte-compared through vi-guide-golden.json).
///
/// Google's banner (read from the screen) or Apple's step text goes in; Russian street names come out in Latin letters
/// with the street kind in Vietnamese in front ("ул. Кольская" -> "phố Kolskaya"), and a verb from the arrow is put in
/// front when the banner has none ("về phía ..." -> "Đi thẳng về phía ...").
public enum ViGuide {
    public static let guideMax = 120

    static let lat: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "yo", "ж": "zh", "з": "z", "и": "i",
        "й": "y", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t",
        "у": "u", "ф": "f", "х": "kh", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "shch", "ъ": "", "ы": "y", "ь": "",
        "э": "e", "ю": "yu", "я": "ya", "і": "i", "ї": "yi", "є": "ye", "ґ": "g"]

    static let kinds: [(String, String)] = [
        ("улица", "phố"), ("ул.", "phố"), ("ул", "phố"), ("проспект", "đại lộ"), ("просп.", "đại lộ"),
        ("пр-т", "đại lộ"), ("бульвар", "đại lộ"), ("бул.", "đại lộ"), ("б-р", "đại lộ"), ("шоссе", "xa lộ"),
        ("ш.", "xa lộ"), ("переулок", "ngõ"), ("пер.", "ngõ"), ("проезд", "đường nhánh"), ("пр.", "đường nhánh"),
        ("набережная", "bờ kè"), ("наб.", "bờ kè"), ("площадь", "quảng trường"), ("пл.", "quảng trường"),
        ("тупик", "ngõ cụt"), ("аллея", "lối đi"), ("мост", "cầu"), ("тоннель", "hầm"), ("дорога", "đường")]

    public static let verbs: [Int: String] = [
        0: "Đi thẳng", 1: "Rẽ trái", 2: "Rẽ phải", 3: "Giữ bên trái", 4: "Giữ bên phải", 5: "Rẽ gấp trái",
        6: "Rẽ gấp phải", 7: "Quay đầu", 8: "Vào vòng xuyến", 9: "Đến nơi", 10: "Chếch trái", 11: "Chếch phải",
        12: "Nhập làn", 13: "Vào lối rẽ bên trái", 14: "Vào lối rẽ bên phải", 15: "Lên phà",
        16: "Điểm đến bên trái", 17: "Điểm đến bên phải"]

    private static func re(_ p: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: [.caseInsensitive])
    }

    static let enRe = re("^(?:turn|keep|bear|continue|head|make|take|merge|exit|go|slight|sharp|at|use|stay|arrive)\\b(.*)$")
    static let enRoadRe = re("\\b(onto|on|to|toward|towards|into|at)\\s+(.+)$")
    static let verbRe = re("^(?:đi |rẽ|quay|chếch|giữ|nhập|tiếp tục|vào |ra |tại |ở |đến|tới|theo|bám|lên|xuống|hướng về)")
    static let towardRe = re("^(?:về phía|hướng về|toward|towards)\\s+")
    static let cyr = re("[\\u0400-\\u04FF]")
    static let viLetter = re("[\\u00C0-\\u024F\\u1E00-\\u1EFF]")
    static let numRe = re("^[\\d\\-–.,]+$")

    static func has(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    static func groups(_ r: NSRegularExpression, _ s: String) -> [String?]? {
        guard let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } }
    }

    static func words(_ s: String) -> [String] {
        s.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    public static func translit(_ word: String) -> String {
        var out = ""
        for ch in word {
            let lo = Character(String(ch).lowercased())
            if let t = lat[lo] {
                out += ch != lo && !t.isEmpty ? t.prefix(1).uppercased() + t.dropFirst() : t
            } else {
                out.append(ch)
            }
        }
        return out
    }

    static func kind(_ token: String) -> String? {
        let lo = token.lowercased()
        return kinds.first { $0.0 == lo }?.1
    }

    /// Every run of Russian words: its street kind moved in front in Vietnamese, the rest in Latin letters.
    /// "ул." as OCR misreads it before a Russian name ("у.", "yл.", "yn." with Latin letters) (vi_guide._UL_FIX).
    static let ulFix = try! NSRegularExpression(pattern: "(?<![\\w])[yуYУ][лnЛN]?\\.(?=\\s+[\\u0400-\\u04FF])")

    public static func street(_ text: String) -> String {
        let fixed = ulFix.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                   withTemplate: "ул.")
        let ws = words(fixed)
        var out: [String] = []
        var i = 0
        while i < ws.count {
            if !has(cyr, ws[i]) {
                out.append(ws[i])
                i += 1
                continue
            }
            var j = i
            while j < ws.count && (has(cyr, ws[j]) || has(numRe, ws[j])) {
                j += 1
                if ws[j - 1].hasSuffix(",") || ws[j - 1].hasSuffix(";") { break } // "Ярославское ш., МКАД": two names
            }
            var run = Array(ws[i..<j])
            var trail = ""
            if let l = run.last?.last, l == "," || l == ";" {
                trail = String(l)
                run[run.count - 1] = String(run[run.count - 1].dropLast())
            }
            var k: String?
            var rest: [String] = []
            for w in run {
                if k == nil, let v = kind(w) { k = v } else { rest.append(translit(w)) }
            }
            let name = rest.joined(separator: " ")
            let piece = (k != nil && !name.isEmpty) ? "\(k!) \(name)" : (k ?? name)
            out.append(piece + trail)
            i = j
        }
        return out.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// At most limit bytes of UTF-8, cut at a whole letter (code point).
    public static func cut(_ text: String, limit: Int = guideMax) -> String {
        if text.utf8.count <= limit { return text }
        var out = ""
        var n = 0
        for u in text.unicodeScalars {
            let c = String(u).utf8.count
            if n + c > limit { break }
            out.unicodeScalars.append(u)
            n += c
        }
        return out
    }

    /// The line for the watch: Google's/Apple's instruction, Russian names in Latin, a verb in front if none.
    /// kind: contract MANEUVER kind (0 straight ... 9 arrive).
    public static func guide(instruction: String, road: String, kind: Int, exit: Int = 0) -> String {
        var t = words(instruction).joined(separator: " ")
        if t.isEmpty { t = words(road).joined(separator: " ") }
        if let en = groups(enRe, t) {
            let rest = en[1] ?? ""
            if let r = groups(enRoadRe, rest), let prep = r[1], let road = r[2] {
                t = (prep.lowercased().hasPrefix("toward") ? "về phía " : "") + road
            } else {
                t = ""
            }
        }
        t = street(t)
        var verb = verbs[kind] ?? ""
        if kind == 8 && exit > 0 { verb += ", lối ra thứ \(exit)" }
        var out: String
        if t.isEmpty {
            out = verb
        } else if has(towardRe, t) {
            out = verb.isEmpty ? t : "\(verb) \(t.prefix(1).lowercased())\(t.dropFirst())"
        } else if has(verbRe, t) {
            out = t
        } else if !verb.isEmpty && kind != 9 {
            out = "\(verb) \(kind == 0 ? "theo" : "vào") \(t)"
        } else {
            out = verb.isEmpty ? t : "\(verb): \(t)"
        }
        out = out.trimmingCharacters(in: .whitespaces)
        return cut(out.prefix(1).uppercased() + out.dropFirst())
    }

    /// One banner line read twice (Vietnamese, then Russian letters): the Vietnamese reading, with its tail taken from
    /// the Russian reading where that tail is all Russian words. A word with Vietnamese letters is never replaced.
    public static func mergeOcr(vi: String, ru: String) -> String {
        let vw = words(vi), rw = words(ru)
        let lastVi = vw.indices.last { has(viLetter, vw[$0]) } ?? -1
        var i = lastVi + 1
        while i < rw.count {
            let tail = Array(rw[i...])
            if tail.allSatisfy({ has(cyr, $0) || has(numRe, $0) }) && has(cyr, tail[0]) {
                return (Array(vw.prefix(i)) + tail).joined(separator: " ")
            }
            i += 1
        }
        return vi
    }

    static let kRound = re("vòng xuyến|bùng binh|vòng xoay|roundabout|rotary")
    static let kExit = re("lối ra (?:thứ )?(\\d+)|(\\d+)\\s*(?:st|nd|rd|th)\\s+exit|exit\\s+(\\d+)")
    static let kUturn = re("quay đầu|quay lại|u-turn|make a u")
    static let kFerry = re("\\bphà\\b|ferry")
    static let kDest = re("(?:điểm đến|đích|destination).*(?:bên|on the)\\s+(trái|phải|left|right)")
    static let kMerge = re("nhập (?:vào|làn)|\\bmerge")
    static let kRamp = re("lối ra|đường dẫn|lối nhánh|\\bramp\\b|take the exit|\\bexit\\b")
    static let kKeep = re("giữ (?:bên |làn )?(?:trái|phải)|đi (?:theo )?làn (?:bên )?(?:trái|phải)|keep (?:left|right)|\\bfork")
    static let kSlight = re("chếch|hơi (?:rẽ|sang)|slight|\\bbear\\b")
    static let kSharp = re("gấp|gắt|ngoặt|sharp")
    static let kTurn = re("\\brẽ|quẹo|\\bturn\\b")
    static let kLeft = re("trái|\\bleft\\b")
    static let kRight = re("phải|\\bright\\b")

    /// The maneuver named by Google's banner (or a step's text), finer than the arrow read off the icon (straight /
    /// left / right only): slight, sharp, U-turn, roundabout exit, merge, ramp, keep/fork, ferry, destination side.
    /// (kind, roundabout exit); (arrow, 0) when the text names none. Twin of vi_guide.banner_kind.
    public static func bannerKind(_ text: String, arrow: ManeuverKind?) -> (ManeuverKind?, Int) {
        let t = words(text).joined(separator: " ")
        let side: String? = has(kLeft, t) ? "left" : has(kRight, t) ? "right"
            : (arrow == .left ? "left" : arrow == .right ? "right" : nil)
        if has(kRound, t) {
            let n = groups(kExit, t).flatMap { $0.dropFirst().compactMap { $0.flatMap { Int($0) } }.first } ?? 0
            return (.roundabout, n)
        }
        if has(kUturn, t) { return (.uturn, 0) }
        if has(kFerry, t) { return (.ferry, 0) }
        if let g = groups(kDest, t), let s = g[1] {
            return (["trái", "left"].contains(s.lowercased()) ? .destLeft : .destRight, 0)
        }
        if has(kMerge, t) { return (.merge, 0) }
        if let side {
            for (r, k) in [(kKeep, "keep_"), (kRamp, "ramp_"), (kSlight, "slight_"), (kSharp, "sharp_"), (kTurn, "")]
            where has(r, t) {
                return (ManeuverKind(rawValue: k + side), 0)
            }
        }
        return (arrow, 0)
    }
}
