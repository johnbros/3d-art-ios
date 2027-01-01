import Foundation

// Making a surface anew gives it even faces, all of one size. Something carved up close is finer
// than that and would be washed away, and so would fine paint. So where the old surface was finer
// than the new one, the new one is cut finer too and laid back onto the old.

extension Fuse {
    /// - Parameter cell: the size of the faces in `mesh`.
    static func restoringDetail(_ mesh: Mesh, of sources: [Source], cell: Float, triangleLimit: Int) -> SculptMesh {
        let new = SculptMesh(mesh)
        let old = OldSurface(sources, cell: cell)
        guard old.isFiner else { return new }
        var patch = new.startPatch()
        var edge = cell / 2
        // Each round halves the faces, and the next one sees the shape better for it.
        for _ in 0..<4 {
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
private struct OldSurface {
    private struct Triangle {
        var a, b, c: Vec3
        var normal: Vec3
        var colors: (PointColor, PointColor, PointColor)
        var surfaces: (PointSurface, PointSurface, PointSurface)
        var source: Int
    }

    private let cell: Float
    private var triangles: [Triangle] = []
    private var bins: [SIMD3<Int32>: [UInt32]] = [:]
    /// How long the sides of faces are around a place.
    private var edges: [SIMD3<Int32>: Float] = [:]
    var isFiner: Bool { edges.values.contains { $0 < cell * 0.75 } }

    init(_ sources: [Fuse.Source], cell: Float) {
        self.cell = cell
        var sums: [SIMD3<Int32>: (length: Float, count: Float)] = [:]
        for (i, source) in sources.enumerated() {
            let mesh = source.baked
            for f in 0..<mesh.faceCount {
                let corners = mesh.face(f), first = Int(corners.first!)
                for k in corners.indices.dropFirst().dropLast() {
                    let b = Int(corners[k]), c = Int(corners[k + 1])
                    let p = mesh.positions[first], q = mesh.positions[b], r = mesh.positions[c]
                    let normal = (q - p).cross(r - p)
                    guard normal.lengthSquared > 0 else { continue }
                    triangles.append(Triangle(
                        a: p, b: q, c: r, normal: normal.normalized(),
                        colors: (mesh.colors[first], mesh.colors[b], mesh.colors[c]),
                        surfaces: (mesh.surfaces[first], mesh.surfaces[b], mesh.surfaces[c]), source: i))
                    let low = bin(pointwiseMin(p, pointwiseMin(q, r))), high = bin(pointwiseMax(p, pointwiseMax(q, r)))
                    // As long as the sides of an even triangle that is this large.
                    let length = (normal.length * 1.15).squareRoot()
                    for x in low.x...high.x { for y in low.y...high.y { for z in low.z...high.z {
                        let at = SIMD3(x, y, z)
                        bins[at, default: []].append(UInt32(triangles.count - 1))
                        sums[at, default: (0, 0)].length += length
                        sums[at]!.count += 1
                    } } }
                }
            }
        }
        edges = sums.mapValues { $0.length / $0.count }
    }

    private func bin(_ p: Vec3) -> SIMD3<Int32> {
        SIMD3(Int32((p.x / cell).rounded(.down)), Int32((p.y / cell).rounded(.down)), Int32((p.z / cell).rounded(.down)))
    }

    func edge(near p: Vec3) -> Float { edges[bin(p)] ?? .infinity }

    /// Moves points onto the old surface where it is finer than the new one was, colors and all.
    /// Where two shapes flow into each other the new surface stays as it is.
    func lay(_ mesh: SculptMesh) {
        var changed: [(Int, Vec3, PointColor, PointSurface)] = []
        for v in 0..<mesh.pointCount {
            let p = mesh.positions[v], at = bin(p)
            guard edges[at] ?? .infinity < cell * 0.75 else { continue }
            var best: (d: Float, triangle: Int, place: Vec3)?, other = Float.infinity
            // Straight ahead or behind comes first, which finds the top of a ridge. The nearest
            // place would leave everything at its foot.
            var ahead: (d: Float, triangle: Int, place: Vec3)?
            let n = mesh.normals[v]
            var seen = Set<UInt32>()
            for x in -1...1 { for y in -1...1 { for z in -1...1 {
                for i in bins[at &+ SIMD3(Int32(x), Int32(y), Int32(z))] ?? [] where seen.insert(i).inserted {
                    let t = triangles[Int(i)]
                    let q = closestPoint(to: p, t.a, t.b, t.c), d = q.distanceSquared(p)
                    if let b = best, triangles[b.triangle].source != t.source { other = min(other, max(d, b.d)) }
                    let facing = t.normal.dot(n)
                    guard facing > 0.2 else { continue }
                    if d < best?.d ?? cell * cell { best = (d, Int(i), q) }
                    let way = (t.a - p).dot(t.normal) / facing
                    if abs(way) < ahead?.d ?? cell, closestPoint(to: p + n * way, t.a, t.b, t.c).distanceSquared(p + n * way) < cell * cell * 1e-8 {
                        ahead = (abs(way), Int(i), p + n * way)
                    }
                }
            } } }
            guard let best = ahead ?? best, other > cell * cell else { continue }
            let t = triangles[best.triangle]
            // How much of each corner there is at that place.
            let whole = (t.b - t.a).cross(t.c - t.a).length
            let u = (t.b - best.place).cross(t.c - best.place).length / whole
            let w = (t.c - best.place).cross(t.a - best.place).length / whole
            func mix(_ a: SIMD4<UInt8>, _ b: SIMD4<UInt8>, _ c: SIMD4<UInt8>) -> SIMD4<UInt8> {
                let rest = max(0, 1 - u - w)
                let sum = SIMD4<Float>(a) * u + SIMD4<Float>(b) * w + SIMD4<Float>(c) * rest
                return SIMD4<UInt8>(clamping: SIMD4<Int32>(sum.rounded(.toNearestOrEven)))
            }
            func four(_ s: PointSurface) -> SIMD4<UInt8> { SIMD4(s.roughness, s.metallic, s.mask, s.clearness) }
            let s = mix(four(t.surfaces.0), four(t.surfaces.1), four(t.surfaces.2))
            changed.append((
                v, best.place, mix(t.colors.0, t.colors.1, t.colors.2),
                PointSurface(roughness: s.x, metallic: s.y, mask: s.z, clearness: s.w)))
        }
        for (v, position, color, surface) in changed {
            mesh.positions[v] = position
            mesh.colors[v] = color
            mesh.surfaces[v] = surface
        }
        mesh.pointsMoved(changed.map { UInt32($0.0) })
    }
}
