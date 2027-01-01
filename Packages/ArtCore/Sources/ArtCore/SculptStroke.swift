/// What a stroke changed: the old contents of each chunk it touched, and nothing else.
public struct SculptDelta: Sendable {
    struct Piece: Sendable {
        var chunk: Int
        var positions: [Vec3]
    }

    var pieces: [Piece]

    public var chunkCount: Int { pieces.count }
    public var byteCount: Int {
        pieces.reduce(0) { $0 + $1.positions.count * MemoryLayout<Vec3>.stride }
    }
}

/// One stroke on one mesh, from touching down to lifting off. Everything here is in the
/// mesh's own space.
public final class SculptStroke {
    public struct Dab: Sendable {
        public var center: Vec3
        public var normal: Vec3
        public var radius: Float

        public init(center: Vec3, normal: Vec3, radius: Float) {
            self.center = center; self.normal = normal; self.radius = radius
        }

        var mirrored: Dab { Dab(center: center.mirroredX, normal: normal.mirroredX, radius: radius) }
    }

    /// The gap between dabs, as a share of the brush radius.
    public static let spacing: Float = 0.2

    private let mesh: SculptMesh
    private let brush: Brush
    private let mirror: Bool

    private var saved: [Int: [Vec3]] = [:]
    /// Moved since the last `finishBatch`.
    private var moved: [UInt32] = []
    private var movedStamp: [Bool]

    // Scratch reused by every dab.
    private var points: [UInt32] = []
    private var weights: [Vec2] = []
    private var targets: [Vec3] = []
    private var slotPoints: [UInt32] = []
    private var slotWeights: [Vec2] = []

    private var grab: Grab?
    private struct Grab {
        var points: [UInt32]
        var weights: [Vec2]
        var origins: [Vec3]
        var chunks: [Int]
    }

    public init(on mesh: SculptMesh, brush: Brush, mirror: Bool) {
        self.mesh = mesh
        self.brush = brush
        self.mirror = mirror
        movedStamp = Array(repeating: false, count: mesh.pointCount)
    }

    public var hasChanges: Bool { !saved.isEmpty }

    // MARK: Brushes that leave a trail of dabs

    public func apply(_ dab: Dab) {
        guard brush.kind != .grab, dab.radius > 0 else { return }
        let dabs = mirror ? [dab, dab.mirrored] : [dab]
        // Smoothing has to reach round a thin edge; the others must not push the far side
        // of a thin shape.
        gather(dabs, facingOnly: brush.kind != .smooth)
        guard !points.isEmpty else { return }

        switch brush.kind {
        case .smooth: smooth()
        default: displace(dabs)
        }
        let chunks = touchedChunks()
        for c in chunks { save(c) }
        mesh.positions.withUnsafeMutableBufferPointer { p in
            for (i, v) in points.enumerated() { p[Int(v)] = targets[i] }
        }
        mesh.refreshBounds(movedIn: chunks)
        noteMoved(points)
    }

    /// Finds the points under the brushes and how strongly each acts there.
    private func gather(_ dabs: [Dab], facingOnly: Bool) {
        points.removeAll(keepingCapacity: true)
        weights.removeAll(keepingCapacity: true)
        let one = dabs[0], two = dabs.count == 2 ? dabs[1] : dabs[0]
        let hasTwo = dabs.count == 2
        let r2 = one.radius * one.radius
        var near = mesh.chunks(near: one.center, radius: one.radius)
        if hasTwo {
            let seen = Set(near)
            near += mesh.chunks(near: two.center, radius: two.radius).filter { !seen.contains($0) }
        }

        // Each chunk fills its own slice of a shared list, several at once, and the slices
        // are packed together afterward.
        var starts = [0]
        for c in near { starts.append(starts.last! + mesh.chunks[c].points.count) }
        if slotPoints.count < starts.last! {
            slotPoints = Array(repeating: 0, count: starts.last!)
            slotWeights = Array(repeating: .zero, count: starts.last!)
        }
        var found = [Int](repeating: 0, count: near.count)
        mesh.positions.withUnsafeBufferPointer { p in
            mesh.normals.withUnsafeBufferPointer { n in
                mesh.surfaces.withUnsafeBufferPointer { s in
                    slotPoints.withUnsafeMutableBufferPointer { outP in
                        slotWeights.withUnsafeMutableBufferPointer { outW in
                            found.withUnsafeMutableBufferPointer { found in
                                let io = Shared((p, n, s, outP, outW, found))
                                let ranges = near.map { mesh.chunks[$0].points }, first = starts
                                parallelRanges(near.count, grain: 4) { work in
                                    let (p, n, s, outP, outW, found) = io.value
                                    for i in work {
                                        var k = first[i]
                                        for v in ranges[i] {
                                            let a2 = (p[v] - one.center).lengthSquared
                                            let b2 = hasTwo ? (p[v] - two.center).lengthSquared : .infinity
                                            guard a2 < r2 || b2 < r2 else { continue }
                                            var w = Vec2(
                                                falloff(distanceSquared: a2, radius: one.radius),
                                                hasTwo ? falloff(distanceSquared: b2, radius: two.radius) : 0)
                                            if facingOnly {
                                                w.x *= smoothstep(-0.2, 0.4, n[v].dot(one.normal))
                                                w.y *= smoothstep(-0.2, 0.4, n[v].dot(two.normal))
                                            }
                                            w *= 1 - Float(s[v].mask) / 255
                                            guard w.x + w.y > 0 else { continue }
                                            outP[k] = UInt32(v)
                                            outW[k] = w
                                            k += 1
                                        }
                                        found[i] = k - first[i]
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        for i in near.indices where found[i] > 0 {
            points.append(contentsOf: slotPoints[starts[i]..<starts[i] + found[i]])
            weights.append(contentsOf: slotWeights[starts[i]..<starts[i] + found[i]])
        }
    }

    /// Where the two mirrored brushes overlap, their sum is scaled back so the middle line
    /// gets no more than either brush alone would give it.
    @inline(__always)
    private static func overlapScale(_ w: Vec2) -> Float { max(w.x, w.y) / (w.x + w.y) }

    private func displace(_ dabs: [Dab]) {
        // The surface's average direction and middle under the first brush. Its mirror image
        // serves the second, which keeps both sides exactly alike.
        var normal = Vec3.zero, middle = Vec3.zero, total: Float = 0
        for (i, v) in points.enumerated() where weights[i].x > 0 {
            normal += mesh.normals[Int(v)] * weights[i].x
            middle += mesh.positions[Int(v)] * weights[i].x
            total += weights[i].x
        }
        normal = normal.normalized(or: dabs[0].normal)
        middle = total > 0 ? middle / total : dabs[0].center

        let sign: Float = brush.reversed ? -1 : 1
        let r = dabs[0].radius, s = brush.strength
        let kind = brush.kind
        let sides = dabs.count == 2
            ? [(normal, middle, dabs[0].center), (normal.mirroredX, middle.mirroredX, dabs[1].center)]
            : [(normal, middle, dabs[0].center)]

        makeTargets { i, v, p, normals in
            let w = self.weights[i]
            var move = Vec3.zero
            for (k, side) in sides.enumerated() where w[k] > 0 {
                let (n, m, c) = side
                switch kind {
                case .build:
                    move += n * (sign * 0.07 * r * s * w[k])
                case .inflate:
                    move += normals[v] * (sign * 0.06 * r * s * w[k])
                case .crease:
                    let sideways = (c - p[v]) - n * (c - p[v]).dot(n)
                    move += (n * (-sign * 0.065 * r) + sideways * 0.14) * (s * w[k] * w[k])
                case .flatten:
                    move -= n * ((p[v] - m).dot(n) * min(1, 0.6 * s * w[k]))
                case .smooth, .grab:
                    break
                }
            }
            return p[v] + move * Self.overlapScale(w)
        }
    }

    /// Works out where every gathered point goes, without moving any yet.
    private func makeTargets(
        _ place: (Int, Int, UnsafeBufferPointer<Vec3>, UnsafeBufferPointer<Vec3>) -> Vec3
    ) {
        targets.removeAll(keepingCapacity: true)
        targets.reserveCapacity(points.count)
        mesh.positions.withUnsafeBufferPointer { p in
            mesh.normals.withUnsafeBufferPointer { n in
                for (i, v) in points.enumerated() { targets.append(place(i, Int(v), p, n)) }
            }
        }
    }

    private func smooth() {
        targets.removeAll(keepingCapacity: true)
        let s = brush.strength
        mesh.positions.withUnsafeBufferPointer { p in
            mesh.neighborStart.withUnsafeBufferPointer { start in
                mesh.neighbors.withUnsafeBufferPointer { near in
                    for (i, v) in points.enumerated() {
                        let from = Int(start[Int(v)]), to = Int(start[Int(v) + 1])
                        guard to > from else { targets.append(p[Int(v)]); continue }
                        var sum = Vec3.zero
                        for k in from..<to { sum += p[Int(near[k])] }
                        let w = max(weights[i].x, weights[i].y) * s
                        targets.append(mix(p[Int(v)], sum / Float(to - from), w))
                    }
                }
            }
        }
    }

    // MARK: Grab

    /// Picks up everything under the brush. It stays picked up until the stroke ends.
    public func beginGrab(_ dab: Dab) {
        let dabs = mirror ? [dab, dab.mirrored] : [dab]
        gather(dabs, facingOnly: false)
        grab = Grab(
            points: points, weights: weights, origins: points.map { mesh.positions[Int($0)] },
            chunks: touchedChunks())
    }

    /// Moves what was picked up to `offset` from where it started.
    public func moveGrab(to offset: Vec3) {
        guard let grab, !grab.points.isEmpty else { return }
        for c in grab.chunks { save(c) }
        let s = brush.strength
        let other = offset.mirroredX
        mesh.positions.withUnsafeMutableBufferPointer { p in
            for (i, v) in grab.points.enumerated() {
                let w = grab.weights[i]
                let move = (offset * w.x + other * w.y) * (Self.overlapScale(w) * s)
                p[Int(v)] = grab.origins[i] + move
            }
        }
        mesh.refreshBounds(movedIn: grab.chunks)
        noteMoved(grab.points)
    }

    // MARK: Bookkeeping

    private func touchedChunks() -> [Int] {
        var result: [Int] = []
        var seen = Set<UInt32>()
        var last = UInt32.max
        for v in points {
            let c = mesh.chunkOfPoint[Int(v)]
            if c != last {
                last = c
                if seen.insert(c).inserted { result.append(Int(c)) }
            }
        }
        return result
    }

    private func save(_ c: Int) {
        if saved[c] == nil { saved[c] = Array(mesh.positions[mesh.chunks[c].points]) }
    }

    private func noteMoved(_ list: [UInt32]) {
        movedStamp.withUnsafeMutableBufferPointer { s in
            for v in list where !s[Int(v)] {
                s[Int(v)] = true
                moved.append(v)
            }
        }
    }

    /// Call once after the dabs of a frame. Shading is refreshed here, not on every dab.
    public func finishBatch() {
        mesh.pointsMoved(moved)
        movedStamp.withUnsafeMutableBufferPointer { s in for v in moved { s[Int(v)] = false } }
        moved.removeAll(keepingCapacity: true)
    }

    /// Ends the stroke. Nil when it never touched anything.
    public func finish() -> SculptDelta? {
        finishBatch()
        guard hasChanges else { return nil }
        let pieces = saved.sorted { $0.key < $1.key }
            .map { SculptDelta.Piece(chunk: $0.key, positions: $0.value) }
        saved = [:]
        return SculptDelta(pieces: pieces)
    }

    /// Puts everything back as it was before the stroke.
    public func cancel() {
        if let delta = finish() { _ = mesh.exchange(delta.pieces) }
    }
}
