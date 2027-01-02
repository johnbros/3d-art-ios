import Foundation

/// How the points of an object were bowed, so that it can be bowed more, less, or made flat
/// again, with whatever was sculpted on it since.
///
/// The two ends stay where they are and the middle goes out. That is what an arch on two walls
/// does, and a bridge, a hoop or a bent horn.
public struct Arch: Equatable, Codable, Sendable {
    /// The axis that runs from one end to the other: 0, 1 or 2 for the object's own x, y and z.
    public var span: Int
    /// The axis the middle goes out along.
    public var rise: Int
    /// How far the middle goes out. Below zero it goes the other way.
    public var height: Float
    /// What the object's points are multiplied by to get the space it was bowed in. Circles are
    /// round there, which they wouldn't be in points that the object then stretches.
    var scale: Vec3
    /// The box around it in that space, when it was flat.
    var low, high: Vec3

    init(span: Int, rise: Int, height: Float, scale: Vec3, box: Bounds) {
        self.span = span; self.rise = rise; self.height = height; self.scale = scale
        low = box.min
        high = box.max
    }

    var size: Vec3 { high - low }

    /// Flat enough that its ends are cut level, to sit on walls. Anything thicker keeps its ends
    /// square, like a bent pipe.
    var isBoard: Bool { size[rise] < 0.5 * size[span] * 0.6 }

    /// The height that makes it half a circle.
    public var halfCircle: Float { isBoard ? size[span] / 2 - size[rise] : size[span] / 2 }

    /// As far as it can go before it runs into itself.
    public var limit: Float {
        let half = size[span] / 2, tight = size[rise] / 2 * 1.08
        // Too thick for its length, its inner side would fold over.
        return !isBoard && tight > half ? tight - (tight * tight - half * half).squareRoot() : half * 3
    }

    var curve: Curve { Curve(half: Double(size[span] / 2), thick: Double(size[rise]), height: Double(abs(height)), isBoard: isBoard) }

    /// Where a point of the flat object goes. Both in the object's own points.
    func bow(_ p: Vec3, _ curve: Curve) -> Vec3 { move(p) { curve.bow($0) } }

    /// The way back.
    func flatten(_ p: Vec3, _ curve: Curve) -> Vec3 { move(p) { curve.flatten($0) } }

    /// Takes a point to the curve's own two directions, and back.
    private func move(_ p: Vec3, _ body: (SIMD2<Double>) -> SIMD2<Double>) -> Vec3 {
        var q = p * scale
        let middle = (low[span] + high[span]) / 2
        // From the side that stays level, toward the way it goes.
        let y = height < 0 ? high[rise] - q[rise] : q[rise] - low[rise]
        let to = body(SIMD2(Double(q[span] - middle), Double(y)))
        q[span] = middle + Float(to.x)
        q[rise] = height < 0 ? high[rise] - Float(to.y) : low[rise] + Float(to.y)
        return q / scale
    }

    /// The same once the object's points have been made this much larger.
    func scaled(by s: Vec3) -> Arch {
        var a = self
        a.scale = scale / s
        return a
    }

    /// The same, left and right swapped.
    var mirroredX: Arch {
        var a = self
        (a.low.x, a.high.x) = (-high.x, -low.x)
        if rise == 0 { a.height = -height }
        return a
    }

    /// The same arch in an object that has been stretched since.
    func stretched(to new: Vec3) -> Arch {
        var a = self
        let s = new / scale
        a.scale = new
        a.low = low * s
        a.high = high * s
        a.height = height * s[rise]
        return a
    }
}

/// An arch seen from its open end: x from side to side, and y up from the level of its ends.
struct Curve {
    let half, thick, height: Double
    let isBoard: Bool
    /// Half the opening at the level of the ends, on the inner side.
    private var open = 0.0
    /// For a round one, how far the inner side, or the middle of something thick, is from the
    /// middle of the circle, and how high that is.
    private var radius = 0.0, center = 0.0
    private var turn = 0.0
    private enum Form { case flat, round, tall, pipe }
    private let form: Form

    init(half: Double, thick: Double, height: Double, isBoard: Bool) {
        self.half = half; self.thick = thick; self.height = height; self.isBoard = isBoard
        guard height > 1e-4 * half, half > 0 else {
            form = .flat
            return
        }
        if !isBoard {
            form = .pipe
            radius = (half * half + height * height) / (2 * height)
            center = thick / 2 + height - radius
            turn = height <= half ? asin(min(1, half / radius)) : .pi - asin(min(1, half / radius))
        } else if height >= half - thick {
            // Taller than half a circle, it goes on up with its sides straight.
            form = .tall
            open = half - thick
        } else {
            form = .round
            // As wide as it can be with the outer side no wider than the flat shape was.
            var lo = 0.0, hi = half
            for _ in 0..<60 {
                let a = (lo + hi) / 2, r = (a * a + height * height) / (2 * height)
                if a * (1 + thick / r) < half { lo = a } else { hi = a }
            }
            open = lo
            radius = (open * open + height * height) / (2 * height)
            center = height - radius
        }
    }

    /// How far round one side goes at a height within the thickness. The ends are cut level with the
    /// wall tops below and flush with the walls outside, which together is a corner.
    private func end(_ t: Double) -> Double {
        let r = radius + min(max(t, 0), thick)
        return min(asin(min(1, half / r)), acos(min(1, max(-1, -center / r))))
    }

    func bow(_ p: SIMD2<Double>) -> SIMD2<Double> {
        switch form {
        case .flat: return p
        case .round:
            let r = radius + p.y, a = p.x / half * end(p.y)
            return SIMD2(r * sin(a), center + r * cos(a))
        case .tall:
            let a = p.x / half * .pi / 2
            return SIMD2((open + p.y) * sin(a), (height + p.y) * cos(a))
        case .pipe:
            let r = radius + p.y - thick / 2, a = p.x / half * turn
            return SIMD2(r * sin(a), center + r * cos(a))
        }
    }

    func flatten(_ p: SIMD2<Double>) -> SIMD2<Double> {
        switch form {
        case .flat: return p
        case .round:
            let y = p.y - center, r = (p.x * p.x + y * y).squareRoot()
            return SIMD2(atan2(p.x, y) / end(r - radius) * half, r - radius)
        case .tall:
            var lo = -0.999 * min(open, height), hi = (p.x * p.x + p.y * p.y).squareRoot() + 1e-9
            for _ in 0..<60 {
                let t = (lo + hi) / 2, x = p.x / (open + t), y = p.y / (height + t)
                if x * x + y * y > 1 { lo = t } else { hi = t }
            }
            let t = (lo + hi) / 2
            return SIMD2(atan2(p.x / (open + t), p.y / (height + t)) / (.pi / 2) * half, t)
        case .pipe:
            let y = p.y - center, r = (p.x * p.x + y * y).squareRoot()
            return SIMD2(atan2(p.x, y) / turn * half, r - radius + thick / 2)
        }
    }

    /// How high it is over a place between its ends, at a height within its thickness.
    func height(over x: Double, at t: Double) -> Double {
        switch form {
        case .flat, .pipe: return t
        case .round:
            let r = radius + t
            // A little past the end, so that what stands right there isn't now on it and now off it.
            return abs(x) > r * sin(end(t)) + 1e-3 * half ? 0 : max(0, center + max(0, r * r - x * x).squareRoot())
        case .tall:
            let w = open + t
            return abs(x) >= w ? 0 : (height + t) * (1 - x * x / (w * w)).squareRoot()
        }
    }
}

extension SculptMesh {
    /// A separate copy with every point moved.
    convenience init(copying other: SculptMesh, moving body: @Sendable (Vec3) -> Vec3) {
        self.init(copying: other)
        positions.withUnsafeMutableBufferPointer { p in
            let p = Shared(p)
            parallelRanges(p.value.count) { range in
                for i in range { p.value[i] = body(p.value[i]) }
            }
        }
        refreshBounds(movedIn: chunks.indices)
        refreshNormals((0..<UInt32(pointCount)).map { $0 })
    }
}
