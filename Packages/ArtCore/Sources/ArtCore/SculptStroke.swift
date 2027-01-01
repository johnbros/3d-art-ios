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

    private func gather(_ dabs: [Dab], facingOnly: Bool) {
        points.removeAll(keepingCapacity: true)
        weights.removeAll(keepingCapacity: true)
        for (d, dab) in dabs.enumerated() {
            let other = dabs.count == 2 ? dabs[1 - d] : nil
            mesh.forEachPoint(near: dab.center, radius: dab.radius) { v, d2 in
                let p = mesh.positions[v]
                var w = Vec2(falloff(distanceSquared: d2, radius: dab.radius), 0)
                if let other {
                    let e2 = (p - other.center).lengthSquared
                    if e2 < other.radius * other.radius {
                        // Under both brushes: handled once, with the first.
                        if d == 1 { return }
                        w.y = falloff(distanceSquared: e2, radius: other.radius)
                    }
                }
                if d == 1 { w = Vec2(0, w.x) }
                if facingOnly {
                    let n = mesh.normals[v]
                    w.x *= smoothstep(-0.2, 0.4, n.dot(dabs[0].normal))
                    if dabs.count == 2 { w.y *= smoothstep(-0.2, 0.4, n.dot(dabs[1].normal)) }
                }
                w *= 1 - Float(mesh.surfaces[v].mask) / 255
                guard w.x + w.y > 0 else { return }
                points.append(UInt32(v))
                weights.append(w)
            }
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

        targets.removeAll(keepingCapacity: true)
        for (i, v) in points.enumerated() {
            let p = mesh.positions[Int(v)], w = weights[i]
            var move = Vec3.zero
            for (k, side) in sides.enumerated() where w[k] > 0 {
                let (n, m, c) = side
                switch kind {
                case .build:
                    move += n * (sign * 0.07 * r * s * w[k])
                case .inflate:
                    move += mesh.normals[Int(v)] * (sign * 0.06 * r * s * w[k])
                case .crease:
                    let sideways = (c - p) - n * (c - p).dot(n)
                    move += (n * (-sign * 0.065 * r) + sideways * 0.14) * (s * w[k] * w[k])
                case .flatten:
                    move -= n * ((p - m).dot(n) * min(1, 0.6 * s * w[k]))
                case .smooth, .grab:
                    break
                }
            }
            targets.append(p + move * Self.overlapScale(w))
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
