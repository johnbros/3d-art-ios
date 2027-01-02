/// The even surface that the clay around a brush lies on: a gentle bowl or hill through what is near
/// its rim, whatever sticks up or dips in the middle.
///
/// Smoothing toward this takes away a lump as big as the brush, however many points the clay has.
/// Averaging each point with its neighbors only ever reaches as far as the next few points. And
/// because it bends the way the clay around it does, a ball stays as big as it was.
struct Ground {
    var center: Vec3
    /// Which way is up, and two directions across it.
    var up: Vec3
    private var across: Vec3, along: Vec3
    /// The height at a place, from 1, x, y, xx, xy and yy, with the brush's radius as the unit.
    private var shape = (Float(0), Float(0), Float(0), Float(0), Float(0), Float(0))
    private var unit: Float
    /// From 1, when the clay near the rim really lies on it, to 0.
    var trust: Float

    /// How far around the brush it looks, as a share of the brush's radius.
    static let reach: Float = 1.6

    /// - Parameter places: what is within reach, with the way each faces.
    /// - Parameter up: about which way the clay faces there.
    init?(_ places: [(position: Vec3, normal: Vec3)], center: Vec3, up first: Vec3, radius: Float) {
        // Which way it faces as a whole, lumps and all.
        var sum = Vec3.zero
        for p in places where p.normal.dot(first) > 0 {
            sum += p.normal * falloff(distanceSquared: (p.position - center).lengthSquared, radius: radius * Self.reach)
        }
        up = sum.normalized(or: first)
        across = (abs(up.y) < 0.9 ? Vec3(0, 1, 0) : Vec3(1, 0, 0)).cross(up).normalized()
        along = up.cross(across)
        self.center = center
        unit = radius
        trust = 0

        var a = [Double](repeating: 0, count: 42), total = 0.0
        for p in places {
            let facing = Self.facing(p.normal, up)
            guard facing > 0 else { continue }
            let v = p.position - center, t = v.length / radius
            // The rim decides. The middle only helps where there isn't much of a rim.
            let w = Double(facing * (t < 1 ? 0.04 + 0.96 * smoothstep(0.55, 1, t) : 1 - smoothstep(1.2, Self.reach, t)))
            let row = Self.row(v.dot(across) / radius, v.dot(along) / radius), h = Double(v.dot(up) / radius)
            for i in 0..<6 {
                for j in i..<6 { a[i * 7 + j] += w * Double(row[i] * row[j]) }
                a[i * 7 + 6] += w * Double(row[i]) * h
            }
            total += w
        }
        guard total > 0 else { return nil }
        for i in 1..<6 { for j in 0..<i { a[i * 7 + j] = a[j * 7 + i] } }
        // Where there is clay on one side only, it stays rather flat.
        for (i, hold) in [1e-6, 0.001, 0.001, 0.003, 0.003, 0.003].enumerated() { a[i * 8] += hold * total }
        for i in 0..<6 {
            let pivot = a[i * 8]
            guard pivot > 1e-12 else { return nil }
            for j in i...6 { a[i * 7 + j] /= pivot }
            for k in 0..<6 where k != i {
                let f = a[k * 7 + i]
                guard f != 0 else { continue }
                for j in i...6 { a[k * 7 + j] -= f * a[i * 7 + j] }
            }
        }
        shape = (Float(a[6]), Float(a[13]), Float(a[20]), Float(a[27]), Float(a[34]), Float(a[41]))

        var off: Float = 0, seen: Float = 0
        for p in places {
            let t = (p.position - center).length / radius, w = Self.facing(p.normal, up) * (t > 0.8 ? 1 : 0)
            guard w > 0 else { continue }
            let d = height(above: p.position) / radius
            off += w * d * d
            seen += w
        }
        trust = seen > 0 ? 1 - smoothstep(0.12, 0.4, (off / seen).squareRoot()) : 0
        // A horn, or the edge of a box, curls away within the brush. That is its form and not a bump.
        let curl = max(abs(shape.3), abs(shape.4), abs(shape.5))
        trust *= 1 - smoothstep(0.25, 0.55, curl)
    }

    private static func row(_ x: Float, _ y: Float) -> [Float] { [1, x, y, x * x, x * y, y * y] }

    /// Only what faces the same way is part of it, and not the other side of something thin.
    @inline(__always) static func facing(_ normal: Vec3, _ up: Vec3) -> Float { smoothstep(0.25, 0.7, normal.dot(up)) }
    @inline(__always) func facing(_ normal: Vec3) -> Float { Self.facing(normal, up) }

    /// How high it is at a place, over the plane through the middle.
    @inline(__always) func level(at p: Vec3) -> Float {
        let v = p - center, x = v.dot(across) / unit, y = v.dot(along) / unit
        return (shape.0 + (shape.1 + shape.3 * x + shape.4 * y) * x + (shape.2 + shape.5 * y) * y) * unit
    }

    func height(above p: Vec3) -> Float { (p - center).dot(up) - level(at: p) }

    /// Where a place is across the brush, from -1 to 1 within it.
    func spot(_ p: Vec3) -> Vec2 { Vec2((p - center).dot(across), (p - center).dot(along)) / unit }
}

/// How far the clay under a brush is from where it should lie, spread over a small grid, so that the
/// rim of something thin can go along with its top and its underside.
struct LiftMap {
    private static let side = 14
    private var sums = [Float](repeating: 0, count: side * side)
    private var counts = [Float](repeating: 0, count: side * side)

    private static func cell(_ v: Float) -> Int { min(side - 1, max(0, Int((v + 1) * 0.5 * Float(side)))) }

    mutating func add(_ lift: Float, at p: Vec2) {
        let i = Self.cell(p.y) * Self.side + Self.cell(p.x)
        sums[i] += lift
        counts[i] += 1
    }

    /// From the cells around a place, or the nearest that have anything in them.
    func lift(at p: Vec2) -> Float {
        let x = Self.cell(p.x), y = Self.cell(p.y)
        for reach in 1...4 {
            var sum: Float = 0, count: Float = 0
            for j in max(0, y - reach)...min(Self.side - 1, y + reach) {
                for i in max(0, x - reach)...min(Self.side - 1, x + reach) {
                    sum += sums[j * Self.side + i]
                    count += counts[j * Self.side + i]
                }
            }
            if count > 0 { return sum / count }
        }
        return 0
    }
}
