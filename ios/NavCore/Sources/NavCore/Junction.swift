import Foundation

/// The next turn's crossing on the road graph from Google's banner (kind + metres): Swift twin of
/// tools/reference/junction.py (see there). Same order of work and rounding, so both find the same crossing.
public enum Junction {
    public static let keyRes = 0.5
    public static let snapM = 25.0
    public static let headTol = 50.0
    public static let straightMax = 50.0
    public static let armM = 12.0
    public static let exitM = 80.0
    /// kind -> (ideal angle, lowest, highest), degrees clockwise from straight ahead
    static let kinds: [ManeuverKind: (Int, Int, Int)] = [
        .left: (-90, -150, -30), .right: (90, 30, 150), .sharpLeft: (-135, -175, -95),
        .sharpRight: (135, 95, 175), .keepLeft: (-25, -60, -3), .keepRight: (25, 3, 60),
        // v0.7 kinds named by Google's banner
        .slightLeft: (-25, -60, -3), .slightRight: (25, 3, 60), .rampLeft: (-25, -60, -3), .rampRight: (25, 3, 60),
    ]

    public typealias P = (x: Double, y: Double)

    struct Key: Hashable, Comparable {
        var x: Int, y: Int
        static func < (a: Key, b: Key) -> Bool { (a.x, a.y) < (b.x, b.y) }
    }

    static func rnd(_ v: Double) -> Int { Int((v + 0.5).rounded(.down)) }
    static func key(_ p: P) -> Key { Key(x: rnd(p.x / keyRes), y: rnd(p.y / keyRes)) }
    static func dist(_ a: P, _ b: P) -> Double { ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y)).squareRoot() }

    static func unit(_ dx: Double, _ dy: Double) -> P {
        let n = hypot(dx, dy)
        return n > 0 ? (dx / n, dy / n) : (0, 0)
    }

    /// Degrees from u to v, clockwise positive (x east, y north).
    public static func cwAngle(_ u: P, _ v: P) -> Double {
        -atan2(u.x * v.y - u.y * v.x, u.x * v.x + u.y * v.y) * 180 / .pi
    }

    /// Nodes (rounded positions) and their neighbours, from polylines in metres.
    public final class Graph: @unchecked Sendable {
        var pos: [Key: P] = [:]
        var adj: [Key: Set<Key>] = [:]
        var keys: [Key] = []
        var nbrs: [Key: [Key]] = [:]

        public init(_ lines: [[P]]) {
            for ln in lines {
                var prev: Key?
                for p in ln {
                    let k = Junction.key(p)
                    if pos[k] == nil {
                        pos[k] = p
                        adj[k] = []
                    }
                    if let pr = prev, pr != k {
                        adj[pr]!.insert(k)
                        adj[k]!.insert(pr)
                    }
                    prev = k
                }
            }
            keys = adj.keys.sorted()
            for k in keys { nbrs[k] = adj[k]!.sorted() }
        }

        public var isEmpty: Bool { keys.isEmpty }

        func straightOn(_ cur: Key, _ prev: Key) -> Key? {
            let a = pos[prev]!, b = pos[cur]!
            let u = unit(b.x - a.x, b.y - a.y)
            var best: Key?
            var bestT = straightMax
            for n in nbrs[cur]! where n != prev {
                let c = pos[n]!
                let t = abs(cwAngle(u, unit(c.x - b.x, c.y - b.y)))
                if t < bestT {
                    best = n
                    bestT = t
                }
            }
            return best
        }

        func walk(_ cur0: Key, _ prev0: Key, _ length: Double) -> [P] {
            var cur = cur0, prev = prev0
            var pts = [pos[prev]!, pos[cur]!]
            var done = dist(pts[0], pts[1])
            while done < length {
                guard let n = straightOn(cur, prev) else { break }
                done += dist(pos[cur]!, pos[n]!)
                (prev, cur) = (cur, n)
                pts.append(pos[cur]!)
            }
            return pts
        }
    }

    static func pointAt(_ pts: [P], _ m: Double) -> P {
        var done = 0.0
        for i in 0..<max(0, pts.count - 1) {
            let a = pts[i], b = pts[i + 1]
            let d = dist(a, b)
            if done + d >= m && d > 0 {
                let t = (m - done) / d
                return (a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
            }
            done += d
        }
        return pts[pts.count - 1]
    }

    public struct Found {
        public var node: P
        /// Metres along the road from the rider (projected) to the crossing.
        public var dist: Double
        /// Branches, degrees clockwise from straight ahead, ascending.
        public var angles: [Int]
        public var exit: Int
        /// Rider (on the road) -> crossing, then crossing -> exitM along the exit.
        public var path: [P]
        public var exitLine: [P]
    }

    static func snap(_ g: Graph, _ rider: P, _ courseDeg: Double) -> (P, Key, Key)? {
        let h = (x: sin(courseDeg * .pi / 180), y: cos(courseDeg * .pi / 180))
        let cosTol = cos(headTol * .pi / 180)
        var best: (P, Key, Key)?
        var bestS = Double.infinity
        for k in g.keys {
            for n in g.nbrs[k]! where k < n {
                let a = g.pos[k]!, b = g.pos[n]!
                let dx = b.x - a.x, dy = b.y - a.y
                let L2 = dx * dx + dy * dy
                if L2 == 0 { continue }
                let t = max(0, min(1, ((rider.x - a.x) * dx + (rider.y - a.y) * dy) / L2))
                let q = (x: a.x + dx * t, y: a.y + dy * t)
                let d = dist(q, rider)
                if d > snapM { continue }
                let c = (dx * h.x + dy * h.y) / L2.squareRoot()
                if abs(c) < cosTol { continue }
                let s = d + 20 * (1 - abs(c))
                if s < bestS {
                    bestS = s
                    best = c >= 0 ? (q, n, k) : (q, k, n)
                }
            }
        }
        return best
    }

    /// Google's next turn (kind, distM) on the graph, or nil. onStreet(exitLine): metres the exit runs from the street
    /// Google's banner names, nil when not along it (RoadNames.onStreet); the branch that way closest to that street,
    /// at any crossing near distM, wins over the nearer crossing (junction.py find).
    public static func find(_ g: Graph, rider: P, courseDeg: Double, kind: ManeuverKind, distM: Double,
                            onStreet: (([P]) -> Double?)? = nil) -> Found? {
        guard let spec = kinds[kind], distM >= 0, let s = snap(g, rider, courseDeg) else { return nil }
        let (ideal, lo, hi) = spec
        let q = s.0
        var cur = s.1, prev = s.2
        let tol = max(20.0, 0.2 * distM)
        var path: [P] = [q, g.pos[cur]!]
        var travelled = dist(q, g.pos[cur]!)
        var found: [(Double, Key, Key, Int)] = []
        for _ in 0..<4000 {
            if g.nbrs[cur]!.count >= 3 { found.append((travelled, cur, prev, path.count - 1)) }
            if travelled > distM + tol { break }
            guard let n = g.straightOn(cur, prev) else { break }
            travelled += dist(g.pos[cur]!, g.pos[n]!)
            (prev, cur) = (cur, n)
            path.append(g.pos[cur]!)
        }
        let order = found.enumerated().sorted {
            let a = (abs($0.element.0 - distM), $0.element.0, $0.offset)
            let b = (abs($1.element.0 - distM), $1.element.0, $1.offset)
            return a < b
        }.map(\.element)
        var fallback: Found?
        var named: (Double, Found)?
        for (t, node, before, idx) in order {
            if abs(t - distM) > tol { break }
            let here = g.pos[node]!
            let back = pointAt(Array(path[0...idx].reversed()), armM)
            let u = unit(here.x - back.x, here.y - back.y)
            var arms: [(Int, Key)] = []
            for n in g.nbrs[node]! where n != before {
                let end = pointAt(g.walk(n, node, armM), armM)
                arms.append((rnd(cwAngle(u, unit(end.x - here.x, end.y - here.y))), n))
            }
            arms.sort { ($0.0, $0.1) < ($1.0, $1.1) }
            let ways = arms.enumerated().filter { $0.element.0 >= lo && $0.element.0 <= hi }
                .map { (abs($0.element.0 - ideal), $0.offset) }.sorted { $0 < $1 }
            guard let first = ways.first else { continue }
            let make = { (i: Int) in
                Found(node: here, dist: t, angles: arms.map(\.0), exit: i, path: Array(path[0...idx]),
                      exitLine: g.walk(arms[i].1, node, exitM))
            }
            guard let onStreet else { return make(first.1) }
            for (_, i) in ways {
                let j = make(i)
                if let off = onStreet(j.exitLine), named.map({ off < $0.0 }) ?? true { named = (off, j) }
                if fallback == nil && i == first.1 { fallback = j }
            }
        }
        return named?.1 ?? fallback
    }
}
