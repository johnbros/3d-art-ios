import Foundation

// Making a surface anew gives it even faces, all of one size. Something carved up close is finer
// than that and would be washed away, and so would fine paint. So where the old surface was finer
// than the new one, the new one is cut finer too and laid back onto the old.

extension Fuse {
    /// - Parameter cell: the size of the faces in `mesh`.
    public static func restoringDetail(_ mesh: Mesh, of sources: [Source], cell: Float, triangleLimit: Int) -> SculptMesh {
        let new = SculptMesh(mesh)
        let old = OldSurface(sources, cell: cell)
        guard old.isFiner else { return new }
        var patch = new.startPatch()
        var edge = cell / 2
        // Each round halves the faces, and the next one sees the shape better for it.
        for _ in 0..<4 where !Task.isCancelled {
            let didAdd = new.refine(edge: edge, limit: triangleLimit, into: &patch) { t in
                let (a, b, c) = new.corners(t)
                let p = (new.positions[Int(a)] + new.positions[Int(b)] + new.positions[Int(c)]) / 3
                return old.edge(near: p) < edge * 1.5
            }
            guard didAdd else { break }
            old.lay(new)
            edge /= 2
        }
        // In order again, with its points in chunks that are close together.
        return SculptMesh(new.makeMesh())
    }
}

/// What the new surface is made from, sorted by place.
private struct OldSurface: Sendable {
    private struct Triangle {
        var a, b, c: Vec3
        var normal: Vec3
        var corners: SIMD3<UInt32>
        var source: Int32
    }

    private let cell: Float
    private var triangles: [Triangle] = []
    private let meshes: [Mesh]
    /// Boxes around boxes, down to a few triangles each. The boxes of a level are in a row, two
    /// for each of the level above.
    private var boxes: [Bounds] = []
    private var levels: [Int] = []
    private static let leaf = 6
    /// How long the sides of faces are around a place.
    private var edges: [SIMD3<Int32>: Float] = [:]
    let isFiner: Bool

    init(_ sources: [Fuse.Source], cell: Float) {
        self.cell = cell
        meshes = sources.map(\.baked)
        var sums: [SIMD3<Int32>: (length: Float, count: Float)] = [:]
        func bin(_ p: Vec3) -> SIMD3<Int32> { Self.bin(p, cell) }
        for (i, mesh) in meshes.enumerated() {
            for f in 0..<mesh.faceCount {
                let corners = mesh.face(f), first = corners.first!
                for k in corners.indices.dropFirst().dropLast() {
                    let b = corners[k], c = corners[k + 1]
                    let p = mesh.positions[Int(first)], q = mesh.positions[Int(b)], r = mesh.positions[Int(c)]
                    let normal = (q - p).cross(r - p)
                    guard normal.lengthSquared > 0 else { continue }
                    triangles.append(Triangle(
                        a: p, b: q, c: r, normal: normal.normalized(), corners: SIMD3(first, b, c), source: Int32(i)))
                    // What is much larger than the new faces says nothing about fine places.
                    let least = pointwiseMin(p, pointwiseMin(q, r)), most = pointwiseMax(p, pointwiseMax(q, r))
                    guard (most - least).max() < cell * 3 else { continue }
                    let low = bin(least), high = bin(most)
                    // As long as the sides of an even triangle that is this large.
                    let length = (normal.length * 1.15).squareRoot()
                    for x in low.x...high.x { for y in low.y...high.y { for z in low.z...high.z {
                        let old = sums[SIMD3(x, y, z)] ?? (0, 0)
                        sums[SIMD3(x, y, z)] = (old.length + length, old.count + 1)
                    } } }
                }
            }
        }
        edges = sums.mapValues { $0.length / $0.count }
        isFiner = edges.values.contains { $0 < cell * 0.75 }
        if isFiner { sort() }
    }

    /// Puts triangles that are near each other next to each other, and boxes around them.
    private mutating func sort() {
        var box = Bounds.empty
        for t in triangles { box.add(t.a) }
        let scale = 1023 / max(box.size.max(), 1e-12)
        func spread(_ v: Float) -> UInt32 {
            var x = UInt32(min(1023, max(0, v)))
            x = (x | x << 16) & 0x030000FF
            x = (x | x << 8) & 0x0300F00F
            x = (x | x << 4) & 0x030C30C3
            return (x | x << 2) & 0x09249249
        }
        let keys = triangles.enumerated().map { i, t -> UInt64 in
            let p = ((t.a + t.b + t.c) / 3 - box.min) * scale
            return UInt64(spread(p.x) | spread(p.y) << 1 | spread(p.z) << 2) << 32 | UInt64(i)
        }.sorted()
        triangles = keys.map { triangles[Int(UInt32(truncatingIfNeeded: $0))] }

        var level = stride(from: 0, to: triangles.count, by: Self.leaf).map { start in
            var box = Bounds.empty
            for t in triangles[start..<min(start + Self.leaf, triangles.count)] { box.add(t.a); box.add(t.b); box.add(t.c) }
            return box
        }
        var all = [level]
        while level.count > 1 {
            level = stride(from: 0, to: level.count, by: 2).map { i in
                var box = level[i]
                if i + 1 < level.count { box.add(level[i + 1]) }
                return box
            }
            all.append(level)
        }
        for level in all.reversed() {
            levels.append(boxes.count)
            boxes += level
        }
        levels.append(boxes.count)
    }

    /// Looks at every triangle in the boxes that `isWorth` lets through, nearer boxes first.
    @inline(__always)
    private func search(_ isWorth: (Bounds) -> Float?, _ look: (Int) -> Void) {
        let depth = levels.count - 2
        withUnsafeTemporaryAllocation(of: (level: Int32, at: Int32).self, capacity: 80) { stack in
            var top = 1
            stack[0] = (0, 0)
            while top > 0 {
                top -= 1
                let (level, at) = (Int(stack[top].level), Int(stack[top].at))
                guard isWorth(boxes[levels[level] + at]) != nil else { continue }
                if level == depth {
                    for i in at * Self.leaf..<min((at + 1) * Self.leaf, triangles.count) { look(i) }
                    continue
                }
                let first = at * 2, count = levels[level + 2] - levels[level + 1]
                let one = isWorth(boxes[levels[level + 1] + first])
                let two = first + 1 < count ? isWorth(boxes[levels[level + 1] + first + 1]) : nil
                let isOneNearer = one ?? .infinity <= two ?? .infinity
                // The one put on last is looked at first.
                for (far, which) in [(isOneNearer ? two : one, isOneNearer ? 1 : 0), (isOneNearer ? one : two, isOneNearer ? 0 : 1)] where far != nil {
                    stack[top] = (Int32(level + 1), Int32(first + which))
                    top += 1
                }
            }
        }
    }

    private static func bin(_ p: Vec3, _ cell: Float) -> SIMD3<Int32> {
        SIMD3(Int32((p.x / cell).rounded(.down)), Int32((p.y / cell).rounded(.down)), Int32((p.z / cell).rounded(.down)))
    }

    func edge(near p: Vec3) -> Float { edges[Self.bin(p, cell)] ?? .infinity }

    private struct Move {
        var place: Vec3
        var color: PointColor
        var surface: PointSurface
    }

    /// Where a point of the new surface belongs on the old one. Nil where it stays as it is.
    private func move(_ p: Vec3, _ n: Vec3, _ color: PointColor, _ surface: PointSurface) -> Move? {
        // Straight ahead or behind comes first, which finds the top of a ridge. The nearest
        // place would leave everything at its foot.
        var best: (d: Float, triangle: Int, place: Vec3)?, reach = cell
        let end = p + n * cell, start = p - n * cell
        let line = Bounds(min: pointwiseMin(start, end), max: pointwiseMax(start, end))
        search({ $0.intersects(line) ? 0 : nil }) { i in
            let t = triangles[i], facing = t.normal.dot(n)
            guard facing > 0.2 else { return }
            let way = (t.a - p).dot(t.normal) / facing, q = p + n * way
            if abs(way) < reach, closestPoint(to: q, t.a, t.b, t.c).distanceSquared(q) < cell * cell * 1e-8 {
                reach = abs(way)
                best = (abs(way), i, q)
            }
        }
        if best == nil {
            var near = cell * cell
            search({ let d = $0.distanceSquared(to: p); return d < near ? d : nil }) { i in
                let t = triangles[i]
                guard t.normal.dot(n) > 0.2 else { return }
                let q = closestPoint(to: p, t.a, t.b, t.c), d = q.distanceSquared(p)
                if d < near {
                    near = d
                    best = (d, i, q)
                }
            }
        }
        guard let best else { return nil }
        let t = triangles[best.triangle]
        // Where two shapes flow into each other the new surface stays as it is, and a little
        // further away it goes over into the old one.
        var share: Float = 1
        if meshes.count > 1 {
            var other = cell * cell * 2.5 * 2.5
            search({ let d = $0.distanceSquared(to: p); return d < other ? d : nil }) { i in
                let t2 = triangles[i]
                if t2.source != t.source { other = min(other, closestPoint(to: p, t2.a, t2.b, t2.c).distanceSquared(p)) }
            }
            let s = clamp((other.squareRoot() / cell - 1) / 1.5, 0, 1)
            share = s * s * (3 - 2 * s)
            guard share > 0 else { return nil }
        }
        let w = TriangleShape(t.a, t.b, t.c).nearest(to: best.place), mesh = meshes[Int(t.source)]
        let (a, b, c) = (Int(t.corners.x), Int(t.corners.y), Int(t.corners.z))
        let mix = Vec3(1 - share, share, 0)
        let old = PointColor.blend(mesh.colors[a], mesh.colors[b], mesh.colors[c], w)
        let look = PointSurface.blend(mesh.surfaces[a], mesh.surfaces[b], mesh.surfaces[c], w)
        return Move(
            place: p + (best.place - p) * share, color: .blend(color, old, old, mix),
            surface: .blend(surface, look, look, mix))
    }

    /// Moves points onto the old surface where it is finer than the new one was, colors and all.
    func lay(_ mesh: SculptMesh) {
        let count = mesh.pointCount, before = mesh.positions
        var moves = [Move?](repeating: nil, count: count)
        moves.withUnsafeMutableBufferPointer { out in
            let io = Shared(out), normals = mesh.normals, colors = mesh.colors, surfaces = mesh.surfaces
            parallelRanges(count, grain: 512) { range in
                for v in range where edge(near: before[v]) < cell * 0.75 {
                    io.value[v] = move(before[v], normals[v], colors[v], surfaces[v])
                }
            }
        }
        // A thin spike can send neighbors past each other. Those go only part of the way.
        for round in 0..<4 {
            var crossed = Set<Int>()
            for t in 0..<mesh.triangleCount {
                let (i, j, k) = mesh.corners(t), (a, b, c) = (Int(i), Int(j), Int(k))
                guard moves[a] != nil || moves[b] != nil || moves[c] != nil else { continue }
                let p = moves[a]?.place ?? before[a], q = moves[b]?.place ?? before[b], r = moves[c]?.place ?? before[c]
                let was = (before[b] - before[a]).cross(before[c] - before[a]), now = (q - p).cross(r - p)
                if now.dot(was) <= now.length * was.length * 0.02 { crossed.formUnion([a, b, c]) }
            }
            guard !crossed.isEmpty else { break }
            for v in crossed {
                guard let place = moves[v]?.place else { continue }
                moves[v]!.place = round == 3 ? before[v] : (place + before[v]) / 2
            }
        }
        var changed: [UInt32] = []
        for v in 0..<count {
            guard let move = moves[v] else { continue }
            mesh.positions[v] = move.place
            mesh.colors[v] = move.color
            mesh.surfaces[v] = move.surface
            changed.append(UInt32(v))
        }
        mesh.pointsMoved(changed)
    }
}
