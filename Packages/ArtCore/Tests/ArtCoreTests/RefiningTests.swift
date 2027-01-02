import Foundation
import Testing

@testable import ArtCore

@Suite struct RefiningTests {
    /// Every edge between exactly two triangles that run it in opposite directions, and every
    /// list in step with the triangles.
    private func check(_ mesh: SculptMesh, _ at: SourceLocation = #_sourceLocation) {
        var ways: [UInt64: Int] = [:]
        var around: [[UInt32]] = Array(repeating: [], count: mesh.pointCount)
        for t in 0..<mesh.triangleCount {
            let c = mesh.corners(t)
            #expect(c.0 != c.1 && c.1 != c.2 && c.2 != c.0, sourceLocation: at)
            for (a, b) in [(c.0, c.1), (c.1, c.2), (c.2, c.0)] { ways[UInt64(a) << 32 | UInt64(b), default: 0] += 1 }
            for v in [c.0, c.1, c.2] { around[Int(v)].append(UInt32(t)) }
        }
        let good = ways.allSatisfy { $0.value == 1 && ways[$0.key << 32 | $0.key >> 32] == 1 }
        #expect(good, "a hole or a double edge", sourceLocation: at)
        let listed = (0..<mesh.pointCount).allSatisfy { mesh.trianglesOfPoint[$0].sorted() == around[$0] }
        #expect(listed, sourceLocation: at)
        var next = 0
        for (i, c) in mesh.chunks.enumerated() {
            #expect(c.points.lowerBound == next, sourceLocation: at)
            next = c.points.upperBound
            for v in c.points { #expect(mesh.chunkOfPoint[v] == UInt32(i), sourceLocation: at) }
            for t in c.triangles {
                let k = mesh.corners(t)
                for v in [k.0, k.1, k.2] {
                    #expect(c.bounds.distanceSquared(to: mesh.positions[Int(v)]) == 0, sourceLocation: at)
                }
            }
        }
        #expect(next == mesh.pointCount, sourceLocation: at)
    }

    private func smallestAngle(_ mesh: SculptMesh, near p: Vec3, _ r: Float) -> [Float] {
        (0..<mesh.triangleCount).compactMap { t in
            let c = mesh.corners(t)
            let a = mesh.positions[Int(c.0)], b = mesh.positions[Int(c.1)], d = mesh.positions[Int(c.2)]
            guard ((a + b + d) / 3 - p).length < r else { return nil }
            func angle(_ x: Vec3, _ y: Vec3, _ z: Vec3) -> Float {
                acos(clamp((y - x).normalized().dot((z - x).normalized()), -1, 1)) * 180 / .pi
            }
            return min(angle(a, b, d), angle(b, d, a), angle(d, a, b))
        }.sorted()
    }

    @Test func detailAppearsOnlyUnderTheBrush() {
        let mesh = SculptMesh(StartingShape.ball.makeMesh(detail: 16))
        let before = (mesh.pointCount, mesh.makeMesh())
        var patch = mesh.startPatch()
        let spot = Vec3(0.3, 0.2, 0.9).normalized()
        #expect(mesh.refine(near: [spot], radius: 0.1, edge: 0.015, limit: 1_000_000, into: &patch))
        check(mesh)
        print("added", mesh.pointCount - before.0, "points")
        #expect(mesh.pointCount - before.0 < 600)
        let angles = smallestAngle(mesh, near: spot, 0.1)
        print("angles", angles.first!, angles[angles.count / 20], angles[angles.count / 2])
        #expect(angles[angles.count / 20] > 22)
        // It is still a ball.
        for p in mesh.positions where (p - spot).length < 0.1 { #expect(abs(p.length - 1) < 0.002) }
        // Asking again changes nothing.
        #expect(!mesh.refine(near: [spot], radius: 0.1, edge: 0.015, limit: 1_000_000, into: &patch))
        // The saved form keeps the faces nobody touched, and has no holes.
        let saved = mesh.makeMesh()
        #expect(saved.positions.count == mesh.pointCount)
        #expect(saved.triangleCount == mesh.triangleCount)
        #expect((0..<saved.faceCount).filter { saved.face($0).count == 4 }.count > before.1.faceCount * 9 / 10)
        #expect(Array(saved.positions[..<before.0]) == before.1.positions)
        check(SculptMesh(saved))
    }

    private func wander(_ mesh: SculptMesh, _ kind: BrushKind, mirror: Bool = false, from: Vec3) -> SculptDelta? {
        let stroke = SculptStroke(
            on: mesh, brush: Brush(kind: kind, strength: 1), mirror: mirror, detailLimit: 400_000)
        if kind == .grab {
            stroke.beginGrab(.init(center: from, normal: from, radius: 0.3))
            stroke.moveGrab(to: from * 1.5)
            return stroke.finish()
        }
        for i in 0..<20 {
            let p = (from + Vec3(0, 0.01 * Float(i), 0)).normalized()
            guard let hit = mesh.hit(by: Ray(origin: p * 3, direction: -p)) else { continue }
            stroke.apply(.init(center: hit.position, normal: hit.normal, radius: 0.05))
            if i % 3 == 0 { stroke.finishBatch() }
        }
        return stroke.finish()
    }

    @Test(arguments: [BrushKind.build, .crease, .inflate, .grab])
    func undoAndRedoBringBackEveryPoint(_ kind: BrushKind) throws {
        let mesh = SculptMesh(StartingShape.ball.makeMesh(detail: 20))
        var states = [mesh.makeMesh()], history: [SculptDelta] = []
        for from in [Vec3(0.2, 0, 1), Vec3(0.25, 0.1, 1), Vec3(-0.6, 0.2, 0.8)] {
            history.append(try #require(wander(mesh, kind, from: from.normalized())))
            check(mesh)
            states.append(mesh.makeMesh())
        }
        #expect(states[3].positions.count > states[0].positions.count + 100)
        for _ in 0..<2 {
            for i in (0..<3).reversed() {
                history[i] = mesh.exchange(history[i])
                check(mesh)
                #expect(mesh.makeMesh() == states[i])
            }
            for i in 0..<3 {
                history[i] = mesh.exchange(history[i])
                check(mesh)
                #expect(mesh.makeMesh() == states[i + 1])
            }
        }
        // Fine strokes cost little to remember.
        print(kind, history.map(\.byteCount))
    }

    @Test func aCancelledStrokeTakesItsPointsAway() {
        let mesh = SculptMesh(StartingShape.ball.makeMesh(detail: 20)), before = mesh.makeMesh()
        let stroke = SculptStroke(on: mesh, brush: .standard(.build), mirror: true, detailLimit: 400_000)
        stroke.apply(.init(center: Vec3(0, 0, 1), normal: Vec3(0, 0, 1), radius: 0.06))
        #expect(mesh.pointCount > before.positions.count)
        stroke.cancel()
        check(mesh)
        #expect(mesh.makeMesh() == before)
    }

    @Test func bothSidesOfAMirroredStrokeGetFiner() throws {
        let mesh = SculptMesh(StartingShape.ball.makeMesh(detail: 20))
        _ = try #require(wander(mesh, .build, mirror: true, from: Vec3(0.5, 0, 0.8).normalized()))
        let right = mesh.positions.filter { $0.x > 0.1 }.count, left = mesh.positions.filter { $0.x < -0.1 }.count
        #expect(abs(right - left) < right / 50)
    }

    @Test func pullingAddsPointsOnlyWhereItPulled() throws {
        let mesh = SculptMesh(StartingShape.ball.makeMesh(detail: 20)), old = mesh.pointCount, spot = Vec3(0, 0, 1)
        let stroke = SculptStroke(on: mesh, brush: .standard(.grab), mirror: false, detailLimit: 400_000)
        stroke.beginGrab(.init(center: spot, normal: spot, radius: 0.35))
        stroke.moveGrab(to: Vec3(0, 0, 0.5))
        _ = try #require(stroke.finish())
        check(mesh)
        #expect(mesh.pointCount > old + 50)
        // No further than one of the old triangles past the edge of what was picked up.
        let far = mesh.positions[old...].map { Vec2($0.x, $0.y).length }.max()!
        #expect(far < 0.35 + 0.15, "\(far)")
    }

    @Test func aMirroredStrokeDoesntFallApartIntoManyPieces() throws {
        let mesh = SculptMesh(StartingShape.ball.makeMesh(detail: 20)), old = mesh.chunks.count
        _ = try #require(wander(mesh, .build, mirror: true, from: Vec3(0.5, 0, 0.8).normalized()))
        #expect(mesh.chunks.count - old <= mesh.triangleCount / 300 + 2, "\(mesh.chunks.count - old)")
    }

    @Test func goingBackAndForthTakesNoMoreRoom() throws {
        let mesh = SculptMesh(StartingShape.ball.makeMesh(detail: 20))
        var delta = try #require(wander(mesh, .build, from: Vec3(0.2, 0, 1).normalized()))
        for _ in 0..<80 { delta = mesh.exchange(delta) }
        check(mesh)
        let used = (0..<mesh.pointCount).reduce(0) { $0 + mesh.trianglesOfPoint[$1].count }
        #expect(mesh.trianglesOfPoint.items.count <= 3 * used + 4096 && mesh.neighbors.items.count <= 3 * used + 4096)
    }

    @Test func aBoxStaysFlatAndColorsCarryOver() {
        var box = StartingShape.block.makeMesh(detail: 12)
        box.colors = box.positions.map { $0.y > 0 ? PointColor(200, 0, 0, 255) : PointColor(0, 0, 200, 255) }
        let mesh = SculptMesh(box)
        var patch = mesh.startPatch()
        let top = mesh.bounds.max.y
        mesh.refine(near: [Vec3(0, top, 0)], radius: 0.1, edge: 0.01, limit: 1_000_000, into: &patch)
        check(mesh)
        for (p, c) in zip(mesh.positions, mesh.colors) where p.x * p.x + p.z * p.z < 0.01 && p.y > 0 {
            #expect(abs(p.y - top) < 1e-4)
            #expect(c == PointColor(200, 0, 0, 255))
        }
    }

    @Test func aStretchedShapeKeepsItsShapeWhenSizesAreBakedIn() {
        let ball = SculptMesh(StartingShape.ball.makeMesh(detail: 16))
        let long = SculptMesh(copying: ball, scaledBy: Vec3(1, 3, 1))
        #expect(abs(long.bounds.max.y - 3) < 1e-4 && abs(ball.bounds.max.y - 1) < 1e-4)
        #expect(long.hit(by: Ray(origin: Vec3(0, 5, 0), direction: Vec3(0, -1, 0)))!.position.y > 2.99)
        #expect(long.makeMesh().faceCount == ball.makeMesh().faceCount)
    }

    @Test func refiningKeepsUpWithAFinger() {
        let mesh = SculptMesh(StartingShape.ball.makeMesh(detail: 180))
        let clock = ContinuousClock()
        var slowest = Duration.zero, total = Duration.zero
        let count = mesh.triangleCount
        let stroke = SculptStroke(on: mesh, brush: .standard(.build), mirror: true, detailLimit: 2_000_000)
        for i in 0..<60 {
            let p = Vec3(0.3, 0.004 * Float(i), 0.9).normalized()
            let time = clock.measure {
                stroke.apply(.init(center: p, normal: p, radius: 0.02))
                stroke.finishBatch()
            }
            slowest = max(slowest, time); total += time
        }
        print("fine dabs on \(count) triangles: slowest \(slowest), average \(total / 60), added \(mesh.triangleCount - count)")
        #expect(mesh.triangleCount > count)
    }
}
