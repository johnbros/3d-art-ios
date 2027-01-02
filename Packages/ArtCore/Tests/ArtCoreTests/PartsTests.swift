import Foundation
import Testing

@testable import ArtCore

/// Protecting part of a shape, hiding things, evening out, and adding detail by hand.
@Suite struct PartsTests {
    private let phone = Viewport(size: Vec2(402, 874))

    private func session(_ shape: StartingShape = .ball, scale: Vec3 = .one, detail: Int = 40) -> SculptSession {
        let document = ArtDocument(shape: shape, detail: detail)
        var scene = document.scene
        scene.objects[0].transform.scale = scale
        document.preview(scene)
        let s = SculptSession(document: document)
        s.viewport = phone
        return s
    }

    private func drag(_ s: SculptSession, _ a: Vec2, _ b: Vec2, at time: Double) {
        s.touchBegan(.init(id: 1, point: a, time: time))
        for i in 1...12 {
            s.touchMoved(.init(id: 1, point: a + (b - a) * (Float(i) / 12), time: time + 0.02 * Double(i)))
            s.tick(time: time + 0.02 * Double(i))
        }
        s.touchEnded(.init(id: 1, point: b, time: time + 0.3))
        s.tick(time: time + 0.3, strokeBudget: .infinity)
    }

    @Test func zoomingInMakesFinerMarks() {
        let s = session()
        let far = s.mesh!.pointCount
        drag(s, phone.center, phone.center + Vec2(60, 0), at: 0)
        let first = s.mesh!.pointCount - far
        for _ in 0..<3 { s.camera = s.camera.focusing(on: s.sceneHit(phone.center)!.position) }
        drag(s, phone.center, phone.center + Vec2(60, 0), at: 1)
        #expect(s.mesh!.pointCount > far + first + 100)
        s.undo()
        #expect(s.mesh!.pointCount == far + first)
        s.undo()
        #expect(s.mesh!.pointCount == far && !s.canUndo)
        s.addsDetail = false
        drag(s, phone.center, phone.center + Vec2(60, 0), at: 2)
        #expect(s.mesh!.pointCount == far)
    }

    @Test func marksOnAStretchedShapeAreRound() {
        let s = session(scale: Vec3(1, 3, 1))
        let before = s.sceneBounds
        drag(s, phone.center, phone.center + Vec2(1, 0), at: 0)
        #expect(s.document.scene.objects[0].transform.scale == .one)
        #expect((s.sceneBounds.size - before.size).length < 0.2)
        // One step takes back both the mark and the change of scale.
        s.undo()
        #expect(s.document.scene.objects[0].transform.scale == Vec3(1, 3, 1) && !s.canUndo)
        s.redo()
        #expect(s.document.scene.objects[0].transform.scale == .one && s.canUndo)
    }

    @Test func aTouchThatDoesNothingLeavesTheStretchAlone() {
        let s = session(scale: Vec3(1, 3, 1))
        s.touchBegan(.init(id: 1, point: phone.center, time: 0))
        s.touchMoved(.init(id: 1, point: phone.center + Vec2(20, 0), time: 0.1))
        s.tick(time: 0.1)
        s.touchesCancelled()
        #expect(s.document.scene.objects[0].transform.scale == Vec3(1, 3, 1) && !s.canUndo)
    }

    @Test func whatIsProtectedStaysAndCanBeSwappedAndHidden() {
        let s = session()
        s.camera.yaw = 0; s.camera.pitch = 0
        s.kind = .protect
        drag(s, phone.center, phone.center + Vec2(1, 0), at: 0)
        #expect(s.hasProtection)
        let covered = s.mesh!.surfaces.map { $0.mask == 255 }
        #expect(covered.contains(true))
        let places = s.mesh!.positions
        s.kind = .build
        drag(s, phone.center, phone.center + Vec2(80, 0), at: 1)
        for (v, was) in places.enumerated() where covered[v] { #expect(s.mesh!.positions[v] == was) }
        s.undo()

        let front = s.sceneHit(phone.center)!.position
        s.hidesProtected = true
        #expect(s.sceneHit(phone.center) == nil || (s.sceneHit(phone.center)!.position - front).length > 0.5)
        s.hidesProtected = false
        s.swapProtection()
        #expect(zip(covered, s.mesh!.surfaces).allSatisfy { !$0 || $1.mask == 0 })
        s.undo()
        #expect(s.mesh!.surfaces.map { $0.mask == 255 } == covered)
        s.clearProtection()
        #expect(!s.hasProtection)
        s.undo(); s.undo()
        #expect(!s.hasProtection && !s.canUndo)
    }

    @Test func hiddenShapesCantBeTouchedAndComeBack() {
        let s = session()
        s.mode = .shapes
        s.hideActive()
        #expect(s.hiddenCount == 1 && s.sceneHit(phone.center) == nil && !s.isPicked)
        s.showHidden()
        #expect(s.hiddenCount == 0 && s.sceneHit(phone.center) != nil)
        s.undo()
        #expect(s.hiddenCount == 1)
    }

    @Test func aHiddenShapeIsNoLongerInHand() {
        let s = session()
        s.mode = .shapes
        s.add(.block, mesh: SculptMesh(StartingShape.block.makeMesh(detail: 8)))
        let box = s.activeID
        s.hideActive()
        #expect(s.activeID != box && !s.isPicked)
        s.mode = .sculpt
        s.mode = .shapes
        #expect(s.activeObject?.isVisible == true)
        s.hideActive()
        s.isPicked = true
        s.hideActive()
        s.mode = .sculpt
        s.mode = .shapes
        #expect(s.hiddenCount == 2 && !s.isPicked)
    }

    @Test func aNewerVersionComesInAsStretchedAsTheOldOneWas() {
        let s = session(), piece = UUID()
        func ball() -> SculptMesh { SculptMesh(StartingShape.ball.makeMesh(detail: 20)) }
        s.place(ball(), name: "Guard", from: piece, changed: .distantPast)
        var scene = s.document.scene
        scene[s.activeID]!.transform = Transform(scale: Vec3(1, 2, 1))
        scene.objects[0].isVisible = false
        s.document.perform(.scene(scene))
        let id = s.activeID
        let size = s.bounds { $0 == id }.size
        s.mode = .sculpt
        s.frameAll(animated: false)
        drag(s, phone.center, phone.center + Vec2(1, 0), at: 0)
        #expect(s.document.scene[id]!.transform.scale == .one)
        s.update(from: piece, changed: .now) { ball() }
        #expect((s.bounds { $0 == id }.size - size).length < 1e-3)
        s.undo()
        #expect(s.document.scene[id]!.transform.scale == .one)
    }

    @Test func workOnADrawingsPointsIsKept() throws {
        func sketch() -> SculptSession {
            let s = session()
            let drawing = Drawing(lines: [.init(
                points: [.init(position: Vec3(-1, 0, 0), radius: 0.2), .init(position: Vec3(1, 0, 0), radius: 0.2)],
                color: PointColor(9, 9, 9, 255))])
            var scene = s.document.scene
            scene.objects[0].content = .drawing(drawing)
            s.document.perform(.group([.mesh(s.activeID, SculptMesh(drawing.makeMesh())), .scene(scene)]))
            return s
        }
        var s = sketch()
        s.swapProtection()
        #expect(s.activeObject!.content == .mesh)
        s.undo()
        #expect(s.activeObject!.content != .mesh && !s.hasProtection)
        s = sketch()
        let plan = try #require(s.planEvenOut())
        #expect(s.finishEvenOut(plan, with: plan.build()) && s.activeObject!.content == .mesh)
        s = sketch()
        #expect(s.replaceMesh(s.mesh!, revision: s.mesh!.revision, with: SculptMesh(StartingShape.ball.makeMesh(detail: 8))))
        #expect(s.activeObject!.content == .mesh)
    }

    @Test func aFinelySculptedShapeFlowsIntoWhatItIsJoinedWith() throws {
        // A ball with fine faces at the front, standing in a slab.
        let ball = SculptMesh(StartingShape.ball.makeMesh(detail: 30))
        var patch = ball.startPatch()
        for _ in 0..<4 {
            ball.refine(near: [Vec3(0, -0.75, 0.66).normalized()], radius: 0.4, edge: 0.01, limit: 300_000, into: &patch)
        }
        for v in 0..<ball.pointCount { ball.positions[v] = ball.positions[v].normalized() }
        let sources = [
            Fuse.Source(mesh: ball.makeMesh()),
            Fuse.Source(
                mesh: StartingShape.slab.makeMesh(detail: 20),
                matrix: Transform(position: Vec3(0, -0.8, 0), scale: Vec3(2, 1.5, 2)).matrix),
        ]
        let cell = try #require(Fuse.cellSize(for: sources, triangleLimit: 60_000))
        let even = try #require(Fuse.fuse(sources, cell: cell))
        let new = Fuse.restoringDetail(even, of: sources, cell: cell, triangleLimit: 100_000)
        #expect(new.triangleCount > even.triangleCount * 11 / 10 && new.triangleCount < 100_100)
        // No neighbors fold over each other, along the seam or anywhere else.
        var ways: [SIMD2<UInt32>: Vec3] = [:], folds = 0
        for t in 0..<new.triangleCount {
            let (a, b, c) = new.corners(t), p = new.positions[Int(a)]
            let way = (new.positions[Int(b)] - p).cross(new.positions[Int(c)] - p).normalized(or: .zero)
            for (x, y) in [(a, b), (b, c), (c, a)] {
                let key = SIMD2(min(x, y), max(x, y))
                if let other = ways[key], other.dot(way) < 0 { folds += 1 }
                ways[key] = way
            }
        }
        #expect(folds == 0)
    }

    @Test func aFewLargeFacesAreNoTroubleToJoin() throws {
        let corners = (0..<8).map { Vec3($0 & 1 == 0 ? -2 : 2, $0 & 2 == 0 ? -2 : 2, $0 & 4 == 0 ? -2 : 2) }
        let faces: [[UInt32]] = [[0, 4, 6, 2], [1, 3, 7, 5], [0, 1, 5, 4], [2, 6, 7, 3], [0, 2, 3, 1], [4, 5, 7, 6]]
        let box = Mesh(positions: corners, faces: faces)
        let sources = [
            Fuse.Source(mesh: box, matrix: Transform(rotation: Quat(angle: 0.7, axis: Vec3(1, 0.4, 0.2).normalized())).matrix),
            Fuse.Source(mesh: StartingShape.ball.makeMesh(detail: 30), matrix: Transform(position: Vec3(0, 4.5, 0)).matrix),
        ]
        let cell = try #require(Fuse.cellSize(for: sources, triangleLimit: 60_000))
        let even = try #require(Fuse.fuse(sources, cell: cell))
        let new = Fuse.restoringDetail(even, of: sources, cell: cell, triangleLimit: 100_000)
        // The ball gets its finer faces back. The box had none to give, so it stays as it was. How
        // long this takes is for ArtBench to say, since tests all run at once.
        func sides(_ mesh: Mesh, above: Bool) -> Int { mesh.positions.count { ($0.y > 3.6) == above } }
        #expect(sides(new.makeMesh(), above: true) >= sides(even, above: true))
        #expect(abs(sides(new.makeMesh(), above: false) - sides(even, above: false)) < sides(even, above: false) / 20)
    }

    @Test(arguments: [false, true]) func whatWasCarvedUpCloseSurvivesANewSurface(joins: Bool) throws {
        let s = session(detail: 30)
        // A fine ridge, made from close by.
        s.camera.distance *= 0.25
        s.kind = .build
        s.brush.screenRadius = 20
        for i in 0..<3 { drag(s, phone.center + Vec2(-40, 0), phone.center + Vec2(40, 0), at: Double(i) * 2) }
        let old = try #require(s.mesh).snapshot().makeMesh(), sight = s.camera.ray(through: phone.center, phone)
        let size = s.camera.worldPerPoint(at: s.sceneHit(phone.center)!.position, phone)
        func profile(_ m: SculptMesh) throws -> [Float] {
            try stride(from: Float(-40), through: 40, by: 4).map { off in
                try #require(m.hit(by: Ray(origin: sight.origin + Vec3(0, off * size, 0), direction: sight.direction))?.distance)
            }
        }
        let before = try profile(SculptMesh(old)), height = before.max()! - before.min()!
        #expect(height > 3 * size)
        let new: SculptMesh
        if joins {
            s.mode = .shapes
            s.add(.ball, mesh: SculptMesh(StartingShape.ball.makeMesh(detail: 20)))
            s.beginJoining()
            new = try #require(s.planJoin()?.build())
        } else {
            new = try #require(s.planEvenOut()?.build())
        }
        let off = zip(before, try profile(new)).map { abs($0 - $1) }.max()!
        #expect(off < height * 0.12, "\(height / size) \(off / size) \(old.faceCount) \(new.triangleCount)")
        #expect(new.triangleCount < 1_000_000)
        // Nothing came apart.
        var edges: [SIMD2<UInt32>: Int] = [:]
        for t in 0..<new.triangleCount {
            let (a, b, c) = new.corners(t)
            for (x, y) in [(a, b), (b, c), (c, a)] { edges[SIMD2(min(x, y), max(x, y)), default: 0] += 1 }
        }
        #expect(edges.values.allSatisfy { $0 == 2 })
    }

    @Test func eveningOutKeepsTheShapeAndSpreadsThePoints() throws {
        let s = session(detail: 48)
        s.kind = .grab
        drag(s, phone.center + Vec2(0, -60), phone.center + Vec2(0, -230), at: 0)
        let before = s.sceneBounds
        func spread(_ m: SculptMesh) -> Float {
            let l = (0..<m.triangleCount).map { t -> Float in
                let c = m.corners(t)
                return (m.positions[Int(c.0)] - m.positions[Int(c.1)]).length
            }.sorted()
            return l[l.count * 98 / 100] / l[l.count / 2]
        }
        let plan = try #require(s.planEvenOut())
        #expect(s.finishEvenOut(plan, with: plan.build()))
        #expect((s.sceneBounds.size - before.size).length < 0.06)
        #expect(spread(s.mesh!) < 1.8)
        s.undo()
        #expect((s.sceneBounds.size - before.size).length < 1e-4)
    }
}
