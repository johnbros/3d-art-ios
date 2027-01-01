#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The forms a sculpt can start from. Each is closed, made only of four-sided faces of
/// roughly even size, and about two units tall, so every brush behaves the same on all of
/// them.
public enum StartingShape: String, CaseIterable, Codable, Sendable {
    case ball, egg, block, tube, cone, ring
    /// Thin and lying down, for floors, tables and shelves.
    case slab
    /// Thin and standing up.
    case wall

    /// - Parameter detail: faces along one edge of the cube the shape is folded from.
    public func makeMesh(detail: Int = 64) -> Mesh {
        let n = max(2, detail)
        switch self {
        case .ball:
            return Self.foldedCube(n) { Self.evenSphere($0) }
        case .egg:
            return Self.foldedCube(n) { c in
                let p = Self.evenSphere(c)
                let narrowing = 1 - 0.22 * p.y
                return Vec3(p.x * 0.8 * narrowing, p.y * 1.1, p.z * 0.8 * narrowing)
            }
        case .block:
            return Self.foldedCube(n) { c in
                let round: Float = 0.14
                let inner = pointwiseMin(
                    pointwiseMax(c, Vec3(repeating: round - 1)), Vec3(repeating: 1 - round))
                let out = c - inner
                // Only points past an edge are pulled in, and flat sides stay flat.
                return (inner + out.normalized(or: .zero) * round) * 0.85
            }
        case .tube:
            return Self.foldedCube(n) { Self.turned($0, topRadius: 1) }
        case .cone:
            return Self.foldedCube(n) { Self.turned($0, topRadius: 0.12) }
        case .ring:
            return Self.ring(around: n * 4, across: max(8, n * 3 / 2))
        case .slab:
            return Self.board(SIMD3(n, max(2, n / 10), n), half: Vec3(1, 0.1, 1))
        case .wall:
            return Self.board(SIMD3(n, n, max(2, n / 10)), half: Vec3(1, 1, 0.1))
        }
    }

    /// Spreads the cube's grid more evenly over the sphere than plain normalizing does.
    private static func evenSphere(_ c: Vec3) -> Vec3 {
        let s = c * c
        return Vec3(
            c.x * (1 - s.y / 2 - s.z / 2 + s.y * s.z / 3).squareRoot(),
            c.y * (1 - s.z / 2 - s.x / 2 + s.z * s.x / 3).squareRoot(),
            c.z * (1 - s.x / 2 - s.y / 2 + s.x * s.y / 3).squareRoot())
    }

    /// A tube or cone: the cube's square cross-section becomes a disc.
    private static func turned(_ c: Vec3, topRadius: Float) -> Vec3 {
        let square = max(abs(c.x), abs(c.z))
        var direction = Vec2.zero
        if square > 0 {
            // Map the square ring to a circle by angle, which keeps the faces even.
            let angle: Float
            if abs(c.x) >= abs(c.z) {
                angle = (c.z / c.x) * .pi / 4 + (c.x < 0 ? .pi : 0)
            } else {
                angle = .pi / 2 - (c.x / c.z) * .pi / 4 + (c.z < 0 ? .pi : 0)
            }
            direction = Vec2(cos(angle), sin(angle))
        }
        // Soften the rim.
        let round: Float = 0.12
        let inner = Vec2(min(square, 1 - round), clamp(c.y, round - 1, 1 - round))
        let out = Vec2(square, c.y) - inner
        let l = out.length
        let profile = l > 0 ? inner + out / l * round : inner
        let taper = mix(1, topRadius, (profile.y + 1) / 2)
        let radius = profile.x * taper * 0.8
        return Vec3(direction.x * radius, profile.y, direction.y * radius)
    }

    /// A cube made of `n` by `n` faces a side, with shared edges, passed through `shape`.
    private static func foldedCube(_ n: Int, _ shape: (Vec3) -> Vec3) -> Mesh {
        var index: [SIMD3<Int32>: UInt32] = [:]
        index.reserveCapacity(6 * n * n + 2)
        var positions: [Vec3] = []
        var corners: [UInt32] = []
        positions.reserveCapacity(6 * n * n + 2)
        corners.reserveCapacity(24 * n * n)

        func point(_ key: SIMD3<Int32>) -> UInt32 {
            if let i = index[key] { return i }
            let i = UInt32(positions.count)
            index[key] = i
            positions.append(shape(Vec3(Float(key.x), Float(key.y), Float(key.z)) / Float(n)))
            return i
        }

        // Grid keys run from -n to n in steps of two, so opposite points are exact
        // negatives and the mesh is exactly symmetric.
        for axis in 0..<3 {
            for side: Int32 in [-1, 1] {
                for v in 0..<n {
                    for u in 0..<n {
                        func key(_ du: Int, _ dv: Int) -> SIMD3<Int32> {
                            var k = SIMD3<Int32>()
                            k[axis] = side * Int32(n)
                            k[(axis + 1) % 3] = Int32(2 * (u + du) - n)
                            k[(axis + 2) % 3] = Int32(2 * (v + dv) - n)
                            return k
                        }
                        let q = [point(key(0, 0)), point(key(1, 0)), point(key(1, 1)), point(key(0, 1))]
                        corners += side > 0 ? q : q.reversed()
                    }
                }
            }
        }
        let faces = corners.count / 4
        return Mesh(
            positions: positions, faceOffsets: (0...faces).map { UInt32($0 * 4) }, corners: corners)
    }

    /// A flat box with softened edges, and faces of even size on every side.
    private static func board(_ count: SIMD3<Int>, half: Vec3) -> Mesh {
        var index: [SIMD3<Int>: UInt32] = [:]
        var positions: [Vec3] = [], corners: [UInt32] = []
        let round: Float = 0.03
        func point(_ k: SIMD3<Int>) -> UInt32 {
            if let i = index[k] { return i }
            let i = UInt32(positions.count)
            index[k] = i
            // Whole numbers up to here, so opposite points are exact negatives.
            let share = Vec3(
                Float(2 * k.x - count.x) / Float(count.x), Float(2 * k.y - count.y) / Float(count.y),
                Float(2 * k.z - count.z) / Float(count.z))
            let p = share * half
            let inner = pointwiseMin(pointwiseMax(p, Vec3(repeating: round) - half), half - round)
            positions.append(inner + (p - inner).normalized(or: .zero) * round)
            return i
        }
        for axis in 0..<3 {
            let a = (axis + 1) % 3, b = (axis + 2) % 3
            for side in [0, count[axis]] {
                for v in 0..<count[b] {
                    for u in 0..<count[a] {
                        func key(_ du: Int, _ dv: Int) -> SIMD3<Int> {
                            var k = SIMD3<Int>()
                            k[axis] = side; k[a] = u + du; k[b] = v + dv
                            return k
                        }
                        let q = [point(key(0, 0)), point(key(1, 0)), point(key(1, 1)), point(key(0, 1))]
                        corners += side > 0 ? q : q.reversed()
                    }
                }
            }
        }
        let faces = corners.count / 4
        return Mesh(
            positions: positions, faceOffsets: (0...faces).map { UInt32($0 * 4) }, corners: corners)
    }

    private static func ring(around: Int, across: Int) -> Mesh {
        let major: Float = 0.72, minor: Float = 0.28
        var positions: [Vec3] = []
        var corners: [UInt32] = []
        for i in 0..<around {
            let a = Float(i) / Float(around) * 2 * .pi
            for j in 0..<across {
                let b = Float(j) / Float(across) * 2 * .pi
                let r = major + minor * cos(b)
                positions.append(Vec3(r * cos(a), r * sin(a), minor * sin(b)))
            }
        }
        for i in 0..<around {
            for j in 0..<across {
                let i1 = (i + 1) % around, j1 = (j + 1) % across
                corners += [i * across + j, i1 * across + j, i1 * across + j1, i * across + j1]
                    .map(UInt32.init)
            }
        }
        let faces = corners.count / 4
        return Mesh(
            positions: positions, faceOffsets: (0...faces).map { UInt32($0 * 4) }, corners: corners)
    }
}
