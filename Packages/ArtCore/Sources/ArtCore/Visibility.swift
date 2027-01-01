extension SculptMesh {
    /// The runs of triangles worth drawing: chunks outside the picture are skipped, and
    /// neighbors in the list are joined so there are few draw calls.
    public func visibleRuns(_ clipFromObject: Mat4) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        for chunk in chunks where !chunk.triangles.isEmpty {
            guard Self.mayShow(chunk.bounds, clipFromObject) else { continue }
            if let last = runs.last, last.upperBound == chunk.triangles.lowerBound {
                runs[runs.count - 1] = last.lowerBound..<chunk.triangles.upperBound
            } else {
                runs.append(chunk.triangles)
            }
        }
        return runs
    }

    /// False only when all eight corners are past the same edge of the picture.
    private static func mayShow(_ b: Bounds, _ m: Mat4) -> Bool {
        var left = 0, right = 0, below = 0, above = 0, behind = 0
        for i in 0..<8 {
            let p = m * Vec4(
                i & 1 == 0 ? b.min.x : b.max.x, i & 2 == 0 ? b.min.y : b.max.y,
                i & 4 == 0 ? b.min.z : b.max.z, 1)
            if p.x < -p.w { left += 1 }
            if p.x > p.w { right += 1 }
            if p.y < -p.w { below += 1 }
            if p.y > p.w { above += 1 }
            if p.w <= 0 { behind += 1 }
        }
        return max(left, right, max(below, above, behind)) < 8
    }
}
