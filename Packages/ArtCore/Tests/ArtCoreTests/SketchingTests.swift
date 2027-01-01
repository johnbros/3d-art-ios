import Foundation
import Testing

@testable import ArtCore

@Suite struct SketchingTests {
    private func session(_ shape: StartingShape? = .ball) -> SculptSession {
        let document = shape.map { ArtDocument(shape: $0, detail: 24) } ?? ArtDocument()
        let s = SculptSession(document: document, camera: OrbitCamera(distance: 7, yaw: 0, pitch: 0))
        s.viewport = phone
        s.mode = .draw
        s.mirror = false
        return s
    }

    private func draw(_ s: SculptSession, _ points: [Vec2], hold: Double = 0) {
        var time = 1.0
        s.touchBegan(.init(id: 1, point: points[0], time: time))
        for p in points.dropFirst() {
            time += 0.016
            s.touchMoved(.init(id: 1, point: p, time: time))
            s.tick(time: time)
        }
        if hold > 0 {
            s.tick(time: time + 0.01)
            time += hold
            s.tick(time: time)
        }
        s.touchEnded(.init(id: 1, point: points.last!, time: time))
        s.tick(time: time + 1)
    }

    private func line(_ a: Vec2, _ b: Vec2) -> [Vec2] { (0...30).map { a + (b - a) * (Float($0) / 30) } }
    private func screen(_ s: SculptSession, _ p: Vec3) -> Vec2 { s.camera.project(p, phone)! }
    private func lines(_ s: SculptSession) -> [Drawing.Line] {
        s.document.scene.objects.flatMap { object -> [Drawing.Line] in
            if case .drawing(let d) = object.content { d.lines } else { [] }
        }
    }

    @Test func aLineOnASurfaceStaysOnIt() {
        let s = session()
        draw(s, line(screen(s, Vec3(-0.5, 0.3, 0.8)), screen(s, Vec3(0.5, 0.3, 0.8))))
        let drawn = lines(s)
        #expect(drawn.count == 1)
        for p in drawn[0].points { #expect(abs(p.position.length - 1) < p.radius, "\(p.position.length)") }
        #expect(s.document.scene.objects.count == 2 && s.lineMesh == nil)
        // The next goes into the same sketch.
        draw(s, line(screen(s, Vec3(-0.5, 0, 0.9)), screen(s, Vec3(0.5, 0, 0.9))))
        #expect(s.document.scene.objects.count == 2 && lines(s).count == 2)
        s.undo()
        #expect(lines(s).count == 1)
        s.undo()
        #expect(s.document.scene.objects.count == 1 && s.document.meshes.count == 1)
    }

    @Test func aLineCanLeaveTheSurfaceLikeAWhisker() {
        let s = session()
        draw(s, line(screen(s, Vec3(0.3, 0, 0.9)), phone.center + Vec2(190, 0)))
        let points = lines(s)[0].points
        #expect(abs(points.first!.position.length - 1) < 0.05)
        #expect(points.last!.position.length > 1.2)
        // No jump where it comes off.
        for (a, b) in zip(points, points.dropFirst()) { #expect((a.position - b.position).length < 1.2) }
        // And no kink: seen from above it never turns sharply.
        let ways = zip(points, points.dropFirst()).map { ($1.position - $0.position).normalized() }
        for (a, b) in zip(ways, ways.dropFirst()) { #expect(a.dot(b) > 0.75, "\(a) \(b)") }
        // It stays in front of the ball.
        for p in points { #expect(p.position.length > 0.98) }
    }

    @Test func aLineOverTheEdgeAndBackHasNoSpike() {
        let s = session()
        let out = screen(s, Vec3(0.3, 0, 0.95)), far = phone.center + Vec2(175, 0), back = screen(s, Vec3(0.3, 0.4, 0.85))
        draw(s, line(out, far) + line(far, back))
        let points = lines(s)[0].points
        #expect(abs(points.last!.position.length - 1) < 0.05)
        for (a, b) in zip(points, points.dropFirst()) {
            let way = b.position - a.position, across = Vec3(way.x, way.y, 0).length
            #expect(abs(way.z) < max(across, 0.02) * 3, "\(a.position) \(b.position)")
        }
    }

    @Test func aLineOnAFlatTopStaysOnItUpToTheEdge() {
        let s = session(.block)
        s.camera = OrbitCamera(distance: 7, yaw: 0, pitch: 0.35)
        let box = s.sceneBounds, top = box.max.y
        let from = screen(s, Vec3(0.1, top, box.max.z * 0.7)), to = screen(s, Vec3(0.1, top, box.min.z * 0.85))
        draw(s, line(from, to + Vec2(0, -30)))
        let flat = lines(s)[0].points.filter { abs($0.position.y - top) < 0.03 }
        #expect(flat.first!.position.z > 0.5 && flat.last!.position.z < -0.6, "\(flat.last!.position)")
    }

    @Test func aLineOnTheFloorStaysFlatToItsFarEnd() {
        let s = SculptSession(document: ArtDocument(scene: Scene(floor: 0)), camera: OrbitCamera(distance: 12, yaw: 0, pitch: 0.42))
        s.viewport = phone
        s.mirror = false
        s.mode = .draw
        draw(s, line(Vec2(200, 600), Vec2(200, 120)))
        let near = lines(s)[0].points.filter { $0.position.z > -10 }
        #expect(!near.isEmpty && near.allSatisfy { $0.position.y < 0.05 })
    }

    @Test func aLineOverTheEdgeDoesNotDiveToTheFloorFarBehind() {
        let s = SculptSession(
            document: ArtDocument(scene: Scene(objects: [], floor: 0)), camera: OrbitCamera(distance: 9, yaw: 0, pitch: 0.35))
        s.viewport = phone
        s.mirror = false
        s.add(.ball, mesh: SculptMesh(StartingShape.ball.makeMesh(detail: 24)))
        s.mode = .draw
        let middle = s.activeObject!.transform.position
        let from = screen(s, middle + Vec3(0, 0.3, 0.9)), up = screen(s, middle + Vec3(0, 1.6, 0))
        draw(s, line(from, Vec2(from.x + 10, up.y)))
        let points = lines(s)[0].points
        for p in points { #expect((p.position - middle).length < 2, "\(p.position)") }
    }

    @Test func inEmptySpaceALineFacesTheViewer() {
        let s = session(nil)
        draw(s, line(Vec2(60, 250), Vec2(300, 420)))
        #expect(lines(s).count == 1 && lines(s)[0].points.allSatisfy { abs($0.position.z) < 1e-4 })
        #expect(s.document.meshes.count == 1)
    }

    @Test func restingAtTheEndPullsItStraight() {
        let s = session(nil)
        let wobbly = (0...40).map { Vec2(60 + Float($0) * 6, 300 + 14 * sin(Float($0) * 0.5)) }
        draw(s, wobbly, hold: 0.7)
        #expect(lines(s)[0].points.count == 2)
        #expect(s.snapCount == 1)
    }

    @Test func comingBackToTheStartClosesTheLine() {
        let s = session(nil)
        draw(s, (0...60).map { i in
            let a = Float(i) / 60 * 2 * .pi
            return Vec2(200 + 80 * cos(a), 400 + 80 * sin(a))
        })
        #expect(lines(s)[0].isClosed)
        let report = s.mesh!.makeMesh().edgeReport
        #expect(report.borders == 0 && report.flipped == 0)
    }

    @Test func aTapLeavesADotOnBothSides() {
        let s = session()
        s.mirror = true
        s.penColor = PointColor(20, 20, 20, 255)
        let eye = screen(s, Vec3(0.3, 0.3, 0.9))
        s.touchBegan(.init(id: 1, point: eye, time: 1))
        s.touchEnded(.init(id: 1, point: eye, time: 1.05))
        #expect(lines(s).count == 1 && lines(s)[0].isMirrored)
        #expect(s.mesh!.makeMesh().pieceCount == 2)
        #expect(s.mesh!.colors.allSatisfy { $0.x == 20 })
    }

    @Test func erasingCutsALineAndUndoesAsOneStep() {
        let s = session(nil)
        draw(s, line(Vec2(60, 400), Vec2(340, 400)))
        let before = s.document.scene, mesh = s.mesh!
        s.pen = .erase
        draw(s, line(Vec2(200, 340), Vec2(200, 460)))
        #expect(lines(s).count == 2)
        s.undo()
        #expect(s.document.scene == before && s.mesh === mesh)
        s.redo()
        #expect(lines(s).count == 2)
        draw(s, line(Vec2(40, 400), Vec2(360, 400)))
        #expect(s.document.scene.objects.isEmpty && s.document.meshes.isEmpty)
        s.undo()
        #expect(lines(s).count == 2)
    }

    @Test func aTapErasesToo() {
        let s = session(nil)
        draw(s, line(Vec2(60, 400), Vec2(340, 400)))
        s.pen = .erase
        draw(s, [Vec2(200, 401)])
        #expect(lines(s).count == 2)
    }

    @Test func aLongScribbleStaysQuickAndWhole() {
        let s = session(nil)
        s.touchBegan(.init(id: 1, point: Vec2(40, 200), time: 0))
        var time = 0.0
        func scribble(_ rows: Range<Int>) {
            for row in rows {
                for i in 0...60 {
                    time += 0.008
                    let x = Float(row % 2 == 0 ? i : 60 - i)
                    s.touchMoved(.init(id: 1, point: Vec2(40 + x * 5, 200 + Float(row) * 10), time: time))
                    if i % 10 == 0 { s.tick(time: time) }
                }
            }
        }
        scribble(0..<30)
        let shown = s.lineMesh!, box = shown.makeMesh().bounds
        // Most of it is straight, so few of the thousands of places are needed.
        #expect(shown.triangleCount < 20_000, "\(shown.triangleCount)")
        s.touchEnded(.init(id: 1, point: Vec2(40, 490), time: time))
        s.tick(time: time + 1)
        let kept = s.mesh!.makeMesh().bounds
        #expect((kept.center - box.center).length < 0.02 && abs(kept.radius - box.radius) < 0.02)
    }

    @Test func onlyASketchInSightTurnsToClay() {
        let s = session()
        draw(s, line(Vec2(60, 300), Vec2(340, 300)))
        #expect(s.hasSketch)
        var scene = s.document.scene
        scene[s.activeID]!.isLocked = true
        s.document.perform(.scene(scene))
        #expect(!s.hasSketch && s.planClay() == nil)
    }

    @Test func aSketchMadeIntoOneOfAPairKeepsItsLinesWhereTheyAre() throws {
        let s = session(nil)
        draw(s, line(Vec2(230, 300), Vec2(340, 420)))
        var scene = s.document.scene
        scene[s.activeID]!.mirrors = true
        scene[s.activeID]!.transform.position.x = 0.5
        s.document.perform(.scene(scene))
        let twin = s.document.scene.places(of: s.activeID)[1]
        let before = s.mesh!.makeMesh().transformed(by: twin).bounds
        s.mode = .shapes
        s.isOnTwin = true
        s.mirror = false
        let object = try #require(s.activeObject)
        guard case .drawing(let drawing) = object.content else { return #expect(Bool(false)) }
        for mesh in [s.mesh!.makeMesh(), drawing.makeMesh()] {
            let after = mesh.transformed(by: object.transform.matrix).bounds
            #expect((after.center - before.center).length < 1e-4)
        }
    }

    @Test func anOutlineFillsIntoASolidWhereItWasDrawn() throws {
        let s = session()
        s.pen = .puff
        s.penColor = PointColor(200, 50, 40, 255)
        let c = screen(s, Vec3(0.5, 0.9, 0.3))
        draw(s, (0...40).map { i in
            let a = Float(i) / 40 * 2 * .pi
            return c + Vec2(50 * cos(a), 34 * sin(a))
        })
        let plan = try #require(s.takePuff()), built = try #require(plan.build())
        #expect(s.takePuff() == nil)
        s.finishPuff(plan, with: built)
        let box = s.bounds { $0 == s.activeID }, at = screen(s, box.center)
        #expect((at - c).length < 4, "\(at) \(c)")
        #expect(built.mesh.makeMesh().volume > 0 && built.mesh.colors.allSatisfy { $0.x == 200 })
        s.undo()
        #expect(s.document.scene.objects.count == 1)
    }

    @Test func aMirroredOutlineAcrossTheMiddleComesOutAlike() throws {
        let s = session(nil)
        s.mirror = true
        s.pen = .puff
        // Lopsided on purpose.
        draw(s, (0...40).map { i in
            let a = Float(i) / 40 * 2 * .pi
            return phone.center + Vec2(12 + 90 * cos(a), 60 * sin(a) + 20 * cos(a))
        })
        let plan = try #require(s.takePuff()), built = try #require(plan.build())
        s.finishPuff(plan, with: built)
        let b = s.bounds { $0 == s.activeID }
        #expect(abs(b.min.x + b.max.x) < 0.01 && !s.document.scene.isPair(s.activeID))
        #expect(built.mesh.makeMesh().edgeReport.borders == 0)
    }

    @Test func aSheetKeepsLinesFlat() {
        let s = session()
        s.camera.yaw = 0.4
        s.camera.pitch = 0.2
        s.showSheet(true)
        s.tick(time: 0)
        s.tick(time: 10)
        #expect(s.camera.yaw == 0 && s.camera.pitch == 0)
        draw(s, line(phone.center + Vec2(-100, -50), phone.center + Vec2(100, 60)))
        let depth = s.sheet!.center.z
        #expect(lines(s)[0].points.allSatisfy { abs($0.position.z - depth) < 1e-4 })
        // Turning doesn't move the sheet.
        s.turn(by: Vec2(60, 0))
        draw(s, line(phone.center + Vec2(-50, -50), phone.center + Vec2(50, 60)))
        #expect(lines(s)[1].points.allSatisfy { abs($0.position.z - depth) < 1e-3 })
        s.showSheet(false)
        #expect(s.sheet == nil)
    }

    @Test func linesAreSavedAsLinesAndComeBack() async throws {
        let s = session()
        draw(s, line(screen(s, Vec3(-0.5, 0.3, 0.8)), screen(s, Vec3(0.5, 0.3, 0.8))))
        let folder = temporaryFolder()
        #expect(try await ArtStore(folder: folder).save(ArtStore.snapshot(of: s.document, camera: s.camera)) == 1)
        let loaded = try #require(try await ArtStore(folder: folder).load())
        #expect(loaded.scene == s.document.scene && loaded.meshes.count == 2)
        #expect(loaded.meshes[s.activeID]?.pointCount == s.mesh?.pointCount)
    }

    @Test func aSketchBecomesClayToSculpt() throws {
        let s = session(nil)
        s.penRadius = 14
        draw(s, line(Vec2(80, 300), Vec2(300, 500)))
        draw(s, line(Vec2(300, 300), Vec2(80, 500)))
        let plan = try #require(s.planClay()), clay = try #require(plan.build())
        #expect(s.finishJoin(plan, with: clay))
        #expect(s.activeObject?.content == .mesh && !s.hasSketch)
        let mesh = clay.makeMesh()
        #expect(mesh.pieceCount == 1 && mesh.edgeReport.borders == 0)
        s.undo()
        #expect(s.hasSketch)
    }

    @Test func aMovedSketchTakesNewLinesWhereTheyAreDrawn() {
        let s = session(nil)
        draw(s, line(Vec2(80, 300), Vec2(300, 300)))
        var scene = s.document.scene
        scene[s.activeID]!.transform = Transform(
            position: Vec3(0.2, 0.5, 0), rotation: Quat(angle: 0.6, axis: Vec3(0, 1, 0)), scale: Vec3(repeating: 1.5))
        s.document.perform(.scene(scene))
        s.drawDepth = .zero
        let a = Vec2(100, 420), b = Vec2(280, 460)
        draw(s, line(a, b))
        #expect(s.document.scene.objects.count == 1)
        let m = s.document.scene.worldMatrix(of: s.activeID), points = lines(s)[1].points
        #expect((screen(s, m.transformPoint(points.first!.position)) - a).length < 1)
        #expect((screen(s, m.transformPoint(points.last!.position)) - b).length < 1)
    }

    @Test func aSecondFingerTakesBackALineJustBegun() {
        let s = session(nil)
        s.touchBegan(.init(id: 1, point: Vec2(200, 400), time: 1))
        s.touchMoved(.init(id: 1, point: Vec2(208, 400), time: 1.02))
        s.tick(time: 1.02)
        s.touchBegan(.init(id: 2, point: Vec2(100, 400), time: 1.03))
        #expect(s.line == nil && s.lineMesh == nil && !s.document.canUndo)
    }
}
