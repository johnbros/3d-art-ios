import Foundation
import Testing

@testable import ArtCore

@Suite struct SculptTests {
    let ball = StartingShape.ball.makeMesh(detail: 48)

    @Test func chunksCoverEverythingOnce() {
        let mesh = SculptMesh(ball)
        #expect(mesh.chunks.count > 10)
        var nextPoint = 0, nextTriangle = 0
        for chunk in mesh.chunks {
            #expect(chunk.points.lowerBound == nextPoint)
            #expect(chunk.triangles.lowerBound == nextTriangle)
            #expect(chunk.triangles.count <= SculptMesh.facesPerChunk * 2)
            nextPoint = chunk.points.upperBound
            nextTriangle = chunk.triangles.upperBound
        }
        #expect(nextPoint == ball.positions.count)
        #expect(nextTriangle == ball.triangleCount)
        #expect(mesh.triangleCount == ball.triangleCount)
    }

    @Test func savedFormComesBackUnchanged() {
        var mesh = ball
        mesh.colors[7] = PointColor(1, 2, 3, 255)
        mesh.surfaces[9].mask = 77
        #expect(SculptMesh(mesh).makeMesh() == mesh)
        // Points no face uses are kept too.
        mesh.positions.append(Vec3(5, 5, 5))
        mesh.colors.append(.zero)
        mesh.surfaces.append(.clay)
        #expect(SculptMesh(mesh).makeMesh() == mesh)
    }

    @Test func normalsPointOutOfABall() {
        let mesh = SculptMesh(ball)
        for (p, n) in zip(mesh.positions, mesh.normals) { #expect(p.normalized().dot(n) > 0.999) }
    }

    @Test func hitsMatchCheckingEveryTriangle() {
        let mesh = SculptMesh(StartingShape.ring.makeMesh(detail: 12))
        var dice = Dice(state: 1)
        var hits = 0
        for _ in 0..<300 {
            let origin = dice.direction() * 4
            let aim = dice.direction() * 0.9
            let ray = Ray(origin: origin, direction: (aim - origin).normalized())
            var best = Float.infinity
            for t in 0..<mesh.triangleCount {
                let a = mesh.positions[Int(mesh.triangleIndices[t * 3])]
                let b = mesh.positions[Int(mesh.triangleIndices[t * 3 + 1])]
                let c = mesh.positions[Int(mesh.triangleIndices[t * 3 + 2])]
                let n = (b - a).cross(c - a)
                let facing = ray.direction.dot(n)
                guard facing < 0 else { continue }
                let d = (a - origin).dot(n) / facing
                let p = ray.at(d)
                if d > 0, (b - a).cross(p - a).dot(n) >= 0, (c - b).cross(p - b).dot(n) >= 0,
                    (a - c).cross(p - c).dot(n) >= 0
                { best = min(best, d) }
            }
            let found = mesh.hit(by: ray)
            if best < .infinity {
                hits += 1
                #expect(abs((found?.distance ?? 0) - best) < 1e-3)
            } else {
                #expect(found == nil)
            }
        }
        #expect(hits > 50 && hits < 290)
    }

    @Test func raysAlongAnAxisStillHit() {
        let mesh = SculptMesh(StartingShape.block.makeMesh(detail: 8))
        let hit = mesh.hit(by: Ray(origin: Vec3(0, 0, 5), direction: Vec3(0, 0, -1)))
        #expect(abs((hit?.position.z ?? 0) - 0.85) < 1e-4)
        #expect((hit?.normal.z ?? 0) > 0.99)
    }

    @Test func raysNeverSlipBetweenTriangles() {
        let mesh = SculptMesh(ball)
        // Straight down the seam at x = 0, out to a glancing angle near the rim.
        for i in 0..<400 {
            let y = Float(i) / 400 * 0.998
            for side in [Vec3(0, y, 9), Vec3(0, -y, 9), Vec3(y, 0, 9)] {
                #expect(mesh.hit(by: Ray(origin: side, direction: Vec3(0, 0, -1))) != nil)
            }
        }
    }

    private func stroke(
        _ kind: BrushKind, on mesh: SculptMesh, at direction: Vec3 = Vec3(0.4, 0.3, 1),
        reversed: Bool = false, mirror: Bool = false, dabs: Int = 6
    ) -> SculptDelta? {
        var brush = Brush.standard(kind)
        brush.reversed = reversed
        let stroke = SculptStroke(on: mesh, brush: brush, mirror: mirror)
        for _ in 0..<dabs { stroke.apply(dabOnBall(direction)) }
        return stroke.finish()
    }

    private func reach(_ mesh: SculptMesh, toward direction: Vec3 = Vec3(0.4, 0.3, 1)) -> Float {
        let d = direction.normalized()
        return mesh.hit(by: Ray(origin: d * 5, direction: d * -1))!.position.length
    }

    @Test func buildAddsAndReversedDigs() {
        let mesh = SculptMesh(ball)
        _ = stroke(.build, on: mesh)
        #expect(reach(mesh) > 1.02)
        let other = SculptMesh(ball)
        _ = stroke(.build, on: other, reversed: true)
        #expect(reach(other) < 0.98)
    }

    @Test func inflateCreaseAndFlatten() {
        var mesh = SculptMesh(ball)
        _ = stroke(.inflate, on: mesh)
        #expect(reach(mesh) > 1.02)
        mesh = SculptMesh(ball)
        _ = stroke(.crease, on: mesh)
        #expect(reach(mesh) < 0.98)
        mesh = SculptMesh(ball)
        _ = stroke(.flatten, on: mesh, dabs: 40)
        #expect(reach(mesh) < 0.998)
    }

    @Test func smoothRemovesABump() {
        let mesh = SculptMesh(ball)
        _ = stroke(.build, on: mesh, dabs: 10)
        let bump = reach(mesh)
        _ = stroke(.smooth, on: mesh, dabs: 300)
        #expect(reach(mesh) < bump - 0.01)
    }

    /// A lump as wide as the brush, on clay that is coarse or dense.
    @Test(arguments: [24, 90]) func aFewRubsTakeAwayALumpAsBigAsTheBrush(detail: Int) {
        var lumpy = StartingShape.ball.makeMesh(detail: detail)
        let top = Vec3(0, 0, 1)
        for i in lumpy.positions.indices {
            lumpy.positions[i] += top * (0.15 * falloff(distanceSquared: (lumpy.positions[i] - top).lengthSquared, radius: 0.3))
        }
        let mesh = SculptMesh(lumpy), stroke = SculptStroke(on: mesh, brush: .standard(.smooth), mirror: false)
        #expect(reach(mesh, toward: top) > 1.14)
        for rub in 0..<4 {
            for i in -5...5 { stroke.apply(dabOnBall(Vec3(Float(rub % 2 == 0 ? i : -i) * 0.05, 0, 1), radius: 0.3)) }
        }
        _ = stroke.finish()
        #expect(reach(mesh, toward: top) < 1.045, "\(reach(mesh, toward: top))")
        // And nothing was worn away around it.
        #expect(mesh.positions.allSatisfy { $0.length > 0.99 })
    }

    @Test func smoothingABallLeavesItAsBigAsItWas() {
        let mesh = SculptMesh(StartingShape.ball.makeMesh(detail: 60))
        let stroke = SculptStroke(on: mesh, brush: .standard(.smooth), mirror: true)
        for i in 0..<400 { stroke.apply(dabOnBall(Vec3(sin(Float(i) * 0.7), cos(Float(i) * 0.31), 0.9), radius: 0.35)) }
        _ = stroke.finish()
        for p in mesh.positions { #expect(abs(p.length - 1) < 0.02, "\(p.length)") }
    }

    @Test func aThinRoofIsSmoothedOnBothSides() {
        var roof = StartingShape.slab.makeMesh(detail: 60)
        let thick = roof.bounds.size.y, dent = Vec3(0, 0, 0)
        for i in roof.positions.indices {
            let p = roof.positions[i], d = Vec3(p.x, 0, p.z) - dent
            roof.positions[i].y -= 0.15 * falloff(distanceSquared: d.lengthSquared, radius: 0.35)
        }
        let mesh = SculptMesh(roof), stroke = SculptStroke(on: mesh, brush: .standard(.smooth), mirror: false)
        func side(_ up: Float) -> Float { mesh.hit(by: Ray(origin: Vec3(0, 5 * up, 0), direction: Vec3(0, -up, 0)))!.position.y }
        #expect(side(1) < thick / 2 - 0.14)
        for rub in 0..<6 {
            for i in -5...5 {
                let x = Float(rub % 2 == 0 ? i : -i) * 0.06
                let hit = mesh.hit(by: Ray(origin: Vec3(x, 5, 0), direction: Vec3(0, -1, 0)))!
                stroke.apply(.init(center: hit.position, normal: hit.normal, radius: 0.35))
                stroke.finishBatch()
            }
        }
        _ = stroke.finish()
        #expect(side(1) > thick / 2 - 0.05 && side(-1) > -thick / 2 - 0.05, "\(side(1)) \(side(-1)) \(thick)")
        // As thick as it was.
        #expect(abs(side(1) - side(-1) - thick) < 0.03)
    }

    @Test func grabMovesTheMiddleAsFarAsTheFinger() {
        let mesh = SculptMesh(ball)
        let stroke = SculptStroke(on: mesh, brush: .standard(.grab), mirror: false)
        stroke.beginGrab(dabOnBall(Vec3(0, 0, 1), radius: 0.5))
        stroke.moveGrab(to: Vec3(0, 0, 0.2))
        stroke.moveGrab(to: Vec3(0, 0, 0.4))
        #expect(stroke.finish() != nil)
        #expect(abs(reach(mesh, toward: Vec3(0, 0, 1)) - 1.4) < 0.01)
        #expect(abs(reach(mesh, toward: Vec3(0, 0, -1)) - 1) < 0.01)
    }

    @Test(arguments: [BrushKind.build, .crease, .inflate, .flatten, .smooth])
    func mirrorKeepsBothSidesAlike(kind: BrushKind) {
        let mesh = SculptMesh(ball)
        // One stroke that crosses the middle, where the two brushes overlap.
        let stroke = SculptStroke(on: mesh, brush: .standard(kind), mirror: true)
        for i in 0..<12 { stroke.apply(dabOnBall(Vec3(Float(i) * 0.05 - 0.2, 0.2, 1))) }
        _ = stroke.finish()
        let after = mesh.makeMesh().positions
        let partner = mirrorPartners(ball.positions)
        for (v, p) in after.enumerated() { #expect((after[partner[v]] - p.mirroredX).length < 2e-4) }
    }

    private func mirrorPartners(_ points: [Vec3]) -> [Int] {
        var byKey: [SIMD3<Int32>: Int] = [:]
        func key(_ p: Vec3) -> SIMD3<Int32> {
            SIMD3(Int32((p.x * 1e4).rounded()), Int32((p.y * 1e4).rounded()), Int32((p.z * 1e4).rounded()))
        }
        for (i, p) in points.enumerated() { byKey[key(p)] = i }
        return points.map { byKey[key($0.mirroredX)]! }
    }

    @Test func mirrorOverTheMiddleIsNoStrongerThanOneBrush() {
        let one = SculptMesh(ball), two = SculptMesh(ball)
        _ = stroke(.build, on: one, at: Vec3(0, 0, 1))
        _ = stroke(.build, on: two, at: Vec3(0, 0, 1), mirror: true)
        #expect(abs(reach(one, toward: Vec3(0, 0, 1)) - reach(two, toward: Vec3(0, 0, 1))) < 1e-3)
    }

    @Test func maskedPointsStayPut() {
        var masked = ball
        for v in masked.surfaces.indices { masked.surfaces[v].mask = 255 }
        let mesh = SculptMesh(masked)
        for kind in BrushKind.allCases where kind != .protect { #expect(stroke(kind, on: mesh) == nil) }
        #expect(mesh.makeMesh() == masked)
    }

    @Test func theFarSideOfAThinSheetIsLeftAlone() {
        var thin = StartingShape.block.makeMesh(detail: 24)
        for v in thin.positions.indices { thin.positions[v].z *= 0.03 }
        let mesh = SculptMesh(thin)
        let stroke = SculptStroke(on: mesh, brush: .standard(.build), mirror: false)
        for _ in 0..<5 { stroke.apply(.init(center: Vec3(0, 0, 0.025), normal: Vec3(0, 0, 1), radius: 0.3)) }
        _ = stroke.finish()
        let front = mesh.hit(by: Ray(origin: Vec3(0, 0, 3), direction: Vec3(0, 0, -1)))!.position.z
        let back = mesh.hit(by: Ray(origin: Vec3(0, 0, -3), direction: Vec3(0, 0, 1)))!.position.z
        #expect(front > 0.04)
        #expect(abs(back + 0.0255) < 1e-3)
    }

    @Test func aStrokeSavesOnlyTheChunksItTouched() {
        let mesh = SculptMesh(ball)
        let revision = mesh.revision
        let delta = stroke(.build, on: mesh)!
        #expect(delta.chunkCount < mesh.chunks.count / 2)
        let changed = mesh.chunks.filter { $0.revision > revision }.count
        #expect(changed >= delta.chunkCount && changed < mesh.chunks.count)
    }

    /// The quick updates during strokes must land exactly where starting fresh would.
    @Test func quickUpdatesMatchAFreshBuild() {
        let mesh = SculptMesh(ball)
        var dice = Dice(state: 4)
        for i in 0..<40 {
            _ = stroke(BrushKind.allCases[i % 2 == 0 ? 0 : 3], on: mesh, at: dice.direction(), mirror: i % 3 == 0)
        }
        for c in mesh.chunks {
            for i in c.triangles.lowerBound * 3..<c.triangles.upperBound * 3 {
                #expect(c.bounds.distanceSquared(to: mesh.positions[Int(mesh.triangleIndices[i])]) == 0)
            }
        }
        var sums = [Vec3](repeating: .zero, count: mesh.pointCount)
        for t in 0..<mesh.triangleCount {
            let v = (0..<3).map { Int(mesh.triangleIndices[t * 3 + $0]) }
            let n = (mesh.positions[v[1]] - mesh.positions[v[0]]).cross(mesh.positions[v[2]] - mesh.positions[v[0]])
            for i in v { sums[i] += n }
        }
        for (a, b) in zip(mesh.normals, sums) { #expect((a - b.normalized()).length < 1e-3) }
    }

    @Test func cancellingPutsEverythingBack() {
        let mesh = SculptMesh(ball)
        let stroke = SculptStroke(on: mesh, brush: .standard(.build), mirror: true)
        for i in 0..<5 { stroke.apply(dabOnBall(Vec3(Float(i) * 0.1, 0, 1))) }
        stroke.cancel()
        #expect(mesh.makeMesh() == ball)
    }

    @Test func packedPointsMatchTheShaderLayout() {
        #expect(MemoryLayout<PackedVertex>.size == 28 && MemoryLayout<PackedVertex>.stride == 28)
        #expect(MemoryLayout<PackedVertex>.offset(of: \.nx) == 12)
        #expect(MemoryLayout<PackedVertex>.offset(of: \.color) == 20)
        #expect(MemoryLayout<PackedVertex>.offset(of: \.roughness) == 24)
        #expect(MemoryLayout<Mat4>.stride == 64)
    }
}
