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
            weights = Array(repeating: Weights(bones: .zero, shares: SIMD4(UInt16(Weights.whole), 0, 0, 0)), count: positions.count)
            slopes = Array(repeating: Slopes(), count: positions.count)
            return
        }
        let grid = Inside(positions: positions, triangles: triangles, cellsAlong: Self.cellsAlong)
        let count = bones.count
        // For every cell inside, how much each bone counts there.
        let cells = (0..<Self.softenings).reduce(grid.shares(of: bones)) { cells, _ in grid.softened(cells, count) }
        let outward = Self.normals(positions, triangles)
        var shares = [Float](repeating: 0, count: positions.count * count)
        shares.withUnsafeMutableBufferPointer { out in
            let out = Shared(out)
            parallelRanges(positions.count, grain: 4096) { range in
                for v in range {
                    for (cell, near) in grid.around(positions[v], facing: outward[v]) {
                        for b in 0..<count { out.value[v * count + b] += cells[cell * count + b] * near }
                    }
                    var sum: Float = 0
                    for b in 0..<count { sum += out.value[v * count + b] }
                    if sum > 0 { for b in 0..<count { out.value[v * count + b] /= sum } }
                }
            }
        }
        Self.carryLoosePieces(&shares, positions, bones, neighbors)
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

    /// Enough that the steps between cells don't show as ripples where a thick shape folds.
    private static let softenings = 8

    private static func normals(_ positions: [Vec3], _ triangles: [UInt32]) -> [Vec3] {
        var result = [Vec3](repeating: .zero, count: positions.count)
        for t in stride(from: 0, to: triangles.count, by: 3) {
            let a = Int(triangles[t]), b = Int(triangles[t + 1]), c = Int(triangles[t + 2])
            let n = (positions[b] - positions[a]).cross(positions[c] - positions[a])
            result[a] += n; result[b] += n; result[c] += n
        }
        return result.map { $0.normalized(or: .zero) }
    }

    /// A piece that no bone reaches, such as a floating eye, goes whole with the nearest one.
    private static func carryLoosePieces(
        _ shares: inout [Float], _ positions: [Vec3], _ bones: [Skeleton.Bone], _ neighbors: (Int) -> ArraySlice<UInt32>
    ) {
        let count = bones.count
        func isLoose(_ v: Int) -> Bool { (0..<count).allSatisfy { shares[v * count + $0] == 0 } }
        var isSeen = [Bool](repeating: false, count: positions.count)
        for first in positions.indices where !isSeen[first] && isLoose(first) {
            var piece = [first], k = 0, best = (bone: 0, far: Float.infinity)
            isSeen[first] = true
            while k < piece.count {
                let v = piece[k]
                k += 1
                for (b, bone) in bones.enumerated() {
                    let d = distance(positions[v], bone.head, bone.tail)
                    if d < best.far { best = (b, d) }
                }
                for n in neighbors(v) where !isSeen[Int(n)] && isLoose(Int(n)) { isSeen[Int(n)] = true; piece.append(Int(n)) }
            }
            for v in piece { shares[v * count + best.bone] = 1 }
        }
    }

    /// How much each bone counts, from how far away each is and how thick the shape is around it.
    /// A belly is nearer to the bones of the back than to a leg beside it, because the back is thick
    /// enough to reach it and the leg isn't.
    static func share(_ distances: [Float], _ thick: [Float], _ cell: Float, _ put: (Int, Float) -> Void) {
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
        var total = best[0] + best[1] + best[2] + best[3]
        guard total > 0 else { result.shares[0] = UInt16(Weights.whole); return result }
        // Where five or more count alike, taking all of it off would leave next to nothing.
        let off = best[4] * min(1, (total - 4 * best[4]) / (0.3 * total))
        for k in 0..<4 { best[k] -= off }
        total -= 4 * off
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
