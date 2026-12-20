import Foundation

/// Apple Maps (and OSM) as the watch's map picture, placed by Google's geometry. Twin of tools/reference/blend.py:
/// Google's route cells stay on top, the turn and the metres come from Google only; the background is a class map
/// of the world (WorldMap) seen through the OSM/Apple fit (anchor metres -> Google screen metres).
public enum Blend {
    public static let resM = 2.0
    public static let size = Int(AppleRoads.tileM * Double(AppleRoads.grid) / resM)
    static let roadHalfM = 3.0
    static let building = (42, 58, 82)
    static let buildingTol = 10
    /// Of 9 samples: one alone drew every alley as a full cell (a jumble on the watch).
    static let roadMin = 3

    /// Classes (0 ground, 1 building, 2 road) on a north-up grid centred on (lat0, lon0); row 0 is the north edge.
    public final class WorldMap: @unchecked Sendable {
        public let lat0: Double, lon0: Double, size: Int, res: Double
        public var c: [UInt8]

        public init(lat0: Double, lon0: Double, size: Int = Blend.size, res: Double = Blend.resM) {
            (self.lat0, self.lon0, self.size, self.res) = (lat0, lon0, size, res)
            c = [UInt8](repeating: 0, count: size * size)
        }

        func cell(_ e: Double, _ n: Double) -> (Int, Int) {
            let h = Double(size) * res / 2
            return (Int(((e + h) / res).rounded(.down)), Int(((h - n) / res).rounded(.down)))
        }

        func at(_ e: Double, _ n: Double) -> UInt8 {
            let (i, j) = cell(e, n)
            return i >= 0 && i < size && j >= 0 && j < size ? c[j * size + i] : 0
        }

        /// One Apple picture (dark muted, north up, AppleRoads.tileM across) centred on (lat, lon).
        public func addApple(_ img: RGBAImage, lat: Double, lon: Double) {
            let W = img.width, H = img.height
            let k = AppleRoads.tileM / Double(W)
            let (oe, on) = Osm.enu(lat, lon, lat0, lon0)
            for y in 0..<H {
                for x in 0..<W {
                    let p = img.rgb(x, y)
                    let v: UInt8
                    if AppleRoads.dark(p) {
                        v = 2
                    } else if abs(p.0 - building.0) + abs(p.1 - building.1) + abs(p.2 - building.2) <= buildingTol {
                        v = 1
                    } else {
                        continue
                    }
                    let (i, j) = cell(oe + (Double(x) + 0.5 - Double(W) / 2) * k, on + (Double(H) / 2 - Double(y) - 0.5) * k)
                    if i >= 0, i < size, j >= 0, j < size, v > c[j * size + i] { c[j * size + i] = v }
                }
            }
        }

        /// (lat, lon) road lines (OpenStreetMap), roadHalfM each side.
        public func addWays(_ ways: [[(lat: Double, lon: Double)]]) {
            let r = max(0, Int(roadHalfM / res))
            for w in ways {
                let pts = w.map { Osm.enu($0.lat, $0.lon, lat0, lon0) }
                for (a, b) in zip(pts, pts.dropFirst()) {
                    let steps = max(1, Int(hypot(b.x - a.x, b.y - a.y) / (res / 2)))
                    for s in 0...steps {
                        let t = Double(s) / Double(steps)
                        let (i, j) = cell(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
                        for dj in -r...r {
                            for di in -r...r where i + di >= 0 && i + di < size && j + dj >= 0 && j + dj < size {
                                c[(j + dj) * size + i + di] = 2
                            }
                        }
                    }
                }
            }
        }
    }

    static func decode(_ data: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(Raster.grid * Raster.grid)
        for b in data { out += [UInt8](repeating: b >> 6, count: Int(b & 63) + 1) }
        return out
    }

    /// The watch picture: world classes through Google's view, Google's route on top (and Google's roads where the
    /// world has none). sim: anchor metres -> Google screen metres; anchor: the fit frame's (lat, lon);
    /// metresPerPx: Google metres per reference pixel.
    public static func compose(google: [UInt8], world: WorldMap, sim: Osm.Sim, anchor: (lat: Double, lon: Double),
                               metresPerPx: Double, zoom: Double = 1,
                               me: (x: Int, y: Int) = Raster.me) -> [UInt8]? {
        let gc = decode(google)
        guard gc.count == Raster.grid * Raster.grid else { return nil }
        let inv = sim.inverse
        let (ae, an) = Osm.enu(anchor.lat, anchor.lon, world.lat0, world.lon0)
        let mpw = metresPerPx * GScreen.refW / (Double(Raster.fitPx) * zoom)
        var out = [UInt8](repeating: 0, count: gc.count)
        let (cx, cy, r) = Raster.circle
        for j in 0..<Raster.grid {
            for i in 0..<Raster.grid {
                let X = i * Raster.cell + Raster.cell / 2, Y = j * Raster.cell + Raster.cell / 2 // circle test only
                if (X - cx) * (X - cx) + (Y - cy) * (Y - cy) > r * r { continue }
                let gv = gc[j * Raster.grid + i]
                if gv == 3 { out[j * Raster.grid + i] = 3; continue }
                // a watch cell spans several world cells: sub x sub samples, a road wins with roadMin, a building with half
                var cnt = [0, 0, 0]
                let sub = Raster.sub, cell = Double(Raster.cell)
                for sj in 0..<sub {
                    for si in 0..<sub {
                        let wx = Double(i) * cell + Double(2 * si + 1) * cell / Double(2 * sub)
                        let wy = Double(j) * cell + Double(2 * sj + 1) * cell / Double(2 * sub)
                        let p = inv.apply((wx - Double(me.x)) * mpw, (Double(me.y) - wy) * mpw)
                        cnt[Int(world.at(p.x + ae, p.y + an))] += 1
                    }
                }
                let v: UInt8 = cnt[2] >= roadMin ? 2 : cnt[1] * 2 >= sub * sub ? 1 : 0
                out[j * Raster.grid + i] = v == 0 && gv == 2 ? 2 : v
            }
        }
        let data = Raster.encode(out)
        return data.count <= Raster.maxBytes ? data : nil
    }
}
