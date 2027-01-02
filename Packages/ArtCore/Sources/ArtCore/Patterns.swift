import Foundation

/// What a surface is made of.
///
/// Nothing is stored but a number and a size for each point. The stones, bricks and planks are worked
/// out while drawing, so they are sharp from any distance and go with any color. `Shaders.metal` has
/// the same sums, for the screen. Here they are for what leaves the app, and for tests.
public enum Pattern: UInt8, CaseIterable, Codable, Sendable {
    case plain = 0
    case stone, blocks, mossy, bricks
    case marble, wood, planks, tiles
    case checks, shingles, cloth, brocade
    case hammered, ground, cracked

    public init(_ s: PointSurface) { self = Pattern(rawValue: s.pattern & 63) ?? .plain }

    /// A size from a byte: 128 is 1, and every 12 more is twice as big.
    public static func size(_ grain: UInt8) -> Float { exp2((Float(grain) - 128) / 12) }
    static func steps(for times: Float) -> Int { Int((log2(max(times, 1e-6)) * 12).rounded()) }
    public static func grain(_ size: Float) -> UInt8 { UInt8(clamping: 128 + steps(for: size)) }
    /// Right for a shape fresh from the Add button, about six rows of bricks high.
    public static let usualGrain = grain(0.3)

    /// The finish that suits it, unless someone has chosen another.
    public var usualFinish: Finish {
        switch self {
        case .marble, .tiles, .checks: .shiny
        case .wood, .planks, .shingles: .satin
        case .hammered: .metal
        default: .clay
        }
    }

    /// A color that looks like the real thing, as a place to start.
    public var usualColor: PointColor? {
        switch self {
        case .plain: nil
        case .stone, .cracked: PointColor(142, 145, 150, 255)
        case .blocks, .mossy: PointColor(172, 160, 142, 255)
        case .bricks: PointColor(168, 82, 60, 255)
        case .marble, .tiles, .checks: PointColor(236, 233, 226, 255)
        case .wood, .planks: PointColor(142, 94, 62, 255)
        case .shingles: PointColor(74, 77, 84, 255)
        case .cloth, .brocade: PointColor(198, 54, 46, 255)
        case .hammered: PointColor(236, 182, 56, 255)
        case .ground: PointColor(104, 92, 66, 255)
        }
    }

    // MARK: Which way the grain runs

    /// Whether it runs along something, as wood does.
    private var hasDirection: Bool { self == .wood || self == .planks }

    /// The number to store for a shape this big, with wood running the long way.
    func along(_ size: Vec3) -> UInt8 {
        guard hasDirection else { return rawValue }
        let axis: UInt8 = size.x >= size.y && size.x >= size.z ? 0 : size.y >= size.z ? 1 : 2
        return rawValue | axis << 6
    }

    /// The same once the shape has been turned for good.
    static func turned(_ stored: UInt8, by m: Mat4) -> UInt8 {
        guard Pattern(rawValue: stored & 63)?.hasDirection == true else { return stored }
        let c = [m.c0, m.c1, m.c2][min(Int(stored >> 6), 2)], a = Vec3(abs(c.x), abs(c.y), abs(c.z))
        let axis: UInt8 = a.x >= a.y && a.x >= a.z ? 0 : a.y >= a.z ? 1 : 2
        return stored & 63 | axis << 6
    }

    // MARK: How it looks

    /// What a spot on the surface looks like.
    public struct Look: Equatable, Sendable {
        /// Multiplies the color. Linear.
        public var tint = Vec3.one
        /// Takes over from the color, for mortar and moss, by `share`.
        public var other = Vec3.zero
        public var share: Float = 0
        /// How far it stands out, in parts of the size.
        public var height: Float = 0
        /// Added to the roughness.
        public var rough: Float = 0
    }

    private static func hash(_ x: Float, _ y: Float, _ z: Float) -> Float {
        var h = UInt32(bitPattern: Int32(x)) &* 0x9E37_79B1 ^ UInt32(bitPattern: Int32(y)) &* 0x85EB_CA77 ^ UInt32(bitPattern: Int32(z)) &* 0xC2B2_AE3D
        h = (h ^ h >> 15) &* 0x2C1B_3C6D
        h = (h ^ h >> 12) &* 0x297A_2D39
        return Float((h ^ h >> 15) & 0xFFFF) / 65535
    }

    private static func noise(_ p: Vec3) -> Float {
        let i = Vec3(floor(p.x), floor(p.y), floor(p.z)), f = p - i, u = f * f * (Vec3(repeating: 3) - f * 2)
        func at(_ x: Float, _ y: Float, _ z: Float) -> Float { hash(i.x + x, i.y + y, i.z + z) }
        let a = mix(mix(at(0, 0, 0), at(1, 0, 0), u.x), mix(at(0, 1, 0), at(1, 1, 0), u.x), u.y)
        let b = mix(mix(at(0, 0, 1), at(1, 0, 1), u.x), mix(at(0, 1, 1), at(1, 1, 1), u.x), u.y)
        return mix(a, b, u.z)
    }

    private static func cloud(_ p: Vec3) -> Float {
        noise(p) * 0.5 + noise(p * 2.03 + Vec3(repeating: 7.1)) * 0.27 + noise(p * 4.1 + Vec3(repeating: 3.7)) * 0.15
            + noise(p * 8.3 + Vec3(repeating: 1.3)) * 0.08
    }

    /// The distance to the nearest joint between cells, as it runs across the surface, and a number of
    /// its own for each cell.
    ///
    /// Cells fill space, so the joints on one side of a wall meet those on the next.
    private static func cells(_ p: Vec3, _ n: Vec3, _ size: Vec3, offset: Float) -> (edge: Float, own: Float, id: Vec3) {
        let row = floor(p.y / size.y)
        var q = p / size
        q.x += offset * row + hash(row, 3, 1) * offset * 0.3
        q.z += offset * row + hash(row, 5, 2) * offset * 0.3
        let id = Vec3(floor(q.x), row, floor(q.z)), f = q - id
        var edge = Float.infinity
        for a in 0..<3 {
            // A joint that lies flat in the surface isn't a line on it.
            let slope = max(1 - n[a] * n[a], 0).squareRoot()
            edge = min(edge, min(f[a], 1 - f[a]) * size[a] / max(slope, 1e-3) + (slope < 0.25 ? 9 : 0))
        }
        return (edge, hash(id.x, id.y, id.z), id)
    }

    /// Round stones of any shape: how near the closest two middles are.
    private static func pebbles(_ p: Vec3) -> (near: Float, next: Float, own: Float) {
        let i = Vec3(floor(p.x), floor(p.y), floor(p.z))
        var best = Float.infinity, next = Float.infinity, own: Float = 0
        for x in -1...1 { for y in -1...1 { for z in -1...1 {
            let c = i + Vec3(Float(x), Float(y), Float(z))
            let m = c + Vec3(hash(c.x, c.y, c.z), hash(c.y, c.z, c.x + 9), hash(c.z, c.x, c.y + 17)), d = (m - p).length
            if d < best { (next, best, own) = (best, d, hash(c.x, c.y + 5, c.z)) } else if d < next { next = d }
        } } }
        return (best, next, own)
    }

    /// - Parameters:
    ///   - p: the place, counted in sizes of the pattern.
    ///   - n: which way the surface faces.
    ///   - up: how much it faces the sky.
    public func look(at p: Vec3, facing n: Vec3, up: Float, axis: Int = 1) -> Look {
        var out = Look()
        // Along the grain first, for wood.
        func alongGrain(_ v: Vec3) -> Vec3 { axis == 0 ? Vec3(v.x, v.y, v.z) : axis == 1 ? Vec3(v.y, v.z, v.x) : Vec3(v.z, v.x, v.y) }
        switch self {
        case .plain:
            break
        case .stone:
            let a = Self.cloud(p * 0.7), b = Self.cloud(p * 2.6 + Vec3(repeating: 11))
            let crease = smoothstep(0, 0.09, abs(a - 0.47))
            out.tint = Vec3(repeating: 0.62 + 0.75 * b) * (0.72 + 0.28 * crease)
            out.height = a * 0.5 + b * 0.28 + crease * 0.05
        case .cracked:
            let w = Vec3(Self.noise(p * 1.7), Self.noise(p * 1.7 + Vec3(repeating: 5)), Self.noise(p * 1.7 + Vec3(repeating: 9))) * 0.5
            let c = Self.pebbles(p * 0.8 + w), edge = c.next - c.near, fine = Self.cloud(p * 3)
            let open = smoothstep(0.015, 0.09, edge)
            out.tint = Vec3(repeating: (0.8 + 0.3 * c.own) * (0.75 + 0.5 * fine) * (0.28 + 0.72 * open))
            out.height = open * 0.16 + fine * 0.07
        case .blocks, .mossy:
            let c = Self.cells(p, n, Vec3(1.9, 1, 1.9), offset: 0.5), fine = Self.cloud(p * 2.3), wear = Self.cloud(p * 0.5)
            let e = c.edge + (fine - 0.5) * 0.06
            let open = smoothstep(0.015, 0.05, e), round = smoothstep(0, 0.2, e)
            let warm = Self.hash(c.id.z, c.id.x, c.id.y + 31)
            out.tint = Vec3(1 + 0.05 * (warm - 0.5), 1, 1 - 0.1 * (warm - 0.5)) * ((0.68 + 0.5 * c.own) * (0.66 + 0.68 * fine) * (0.8 + 0.4 * wear) * (0.3 + 0.7 * open))
            out.height = round * 0.16 + fine * 0.09 + c.own * 0.03
            if self == .mossy {
                // It grows where water stays: on top of things, and in the joints.
                let m = smoothstep(0.5, 0.72, Self.cloud(p * 0.9 + Vec3(repeating: 4)) + max(up, 0) * 0.42 + (1 - round) * 0.14 - 0.06)
                let leaf = Self.cloud(p * 7)
                out.share = m
                out.other = Vec3(0.055, 0.105, 0.022) * (0.45 + 1.4 * leaf)
                out.height += m * (0.05 + leaf * 0.09)
            }
        case .bricks:
            let c = Self.cells(p, n, Vec3(2.1, 0.72, 2.1), offset: 0.5), fine = Self.cloud(p * 3.3)
            let e = c.edge + (fine - 0.5) * 0.035, open = smoothstep(0.03, 0.065, e)
            let hue = Self.hash(c.id.z, c.id.x, c.id.y + 31)
            out.tint = Vec3(1, 0.85 + 0.3 * hue, 0.8 + 0.4 * hue) * ((0.55 + 0.75 * c.own) * (0.72 + 0.56 * fine))
            out.share = 1 - open
            out.other = Vec3(0.30, 0.27, 0.23) * (0.5 + 0.9 * fine)
            out.height = open * 0.11 + fine * 0.05
        case .marble:
            let a = Self.cloud(p * 0.55), b = Self.cloud(p * 1.3 + Vec3(repeating: 21))
            let wave = abs(sin((p.x + p.y * 0.7 + p.z * 0.5) * 0.8 + a * 9)), thin = abs(sin((p.x * 0.6 - p.y + p.z) * 1.7 + b * 11))
            let vein = pow(1 - wave, 5) * (0.45 + 1.1 * b) + pow(1 - thin, 9) * 0.45
            let v = clamp(vein, 0, 1)
            out.tint = Vec3(1 - 0.66 * v, 1 - 0.64 * v, 1 - 0.58 * v) * (0.84 + 0.3 * a)
        case .wood:
            let q = alongGrain(p), bend = Self.noise(Vec3(q.x * 0.35, 0, 0)) * 0.5
            out = Self.timber(q, seed: 0, bend: bend)
        case .planks:
            let q = alongGrain(p), m = alongGrain(n)
            let c = Self.cells(Vec3(q.y, 0.5, q.z), Vec3(m.y, 0, m.z), Vec3(1, 1e4, 1), offset: 0)
            // Every board ends somewhere else.
            let board = Self.hash(c.id.x, 2, c.id.z), along = q.x / 7 + board, part = floor(along), end = min(along - part, 1 - along + part) * 7
            let m2 = Self.hash(c.id.x, part, c.id.z)
            let e = min(c.edge, end), open = smoothstep(0.012, 0.04, e)
            out = Self.timber(q + Vec3(0, m2 * 17, m2 * 31), seed: m2, bend: 0)
            out.tint *= (0.62 + 0.62 * m2) * (0.22 + 0.78 * open)
            out.height = out.height * 0.6 + smoothstep(0, 0.09, e) * 0.1
        case .tiles, .checks:
            let c = Self.cells(p, n, Vec3(1, 1, 1), offset: 0), fine = Self.cloud(p * 2.1), open = smoothstep(0.012, 0.03, c.edge)
            let veins = Self.cloud(p * 1.1 + Vec3(repeating: c.own * 40))
            var shade = 0.84 + 0.2 * c.own + 0.22 * (veins - 0.5)
            if self == .checks {
                let sum = c.id.x + (abs(n.y) > 0.7 ? 0 : c.id.y) + c.id.z
                if sum - 2 * floor(sum / 2) > 0.5 { shade *= 0.13 }
            }
            out.tint = Vec3(repeating: shade)
            out.share = 1 - open
            out.other = Vec3(0.075, 0.07, 0.065) * (0.6 + 0.8 * fine)
            out.height = smoothstep(0, 0.045, c.edge) * 0.035
            out.rough = (1 - open) * 0.6 + (fine - 0.5) * 0.14
        case .shingles:
            let u = abs(n.x) < abs(n.z) ? p.x : p.z, v = abs(n.y) > 0.94 ? (abs(n.x) < abs(n.z) ? p.z : p.x) : p.y
            let row = floor(v / 0.62), s = u + 0.5 * (row - 2 * floor(row / 2)), i = floor(s), x = s - i - 0.5, y = v / 0.62 - row
            // Round at the bottom, and tucked under the one above at the top.
            let low = 0.34 - (max(0, 0.25 - x * x)).squareRoot() * 0.66, isNext = y < low
            let own = isNext ? Self.hash(i + (x > 0 ? 1 : 0) + 40, row - 1, 2) : Self.hash(i, row, 2), fine = Self.cloud(p * 3.1)
            let edge = isNext ? (low - y) * 0.62 : min((y - low) * 0.62, 0.5 - abs(x))
            out.tint = Vec3(repeating: (0.62 + 0.6 * own) * (0.75 + 0.5 * fine) * (0.3 + 0.7 * smoothstep(0, 0.06, isNext ? edge * 0.35 : edge)))
            out.height = isNext ? -0.02 - y * 0.1 : 0.16 - y * 0.12 + fine * 0.03
        case .cloth, .brocade:
            let u = abs(n.x) < abs(n.z) || abs(n.y) > 0.8 ? p.x : p.z, v = abs(n.y) > 0.8 ? p.z : p.y
            let weave = sin(u * 62) * sin(v * 62), fold = Self.cloud(p * 0.6)
            out.tint = Vec3(repeating: (0.82 + 0.36 * fold) * (0.95 + 0.06 * weave))
            out.height = weave * 0.004 + fold * 0.1
            if self == .brocade {
                let m = Self.flower(u, v)
                out.share = m * 0.82
                out.other = Vec3(0.62, 0.34, 0.07) * (0.72 + 0.5 * Self.noise(p * 9))
                out.height += m * 0.012
                out.rough = m * -0.35
            }
        case .hammered:
            let c = Self.pebbles(p * 2.2), deep = c.near * c.near
            out.tint = Vec3(repeating: 0.86 + 0.24 * c.own)
            out.height = deep * 0.11
            out.rough = (Self.noise(p * 3) - 0.5) * 0.12
        case .ground:
            let a = Self.cloud(p * 0.8), b = Self.cloud(p * 5), c = Self.pebbles(p * 1.5)
            let green = smoothstep(0.46, 0.62, a + max(up, 0) * 0.06)
            out.tint = Vec3(repeating: (0.5 + 0.95 * b) * (0.75 + 0.4 * c.own))
            out.share = green * 0.85
            out.other = Vec3(0.06, 0.115, 0.025) * (0.35 + 1.5 * b)
            out.height = a * 0.3 + b * 0.16 + (1 - smoothstep(0.1, 0.4, c.near)) * 0.08 * (1 - green)
        }
        return out
    }

    /// Lines that run along, close together, and the rings they come from.
    private static func timber(_ q: Vec3, seed: Float, bend: Float) -> Look {
        let wave = cloud(Vec3(q.x * 0.22, q.y * 0.8, q.z * 0.8) + Vec3(repeating: seed * 13))
        let across = Vec2(q.y + bend + wave * 0.9, q.z + bend * 0.7 + wave * 0.6).length
        let t = across * 3.2, ring = t - floor(t), line = smoothstep(0, 0.75, ring) * (1 - smoothstep(0.82, 1, ring))
        let fiber = noise(Vec3(q.x * 0.9, q.y * 15, q.z * 15))
        var out = Look()
        out.tint = Vec3(1, 0.96 + 0.05 * line, 0.92 + 0.1 * line) * ((0.6 + 0.42 * line) * (0.74 + 0.46 * fiber) * (0.82 + 0.4 * wave))
        out.height = line * 0.03 + fiber * 0.035
        return out
    }

    /// A flower in a pointed frame, over and over, as on a king's cloth.
    private static func flower(_ u: Float, _ v: Float) -> Float {
        let w = 1.25 as Float, h = 1.9 as Float, row = floor(v / h * 2), s = u / w + 0.5 * (row - 2 * floor(row / 2))
        let x = (s - floor(s) - 0.5) * w, y = (v / h * 2 - row - 0.5) * h / 2
        let r = Vec2(x, y * 0.9).length, a = atan2(y * 0.9, x)
        let petals = 0.2 + 0.11 * cos(a * 6), heart = 1 - smoothstep(petals - 0.02, petals + 0.01, r), eye = smoothstep(0.05, 0.075, r)
        // Two waves that swing apart and together make the frame.
        let t = u / w * 2 * .pi, sway = cos(v / h * 2 * .pi) * 0.5
        let one = abs(sin(t * 0.5 + sway * 1.5)), two = abs(sin(t * 0.5 - sway * 1.5 + .pi / 2))
        let frame = max(1 - smoothstep(0.05, 0.11, one), 1 - smoothstep(0.05, 0.11, two))
        return max(heart * eye, frame)
    }

    /// How the surface leans where the pattern has depth.
    public func lean(at p: Vec3, facing n: Vec3, up: Float, axis: Int = 1) -> Vec3 {
        let step: Float = 0.02, h = look(at: p, facing: n, up: up, axis: axis).height
        let slope = Vec3(
            look(at: p + Vec3(step, 0, 0), facing: n, up: up, axis: axis).height - h,
            look(at: p + Vec3(0, step, 0), facing: n, up: up, axis: axis).height - h,
            look(at: p + Vec3(0, 0, step), facing: n, up: up, axis: axis).height - h) / step
        return (n - (slope - n * slope.dot(n))).normalized(or: n)
    }
}
