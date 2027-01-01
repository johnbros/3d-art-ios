import Foundation

/// One point as the graphics chip reads it. 28 bytes, matching `PackedVertex` in the shader.
public struct PackedVertex: Sendable {
    public var px, py, pz: Float
    public var nx, ny, nz, nw: Int16
    public var color: PointColor
    public var roughness, metallic, mask, clearness: UInt8
}

/// The live copy of a mesh that brushes work on.
///
/// The mesh is cut into chunks of a few hundred faces that sit next to each other in space,
/// and points are renumbered so each chunk owns one unbroken run of them. Finding the points
/// under a brush, saving undo, and sending changes to the graphics chip then all work on the
/// few chunks a stroke touches, whatever the size of the whole model.
///
/// Not safe to share between threads while it is being changed.
public final class SculptMesh: @unchecked Sendable {
    public struct Chunk: Sendable {
        /// The points this chunk owns. Every point belongs to exactly one chunk.
        public internal(set) var points: Range<Int>
        /// This chunk's run in `triangleIndices`, counted in triangles.
        public internal(set) var triangles: Range<Int>
        /// Holds every point its triangles use, including ones a neighbor owns.
        public internal(set) var bounds: Bounds
        /// `SculptMesh.revision` when something in this chunk last changed.
        public internal(set) var revision: UInt64
    }

    /// Tells two meshes apart even when their revisions match.
    public let instance = UUID()

    public internal(set) var positions: [Vec3]
    public internal(set) var normals: [Vec3]
    public internal(set) var colors: [PointColor]
    public internal(set) var surfaces: [PointSurface]
    public internal(set) var chunks: [Chunk] = []
    /// Three point numbers per triangle, grouped by chunk.
    public private(set) var triangleIndices: [UInt32] = []
    /// Goes up with every change, so a reader can ask what is newer than what it has.
    public internal(set) var revision: UInt64 = 1

    // The saved form's faces and point order.
    private let savedFaceOffsets: [UInt32]
    private let savedCorners: [UInt32]
    /// The saved number of each live point.
    private let savedIndex: [UInt32]

    private(set) var chunkOfPoint: [UInt32] = []
    // Points joined to each point by an edge, and triangles touching each point. Both are
    // flat lists with a start offset per point.
    private(set) var neighborStart: [UInt32] = []
    private(set) var neighbors: [UInt32] = []
    private(set) var triangleStart: [UInt32] = []
    private(set) var trianglesOfPoint: [UInt32] = []
    /// Chunks whose bounds depend on points this chunk owns, itself included.
    private var dependents: [[UInt32]] = []

    // Scratch for `pointsMoved`, kept to avoid clearing a big array on every dab.
    private var stamp: [UInt32]
    private var stampValue: UInt32 = 0
    private var affected: [UInt32] = []

    public var pointCount: Int { positions.count }
    public var triangleCount: Int { triangleIndices.count / 3 }
    public var faceCount: Int { savedFaceOffsets.count - 1 }

    public var bounds: Bounds {
        var b = Bounds.empty
        for c in chunks { b.add(c.bounds) }
        return b
    }

    static let facesPerChunk = 512

    // MARK: Building

    public init(_ mesh: Mesh) {
        let faceOrder = Self.groupFaces(of: mesh)
        let pointCount = mesh.positions.count

        // Number points in the order the grouped faces first use them.
        var liveIndex = [UInt32](repeating: .max, count: pointCount)
        var saved: [UInt32] = []
        saved.reserveCapacity(pointCount)
        var triangles: [UInt32] = []
        triangles.reserveCapacity(mesh.triangleCount * 3)
        var chunks: [Chunk] = []
        for group in faceOrder.groups {
            let firstPoint = saved.count, firstTriangle = triangles.count / 3
            for f in faceOrder.faces[group] {
                let c = mesh.face(Int(f))
                for v in c where liveIndex[Int(v)] == .max {
                    liveIndex[Int(v)] = UInt32(saved.count)
                    saved.append(v)
                }
                let a = liveIndex[Int(c.first!)]
                for k in c.indices.dropFirst().dropLast() {
                    triangles.append(a)
                    triangles.append(liveIndex[Int(c[k])])
                    triangles.append(liveIndex[Int(c[k + 1])])
                }
            }
            chunks.append(Chunk(
                points: firstPoint..<saved.count, triangles: firstTriangle..<triangles.count / 3,
                bounds: .empty, revision: 1))
        }
        // Points no face uses still have to survive a save.
        let firstLoose = saved.count
        for v in 0..<pointCount where liveIndex[v] == .max {
            liveIndex[v] = UInt32(saved.count)
            saved.append(UInt32(v))
        }
        if firstLoose < saved.count {
            chunks.append(Chunk(
                points: firstLoose..<saved.count,
                triangles: triangles.count / 3..<triangles.count / 3, bounds: .empty, revision: 1))
        }

        positions = saved.map { mesh.positions[Int($0)] }
        colors = saved.map { mesh.colors[Int($0)] }
        surfaces = saved.map { mesh.surfaces[Int($0)] }
        normals = Array(repeating: Vec3(0, 1, 0), count: pointCount)
        stamp = Array(repeating: 0, count: pointCount)
        savedFaceOffsets = mesh.faceOffsets
        savedCorners = mesh.corners
        savedIndex = saved
        triangleIndices = triangles
        self.chunks = chunks

        chunkOfPoint = Array(repeating: 0, count: pointCount)
        for (c, chunk) in chunks.enumerated() {
            for v in chunk.points { chunkOfPoint[v] = UInt32(c) }
        }
        linkPoints(mesh, liveIndex)
        linkTriangles()
        linkChunks()
        refreshBounds(movedIn: chunks.indices)
        let everyPoint = (0..<UInt32(pointCount)).map { $0 }
        refreshNormals(everyPoint)
    }

    /// The mesh in its saved form, with faces and point order as they came in.
    public func makeMesh() -> Mesh { snapshot().makeMesh() }

    /// Everything a save needs. Taking one is instant, and it stays as it was while
    /// sculpting goes on, so the slow part can run in the background.
    public struct Snapshot: Sendable {
        let positions: [Vec3]
        let colors: [PointColor]
        let surfaces: [PointSurface]
        let faceOffsets, corners, savedIndex: [UInt32]

        public func makeMesh() -> Mesh {
            var p = positions, c = colors, s = surfaces
            for (live, saved) in savedIndex.enumerated() {
                p[Int(saved)] = positions[live]
                c[Int(saved)] = colors[live]
                s[Int(saved)] = surfaces[live]
            }
            return Mesh(
                positions: p, faceOffsets: faceOffsets, corners: corners, colors: c, surfaces: s)
        }
    }

    public func snapshot() -> Snapshot {
        Snapshot(
            positions: positions, colors: colors, surfaces: surfaces,
            faceOffsets: savedFaceOffsets, corners: savedCorners, savedIndex: savedIndex)
    }

    /// Splits the faces in half by position, again and again, until each group is small.
    private static func groupFaces(of mesh: Mesh) -> (faces: [UInt32], groups: [Range<Int>]) {
        let middles = (0..<mesh.faceCount).map { f -> Vec3 in
            let c = mesh.face(f)
            return c.reduce(Vec3.zero) { $0 + mesh.positions[Int($1)] } / Float(c.count)
        }
        var order = (0..<UInt32(mesh.faceCount)).map { $0 }
        var groups: [Range<Int>] = []
        var pending = mesh.faceCount > 0 ? [0..<mesh.faceCount] : []
        while let range = pending.popLast() {
            if range.count <= facesPerChunk {
                groups.append(range)
                continue
            }
            var box = Bounds.empty
            for i in range { box.add(middles[Int(order[i])]) }
            let size = box.size
            let axis = size.x >= size.y && size.x >= size.z ? 0 : (size.y >= size.z ? 1 : 2)
            let middle = range.lowerBound + range.count / 2
            order.withUnsafeMutableBufferPointer { o in
                middles.withUnsafeBufferPointer { m in
                    selectNth(o, range, middle) { m[Int($0)][axis] }
                }
            }
            pending.append(middle..<range.upperBound)
            pending.append(range.lowerBound..<middle)
        }
        return (order, groups)
    }

    /// Reorders `range` so that everything before `n` has a key no larger than what follows.
    private static func selectNth(
        _ a: UnsafeMutableBufferPointer<UInt32>, _ range: Range<Int>, _ n: Int,
        key: (UInt32) -> Float
    ) {
        var lo = range.lowerBound, hi = range.upperBound - 1
        while lo < hi {
            let x = key(a[lo]), y = key(a[(lo + hi) / 2]), z = key(a[hi])
            let pivot = max(min(x, y), min(max(x, y), z))
            var i = lo, j = hi
            while i <= j {
                while key(a[i]) < pivot { i += 1 }
                while key(a[j]) > pivot { j -= 1 }
                if i <= j {
                    a.swapAt(i, j)
                    i += 1; j -= 1
                }
            }
            if n <= j { hi = j } else if n >= i { lo = i } else { return }
        }
    }

    private func linkPoints(_ mesh: Mesh, _ liveIndex: [UInt32]) {
        let edges = EdgeTable(mesh)
        var start = [UInt32](repeating: 0, count: pointCount + 1)
        for e in edges.ends {
            start[Int(liveIndex[Int(e.x)]) + 1] += 1
            start[Int(liveIndex[Int(e.y)]) + 1] += 1
        }
        for v in 0..<pointCount { start[v + 1] += start[v] }
        var fill = start
        var list = [UInt32](repeating: 0, count: edges.count * 2)
        for e in edges.ends {
            let a = liveIndex[Int(e.x)], b = liveIndex[Int(e.y)]
            list[Int(fill[Int(a)])] = b; fill[Int(a)] += 1
            list[Int(fill[Int(b)])] = a; fill[Int(b)] += 1
        }
        neighborStart = start
        neighbors = list
    }

    private func linkTriangles() {
        var start = [UInt32](repeating: 0, count: pointCount + 1)
        for v in triangleIndices { start[Int(v) + 1] += 1 }
        for v in 0..<pointCount { start[v + 1] += start[v] }
        var fill = start
        var list = [UInt32](repeating: 0, count: triangleIndices.count)
        for (i, v) in triangleIndices.enumerated() {
            list[Int(fill[Int(v)])] = UInt32(i / 3)
            fill[Int(v)] += 1
        }
        triangleStart = start
        trianglesOfPoint = list
    }

    private func linkChunks() {
        dependents = chunks.indices.map { [UInt32($0)] }
        for (c, chunk) in chunks.enumerated() {
            for i in chunk.triangles.lowerBound * 3..<chunk.triangles.upperBound * 3 {
                let owner = Int(chunkOfPoint[Int(triangleIndices[i])])
                // Chunks are visited in order, so a repeat is always the last one added.
                if owner != c, dependents[owner].last != UInt32(c) {
                    dependents[owner].append(UInt32(c))
                }
            }
        }
    }

    // MARK: Keeping derived data right

    private static func measure(
        _ chunk: Chunk, _ p: UnsafeBufferPointer<Vec3>, _ tri: UnsafeBufferPointer<UInt32>
    ) -> Bounds {
        var b = Bounds.empty
        for v in chunk.points { b.add(p[v]) }
        for i in chunk.triangles.lowerBound * 3..<chunk.triangles.upperBound * 3 { b.add(p[Int(tri[i])]) }
        return b
    }

    /// Call after moving points, so the next hit test sees them where they are now.
    /// Normals wait for `pointsMoved`, because several dabs can share one refresh.
    func refreshBounds(movedIn touched: some Sequence<Int>) {
        var stale: [Int] = []
        var seen = [Bool](repeating: false, count: chunks.count)
        for c in touched {
            for d in dependents[c] where !seen[Int(d)] {
                seen[Int(d)] = true
                stale.append(Int(d))
            }
        }
        positions.withUnsafeBufferPointer { p in
            triangleIndices.withUnsafeBufferPointer { tri in
                chunks.withUnsafeMutableBufferPointer { c in
                    let io = Shared((p, tri, c)), list = stale
                    parallelRanges(list.count, grain: 6) { range in
                        let (p, tri, c) = io.value
                        for i in range { c[list[i]].bounds = Self.measure(c[list[i]], p, tri) }
                    }
                }
            }
        }
    }

    /// Call once a batch of moves is finished. Fixes the shading of the moved points and the
    /// ring around them, and marks their chunks as changed.
    func pointsMoved(_ moved: [UInt32]) {
        guard !moved.isEmpty else { return }
        stampValue &+= 1
        if stampValue == 0 {
            stamp = Array(repeating: 0, count: pointCount)
            stampValue = 1
        }
        affected.removeAll(keepingCapacity: true)
        let value = stampValue
        stamp.withUnsafeMutableBufferPointer { s in
            triangleStart.withUnsafeBufferPointer { ts in
                trianglesOfPoint.withUnsafeBufferPointer { tp in
                    triangleIndices.withUnsafeBufferPointer { tri in
                        for v in moved {
                            if s[Int(v)] != value { s[Int(v)] = value; affected.append(v) }
                            for k in Int(ts[Int(v)])..<Int(ts[Int(v) + 1]) {
                                let t = Int(tp[k]) * 3
                                for j in t..<t + 3 where s[Int(tri[j])] != value {
                                    s[Int(tri[j])] = value
                                    affected.append(tri[j])
                                }
                            }
                        }
                    }
                }
            }
        }
        refreshNormals(affected)
        markChanged(affected)
    }

    /// Gives every point its color.
    func recolor(_ new: [PointColor]) {
        precondition(new.count == pointCount)
        colors = new
        revision += 1
        for i in chunks.indices { chunks[i].revision = revision }
    }

    /// Call after changing color or surface only.
    func markChanged(_ points: [UInt32]) {
        revision += 1
        chunkOfPoint.withUnsafeBufferPointer { owner in
            chunks.withUnsafeMutableBufferPointer { c in
                for v in points { c[Int(owner[Int(v)])].revision = revision }
            }
        }
    }

    private func refreshNormals(_ points: [UInt32]) {
        positions.withUnsafeBufferPointer { p in
            points.withUnsafeBufferPointer { list in
                triangleIndices.withUnsafeBufferPointer { tri in
                    triangleStart.withUnsafeBufferPointer { ts in
                        trianglesOfPoint.withUnsafeBufferPointer { tp in
                            normals.withUnsafeMutableBufferPointer { n in
                                let io = Shared((p, list, tri, ts, tp, n))
                                parallelRanges(list.count) { range in
                                    let (p, list, tri, ts, tp, n) = io.value
                                    for i in range {
                                        let v = Int(list[i])
                                        var sum = Vec3.zero
                                        for k in Int(ts[v])..<Int(ts[v + 1]) {
                                            let t = Int(tp[k]) * 3
                                            let a = p[Int(tri[t])]
                                            // Longer for bigger triangles, which is the
                                            // weighting we want.
                                            sum += (p[Int(tri[t + 1])] - a).cross(p[Int(tri[t + 2])] - a)
                                        }
                                        n[v] = sum.normalized(or: n[v])
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Asking questions

    public struct Hit: Equatable, Sendable {
        public var position: Vec3
        /// The flat direction of the triangle that was hit.
        public var normal: Vec3
        public var distance: Float
    }

    /// The nearest front-facing place the ray meets the surface.
    public func hit(by ray: Ray) -> Hit? {
        var entries: [(distance: Float, chunk: Int)] = []
        for (c, chunk) in chunks.enumerated() where !chunk.triangles.isEmpty {
            if let t = ray.entry(into: chunk.bounds) { entries.append((t, c)) }
        }
        entries.sort { $0.distance < $1.distance }

        var best = Float.infinity
        var bestNormal = Vec3.zero
        positions.withUnsafeBufferPointer { p in
            triangleIndices.withUnsafeBufferPointer { tri in
                for entry in entries {
                    if entry.distance > best { break }
                    // Measuring from where the ray enters the chunk keeps the numbers small
                    // and exact, even from far away.
                    let origin = ray.at(entry.distance)
                    for t in chunks[entry.chunk].triangles {
                        let a = p[Int(tri[t * 3])]
                        let e1 = p[Int(tri[t * 3 + 1])] - a, e2 = p[Int(tri[t * 3 + 2])] - a
                        let h = ray.direction.cross(e2)
                        let det = e1.dot(h)
                        guard det > 1e-20 else { continue }
                        let s = origin - a
                        let u = s.dot(h)
                        // A hair of overlap, so a ray along a shared edge can't slip
                        // between its two triangles. Rounding matters most at a glancing
                        // angle, where `det` is tiny, so the size of the inputs counts too.
                        let slack = det * 1e-5 + 5e-7 * (s * s).sum().squareRoot() * (h * h).sum().squareRoot()
                        guard u >= -slack, u <= det + slack else { continue }
                        let q = s.cross(e1)
                        let v = ray.direction.dot(q)
                        guard v >= -slack, u + v <= det + slack else { continue }
                        let d = entry.distance + e2.dot(q) / det
                        if d >= 0, d < best {
                            best = d
                            bestNormal = e1.cross(e2)
                        }
                    }
                }
            }
        }
        guard best < .infinity else { return nil }
        return Hit(position: ray.at(best), normal: bestNormal.normalized(), distance: best)
    }

    /// The chunks a ball of this size might touch.
    func chunks(near center: Vec3, radius: Float) -> [Int] {
        chunks.indices.filter { chunks[$0].bounds.distanceSquared(to: center) < radius * radius }
    }

    // MARK: Changing it

    /// Swaps in saved chunks and hands back what was there. Undo and redo are both this.
    func exchange(_ saved: [SculptDelta.Piece]) -> [SculptDelta.Piece] {
        var previous: [SculptDelta.Piece] = []
        previous.reserveCapacity(saved.count)
        var moved: [UInt32] = []
        for piece in saved {
            let range = chunks[piece.chunk].points
            previous.append(SculptDelta.Piece(chunk: piece.chunk, positions: Array(positions[range])))
            positions.replaceSubrange(range, with: piece.positions)
            moved.append(contentsOf: range.lazy.map(UInt32.init))
        }
        refreshBounds(movedIn: saved.map(\.chunk))
        pointsMoved(moved)
        return previous
    }

    // MARK: Drawing

    /// Writes one chunk's points to `destination`, which starts at the first point of the
    /// whole mesh.
    public func pack(chunk c: Int, into destination: UnsafeMutablePointer<PackedVertex>) {
        for v in chunks[c].points {
            let p = positions[v], n = normals[v] * 32767, s = surfaces[v]
            destination[v] = PackedVertex(
                px: p.x, py: p.y, pz: p.z,
                nx: Int16(n.x), ny: Int16(n.y), nz: Int16(n.z), nw: 0,
                color: colors[v],
                roughness: s.roughness, metallic: s.metallic, mask: s.mask, clearness: s.clearness)
        }
    }
}
