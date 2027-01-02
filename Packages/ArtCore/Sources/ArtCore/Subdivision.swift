extension Mesh {
    /// Splits every face into four, smoothing as it goes (Catmull–Clark), and carries color,
    /// surface and mask along. This is how a sculpt gets room for finer detail.
    ///
    /// The original points keep their numbers and the new ones follow them.
    public func subdivided() -> Mesh {
        let pointCount = positions.count
        let edges = EdgeTable(self)
        let edgeStart = pointCount
        let faceStart = pointCount + edges.count
        let total = faceStart + faceCount

        var outPositions = [Vec3](repeating: .zero, count: total)
        var outColors = [PointColor](repeating: .zero, count: total)
        var outSurfaces = [PointSurface](repeating: .clay, count: total)

        // Middle of each face, and what each original point sees around it.
        var faceSum = [Vec3](repeating: .zero, count: pointCount)
        var faceTally = [Float](repeating: 0, count: pointCount)
        for f in 0..<faceCount {
            let c = face(f)
            var middle = Vec3.zero
            var color = SIMD4<UInt32>.zero, surface = SIMD8<UInt32>.zero
            for v in c {
                middle += positions[Int(v)]
                color &+= SIMD4<UInt32>(truncatingIfNeeded: colors[Int(v)])
                surface &+= surfaces[Int(v)].wide
            }
            let n = UInt32(c.count)
            middle /= Float(n)
            outPositions[faceStart + f] = middle
            outColors[faceStart + f] = PointColor(truncatingIfNeeded: (color &+ n / 2) / n)
            outSurfaces[faceStart + f] = PointSurface(wide: (surface &+ n / 2) / n, like: surfaces[Int(c.first!)])
            for v in c {
                faceSum[Int(v)] += middle
                faceTally[Int(v)] += 1
            }
        }

        // Each edge: average of its ends and its two faces, or just its ends on a border.
        var edgeSum = [Vec3](repeating: .zero, count: pointCount)
        var edgeTally = [Float](repeating: 0, count: pointCount)
        var borderSum = [Vec3](repeating: .zero, count: pointCount)
        var borderTally = [Int](repeating: 0, count: pointCount)
        for e in 0..<edges.count {
            let a = Int(edges.ends[e].x), b = Int(edges.ends[e].y)
            let middle = (positions[a] + positions[b]) * 0.5
            if edges.faceTally[e] == 2 {
                let sides = outPositions[faceStart + Int(edges.faces[e].x)]
                    + outPositions[faceStart + Int(edges.faces[e].y)]
                outPositions[edgeStart + e] = (middle * 2 + sides) * 0.25
            } else {
                outPositions[edgeStart + e] = middle
                borderSum[a] += middle; borderSum[b] += middle
                borderTally[a] += 1; borderTally[b] += 1
            }
            edgeSum[a] += middle; edgeSum[b] += middle
            edgeTally[a] += 1; edgeTally[b] += 1
            let color = SIMD4<UInt32>(truncatingIfNeeded: colors[a]) &+ SIMD4(truncatingIfNeeded: colors[b])
            outColors[edgeStart + e] = PointColor(truncatingIfNeeded: (color &+ 1) / 2)
            outSurfaces[edgeStart + e] = PointSurface(wide: (surfaces[a].wide &+ surfaces[b].wide &+ 1) / 2, like: surfaces[a])
        }

        for v in 0..<pointCount {
            outColors[v] = colors[v]
            outSurfaces[v] = surfaces[v]
            let p = positions[v], n = faceTally[v]
            if borderTally[v] == 2 {
                outPositions[v] = p * 0.5 + borderSum[v] * 0.25
            } else if borderTally[v] > 0 || n < 3 {
                outPositions[v] = p
            } else {
                outPositions[v] = (faceSum[v] / n + edgeSum[v] / edgeTally[v] * 2 + p * (n - 3)) / n
            }
        }

        var outCorners = [UInt32]()
        outCorners.reserveCapacity(corners.count * 4)
        for f in 0..<faceCount {
            let start = Int(faceOffsets[f]), end = Int(faceOffsets[f + 1])
            for k in start..<end {
                let before = k == start ? end - 1 : k - 1
                outCorners.append(corners[k])
                outCorners.append(UInt32(edgeStart) + edges.edgeOfCorner[k])
                outCorners.append(UInt32(faceStart + f))
                outCorners.append(UInt32(edgeStart) + edges.edgeOfCorner[before])
            }
        }
        return Mesh(
            positions: outPositions, faceOffsets: (0...corners.count).map { UInt32($0 * 4) },
            corners: outCorners, colors: outColors, surfaces: outSurfaces)
    }
}

extension PointSurface {
    var wide: SIMD8<UInt32> {
        SIMD8(UInt32(roughness), UInt32(metallic), UInt32(mask), UInt32(clearness), UInt32(glow), UInt32(wear), 0, 0)
    }

    /// - Parameter like: gives what can't be averaged.
    init(wide w: SIMD8<UInt32>, like other: PointSurface) {
        self.init(
            roughness: UInt8(truncatingIfNeeded: w[0]), metallic: UInt8(truncatingIfNeeded: w[1]),
            mask: UInt8(truncatingIfNeeded: w[2]), clearness: UInt8(truncatingIfNeeded: w[3]), glow: UInt8(truncatingIfNeeded: w[4]),
            pattern: other.pattern, grain: other.grain, wear: UInt8(truncatingIfNeeded: w[5]))
    }
}

/// Every edge of a mesh once, with the faces on either side.
struct EdgeTable {
    private(set) var ends: [SIMD2<UInt32>] = []
    private(set) var faces: [SIMD2<UInt32>] = []
    /// How many faces share the edge: two inside a closed surface, one on a border.
    private(set) var faceTally: [UInt8] = []
    /// The edge running from each face corner to the next corner of that face.
    private(set) var edgeOfCorner: [UInt32]

    var count: Int { ends.count }

    init(_ mesh: Mesh) {
        edgeOfCorner = Array(repeating: 0, count: mesh.corners.count)
        ends.reserveCapacity(mesh.corners.count / 2 + 8)
        faces.reserveCapacity(mesh.corners.count / 2 + 8)
        faceTally.reserveCapacity(mesh.corners.count / 2 + 8)
        // Edges hang off their lower-numbered end as a short linked list.
        var first = [UInt32](repeating: .max, count: mesh.positions.count)
        var next: [UInt32] = []
        next.reserveCapacity(mesh.corners.count / 2 + 8)
        for f in 0..<mesh.faceCount {
            let start = Int(mesh.faceOffsets[f]), end = Int(mesh.faceOffsets[f + 1])
            for k in start..<end {
                let a = mesh.corners[k], b = mesh.corners[k + 1 == end ? start : k + 1]
                let lo = min(a, b), hi = max(a, b)
                var e = first[Int(lo)]
                while e != .max, ends[Int(e)].y != hi { e = next[Int(e)] }
                if e == .max {
                    e = UInt32(ends.count)
                    ends.append(SIMD2(lo, hi))
                    faces.append(SIMD2(UInt32(f), .max))
                    faceTally.append(1)
                    next.append(first[Int(lo)])
                    first[Int(lo)] = e
                } else {
                    if faceTally[Int(e)] == 1 { faces[Int(e)].y = UInt32(f) }
                    faceTally[Int(e)] = min(faceTally[Int(e)] + 1, 3)
                }
                edgeOfCorner[k] = e
            }
        }
    }
}
