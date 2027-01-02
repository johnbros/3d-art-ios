/// What a stroke changed: the old contents of each chunk it touched, and nothing else.
public struct SculptDelta: Sendable {
    struct Piece: Sendable {
        var chunk: Int
        var positions: [Vec3]?
        var colors: [PointColor]?
        var surfaces: [PointSurface]?
    }

    var pieces: [Piece] = []
    /// Points and triangles that were added, when there were any.
    var patch: MeshPatch?

    public var chunkCount: Int { pieces.count }
    public var byteCount: Int {
        pieces.reduce(patch?.byteCount ?? 0) {
            $0 + ($1.positions?.count ?? 0) * MemoryLayout<Vec3>.stride
                + (($1.colors?.count ?? 0) + ($1.surfaces?.count ?? 0)) * 4
        }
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

    let mesh: SculptMesh
    let brush: Brush
    private let paint: Paint
    private let mirror: Bool
    /// How many triangles adding detail may lead to. Zero leaves the points as they are.
    private let detailLimit: Int

    private var saved: [Int: SculptDelta.Piece] = [:]
    private var patch: MeshPatch?
    /// Moved since the last `finishBatch`.
    private var moved: [UInt32] = []
    private var movedStamp: [Bool]

    // Scratch reused by every dab.
    private(set) var points: [UInt32] = []
    private(set) var weights: [Vec2] = []
    private var targets: [Vec3] = []
    private var slotPoints: [UInt32] = []
    private var slotWeights: [Vec2] = []

    private var grab: Grab?
    private struct Grab {
        var points: [UInt32]
        var weights: [Vec2]
        var origins: [Vec3]
        var chunks: [Int]
        var dab: Dab
        var slide: (way: Vec3, ahead: Float)?
    }

    /// The length of a triangle's side where a brush adds detail, as a share of its radius.
    static let detailShare: Float = 1 / 7
    /// The edge of a painted line has to look sharp, so paint needs more points than clay.
    static let paintShare: Float = 1 / 11

    public init(
        on mesh: SculptMesh, brush: Brush, mirror: Bool, detailLimit: Int = 0,
        paint: Paint = Paint(color: Mesh.clayColor)
    ) {
        self.paint = paint
        self.detailLimit = detailLimit
        self.mesh = mesh
        self.brush = brush
        self.mirror = mirror
        movedStamp = Array(repeating: false, count: mesh.pointCount)
    }

    public var hasChanges: Bool { !saved.isEmpty || patch != nil }

    // MARK: Brushes that leave a trail of dabs

    public func apply(_ dab: Dab) {
        guard brush.kind != .grab, dab.radius > 0 else { return }
        let dabs = mirror ? [dab, dab.mirrored] : [dab]
        if brush.kind == .protect {
            protect(dabs)
            return
        }
        if ![.smooth, .flatten, .soften].contains(brush.kind) { addDetail(dabs) }
        // Smoothing has to reach round a thin edge; the others must not push the far side
        // of a thin shape.
        gather(dabs, facingOnly: brush.kind != .smooth)
        guard !points.isEmpty else { return }
        if brush.kind.isForColor {
            for c in touchedChunks() { saveColors(c) }
            if brush.kind == .paint { lay(paint) } else { soften() }
            mesh.markChanged(points)
            return
        }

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
    private func gather(_ dabs: [Dab], facingOnly: Bool, heedsMask: Bool = true) {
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
                                            if heedsMask { w *= 1 - Float(s[v].mask) / 255 }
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
                    move += n * (sign * 0.11 * r * s * w[k])
                case .inflate:
                    move += normals[v] * (sign * 0.06 * r * s * w[k])
                case .crease:
                    let sideways = (c - p[v]) - n * (c - p[v]).dot(n)
                    move += (n * (-sign * 0.065 * r) + sideways * 0.14) * (s * w[k] * w[k])
                case .flatten:
                    move -= n * ((p[v] - m).dot(n) * min(1, 0.6 * s * w[k]))
                case .smooth, .grab, .protect, .paint, .soften:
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
            mesh.neighbors.spans.withUnsafeBufferPointer { spans in
                mesh.neighbors.items.withUnsafeBufferPointer { near in
                    for (i, v) in points.enumerated() {
                        let around = spans[Int(v)].range
                        guard !around.isEmpty else { targets.append(p[Int(v)]); continue }
                        var sum = Vec3.zero
                        for k in around { sum += p[Int(near[k])] }
                        let w = max(weights[i].x, weights[i].y) * s
                        targets.append(mix(p[Int(v)], sum / Float(around.count), w))
                    }
                }
            }
        }
    }

    // MARK: Protect

    /// Full right up to near the rim, so that one pass covers an area evenly.
    private func protect(_ dabs: [Dab]) {
        gather(dabs, facingOnly: false, heedsMask: false)
        guard !points.isEmpty else { return }
        for c in touchedChunks() where saved[c] == nil {
            saved[c] = .init(chunk: c, surfaces: Array(mesh.surfaces[mesh.chunks[c].points]))
        }
        let strength = brush.strength
        mesh.surfaces.withUnsafeMutableBufferPointer { s in
            for (i, v) in points.enumerated() {
                let cover = UInt8(min(1, max(weights[i].x, weights[i].y) * 6) * strength * 255)
                let old = s[Int(v)].mask
                s[Int(v)].mask = brush.reversed ? min(old, 255 - cover) : max(old, cover)
            }
        }
        mesh.markChanged(points)
    }

    // MARK: Grab

    /// Picks up everything under the brush. It stays picked up until the stroke ends.
    public func beginGrab(_ dab: Dab) {
        let dabs = mirror ? [dab, dab.mirrored] : [dab]
        gather(dabs, facingOnly: false)
        grab = Grab(
            points: points, weights: weights, origins: points.map { mesh.positions[Int($0)] },
            chunks: touchedChunks(), dab: dab)
    }

    /// Takes clay along that lies ahead of the brush, or only what is under it. `moveGrab` has to
    /// follow.
    func slideGrab(_ slide: (way: Vec3, ahead: Float)?) {
        guard let old = grab, old.slide != nil || slide != nil else { return }
        if let slide, let was = old.slide, was.way.dot(slide.way) > 0.9995, abs(was.ahead / slide.ahead - 1) < 0.02 { return }
        if !saved.isEmpty { moveGrab(to: .zero) }
        guard let slide else { return beginGrab(old.dab) }
        beginGrab(Dab(center: old.dab.center, normal: old.dab.normal, radius: slide.ahead))
        // An egg with its long end ahead, cut out of the ball that was gathered.
        let r = old.dab.radius, squeeze = r / slide.ahead
        func weight(_ p: Vec3, _ center: Vec3, _ way: Vec3) -> Float {
            let v = p - center, along = v.dot(way), side = v - way * along, a = along > 0 ? along * squeeze : along
            let d2 = side.lengthSquared + a * a
            return d2 < r * r ? falloff(distanceSquared: d2, radius: r) : 0
        }
        var new = grab!
        new.points.removeAll(keepingCapacity: true)
        new.weights.removeAll(keepingCapacity: true)
        new.origins.removeAll(keepingCapacity: true)
        for (i, v) in grab!.points.enumerated() {
            let p = grab!.origins[i]
            var w = Vec2(
                weight(p, old.dab.center, slide.way), mirror ? weight(p, old.dab.center.mirroredX, slide.way.mirroredX) : 0)
            w *= 1 - Float(mesh.surfaces[Int(v)].mask) / 255
            guard w.x + w.y > 0 else { continue }
            new.points.append(v)
            new.weights.append(w)
            new.origins.append(p)
        }
        new.dab = old.dab
        new.slide = slide
        grab = new
    }

    /// Looks at the clay as it was before the pull. `moveGrab` has to follow.
    func beforeGrab<T>(_ look: () -> T) -> T {
        if !saved.isEmpty { moveGrab(to: .zero) }
        return look()
    }

    /// Moves what was picked up to `offset` from where it started.
    ///
    /// - Parameter lift: how far the way there arches over the clay. What is only partly held
    ///   trails behind along that arch, and doesn't cut through below it.
    public func moveGrab(to offset: Vec3, lift: Vec3 = .zero) {
        guard let grab, !grab.points.isEmpty else { return }
        for c in grab.chunks { save(c) }
        let s = brush.strength
        let other = offset.mirroredX, otherLift = lift.mirroredX
        mesh.positions.withUnsafeMutableBufferPointer { p in
            for (i, v) in grab.points.enumerated() {
                let w = grab.weights[i]
                let arch = lift * (4 * w.x * (1 - w.x)) + otherLift * (4 * w.y * (1 - w.y))
                let move = (offset * w.x + other * w.y + arch) * (Self.overlapScale(w) * s)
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
        // What was added during the stroke goes away again with the patch.
        if let patch, c >= patch.chunkCount { return }
        if saved[c] == nil { saved[c] = .init(chunk: c, positions: Array(mesh.positions[mesh.chunks[c].points])) }
    }

    private func saveColors(_ c: Int) {
        if let patch, c >= patch.chunkCount { return }
        guard saved[c] == nil else { return }
        let range = mesh.chunks[c].points
        saved[c] = .init(chunk: c, colors: Array(mesh.colors[range]), surfaces: Array(mesh.surfaces[range]))
    }

    /// Adds points where pulling stretched the surface thin.
    private func fillIn(_ grab: Grab) {
        self.grab = nil
        guard detailLimit > mesh.triangleCount else { return }
        var new = mesh.startPatch()
        if mesh.refine(
            around: grab.points, edge: grab.dab.radius * Self.detailShare, limit: detailLimit, into: &new)
        { patch = new }
    }

    /// Makes sure there are enough points under the brush to show what it does.
    private func addDetail(_ dabs: [Dab]) {
        guard detailLimit > mesh.triangleCount else { return }
        let isFirst = patch == nil
        // Taken out, not copied. It can be big by the end of a stroke.
        var new = patch ?? mesh.startPatch()
        patch = nil
        let radius = dabs[0].radius
        let share = brush.kind == .paint ? Self.paintShare : Self.detailShare
        let isFiner = mesh.refine(
            near: dabs.map(\.center), radius: radius, edge: radius * share, limit: detailLimit, into: &new)
        if isFiner || !isFirst { patch = new }
        guard isFiner else { return }
        movedStamp += Array(repeating: false, count: mesh.pointCount - movedStamp.count)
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
        if let grab, !saved.isEmpty { fillIn(grab) }
        guard hasChanges else { return nil }
        defer { saved = [:]; patch = nil }
        return SculptDelta(pieces: saved.sorted { $0.key < $1.key }.map(\.value), patch: patch)
    }

    /// Puts everything back as it was before the stroke.
    public func cancel() {
        // Nothing to fill in when it all goes back.
        grab = nil
        if let delta = finish() { _ = mesh.exchange(delta) }
    }
}
