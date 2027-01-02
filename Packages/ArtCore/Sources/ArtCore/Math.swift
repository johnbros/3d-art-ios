#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public typealias Vec2 = SIMD2<Float>
public typealias Vec3 = SIMD3<Float>
public typealias Vec4 = SIMD4<Float>

// Methods rather than free functions, so they never clash with the `simd` module.
extension SIMD2 where Scalar == Float {
    @inlinable public func dot(_ o: Self) -> Float { x * o.x + y * o.y }
    @inlinable public var length: Float { dot(self).squareRoot() }
}

extension SIMD3 where Scalar == Float {
    @inlinable public func dot(_ o: Self) -> Float { x * o.x + y * o.y + z * o.z }
    @inlinable public var lengthSquared: Float { dot(self) }
    @inlinable public var length: Float { dot(self).squareRoot() }
    @inlinable public func cross(_ o: Self) -> Self {
        Self(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x)
    }
    /// The unit vector, or `fallback` when this one is too short to have a direction.
    @inlinable public func normalized(or fallback: Self = Self(0, 1, 0)) -> Self {
        let l = length
        return l > 1e-20 ? self / l : fallback
    }
    /// Reflected across the YZ plane, which is what the mirror tool uses.
    @inlinable public var mirroredX: Self { Self(-x, y, z) }
    @inlinable public var isFinite: Bool { x.isFinite && y.isFinite && z.isFinite }
}

/// A column-major matrix with the same memory layout as Metal's `float4x4`.
public struct Mat4: Equatable, Sendable {
    public var c0, c1, c2, c3: Vec4

    public init(_ c0: Vec4, _ c1: Vec4, _ c2: Vec4, _ c3: Vec4) {
        self.c0 = c0; self.c1 = c1; self.c2 = c2; self.c3 = c3
    }

    public static let identity = Mat4(
        Vec4(1, 0, 0, 0), Vec4(0, 1, 0, 0), Vec4(0, 0, 1, 0), Vec4(0, 0, 0, 1))

    public static func * (m: Mat4, v: Vec4) -> Vec4 {
        m.c0 * v.x + m.c1 * v.y + m.c2 * v.z + m.c3 * v.w
    }

    public static func * (a: Mat4, b: Mat4) -> Mat4 {
        Mat4(a * b.c0, a * b.c1, a * b.c2, a * b.c3)
    }

    public func transformPoint(_ p: Vec3) -> Vec3 {
        let r = self * Vec4(p.x, p.y, p.z, 1)
        return Vec3(r.x, r.y, r.z)
    }

    public func transformVector(_ v: Vec3) -> Vec3 {
        let r = self * Vec4(v.x, v.y, v.z, 0)
        return Vec3(r.x, r.y, r.z)
    }

    /// How many times longer things get, on the whole.
    var stretch: Float {
        let a = Vec3(c0.x, c0.y, c0.z), b = Vec3(c1.x, c1.y, c1.z), c = Vec3(c2.x, c2.y, c2.z)
        return cbrt(abs(a.cross(b).dot(c)))
    }

    /// Whether it turns things inside out, as a mirror does.
    public var isReflection: Bool {
        Vec3(c0.x, c0.y, c0.z).dot(Vec3(c1.x, c1.y, c1.z).cross(Vec3(c2.x, c2.y, c2.z))) < 0
    }

    /// Left becomes right, across the world's middle plane.
    public static let mirrorX = Mat4(
        Vec4(-1, 0, 0, 0), Vec4(0, 1, 0, 0), Vec4(0, 0, 1, 0), Vec4(0, 0, 0, 1))

    /// Inverse of a matrix whose last row is (0, 0, 0, 1), such as an object's transform.
    public var affineInverse: Mat4 {
        let a = Vec3(c0.x, c0.y, c0.z), b = Vec3(c1.x, c1.y, c1.z), c = Vec3(c2.x, c2.y, c2.z)
        let t = Vec3(c3.x, c3.y, c3.z)
        let bc = b.cross(c), ca = c.cross(a), ab = a.cross(b)
        let det = a.dot(bc)
        let k: Float = det == 0 ? 0 : 1 / det
        let r0 = bc * k, r1 = ca * k, r2 = ab * k
        return Mat4(
            Vec4(r0.x, r1.x, r2.x, 0), Vec4(r0.y, r1.y, r2.y, 0), Vec4(r0.z, r1.z, r2.z, 0),
            Vec4(-r0.dot(t), -r1.dot(t), -r2.dot(t), 1))
    }
}

/// A unit quaternion.
public struct Quat: Equatable, Sendable, Codable {
    public var x, y, z, w: Float

    public init(x: Float, y: Float, z: Float, w: Float) {
        self.x = x; self.y = y; self.z = z; self.w = w
    }

    public static let identity = Quat(x: 0, y: 0, z: 0, w: 1)

    /// The turn that takes the x, y and z directions to these three, which are square to each
    /// other.
    public init(columns x: Vec3, _ y: Vec3, _ z: Vec3) {
        // Work from the biggest of the four parts, so nothing is divided by nearly zero.
        let trace = x.x + y.y + z.z
        if trace > 0 {
            let s = (trace + 1).squareRoot() * 2
            self.init(x: (y.z - z.y) / s, y: (z.x - x.z) / s, z: (x.y - y.x) / s, w: s / 4)
        } else if x.x > y.y, x.x > z.z {
            let s = (1 + x.x - y.y - z.z).squareRoot() * 2
            self.init(x: s / 4, y: (y.x + x.y) / s, z: (z.x + x.z) / s, w: (y.z - z.y) / s)
        } else if y.y > z.z {
            let s = (1 + y.y - x.x - z.z).squareRoot() * 2
            self.init(x: (y.x + x.y) / s, y: s / 4, z: (z.y + y.z) / s, w: (z.x - x.z) / s)
        } else {
            let s = (1 + z.z - x.x - y.y).squareRoot() * 2
            self.init(x: (z.x + x.z) / s, y: (z.y + y.z) / s, z: s / 4, w: (x.y - y.x) / s)
        }
    }

    public init(angle: Float, axis: Vec3) {
        let a = axis.normalized(), s = sin(angle / 2)
        self.init(x: a.x * s, y: a.y * s, z: a.z * s, w: cos(angle / 2))
    }

    /// The shortest turn that points `a` where `b` points. Both are unit vectors.
    public init(from a: Vec3, to b: Vec3) {
        let d = a.dot(b)
        if d < -0.99999 {
            // Straight back: half a turn around anything sideways.
            let side = a.cross(abs(a.x) < 0.9 ? Vec3(1, 0, 0) : Vec3(0, 1, 0))
            self.init(angle: .pi, axis: side)
            return
        }
        let c = a.cross(b)
        self = Quat(x: c.x, y: c.y, z: c.z, w: 1 + d).normalized
    }

    public func dot(_ o: Quat) -> Float { x * o.x + y * o.y + z * o.z + w * o.w }

    public var inverse: Quat { Quat(x: -x, y: -y, z: -z, w: w) }

    public static func * (a: Quat, b: Quat) -> Quat {
        Quat(
            x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
            y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
            z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
            w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z)
    }

    public func rotate(_ v: Vec3) -> Vec3 {
        let q = Vec3(x, y, z)
        let t = q.cross(v) * 2
        return v + t * w + q.cross(t)
    }

    public var normalized: Quat {
        let l = (x * x + y * y + z * z + w * w).squareRoot()
        return l > 0 ? Quat(x: x / l, y: y / l, z: z / l, w: w / l) : .identity
    }

    /// Shortest-path spherical interpolation.
    public static func slerp(_ a: Quat, _ b: Quat, _ t: Float) -> Quat {
        var d = a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w
        var e = b
        if d < 0 { d = -d; e = Quat(x: -b.x, y: -b.y, z: -b.z, w: -b.w) }
        var ka = 1 - t, kb = t
        if d < 0.9995 {
            let theta = acos(d), s = sin(theta)
            ka = sin((1 - t) * theta) / s
            kb = sin(t * theta) / s
        }
        return Quat(
            x: a.x * ka + e.x * kb, y: a.y * ka + e.y * kb,
            z: a.z * ka + e.z * kb, w: a.w * ka + e.w * kb
        ).normalized
    }
}

/// Where an object sits: scale, then rotation, then position.
public struct Transform: Equatable, Sendable, Codable {
    public var position: Vec3
    public var rotation: Quat
    public var scale: Vec3

    public init(position: Vec3 = .zero, rotation: Quat = .identity, scale: Vec3 = .one) {
        self.position = position; self.rotation = rotation; self.scale = scale
    }

    public static let identity = Transform()

    public var matrix: Mat4 {
        let x = rotation.rotate(Vec3(scale.x, 0, 0))
        let y = rotation.rotate(Vec3(0, scale.y, 0))
        let z = rotation.rotate(Vec3(0, 0, scale.z))
        return Mat4(Vec4(x, 0), Vec4(y, 0), Vec4(z, 0), Vec4(position, 1))
    }
}

public struct Bounds: Equatable, Sendable {
    public var min: Vec3
    public var max: Vec3

    public init(min: Vec3, max: Vec3) { self.min = min; self.max = max }

    public static let empty = Bounds(
        min: Vec3(repeating: .infinity), max: Vec3(repeating: -.infinity))

    public var isEmpty: Bool { min.x > max.x }
    public var center: Vec3 { isEmpty ? .zero : (min + max) * 0.5 }
    public var size: Vec3 { isEmpty ? .zero : max - min }
    public var radius: Float { size.length * 0.5 }
    var mirroredX: Bounds { Bounds(min: Vec3(-max.x, min.y, min.z), max: Vec3(-min.x, max.y, max.z)) }

    @inlinable public mutating func add(_ p: Vec3) {
        min = pointwiseMin(min, p)
        max = pointwiseMax(max, p)
    }

    @inlinable public mutating func add(_ b: Bounds) {
        min = pointwiseMin(min, b.min)
        max = pointwiseMax(max, b.max)
    }

    /// The bounds of this box after a move, which may be a little larger than what was in it.
    public func transformed(by m: Mat4) -> Bounds {
        var b = Bounds.empty
        guard !isEmpty else { return b }
        for i in 0..<8 {
            b.add(m.transformPoint(Vec3(
                i & 1 == 0 ? min.x : max.x, i & 2 == 0 ? min.y : max.y, i & 4 == 0 ? min.z : max.z)))
        }
        return b
    }

    @inlinable public func intersects(_ b: Bounds) -> Bool {
        min.x <= b.max.x && max.x >= b.min.x && min.y <= b.max.y && max.y >= b.min.y && min.z <= b.max.z && max.z >= b.min.z
    }

    @inlinable public func distanceSquared(to p: Vec3) -> Float {
        (pointwiseMin(pointwiseMax(p, min), max) - p).lengthSquared
    }
}

public struct Ray: Equatable, Sendable {
    public var origin: Vec3
    public var direction: Vec3

    public init(origin: Vec3, direction: Vec3) {
        self.origin = origin; self.direction = direction
    }

    public func at(_ t: Float) -> Vec3 { origin + direction * t }

    /// Distance along the ray at which it enters `b`, or nil when it misses.
    func entry(into b: Bounds) -> Float? {
        // A direction of exactly zero would divide to infinity, and infinity times zero is
        // not a number. A tiny one gives the right answer instead.
        func safe(_ v: Float) -> Float { abs(v) < 1e-20 ? 1e-20 : v }
        let inverse = Vec3(1 / safe(direction.x), 1 / safe(direction.y), 1 / safe(direction.z))
        let a = (b.min - origin) * inverse, c = (b.max - origin) * inverse
        let lo = pointwiseMin(a, c), hi = pointwiseMax(a, c)
        let near = Swift.max(lo.x, Swift.max(lo.y, lo.z))
        let far = Swift.min(hi.x, Swift.min(hi.y, hi.z))
        return far >= Swift.max(near, 0) ? Swift.max(near, 0) : nil
    }
}

@inlinable public func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { min(max(v, lo), hi) }

@inlinable public func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }

@inlinable public func mix(_ a: Vec3, _ b: Vec3, _ t: Float) -> Vec3 { a + (b - a) * t }

@inlinable public func smoothstep(_ lo: Float, _ hi: Float, _ v: Float) -> Float {
    let t = clamp((v - lo) / (hi - lo), 0, 1)
    return t * t * (3 - 2 * t)
}
