import Foundation

@testable import ArtCore

/// Repeatable random numbers.
struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func direction() -> Vec3 {
        while true {
            let v = Vec3(
                .random(in: -1...1, using: &self), .random(in: -1...1, using: &self),
                .random(in: -1...1, using: &self))
            if v.length > 0.1, v.length <= 1 { return v.normalized() }
        }
    }
}

extension Mesh {
    /// How many faces use each edge, and whether any edge is walked twice the same way.
    var edgeReport: (borders: Int, crowded: Int, flipped: Int) {
        var uses: [SIMD2<UInt32>: Int] = [:]
        for f in 0..<faceCount {
            let c = Array(face(f))
            for i in c.indices { uses[SIMD2(c[i], c[(i + 1) % c.count]), default: 0] += 1 }
        }
        var borders = 0, crowded = 0, flipped = 0
        for (edge, n) in uses {
            let back = uses[SIMD2(edge.y, edge.x)] ?? 0
            if n > 1 { flipped += 1 }
            if n + back == 1 { borders += 1 }
            if n + back > 2 { crowded += 1 }
        }
        return (borders, crowded, flipped)
    }

    /// Positive when faces point outward.
    var volume: Float {
        var v: Float = 0
        for f in 0..<faceCount {
            let c = Array(face(f)).map { positions[Int($0)] }
            for i in 1..<c.count - 1 { v += c[0].dot(c[i].cross(c[i + 1])) / 6 }
        }
        return v
    }
}

func plane(_ n: Int) -> Mesh {
    var positions: [Vec3] = [], faces: [[UInt32]] = []
    for y in 0...n {
        for x in 0...n { positions.append(Vec3(Float(x) / Float(n) - 0.5, Float(y) / Float(n) - 0.5, 0)) }
    }
    for y in 0..<n {
        for x in 0..<n {
            let a = UInt32(y * (n + 1) + x), b = a + UInt32(n + 1)
            faces.append([a, a + 1, b + 1, b])
        }
    }
    return Mesh(positions: positions, faces: faces)
}

func dabOnBall(_ direction: Vec3, radius: Float = 0.3) -> SculptStroke.Dab {
    let d = direction.normalized()
    return .init(center: d, normal: d, radius: radius)
}

func temporaryFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("art-\(UUID().uuidString)")
}
