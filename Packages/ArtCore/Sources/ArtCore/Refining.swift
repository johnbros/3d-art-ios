import Foundation

// Adding points in one spot, while a brush is at work there.
//
// Triangles with long sides near the brush are cut in two until they are small enough. What
// is new always goes at the end of the mesh's lists, in chunks of its own, so the rest stays
// where it is and a stroke costs the same on a big model as on a small one.

/// What it takes to go from a mesh with added points back to the one without them, or the
/// other way.
struct MeshPatch: Sendable {
    struct Triangle: Sendable {
        var corners: (UInt32, UInt32, UInt32)
        var face: UInt32
    }

    /// How much there is in the mesh this leads to.
    var pointCount: Int
    var triangleCount: Int
    var chunkCount: Int
    var brokenFaces: Set<UInt32>
    // What was different in the part both share.
    var triangles: [Int: Triangle] = [:]
    var trianglesOfPoint: [UInt32: [UInt32]] = [:]
    var neighbors: [UInt32: [UInt32]] = [:]
    var dependents: [Int: [UInt32]] = [:]
    /// Everything past the end of the smaller mesh, when this leads to the bigger one.
    var tail: Tail?

    struct Tail: Sendable {
        var positions: [Vec3]
        var colors: [PointColor]
        var surfaces: [PointSurface]
        var savedIndex: [UInt32]
        var trianglesOfPoint: [[UInt32]]
        var neighbors: [[UInt32]]
        var triangleIndices: [UInt32]
        var faceOfTriangle: [UInt32]
        var chunks: [SculptMesh.Chunk]
        var dependents: [[UInt32]]
    }

    var byteCount: Int {
        triangles.count * 32 + trianglesOfPoint.count * 100 + brokenFaces.count * 8
            + (tail?.positions.count ?? 0) * 150
    }
}

extension SculptMesh {
    /// Call before the first `refine` of a stroke. What it returns leads back to now, once
    /// `refine` has filled it in.
    func startPatch() -> MeshPatch {
        if faceOfTriangle.isEmpty { faceOfTriangle = originalFaces() }
        return MeshPatch(
            pointCount: pointCount, triangleCount: triangleCount, chunkCount: chunks.count,
            brokenFaces: brokenFaces)
    }

    func corners(_ t: Int) -> (UInt32, UInt32, UInt32) {
        (triangleIndices[t * 3], triangleIndices[t * 3 + 1], triangleIndices[t * 3 + 2])
    }

    /// Cuts triangles near the balls until their sides are about `edge` long. Both sides of a
    /// mirrored brush come in one call, so they can share what is new.
    ///
    /// - Returns: false when everything there was fine enough already.
    @discardableResult
    func refine(
        near centers: [Vec3], radius: Float, edge: Float, limit: Int, into patch: inout MeshPatch
    ) -> Bool {
        guard radius > 0 else { return false }
        let near = Set(centers.flatMap { chunks(near: $0, radius: radius) }).sorted()
        return refine(
            near, edge: edge, limit: limit, near: centers, reach: 2 * radius, into: &patch, added: { _, _, _ in }
        ) { t in
            let (a, b, c) = self.corners(t)
            // What is fully protected stays exactly as it is.
            guard [a, b, c].contains(where: { self.surfaces[Int($0)].mask < 255 }) else { return false }
            return centers.contains { center in
                closestPoint(
                    to: center, self.positions[Int(a)], self.positions[Int(b)], self.positions[Int(c)]
                ).distanceSquared(center) < radius * radius
            }
        }
    }

    /// Cuts triangles at points that were pulled apart.
    @discardableResult
    func refine(around points: [UInt32], edge: Float, limit: Int, into patch: inout MeshPatch) -> Bool {
        var moved = Set(points)
        guard let first = points.first else { return false }
        // Triangles at a moved point can belong to the chunk next door.
        let owners = Set(points.map { chunkOfPoint[Int($0)] })
        let near = Set(owners.flatMap { dependents[Int($0)] }).sorted().map(Int.init)
        return refine(
            near, edge: edge, limit: limit, near: [positions[Int(first)]], reach: .infinity, into: &patch,
            // A new point belongs to what was pulled only when it is between two that do.
            // Otherwise this would go on and on, over the whole model.
            added: { a, b, new in if moved.contains(a), moved.contains(b) { moved.insert(new) } }
        ) { t in
            let (a, b, c) = self.corners(t)
            return moved.contains(a) || moved.contains(b) || moved.contains(c)
        }
    }

    /// Cuts triangles anywhere, where `isWanted` says so.
    @discardableResult
    func refine(edge: Float, limit: Int, into patch: inout MeshPatch, where isWanted: (Int) -> Bool) -> Bool {
        refine(
            Array(chunks.indices), edge: edge, limit: limit, near: [], reach: 0, into: &patch, added: { _, _, _ in },
            where: isWanted)
    }

    private func refine(
        _ near: [Int], edge: Float, limit: Int, near centers: [Vec3], reach: Float, into patch: inout MeshPatch,
        added: (UInt32, UInt32, UInt32) -> Void, where isNear: (Int) -> Bool
    ) -> Bool {
        guard edge > 0, triangleCount < limit else { return false }
        let long = edge * 1.4, long2 = long * long
        func key(_ a: UInt32, _ b: UInt32) -> UInt64 { UInt64(min(a, b)) << 32 | UInt64(max(a, b)) }

        func longEdges(of active: some Sequence<Int>) -> [(length: Float, key: UInt64)] {
            var seen = Set<UInt64>(), result: [(Float, UInt64)] = []
            for t in active {
                let (a, b, c) = corners(t)
                for (x, y) in [(a, b), (b, c), (c, a)] {
                    let l = positions[Int(x)].distanceSquared(positions[Int(y)])
                    guard l > long2, seen.insert(key(x, y)).inserted else { continue }
                    result.append((l, key(x, y)))
                }
            }
            return result.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 > $1.0 }
        }

        var active: [Int] = []
        for c in near {
            for t in chunks[c].triangles {
                let (a, b, c) = corners(t)
                let p = positions[Int(a)], q = positions[Int(b)], r = positions[Int(c)]
                guard max(p.distanceSquared(q), q.distanceSquared(r), r.distanceSquared(p)) > long2, isNear(t)
                else { continue }
                active.append(t)
            }
        }
        var edges = longEdges(of: active)
        guard !edges.isEmpty else { return false }

        // New things go in the last chunk if this stroke made it and it is close by.
        let isRoomy = chunks.count > patch.chunkCount && chunks.last!.triangles.count < Self.facesPerChunk
            && centers.contains { chunks.last!.bounds.distanceSquared(to: $0) < reach * reach }
        if !isRoomy {
            chunks.append(Chunk(
                points: pointCount..<pointCount, triangles: triangleCount..<triangleCount, bounds: .empty,
                revision: revision, triangleRevision: revision))
            dependents.append([UInt32(chunks.count - 1)])
        }
        var changed = Set<Int>()

        while !edges.isEmpty, triangleCount < limit {
            var fresh = Set<Int>()
            for e in edges where triangleCount < limit {
                let a = UInt32(e.key >> 32), b = UInt32(truncatingIfNeeded: e.key)
                if let new = split(a, b, &patch, &fresh) { added(a, b, new) }
            }
            improve(fresh, &patch, &fresh)
            changed.formUnion(fresh)
            edges = longEdges(of: fresh.sorted().lazy.filter(isNear))
        }
        settle(changed, &patch)
        return true
    }

    /// Cuts the edge, and every triangle along it, in the middle.
    private func split(_ a: UInt32, _ b: UInt32, _ patch: inout MeshPatch, _ fresh: inout Set<Int>) -> UInt32? {
        let beside = trianglesOfPoint[Int(a)].filter { t in
            let (x, y, z) = corners(Int(t))
            return x == b || y == b || z == b
        }
        guard !beside.isEmpty else { return nil }
        let m = UInt32(pointCount)
        let pa = positions[Int(a)], pb = positions[Int(b)], na = normals[Int(a)], nb = normals[Int(b)]
        let normal = (na + nb).normalized(or: na)
        // Follows the curve between the two ends, unless they meet at a sharp corner.
        let bulge = (pb - pa).dot(nb - na) / 8 * smoothstep(0.75, 0.95, na.dot(nb))
        positions.append((pa + pb) / 2 + normal * bulge)
        normals.append(normal)
        colors.append(.middle(colors[Int(a)], colors[Int(b)]))
        surfaces.append(.middle(surfaces[Int(a)], surfaces[Int(b)]))
        savedIndex.append(m)
        chunkOfPoint.append(UInt32(chunks.count - 1))
        stamp.append(0)
        trianglesOfPoint.resize(pointCount)
        neighbors.resize(pointCount)

        for t in beside.map(Int.init) {
            keep(triangle: t, &patch)
            let c = corners(t)
            keep(point: c.0, &patch); keep(point: c.1, &patch); keep(point: c.2, &patch)
            let new = triangleCount
            // One half keeps its place with `m` instead of `b`. The other is new, with `m`
            // instead of `a`.
            var far = UInt32(0)
            for k in 0..<3 {
                let v = triangleIndices[t * 3 + k]
                if v != a, v != b { far = v }
                triangleIndices.append(v == a ? m : v)
            }
            for k in 0..<3 where triangleIndices[t * 3 + k] == b { triangleIndices[t * 3 + k] = m }
            markBroken(t)
            faceOfTriangle.append(Self.noFace)
            trianglesOfPoint.replace(UInt32(t), with: UInt32(new), in: Int(b))
            trianglesOfPoint.add(UInt32(new), to: Int(far))
            trianglesOfPoint.add(UInt32(t), to: Int(m))
            trianglesOfPoint.add(UInt32(new), to: Int(m))
            fresh.insert(t)
            fresh.insert(new)
        }
        let last = chunks.count - 1
        chunks[last].points = chunks[last].points.lowerBound..<pointCount
        chunks[last].triangles = chunks[last].triangles.lowerBound..<triangleCount
        return m
    }

    /// Turns edges between neighboring triangles the other way where that makes rounder ones.
    private func improve(_ start: Set<Int>, _ patch: inout MeshPatch, _ fresh: inout Set<Int>) {
        var pending = start.sorted(), turns = start.count * 3
        while let t = pending.popLast(), turns > 0 {
            for k in 0..<3 {
                let a = triangleIndices[t * 3 + k], b = triangleIndices[t * 3 + (k + 1) % 3]
                let c = triangleIndices[t * 3 + (k + 2) % 3]
                var other = -1, count = 0, d = UInt32(0)
                for u in trianglesOfPoint[Int(a)] where Int(u) != t {
                    let w = corners(Int(u))
                    guard w.0 == b || w.1 == b || w.2 == b else { continue }
                    count += 1
                    other = Int(u)
                    d = w.0 != a && w.0 != b ? w.0 : (w.1 != a && w.1 != b ? w.1 : w.2)
                }
                guard count == 1, d != c else { continue }
                let pa = positions[Int(a)], pb = positions[Int(b)], pc = positions[Int(c)], pd = positions[Int(d)]
                // Worth it when the two corners facing the edge add up to more than a half turn.
                let u1 = pa - pc, v1 = pb - pc, u2 = pa - pd, v2 = pb - pd
                let cos1 = u1.dot(v1), cos2 = u2.dot(v2)
                let sin1 = u1.cross(v1).length, sin2 = u2.cross(v2).length
                guard sin1 * cos2 + cos1 * sin2 < -1e-3 * (sin1 * sin2 + abs(cos1 * cos2)) else { continue }
                let n1 = (pb - pa).cross(pc - pa).normalized(), n2 = (pa - pb).cross(pd - pb).normalized()
                let m1 = (pd - pa).cross(pc - pa).normalized(), m2 = (pb - pd).cross(pc - pd).normalized()
                // Never across a fold, and never so that one would face the wrong way.
                guard n1.dot(n2) > 0.85, m1.dot(m2) > 0.85, m1.dot(n1) > 0.5, m2.dot(n1) > 0.5 else { continue }
                guard !trianglesOfPoint[Int(c)].contains(where: {
                    let w = corners(Int($0)); return w.0 == d || w.1 == d || w.2 == d
                }) else { continue }
                keep(triangle: t, &patch); keep(triangle: other, &patch)
                for v in [a, b, c, d] { keep(point: v, &patch) }
                (triangleIndices[t * 3], triangleIndices[t * 3 + 1], triangleIndices[t * 3 + 2]) = (a, d, c)
                (triangleIndices[other * 3], triangleIndices[other * 3 + 1], triangleIndices[other * 3 + 2]) = (d, b, c)
                trianglesOfPoint.remove(UInt32(other), from: Int(a))
                trianglesOfPoint.remove(UInt32(t), from: Int(b))
                trianglesOfPoint.add(UInt32(other), to: Int(c))
                trianglesOfPoint.add(UInt32(t), to: Int(d))
                markBroken(t); markBroken(other)
                fresh.insert(t); fresh.insert(other)
                pending += [t, other]
                turns -= 1
                break
            }
        }
    }

    /// Brings everything else in line with the triangles that changed.
    private func settle(_ changed: Set<Int>, _ patch: inout MeshPatch) {
        var points = Set<UInt32>(), touched = Set<Int>()
        revision += 1
        for t in changed {
            let c = corners(t), owner = chunk(ofTriangle: t)
            chunks[owner].triangleRevision = revision
            touched.insert(owner)
            for v in [c.0, c.1, c.2] {
                points.insert(v)
                let from = Int(chunkOfPoint[Int(v)])
                guard !dependents[from].contains(UInt32(owner)) else { continue }
                if from < patch.chunkCount, patch.dependents[from] == nil { patch.dependents[from] = dependents[from] }
                dependents[from].append(UInt32(owner))
            }
        }
        for v in points {
            var around: [UInt32] = []
            for t in trianglesOfPoint[Int(v)] {
                let c = corners(Int(t))
                for w in [c.0, c.1, c.2] where w != v && !around.contains(w) { around.append(w) }
            }
            neighbors.set(Int(v), around)
        }
        refreshBounds(movedIn: touched.union([chunks.count - 1]))
        pointsMoved(points.sorted())
    }

    private func chunk(ofTriangle t: Int) -> Int {
        var lo = 0, hi = chunks.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if chunks[mid].triangles.upperBound <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func markBroken(_ t: Int) {
        if faceOfTriangle[t] != Self.noFace { brokenFaces.insert(faceOfTriangle[t]) }
    }

    private func keep(triangle t: Int, _ patch: inout MeshPatch) {
        guard t < patch.triangleCount, patch.triangles[t] == nil else { return }
        patch.triangles[t] = .init(corners: corners(t), face: faceOfTriangle[t])
    }

    private func keep(point v: UInt32, _ patch: inout MeshPatch) {
        guard v < patch.pointCount, patch.trianglesOfPoint[v] == nil else { return }
        patch.trianglesOfPoint[v] = Array(trianglesOfPoint[Int(v)])
        patch.neighbors[v] = Array(neighbors[Int(v)])
    }

    /// Goes where the patch leads. Returns the one that leads back, and the points that now
    /// have different triangles.
    func exchange(_ patch: MeshPatch) -> (MeshPatch, [UInt32]) {
        var back = MeshPatch(
            pointCount: pointCount, triangleCount: triangleCount, chunkCount: chunks.count,
            brokenFaces: brokenFaces)
        for t in patch.triangles.keys { back.triangles[t] = .init(corners: corners(t), face: faceOfTriangle[t]) }
        for v in patch.trianglesOfPoint.keys { back.trianglesOfPoint[v] = Array(trianglesOfPoint[Int(v)]) }
        for v in patch.neighbors.keys { back.neighbors[v] = Array(neighbors[Int(v)]) }
        for c in patch.dependents.keys { back.dependents[c] = dependents[c] }

        revision += 1
        var affected = Array(patch.trianglesOfPoint.keys)
        if let tail = patch.tail {
            affected += UInt32(pointCount)..<UInt32(patch.pointCount)
            positions += tail.positions
            colors += tail.colors
            surfaces += tail.surfaces
            normals += repeatElement(Vec3(0, 1, 0), count: tail.positions.count)
            savedIndex += tail.savedIndex
            stamp += repeatElement(0, count: tail.positions.count)
            for v in tail.positions.indices {
                trianglesOfPoint.resize(back.pointCount + v + 1)
                trianglesOfPoint.set(back.pointCount + v, tail.trianglesOfPoint[v])
                neighbors.resize(back.pointCount + v + 1)
                neighbors.set(back.pointCount + v, tail.neighbors[v])
            }
            triangleIndices += tail.triangleIndices
            faceOfTriangle += tail.faceOfTriangle
            for chunk in tail.chunks {
                for _ in chunk.points { chunkOfPoint.append(UInt32(chunks.count)) }
                chunks.append(chunk)
            }
            dependents += tail.dependents
        } else {
            let p = patch.pointCount, t = patch.triangleCount, c = patch.chunkCount
            back.tail = MeshPatch.Tail(
                positions: Array(positions[p...]), colors: Array(colors[p...]), surfaces: Array(surfaces[p...]),
                savedIndex: Array(savedIndex[p...]),
                trianglesOfPoint: (p..<pointCount).map { Array(trianglesOfPoint[$0]) },
                neighbors: (p..<pointCount).map { Array(neighbors[$0]) },
                triangleIndices: Array(triangleIndices[(t * 3)...]), faceOfTriangle: Array(faceOfTriangle[t...]),
                chunks: Array(chunks[c...]), dependents: Array(dependents[c...]))
            positions.removeSubrange(p...)
            colors.removeSubrange(p...)
            surfaces.removeSubrange(p...)
            normals.removeSubrange(p...)
            savedIndex.removeSubrange(p...)
            stamp.removeSubrange(p...)
            chunkOfPoint.removeSubrange(p...)
            trianglesOfPoint.resize(p)
            neighbors.resize(p)
            triangleIndices.removeSubrange((t * 3)...)
            faceOfTriangle.removeSubrange(t...)
            chunks.removeSubrange(c...)
            dependents.removeSubrange(c...)
        }
        for (t, old) in patch.triangles {
            (triangleIndices[t * 3], triangleIndices[t * 3 + 1], triangleIndices[t * 3 + 2]) = old.corners
            faceOfTriangle[t] = old.face
        }
        for (v, list) in patch.trianglesOfPoint { trianglesOfPoint.set(Int(v), list) }
        for (v, list) in patch.neighbors { neighbors.set(Int(v), list) }
        for (c, list) in patch.dependents { dependents[c] = list }
        brokenFaces = patch.brokenFaces
        trianglesOfPoint.tidy()
        neighbors.tidy()
        // Every chunk could be one that drew something different, and there are few.
        for i in chunks.indices { chunks[i].triangleRevision = revision }
        return (back, affected)
    }
}

extension Vec3 {
    @inline(__always) func distanceSquared(_ o: Vec3) -> Float { (self - o).lengthSquared }
}

extension PointColor {
    static func middle(_ a: PointColor, _ b: PointColor) -> PointColor {
        func mid(_ x: UInt8, _ y: UInt8) -> UInt8 { UInt8((Int(x) + Int(y) + 1) / 2) }
        return PointColor(mid(a.x, b.x), mid(a.y, b.y), mid(a.z, b.z), mid(a.w, b.w))
    }
}

extension PointSurface {
    static func middle(_ a: PointSurface, _ b: PointSurface) -> PointSurface {
        func mid(_ x: UInt8, _ y: UInt8) -> UInt8 { UInt8((Int(x) + Int(y) + 1) / 2) }
        return PointSurface(
            roughness: mid(a.roughness, b.roughness), metallic: mid(a.metallic, b.metallic),
            mask: mid(a.mask, b.mask), clearness: mid(a.clearness, b.clearness), glow: mid(a.glow, b.glow),
            pattern: a.pattern, grain: a.grain, wear: mid(a.wear, b.wear))
    }
}

/// The place on a triangle nearest to `p`.
func closestPoint(to p: Vec3, _ a: Vec3, _ b: Vec3, _ c: Vec3) -> Vec3 {
    let ab = b - a, ac = c - a, ap = p - a
    let d1 = ab.dot(ap), d2 = ac.dot(ap)
    if d1 <= 0, d2 <= 0 { return a }
    let bp = p - b, d3 = ab.dot(bp), d4 = ac.dot(bp)
    if d3 >= 0, d4 <= d3 { return b }
    let vc = d1 * d4 - d3 * d2
    if vc <= 0, d1 >= 0, d3 <= 0 { return a + ab * (d1 / (d1 - d3)) }
    let cp = p - c, d5 = ab.dot(cp), d6 = ac.dot(cp)
    if d6 >= 0, d5 <= d6 { return c }
    let vb = d5 * d2 - d1 * d6
    if vb <= 0, d2 >= 0, d6 <= 0 { return a + ac * (d2 / (d2 - d6)) }
    let va = d3 * d6 - d5 * d4
    if va <= 0, d4 - d3 >= 0, d5 - d6 >= 0 { return b + (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6))) }
    let total = va + vb + vc
    guard total > 0 else { return a }
    return a + ab * (vb / total) + ac * (vc / total)
}
