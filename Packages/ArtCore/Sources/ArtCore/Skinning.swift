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
    /// adds up to `whole`. Drawn as it is, so it must match BoneWeights in Shaders.metal.
    public struct Weights: Equatable, Sendable {
        public var bones: SIMD4<UInt8>
        public var shares: SIMD4<UInt16>

        /// Fine enough that rounding never shows as a rough surface.
        static let whole = 65535

        func move(_ p: Vec3, by matrices: [Mat4]) -> Vec3 {
            var sum = Vec3.zero
            for k in 0..<4 where shares[k] > 0 { sum += matrices[Int(bones[k])].transformPoint(p) * share(k) }
            return sum
        }

        func share(_ k: Int) -> Float { Float(shares[k]) / Float(Self.whole) }

    }

    /// Which way the share of each of a point's four bones grows, and how fast. Where the shares
    /// change, bending stretches the surface as well as turning it, and this says which way it
    /// faces afterwards. One row for each of x, y and z. Must match BoneSlopes in Shaders.metal.
    public struct Slopes: Equatable, Sendable {
        public var x = SIMD4<Float16>.zero, y = SIMD4<Float16>.zero, z = SIMD4<Float16>.zero

        func slope(_ k: Int) -> Vec3 { Vec3(Float(x[k]), Float(y[k]), Float(z[k])) }
    }

    /// Tells this one from the next one worked out for the same shape.
    public let name = UUID()

    /// In the order of the live mesh's points.
    public var weights: [Weights]
    public var slopes: [Slopes]

    /// Around all that each bone moves, before it is bent.
    private var boxes: [Bounds] = []

    /// Around the shape once its bones are posed. A point lands between the places that its bones
    /// would take it, so it is never outside.
    public func bounds(by matrices: [Mat4]) -> Bounds {
        var box = Bounds.empty
        for (b, m) in zip(boxes, matrices) where !b.isEmpty { box.add(b.transformed(by: m)) }
        return box
    }

    private static let cellsAlong = 72

    /// - Parameter triangles: three points each.
    public init(positions: [Vec3], triangles: [UInt32], neighbors: @escaping (Int) -> ArraySlice<UInt32>, skeleton: Skeleton) {
        let bones = skeleton.bones
        guard !bones.isEmpty, !positions.isEmpty else {
            weights = Array(repeating: Weights(bones: .zero, shares: SIMD4(255, 0, 0, 0)), count: positions.count)
            slopes = Array(repeating: Slopes(), count: positions.count)
            return
        }
        let grid = Inside(positions: positions, triangles: triangles, cellsAlong: Self.cellsAlong)
        let count = bones.count
        // For every cell inside, how much each bone counts there.
        let cells = (0..<Self.softenings).reduce(grid.shares(of: bones)) { cells, _ in grid.softened(cells, count) }
        var shares = [Float](repeating: 0, count: positions.count * count)
        shares.withUnsafeMutableBufferPointer { out in
            let out = Shared(out)
            parallelRanges(positions.count, grain: 4096) { range in
                for v in range {
                    var total: Float = 0
                    for (cell, near) in grid.corners(of: positions[v]) {
                        for b in 0..<count { out.value[v * count + b] += cells[cell * count + b] * near }
                        total += near
                    }
                    var sum: Float = 0
                    for b in 0..<count { sum += out.value[v * count + b] }
                    if total > 0, sum > 0 { for b in 0..<count { out.value[v * count + b] /= sum }; continue }
                    // A loose piece that no bone reaches goes with the nearest one.
                    Self.share(bones.map { Self.distance(positions[v], $0.head, $0.tail) }, [Float](repeating: 0, count: count), grid.cell) { out.value[v * count + $0] = $1 }
                }
            }
        }
        // Once more along the surface, which takes away the steps the cells leave.
        let around = Shared(neighbors)
        for _ in 0..<2 {
            let old = shares
            shares.withUnsafeMutableBufferPointer { out in
                let out = Shared(out)
                parallelRanges(positions.count, grain: 4096) { range in
                    for v in range {
                        let around = around.value(v)
                        guard !around.isEmpty else { continue }
                        for b in 0..<count {
                            var sum: Float = 0
                            for n in around { sum += old[Int(n) * count + b] }
                            out.value[v * count + b] = (old[v * count + b] + sum / Float(around.count)) / 2
                        }
                    }
                }
            }
        }
        var result = [Weights](repeating: Weights(bones: .zero, shares: .zero), count: positions.count)
        let soft = shares
        result.withUnsafeMutableBufferPointer { out in
            let out = Shared(out)
            parallelRanges(positions.count, grain: 4096) { range in
                for v in range { out.value[v] = Self.pick(soft[(v * count)..<(v * count + count)]) }
            }
        }
        weights = result
        slopes = Self.slopes(positions, result, around)
        boxes = Array(repeating: .empty, count: count)
        for v in positions.indices {
            for k in 0..<4 where result[v].shares[k] > 0 { boxes[Int(result[v].bones[k])].add(positions[v]) }
        }
    }

    /// Fitted to how the shares of a point's neighbors differ from its own.
    private static func slopes(_ positions: [Vec3], _ weights: [Weights], _ neighbors: Shared<(Int) -> ArraySlice<UInt32>>) -> [Slopes] {
        var result = [Slopes](repeating: Slopes(), count: positions.count)
        result.withUnsafeMutableBufferPointer { out in
            let out = Shared(out)
            parallelRanges(positions.count, grain: 4096) { range in
                for v in range {
                    let own = weights[v], around = neighbors.value(v)
                    // All of it moves with one bone.
                    if own.shares[0] == UInt16(Weights.whole), around.allSatisfy({ weights[Int($0)] == own }) { continue }
                    var xx: Float = 0, yy: Float = 0, zz: Float = 0, xy: Float = 0, xz: Float = 0, yz: Float = 0
                    var toward = (Vec3.zero, Vec3.zero, Vec3.zero, Vec3.zero)
                    for n in around {
                        let e = positions[Int(n)] - positions[v], other = weights[Int(n)]
                        let l = e.lengthSquared
                        guard l > 0 else { continue }
                        let d = e / l.squareRoot()
                        xx += d.x * d.x; yy += d.y * d.y; zz += d.z * d.z
                        xy += d.x * d.y; xz += d.x * d.z; yz += d.y * d.z
                        func change(_ k: Int) -> Vec3 {
                            var there: Float = 0
                            for j in 0..<4 where other.bones[j] == own.bones[k] { there += other.share(j) }
                            return e * ((there - own.share(k)) / l)
                        }
                        // A slot that isn't used names the first bone, which has one already.
                        if own.shares[0] > 0 { toward.0 += change(0) }
                        if own.shares[1] > 0 { toward.1 += change(1) }
                        if own.shares[2] > 0 { toward.2 += change(2) }
                        if own.shares[3] > 0 { toward.3 += change(3) }
                    }
                    // Nothing says how it changes straight out of the surface, so that is taken as not at all.
                    let least = 1e-3 * (xx + yy + zz) + 1e-12
                    xx += least; yy += least; zz += least
                    let a = yy * zz - yz * yz, b = xz * yz - xy * zz, c = xy * yz - xz * yy
                    let size = xx * a + xy * b + xz * c
                    guard size > 0 else { continue }
                    let rows = (Vec3(a, b, c) / size, Vec3(b, xx * zz - xz * xz, xy * xz - xx * yz) / size,
                        Vec3(c, xy * xz - xx * yz, xx * yy - xy * xy) / size)
                    for (k, t) in [toward.0, toward.1, toward.2, toward.3].enumerated() {
                        out.value[v].x[k] = Float16(rows.0.dot(t))
                        out.value[v].y[k] = Float16(rows.1.dot(t))
                        out.value[v].z[k] = Float16(rows.2.dot(t))
                    }
                }
            }
        }
        return result
    }

    private static let softenings = 3

    /// How much each bone counts, from how far away each is and how thick the shape is around it.
    /// A belly is nearer to the bones of the back than to a leg beside it, because the back is thick
    /// enough to reach it and the leg isn't.
    fileprivate static func share(_ distances: [Float], _ thick: [Float], _ cell: Float, _ put: (Int, Float) -> Void) {
        var least = Float.infinity
        for (d, r) in zip(distances, thick) { least = min(least, d - r) }
        guard least.isFinite else { return }
        func weight(_ b: Int) -> Float {
            let d = distances[b], w = max(0, 1 - (d - thick[b] - least) / max(min(d, thick[b]), cell))
            return w * w
        }
        let total = distances.indices.reduce(0) { $0 + weight($1) }
        for b in distances.indices { put(b, weight(b) / total) }
    }

    /// The four that count most. Each counts less by as much as the fifth does, so a bone comes in
    /// and goes out at nothing, and there is never a step between one point and the next.
    private static func pick(_ shares: ArraySlice<Float>) -> Weights {
        var best = SIMD8<Float>(repeating: 0), bone = SIMD8<UInt8>(repeating: 0)
        for (b, w) in shares.enumerated() where w > best[4] {
            var k = 4
            while k > 0, best[k - 1] < w { best[k] = best[k - 1]; bone[k] = bone[k - 1]; k -= 1 }
            best[k] = w; bone[k] = UInt8(b)
        }
        var result = Weights(bones: .zero, shares: .zero)
        var total: Float = 0
        for k in 0..<4 { best[k] -= best[4]; total += best[k] }
        guard total > 0 else { result.shares[0] = UInt16(Weights.whole); return result }
        var left = Weights.whole
        for k in (0..<4).reversed() {
            let part = k == 0 ? left : min(left, Int((best[k] / total * Float(Weights.whole)).rounded()))
            guard part > 0 else { continue }
            result.bones[k] = bone[k]
            result.shares[k] = UInt16(part)
            left -= part
        }
        return result
    }

    static func distance(_ p: Vec3, _ a: Vec3, _ b: Vec3) -> Float {
        let ab = b - a, l = ab.lengthSquared
        return (a + ab * (l > 0 ? clamp((p - a).dot(ab) / l, 0, 1) : 0) - p).length
    }

    public init(_ snapshot: SculptMesh.Snapshot, _ skeleton: Skeleton) {
        let mesh = SculptMesh(snapshot.makeMesh())
        // The copy has its points in an order of its own, so they are matched up through the saved one.
        let skin = BoneSkin(mesh, skeleton)
        var live = [Int](repeating: 0, count: mesh.savedIndex.count)
        for (v, saved) in mesh.savedIndex.enumerated() { live[Int(saved)] = v }
        weights = snapshot.savedIndex.map { skin.weights[live[Int($0)]] }
        slopes = snapshot.savedIndex.map { skin.slopes[live[Int($0)]] }
        boxes = skin.boxes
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

    /// Which way the surface faces there. Worked out the same way as in Shaders.metal.
    func turn(_ n: Vec3, at p: Vec3, _ v: Int, by matrices: [Mat4]) -> Vec3 {
        let w = weights[v], s = slopes[v], moved = w.move(p, by: matrices)
        let a = n.cross(abs(n.x) < 0.6 ? Vec3(1, 0, 0) : Vec3(0, 1, 0)).normalized(), b = n.cross(a)
        func along(_ t: Vec3) -> Vec3 {
            var sum = Vec3.zero
            for k in 0..<4 where w.shares[k] > 0 {
                let m = matrices[Int(w.bones[k])]
                sum += m.transformVector(t) * w.share(k) + (m.transformPoint(p) - moved) * s.slope(k).dot(t)
            }
            return sum
        }
        return along(a).cross(along(b)).normalized(or: n)
    }
}

/// The inside of a shape, as small cells.
private struct Inside: Sendable {
    let cell: Float
    private let origin: Vec3
    private let nx, ny, nz: Int
    private let isInside: [Bool]
    /// The cells inside, one after the other, and where each cell is in that list, or -1.
    private let inside: [Int]
    private let place: [Int32]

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
        inside = outside.indices.filter { !outside[$0] }
        var place = [Int32](repeating: -1, count: outside.count)
        for (n, i) in inside.enumerated() { place[i] = Int32(n) }
        self.place = place
    }

    /// For every cell inside, how much each bone counts there. All nothing where none reaches.
    func shares(of bones: [Skeleton.Bone]) -> [Float] {
        let count = bones.count
        var fields = [[Float]](repeating: [], count: count)
        fields.withUnsafeMutableBufferPointer { out in
            let out = Shared(out)
            parallelRanges(count, grain: 1) { range in
                for b in range { out.value[b] = distances(from: bones[b].head, to: bones[b].tail) }
            }
        }
        let deep = depths()
        let thick = bones.map { bone in
            let along = spots(from: bone.head, to: bone.tail).map { deep[$0] }
            return along.isEmpty ? 0 : along.reduce(0, +) / Float(along.count)
        }
        var result = [Float](repeating: 0, count: inside.count * count)
        for (n, i) in inside.enumerated() {
            BoneSkin.share(fields.map { $0[i] }, thick, cell) { result[n * count + $0] = $1 }
        }
        return result
    }

    /// Each cell a little more like the ones it touches.
    func softened(_ shares: [Float], _ count: Int) -> [Float] {
        var result = shares
        let steps = [-1, 1, -nx, nx, -nx * ny, nx * ny]
        result.withUnsafeMutableBufferPointer { out in
            let out = Shared(out)
            parallelRanges(inside.count, grain: 1024) { range in
                for n in range {
                    var around: Float = 1
                    for step in steps {
                        let i = inside[n] + step
                        guard i >= 0, i < place.count, place[i] >= 0 else { continue }
                        around += 1
                        for b in 0..<count { out.value[n * count + b] += shares[Int(place[i]) * count + b] }
                    }
                    for b in 0..<count { out.value[n * count + b] /= around }
                }
            }
        }
        return result
    }

    /// The cells a bone goes through, but for its very ends, where two bones meet and neither is nearer.
    private func spots(from a: Vec3, to b: Vec3) -> [Int] {
        let n = max(1, Int(((b - a).length / cell * 2).rounded(.up)))
        return (0...n).compactMap { i in
            let c = (a + (b - a) * (0.04 + 0.92 * Float(i) / Float(n)) - origin) / cell
            let x = Int(c.x.rounded(.down)), y = Int(c.y.rounded(.down)), z = Int(c.z.rounded(.down))
            guard x > 0, y > 0, z > 0, x < nx - 1, y < ny - 1, z < nz - 1 else { return nil }
            return x + nx * (y + ny * z)
        }
    }

    /// How far every cell is from a bone, walking inside the shape. Infinite where there is no
    /// way through.
    func distances(from a: Vec3, to b: Vec3) -> [Float] { walk(from: spots(from: a, to: b)) }

    /// How deep inside the shape every cell is.
    private func depths() -> [Float] { walk(from: isInside.indices.filter { !isInside[$0] }) }

    private func walk(from starts: [Int]) -> [Float] {
        var result = [Float](repeating: .infinity, count: isInside.count)
        var heap = Heap()
        for j in starts where result[j] > 0 { result[j] = 0; heap.push(0, j) }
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

    /// The cells inside among the eight around a place, and how near each is.
    func corners(of p: Vec3) -> [(Int, Float)] {
        let q = (p - origin) / cell - Vec3(repeating: 0.5)
        let x = Int(q.x.rounded(.down)), y = Int(q.y.rounded(.down)), z = Int(q.z.rounded(.down))
        let f = q - Vec3(Float(x), Float(y), Float(z))
        var out: [(Int, Float)] = []
        for k in 0..<8 {
            let X = x + (k & 1), Y = y + (k >> 1 & 1), Z = z + (k >> 2)
            guard X >= 0, Y >= 0, Z >= 0, X < nx, Y < ny, Z < nz else { continue }
            let j = X + nx * (Y + ny * Z)
            guard place[j] >= 0 else { continue }
            out.append((Int(place[j]), (k & 1 == 1 ? f.x : 1 - f.x) * (k & 2 == 2 ? f.y : 1 - f.y) * (k & 4 == 4 ? f.z : 1 - f.z)))
        }
        return out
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
