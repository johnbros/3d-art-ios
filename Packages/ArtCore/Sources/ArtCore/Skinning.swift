import Foundation

// How much each bone moves each point of a shape.
//
// A point goes with the bone that is nearest to it through the inside of the shape. Measured
// straight through the air, a hand resting on a hip would stick to the hip. So the shape is
// filled with small cells, and distances are walked from cell to cell without leaving it.
// Nobody paints weights by hand, and they are worked out again whenever the shape or its
// bones change, so nothing about them is saved.

/// The bones that move each point, for drawing and for other programs.
public struct BoneSkin: Sendable {
    /// Up to four bones, by their place in the skeleton, and how much each counts. What counts
    /// adds up to 255.
    public struct Weights: Equatable, Sendable {
        public var bones: SIMD4<UInt8>
        public var shares: SIMD4<UInt8>

        func move(_ p: Vec3, by matrices: [Mat4]) -> Vec3 {
            var sum = Vec3.zero
            for k in 0..<4 where shares[k] > 0 { sum += matrices[Int(bones[k])].transformPoint(p) * (Float(shares[k]) / 255) }
            return sum
        }
    }

    /// Tells this one from the next one worked out for the same shape.
    public let name = UUID()

    /// In the order of the live mesh's points.
    public var weights: [Weights]

    private static let cellsAlong = 72

    /// - Parameter triangles: three points each.
    public init(positions: [Vec3], triangles: [UInt32], neighbors: (Int) -> ArraySlice<UInt32>, skeleton: Skeleton) {
        let bones = skeleton.bones
        guard !bones.isEmpty, !positions.isEmpty else {
            weights = Array(repeating: Weights(bones: .zero, shares: SIMD4(255, 0, 0, 0)), count: positions.count)
            return
        }
        let grid = Inside(positions: positions, triangles: triangles, cellsAlong: Self.cellsAlong)
        let count = bones.count
        var fields = [[Float]](repeating: [], count: count)
        fields.withUnsafeMutableBufferPointer { out in
            let out = Shared(out)
            parallelRanges(count, grain: 1) { range in
                for b in range { out.value[b] = grid.distances(from: bones[b].head, to: bones[b].tail) }
            }
        }
        // Smoothed along the surface, which takes away the steps the cells leave.
        var shares = [Float](repeating: 0, count: positions.count * count)
        for v in positions.indices {
            var near = Float.infinity
            let at = grid.corners(of: positions[v])
            for b in 0..<count {
                let d = max(grid.value(fields[b], at), grid.cell * 0.5)
                shares[v * count + b] = d
                near = min(near, d)
            }
            if !near.isFinite {
                // A loose piece that no bone reaches goes with the nearest one.
                for b in 0..<count {
                    let d = max(Self.distance(positions[v], bones[b].head, bones[b].tail), grid.cell * 0.5)
                    shares[v * count + b] = d
                    near = min(near, d)
                }
            }
            var total: Float = 0
            for b in 0..<count {
                let r = near / shares[v * count + b], w = r * r * r * r
                shares[v * count + b] = w.isFinite ? w : 0
                total += shares[v * count + b]
            }
            for b in 0..<count { shares[v * count + b] /= max(total, 1e-12) }
        }
        for _ in 0..<4 {
            let old = shares
            for v in positions.indices {
                let around = neighbors(v)
                guard !around.isEmpty else { continue }
                for b in 0..<count {
                    var sum: Float = 0
                    for n in around { sum += old[Int(n) * count + b] }
                    shares[v * count + b] = (old[v * count + b] + sum / Float(around.count)) / 2
                }
            }
        }
        weights = positions.indices.map { v in
            var best: [(bone: Int, share: Float)] = []
            for b in 0..<count {
                let w = shares[v * count + b]
                guard w > 0.004 else { continue }
                best.append((b, w))
            }
            best.sort { $0.share > $1.share }
            best = Array(best.prefix(4))
            if best.isEmpty { best = [(0, 1)] }
            let total = best.reduce(0) { $0 + $1.share }
            var result = Weights(bones: .zero, shares: .zero), left = 255
            for (k, b) in best.enumerated().reversed() {
                let part = k == 0 ? left : min(left, Int((b.share / total * 255).rounded()))
                result.bones[k] = UInt8(b.bone)
                result.shares[k] = UInt8(part)
                left -= part
            }
            return result
        }
    }

    static func distance(_ p: Vec3, _ a: Vec3, _ b: Vec3) -> Float {
        let ab = b - a, l = ab.lengthSquared
        return (a + ab * (l > 0 ? clamp((p - a).dot(ab) / l, 0, 1) : 0) - p).length
    }

    public init(_ snapshot: SculptMesh.Snapshot, _ skeleton: Skeleton) {
        let mesh = SculptMesh(snapshot.makeMesh())
        // The copy has its points in an order of its own, so they are matched up through the saved one.
        let skin = BoneSkin(mesh, skeleton)
        var bySaved = skin.weights
        for (live, saved) in mesh.savedIndex.enumerated() { bySaved[Int(saved)] = skin.weights[live] }
        weights = snapshot.savedIndex.map { bySaved[Int($0)] }
    }

    init(_ mesh: SculptMesh, _ skeleton: Skeleton) {
        self.init(positions: mesh.positions, triangles: mesh.triangleIndices, neighbors: { mesh.neighbors[$0] }, skeleton: skeleton)
    }

    /// In the order that a saved mesh has its points.
    func saved(_ snapshot: SculptMesh.Snapshot) -> [Weights] {
        var out = weights
        for (live, saved) in snapshot.savedIndex.enumerated() { out[Int(saved)] = weights[live] }
        return out
    }

    /// Where a point goes when the bones are posed.
    public func move(_ p: Vec3, _ v: Int, by matrices: [Mat4]) -> Vec3 { weights[v].move(p, by: matrices) }
}

/// The inside of a shape, as small cells.
private struct Inside: Sendable {
    let cell: Float
    private let origin: Vec3
    private let nx, ny, nz: Int
    private let isInside: [Bool]

    init(positions: [Vec3], triangles: [UInt32], cellsAlong: Int) {
        var box = Bounds.empty
        for p in positions { box.add(p) }
        let size = box.size
        let cell = max(max(size.x, size.y, size.z) / Float(cellsAlong), 1e-5)
        self.cell = cell
        let origin = box.min - Vec3(repeating: cell * 1.5)
        self.origin = origin
        let nx = Int(size.x / cell) + 4, ny = Int(size.y / cell) + 4, nz = Int(size.z / cell) + 4
        (self.nx, self.ny, self.nz) = (nx, ny, nz)
        func index(_ p: Vec3) -> Int {
            let q = (p - origin) / cell
            return min(max(Int(q.x), 0), nx - 1) + nx * (min(max(Int(q.y), 0), ny - 1) + ny * min(max(Int(q.z), 0), nz - 1))
        }
        // The skin of the shape, with points close enough together to leave no gap.
        var skin = [Bool](repeating: false, count: nx * ny * nz)
        for t in stride(from: 0, to: triangles.count, by: 3) {
            let a = positions[Int(triangles[t])], b = positions[Int(triangles[t + 1])], c = positions[Int(triangles[t + 2])]
            let long = max((b - a).length, (c - a).length, (c - b).length)
            let n = max(1, Int((long / cell * 2).rounded(.up)))
            for i in 0...n {
                for j in 0...(n - i) {
                    let u = Float(i) / Float(n), v = Float(j) / Float(n)
                    skin[index(a + (b - a) * u + (c - a) * v)] = true
                }
            }
        }
        // Everything that can be reached from a corner of the box without crossing it is outside.
        var outside = [Bool](repeating: false, count: skin.count), queue = [0]
        outside[0] = true
        while let i = queue.popLast() {
            let x = i % nx, y = i / nx % ny, z = i / (nx * ny)
            func go(_ isThere: Bool, _ j: Int) {
                if isThere, !skin[j], !outside[j] { outside[j] = true; queue.append(j) }
            }
            go(x > 0, i - 1); go(x < nx - 1, i + 1)
            go(y > 0, i - nx); go(y < ny - 1, i + nx)
            go(z > 0, i - nx * ny); go(z < nz - 1, i + nx * ny)
        }
        isInside = outside.map { !$0 }
    }

    /// How far every cell is from a bone, walking inside the shape. Infinite where there is no
    /// way through.
    func distances(from a: Vec3, to b: Vec3) -> [Float] {
        var result = [Float](repeating: .infinity, count: isInside.count)
        var heap = Heap()
        let n = max(1, Int(((b - a).length / cell * 2).rounded(.up)))
        for i in 0...n {
            // Not the very ends, where two bones meet and neither is nearer.
            let p = a + (b - a) * (0.04 + 0.92 * Float(i) / Float(n))
            let c = (p - origin) / cell
            let x = Int(c.x.rounded(.down)), y = Int(c.y.rounded(.down)), z = Int(c.z.rounded(.down))
            guard x > 0, y > 0, z > 0, x < nx - 1, y < ny - 1, z < nz - 1 else { continue }
            let j = x + nx * (y + ny * z)
            if result[j] > 0 { result[j] = 0; heap.push(0, j) }
        }
        let steps: [(Int, Int, Int, Float)] = (-1...1).flatMap { z in (-1...1).flatMap { y in (-1...1).compactMap { x in
            let l = Float(x * x + y * y + z * z)
            return l == 0 ? nil : (x, y, z, l.squareRoot() * cell)
        } } }
        while let (d, i) = heap.pop() {
            guard d <= result[i] else { continue }
            let x = i % nx, y = i / nx % ny, z = i / (nx * ny)
            for (dx, dy, dz, l) in steps {
                let X = x + dx, Y = y + dy, Z = z + dz
                guard X >= 0, Y >= 0, Z >= 0, X < nx, Y < ny, Z < nz else { continue }
                let j = X + nx * (Y + ny * Z)
                guard isInside[j], d + l < result[j] else { continue }
                result[j] = d + l
                heap.push(d + l, j)
            }
        }
        return result
    }

    /// The eight cells around a place, and how near each is.
    func corners(of p: Vec3) -> [(Int, Float)] {
        let q = (p - origin) / cell - Vec3(repeating: 0.5)
        let x = Int(q.x.rounded(.down)), y = Int(q.y.rounded(.down)), z = Int(q.z.rounded(.down))
        let f = q - Vec3(Float(x), Float(y), Float(z))
        var out: [(Int, Float)] = []
        for k in 0..<8 {
            let X = x + (k & 1), Y = y + (k >> 1 & 1), Z = z + (k >> 2)
            guard X >= 0, Y >= 0, Z >= 0, X < nx, Y < ny, Z < nz else { continue }
            let j = X + nx * (Y + ny * Z)
            guard isInside[j] else { continue }
            out.append((j, (k & 1 == 1 ? f.x : 1 - f.x) * (k & 2 == 2 ? f.y : 1 - f.y) * (k & 4 == 4 ? f.z : 1 - f.z)))
        }
        return out
    }

    func value(_ field: [Float], _ at: [(Int, Float)]) -> Float {
        var sum: Float = 0, total: Float = 0
        for (j, w) in at where field[j].isFinite { sum += field[j] * w; total += w }
        return total > 0 ? sum / total : .infinity
    }

    private struct Heap {
        private var items: [(Float, Int)] = []

        mutating func push(_ d: Float, _ i: Int) {
            items.append((d, i))
            var k = items.count - 1
            while k > 0, items[(k - 1) / 2].0 > items[k].0 { items.swapAt(k, (k - 1) / 2); k = (k - 1) / 2 }
        }

        mutating func pop() -> (Float, Int)? {
            guard let top = items.first else { return nil }
            let last = items.removeLast()
            if !items.isEmpty {
                items[0] = last
                var k = 0
                while true {
                    var s = k
                    for c in [2 * k + 1, 2 * k + 2] where c < items.count && items[c].0 < items[s].0 { s = c }
                    if s == k { break }
                    items.swapAt(k, s); k = s
                }
            }
            return top
        }
    }
}
