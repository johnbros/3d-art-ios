import Foundation
import Testing

@testable import ArtCore

/// The iPhone 18 Pro's screen in points, with room for the controls.
let phone = Viewport(size: Vec2(402, 874), topInset: 120, bottomInset: 190)

@Suite struct CameraTests {
    let camera = OrbitCamera(target: Vec3(0.2, -0.1, 0.3), distance: 4, yaw: 0.7, pitch: -0.3)

    private func screen(_ p: Vec3, _ m: Mat4, size: Vec2) -> (Vec2, depth: Float) {
        let c = m * Vec4(p.x, p.y, p.z, 1)
        return (Vec2((c.x / c.w + 1) / 2 * size.x, (1 - c.y / c.w) / 2 * size.y), c.z / c.w)
    }

    @Test func theMatrixTheRayAndTheProjectionAgree() {
        var dice = Dice(state: 3)
        for _ in 0..<50 {
            let p = dice.direction()
            let point = camera.project(p, phone)!
            let (drawn, depth) = screen(p, camera.projectionMatrix(phone) * camera.viewMatrix, size: phone.size)
            #expect((point - drawn).length < 0.01)
            #expect(depth > 0 && depth < 1)
            let ray = camera.ray(through: point, phone)
            #expect((p - ray.origin).cross(ray.direction).length < 1e-4)
        }
    }

    @Test func theTargetSitsBetweenTheControls() {
        #expect((camera.project(camera.target, phone)! - phone.center).length < 0.01)
        #expect(phone.center.y == 120 + (874 - 310) / 2)
    }

    @Test func zoomKeepsThePlaceUnderTheFingers() {
        var c = camera
        let point = Vec2(300, 200)
        let p = c.unproject(point, facingPlaneThrough: c.target, phone)
        c.zoom(by: 3, around: point, phone)
        #expect(abs(c.distance - 4 / 3) < 1e-4)
        #expect((c.project(p, phone)! - point).length < 0.05)
    }

    @Test func panFollowsTheFingers() {
        var c = camera
        let p = c.target
        c.pan(by: Vec2(40, -25), phone)
        #expect((c.project(p, phone)! - phone.center - Vec2(40, -25)).length < 0.05)
    }

    @Test func framingFitsTheWholeThing() {
        let box = Bounds(min: Vec3(-1, -1, -1), max: Vec3(1, 1, 1))
        let c = camera.framing(box, phone)
        var dice = Dice(state: 5)
        var widest: Float = 0
        for _ in 0..<200 {
            let p = c.project(dice.direction(), phone)!
            #expect(p.x > 0 && p.x < 402 && p.y > 120 && p.y < 684)
            widest = max(widest, abs(p.x - 201))
        }
        #expect(widest > 140)
    }

    @Test func tiltStopsBeforeTurningOnlySpinsThePicture() {
        var c = camera
        c.orbit(by: Vec2(0, 10_000))
        #expect(c.pitch < 1.2 && c.pitch > 1)
        c.orbit(by: Vec2(0, -20_000))
        #expect(c.pitch > -1.2 && c.pitch < -1)
        // From straight above, turning tips it back, a little at a time.
        c.pitch = .pi / 2
        c.orbit(by: Vec2(10, 0))
        #expect(c.pitch < .pi / 2 && c.pitch > 1.4)
        for _ in 0..<10 { c.orbit(by: Vec2(10, 0)) }
        #expect(c.pitch < 1.2 && c.pitch > 1)
    }

    @Test func aFlatViewShowsWhatIsInLineInLine() {
        var c = OrbitCamera(target: Vec3(0.5, 1, 0), distance: 9, yaw: 0, pitch: 0)
        func gap() -> Float { (c.project(Vec3(3, 2, 3), phone)! - c.project(Vec3(3, 2, -3), phone)!).length }
        #expect(gap() > 20)
        let wide = c.project(Vec3(3, 1, 0), phone)!
        c.lens = OrbitCamera.flatLens
        #expect(gap() < 3)
        // What is as far away as the middle stays where it was.
        #expect((c.project(Vec3(3, 1, 0), phone)! - wide).length < 0.01)
        let p = Vec3(1.2, 2.3, -2), at = c.project(p, phone)!
        #expect((c.unproject(at, facingPlaneThrough: p, phone) - p).length < 0.01)
    }

    @Test func aViewSavedBeforeThereWereFlatOnesStillOpens() throws {
        let old = #"{"target":[0,1,0],"distance":4,"yaw":0.5,"pitch":0.2}"#
        let c = try JSONDecoder().decode(OrbitCamera.self, from: Data(old.utf8))
        #expect(c.lens == 1 && c.distance == 4)
        var flat = c
        flat.lens = OrbitCamera.flatLens
        #expect(try JSONDecoder().decode(OrbitCamera.self, from: JSONEncoder().encode(flat)) == flat)
    }

    @Test func theBubbleShowsTheBrushInItsMiddle() {
        let p = Vec3(0.3, 0.2, 0.9)
        let point = camera.project(p, phone)!
        let m = camera.bubbleProjection(phone, around: point, diameter: 130, magnification: 1.6) * camera.viewMatrix
        let (middle, _) = screen(p, m, size: Vec2(130, 130))
        #expect((middle - Vec2(65, 65)).length < 0.05)
        // Ten points away on the picture is sixteen in the bubble.
        let q = camera.unproject(point + Vec2(10, 0), facingPlaneThrough: p, phone)
        #expect(abs(screen(q, m, size: Vec2(130, 130)).0.x - 81) < 0.1)
    }

    @Test func theBubbleStaysOnScreenAndOffTheFinger() {
        for x in stride(from: Float(0), through: 402, by: 20) {
            for y in stride(from: Float(120), through: 874, by: 20) {
                let c = BubbleLayout.center(finger: Vec2(x, y), diameter: 130, in: phone)
                #expect(c.x >= 65 && c.x <= 337 && c.y >= 65 && c.y <= 874)
                #expect((c - Vec2(x, y)).length > 65 + 20)
            }
        }
    }

    @Test func nothingOnScreenIsSkippedWhenDrawing() {
        let mesh = SculptMesh(StartingShape.ball.makeMesh(detail: 40))
        #expect(mesh.visibleRuns(camera.projectionMatrix(phone) * camera.viewMatrix) == [0..<mesh.triangleCount])
        var close = camera.focusing(on: Vec3(0, 0, 1))
        close.distance = 0.3
        let m = close.projectionMatrix(phone) * close.viewMatrix
        let runs = mesh.visibleRuns(m)
        #expect(runs.reduce(0) { $0 + $1.count } < mesh.triangleCount / 2)
        for t in 0..<mesh.triangleCount where !runs.contains(where: { $0.contains(t) }) {
            for i in 0..<3 {
                let p = mesh.positions[Int(mesh.triangleIndices[t * 3 + i])]
                let c = m * Vec4(p.x, p.y, p.z, 1)
                #expect(!(c.w > 0 && abs(c.x) < c.w && abs(c.y) < c.w))
            }
        }
    }

    @Test func blendingTurnsTheShortWay() {
        var a = camera, b = camera
        a.yaw = 3
        b.yaw = -3
        #expect(abs(OrbitCamera.blend(a, b, 0.5).yaw - .pi) < 0.01)
        #expect(OrbitCamera.blend(a, b, 1).distance == b.distance)
    }
}

@Suite struct StrokePathTests {
    @Test func pressesAreEvenlySpaced() {
        var path = StrokePath(start: .zero, spacing: 4)
        var presses: [Vec2] = [.zero]
        for i in 1...40 { presses += path.move(to: Vec2(Float(i * i) * 0.1, 0)) }
        presses += path.finish()
        for (a, b) in zip(presses, presses.dropFirst()) { #expect(abs((b - a).length - 4) < 1e-3) }
        #expect(abs(presses.last!.x - 160) <= 4)
    }

    @Test func aShakyLineIsCalmed() {
        var path = StrokePath(start: .zero, spacing: 1, steadiness: 0.7)
        var most: Float = 0
        for i in 1...200 {
            for p in path.move(to: Vec2(Float(i), i % 2 == 0 ? 3 : -3)) { most = max(most, abs(p.y)) }
        }
        #expect(most < 1.5)
    }
}

@Suite struct TouchTests {
    /// Touches starting left of 200 are on the model.
    private func begin(_ t: inout TouchInterpreter, _ id: Int, _ x: Float, _ y: Float, _ time: Double) -> [TouchAction] {
        t.began(.init(id: id, point: Vec2(x, y), time: time)) { $0.x < 200 }
    }
    private func move(_ t: inout TouchInterpreter, _ id: Int, _ x: Float, _ y: Float, _ time: Double) -> [TouchAction] {
        t.moved(.init(id: id, point: Vec2(x, y), time: time))
    }
    private func end(_ t: inout TouchInterpreter, _ id: Int, _ x: Float, _ y: Float, _ time: Double) -> [TouchAction] {
        t.ended(.init(id: id, point: Vec2(x, y), time: time))
    }

    @Test func draggingOnTheModelIsAStrokeFromTheFirstTouch() {
        var t = TouchInterpreter()
        #expect(begin(&t, 1, 100, 100, 0) == [])
        #expect(move(&t, 1, 103, 100, 0.01) == [])
        #expect(move(&t, 1, 110, 100, 0.02) == [
            .strokeBegan(Vec2(100, 100)), .strokeMoved(Vec2(103, 100)), .strokeMoved(Vec2(110, 100)),
        ])
        #expect(move(&t, 1, 120, 100, 0.03) == [.strokeMoved(Vec2(120, 100))])
        #expect(end(&t, 1, 120, 100, 0.04) == [.strokeEnded])
        #expect(t.isIdle)
    }

    @Test func holdingStillStartsAStroke() {
        var t = TouchInterpreter()
        _ = begin(&t, 1, 100, 100, 0)
        #expect(t.tick(time: 0.05) == [])
        #expect(t.tick(time: 0.2) == [.strokeBegan(Vec2(100, 100))])
        #expect(t.tick(time: 0.3) == [])
    }

    @Test func draggingBesideTheModelTurnsIt() {
        var t = TouchInterpreter()
        _ = begin(&t, 1, 300, 100, 0)
        #expect(move(&t, 1, 320, 110, 0.02) == [.orbit(Vec2(20, 10))])
        #expect(move(&t, 1, 325, 110, 0.03) == [.orbit(Vec2(5, 0))])
        #expect(end(&t, 1, 325, 110, 0.04) == [])
    }

    @Test func twoFingersMoveTheViewAndNeverSculpt() {
        var t = TouchInterpreter()
        #expect(begin(&t, 1, 100, 100, 0) == [])
        #expect(begin(&t, 2, 180, 100, 0.03) == [])
        #expect(t.tick(time: 1) == [])
        #expect(move(&t, 2, 200, 100, 1.1) == [])
        let action = move(&t, 2, 300, 100, 1.2)
        #expect(action == [.panZoom(drag: Vec2(50, 0), scale: 2, center: Vec2(200, 100))])
        // Lifting one finger must not turn the other into a stroke.
        #expect(end(&t, 2, 300, 100, 1.3) == [])
        #expect(move(&t, 1, 150, 150, 1.4) == [])
        #expect(end(&t, 1, 150, 150, 1.5) == [])
    }

    @Test func aBarelyStartedStrokeGivesWay() {
        var t = TouchInterpreter()
        _ = begin(&t, 1, 100, 100, 0)
        _ = move(&t, 1, 107, 100, 0.02)
        #expect(begin(&t, 2, 180, 100, 0.04) == [.strokeCancelled])
    }

    @Test func aRestingThumbDoesNotEndALongStroke() {
        var t = TouchInterpreter()
        _ = begin(&t, 1, 100, 100, 0)
        _ = move(&t, 1, 150, 100, 0.02)
        #expect(begin(&t, 2, 180, 500, 0.04) == [])
        #expect(move(&t, 2, 190, 500, 0.05) == [])
        #expect(end(&t, 2, 190, 500, 0.06) == [])
        #expect(move(&t, 1, 160, 100, 0.07) == [.strokeMoved(Vec2(160, 100))])
        #expect(end(&t, 1, 160, 100, 0.08) == [.strokeEnded])
    }

    @Test func tapsWithTwoAndThreeFingers() {
        var t = TouchInterpreter()
        _ = begin(&t, 1, 100, 100, 0)
        _ = begin(&t, 2, 150, 100, 0.02)
        #expect(end(&t, 1, 100, 100, 0.1) == [])
        #expect(end(&t, 2, 151, 100, 0.12) == [.undo])
        _ = begin(&t, 1, 100, 100, 1)
        _ = begin(&t, 2, 150, 100, 1.02)
        _ = begin(&t, 3, 190, 100, 1.03)
        _ = end(&t, 1, 100, 100, 1.1)
        _ = end(&t, 3, 190, 100, 1.1)
        #expect(end(&t, 2, 150, 100, 1.12) == [.redo])
        // Holding two fingers down is not a tap.
        _ = begin(&t, 1, 100, 100, 2)
        _ = begin(&t, 2, 150, 100, 2)
        _ = end(&t, 1, 100, 100, 3)
        #expect(end(&t, 2, 150, 100, 3) == [])
    }

    @Test func doubleTapOnAndOffTheModel() {
        for x in [Float(100), 300] {
            var t = TouchInterpreter()
            _ = begin(&t, 1, x, 100, 0)
            #expect(end(&t, 1, x, 100, 0.08) == [.tap(Vec2(x, 100))])
            _ = begin(&t, 1, x + 4, 100, 0.2)
            #expect(end(&t, 1, x + 4, 100, 0.28) == [.doubleTap(Vec2(x + 4, 100))])
        }
    }

    @Test func losingTheTouchesCancels() {
        var t = TouchInterpreter()
        _ = begin(&t, 1, 100, 100, 0)
        _ = move(&t, 1, 150, 100, 0.02)
        #expect(t.cancelled() == [.strokeCancelled])
        #expect(t.isIdle)
        // A long one was meant, and a phone call in the middle of it keeps it.
        _ = begin(&t, 1, 100, 100, 1)
        for i in 1...8 { _ = move(&t, 1, 100 + Float(i) * 10, 100, 1 + Double(i) * 0.02) }
        #expect(t.cancelled() == [.strokeEnded] && t.isIdle)
    }

    @Test func aDragThatIsOverBeforeItWasSeenIsStillADrag() {
        var t = TouchInterpreter()
        _ = begin(&t, 1, 100, 100, 0)
        #expect(end(&t, 1, 160, 100, 0.1) == [.strokeBegan(Vec2(100, 100)), .strokeMoved(Vec2(160, 100)), .strokeEnded])
        _ = begin(&t, 1, 100, 100, 1)
        _ = move(&t, 1, 120, 100, 1.02)
        #expect(end(&t, 1, 140, 100, 1.1) == [.strokeMoved(Vec2(140, 100)), .strokeEnded])
        // The same beside the model, where a flick turns the view.
        _ = t.began(.init(id: 1, point: Vec2(100, 100), time: 2)) { _ in false }
        #expect(end(&t, 1, 210, 100, 2.1) == [.orbit(Vec2(110, 0))])
    }
}

@Suite struct SessionTests {
    private func session(_ shape: StartingShape = .ball) -> SculptSession {
        let s = SculptSession(document: ArtDocument(shape: shape, detail: 32))
        s.viewport = phone
        return s
    }

    private func drag(_ s: SculptSession, from a: Vec2, to b: Vec2, at time: Double, lift: Bool = true) {
        s.touchBegan(.init(id: 1, point: a, time: time))
        for i in 1...10 {
            s.touchMoved(.init(id: 1, point: a + (b - a) * (Float(i) / 10), time: time + Double(i) * 0.01))
            s.tick(time: time + Double(i) * 0.01)
        }
        if lift {
            s.touchEnded(.init(id: 1, point: b, time: time + 0.11))
            s.finishStroke()
        }
    }

    @Test func aFingerOnTheBallSculptsAndUndoTakesItBack() {
        let s = session()
        let before = s.mesh!.makeMesh()
        drag(s, from: phone.center + Vec2(-40, 0), to: phone.center + Vec2(50, 20), at: 0)
        #expect(s.mesh!.makeMesh() != before)
        #expect(s.canUndo && s.cursor == nil)
        s.undo()
        #expect(s.mesh!.makeMesh() == before)
        s.redo()
        #expect(s.mesh!.makeMesh() != before)
    }

    @Test func practiceIsNoticedOnlyOnceItWorks() {
        let s = session()
        s.touchBegan(.init(id: 1, point: phone.center, time: 0))
        s.touchEnded(.init(id: 1, point: phone.center, time: 0.05))
        #expect(s.practiced.isEmpty)
        drag(s, from: phone.center, to: phone.center + Vec2(50, 0), at: 1)
        #expect(s.practiced == [.sculpt])
        drag(s, from: Vec2(20, 640), to: Vec2(120, 640), at: 2)
        #expect(s.practiced == [.sculpt, .turn])
        s.touchBegan(.init(id: 1, point: Vec2(100, 300), time: 3))
        s.touchBegan(.init(id: 2, point: Vec2(200, 300), time: 3.01))
        for i in 1...5 { s.touchMoved(.init(id: 2, point: Vec2(200 + Float(i) * 10, 300), time: 3 + Double(i) * 0.02)) }
        #expect(s.practiced == [.sculpt, .turn, .moveView])
        s.forgetPractice()
        #expect(s.practiced.isEmpty)
    }

    @Test func twoFingerTapUndoesWithoutLeavingAMark() {
        let s = session()
        let before = s.mesh!.makeMesh()
        drag(s, from: phone.center, to: phone.center + Vec2(50, 0), at: 0)
        s.touchBegan(.init(id: 1, point: phone.center, time: 1))
        s.touchBegan(.init(id: 2, point: phone.center + Vec2(60, 0), time: 1.02))
        s.tick(time: 1.05)
        s.touchEnded(.init(id: 1, point: phone.center, time: 1.1))
        s.touchEnded(.init(id: 2, point: phone.center + Vec2(60, 0), time: 1.1))
        #expect(s.mesh!.makeMesh() == before)
        #expect(!s.canUndo)
    }

    @Test func aFingerBesideTheBallTurnsIt() {
        let s = session()
        let yaw = s.camera.yaw
        drag(s, from: Vec2(20, 640), to: Vec2(120, 640), at: 0)
        #expect(s.camera.yaw != yaw && !s.canUndo)
    }

    @Test func theCursorFollowsTheSurface() {
        let s = session()
        drag(s, from: phone.center, to: phone.center + Vec2(20, 0), at: 0, lift: false)
        let spot = s.cursor!.surface!
        #expect(abs(spot.position.length - 1) < 0.1)
        #expect(spot.normal.dot(s.camera.back) > 0.8)
        #expect((s.cursor!.mirrored!.position - spot.position.mirroredX).length < 1e-5)
        #expect((s.cursor!.mirrored!.normal - spot.normal.mirroredX).length < 1e-5)
        let edge = s.camera.project(spot.position + s.camera.right * spot.radius, phone)!
        #expect(abs((edge - s.camera.project(spot.position, phone)!).length - s.brush.screenRadius) < 1)
    }

    @Test func aRaisedBrushWorksAboveTheFinger() {
        let s = session()
        s.raise = 70
        drag(s, from: phone.center + Vec2(0, 70), to: phone.center + Vec2(10, 70), at: 0, lift: false)
        #expect((s.cursor!.point - phone.center).length < 12)
        #expect(s.cursor!.surface!.normal.dot(s.camera.back) > 0.98)
    }

    @Test func grabFollowsTheFinger() {
        let s = session()
        s.kind = .grab
        s.mirror = false
        // From the edge of the ball outward, so the pull shows in outline.
        let radius = 1 / s.camera.worldPerPoint(at: .zero, phone)
        let start = phone.center + Vec2(radius * 0.9, 0)
        #expect(s.mesh!.bounds.size.x < 2.01)
        drag(s, from: start, to: start + Vec2(40, 0), at: 0)
        let pulled = s.mesh!.positions.map { s.camera.project($0, phone)!.x }.max()!
        #expect(pulled > phone.center.x + radius + 25)
    }

    @Test func theViewCanTurnDuringAStroke() {
        let s = session()
        let before = s.mesh!.makeMesh()
        s.touchBegan(.init(id: 1, point: phone.center, time: 0))
        s.tick(time: 0.2)
        for i in 1...20 {
            s.turn(by: Vec2(10, 0))
            s.touchMoved(.init(id: 1, point: phone.center + Vec2(Float(i % 2), Float(i) * 2), time: 0.2 + Double(i) * 0.01))
            s.tick(time: 0.2 + Double(i) * 0.01)
        }
        s.touchEnded(.init(id: 1, point: phone.center, time: 0.5))
        s.finishStroke()
        let moved = zip(before.positions, s.mesh!.makeMesh().positions).filter { $0 != $1 }.count
        #expect(moved > 100)
        s.undo()
        #expect(s.mesh!.makeMesh() == before)
    }

    @Test func workLeftOverFromAFastStrokeIsFinishedLater() {
        let s = session()
        s.touchBegan(.init(id: 1, point: phone.center + Vec2(-100, 0), time: 0))
        s.touchMoved(.init(id: 1, point: phone.center + Vec2(100, 0), time: 0.01))
        s.touchEnded(.init(id: 1, point: phone.center + Vec2(100, 0), time: 0.02))
        var frames = 0
        while s.tick(time: 0.02, strokeBudget: 0) { frames += 1 }
        #expect(frames > 10)
        #expect(!s.isStroking && s.document.canUndo)
    }

    @Test func doubleTapMovesInAndOutAgain() {
        let s = session()
        let far = s.camera.distance
        func doubleTap(_ p: Vec2, _ time: Double) {
            for t in [time, time + 0.15] {
                s.touchBegan(.init(id: 1, point: p, time: t))
                s.touchEnded(.init(id: 1, point: p, time: t + 0.05))
            }
            s.tick(time: time + 0.2)
            while s.tick(time: time + 1) {}
        }
        doubleTap(phone.center, 0)
        #expect(s.camera.distance < far * 0.5)
        #expect(abs(s.camera.target.length - 1) < 0.02)
        #expect(!s.canUndo)
        s.frameAll(animated: false)
        #expect(abs(s.camera.distance - far) < 1e-3)
    }

    @Test func pinchingNeverGoesThroughTheSurface() {
        let s = session(), far = s.camera
        func pinch(_ scale: Float, _ start: Double) {
            let wide: Float = 60
            s.touchBegan(.init(id: 1, point: phone.center - Vec2(wide, 0), time: start))
            s.touchBegan(.init(id: 2, point: phone.center + Vec2(wide, 0), time: start))
            for i in 1...10 {
                let w = wide * (1 + (scale - 1) * Float(i) / 10), t = start + 0.02 * Double(i)
                s.touchMoved(.init(id: 1, point: phone.center - Vec2(w, 0), time: t))
                s.touchMoved(.init(id: 2, point: phone.center + Vec2(w, 0), time: t))
                s.tick(time: t)
            }
            s.touchEnded(.init(id: 1, point: phone.center, time: start + 0.3))
            s.touchEnded(.init(id: 2, point: phone.center, time: start + 0.3))
            s.tick(time: start + 0.3)
        }
        for i in 0..<5 { pinch(2.5, Double(i)) }
        let hit = s.sceneHit(phone.center)
        #expect(hit != nil && hit!.distance < 0.1)
        for i in 5..<11 { pinch(0.4, Double(i)) }
        #expect(s.camera.distance > far.distance)
        #expect(s.camera.target.length < 0.3)
    }

    @Test func detailIsAddedUnlessTheMeshMovedOn() {
        let s = session()
        let old = s.mesh!, revision = old.revision
        let fine = SculptMesh(old.makeMesh().subdivided())
        drag(s, from: phone.center, to: phone.center + Vec2(50, 0), at: 0)
        #expect(!s.replaceMesh(old, revision: revision, with: fine))
        #expect(s.replaceMesh(old, revision: old.revision, with: fine))
        #expect(s.mesh === fine)
        s.undo()
        #expect(s.mesh === old)
    }

    @Test func aMovedAndScaledObjectSculptsWhereTheFingerIs() {
        let document = ArtDocument(shape: .ball, detail: 32)
        var scene = document.scene
        scene.objects[0].transform = Transform(
            position: Vec3(3, 1, 0), rotation: Quat(angle: 1, axis: Vec3(0, 1, 1)), scale: Vec3(2, 2, 2))
        scene.objects[0].mirrors = false
        document.perform(.scene(scene))
        let s = SculptSession(document: document)
        s.viewport = phone
        drag(s, from: phone.center, to: phone.center + Vec2(6, 0), at: 0, lift: false)
        #expect(abs((s.cursor!.surface!.position - Vec3(3, 1, 0)).length - 2) < 0.15)
    }

    @Test func theViewTurnsAroundWhatWasMade() {
        let s = SculptSession(document: ArtDocument(scene: Scene(floor: 0)), camera: .overAPlace)
        s.viewport = phone
        s.mode = .shapes
        s.add(.ball, mesh: SculptMesh(StartingShape.ball.makeMesh(detail: 12)))
        // Far in front of the middle of the floor, and straight ahead.
        var scene = s.document.scene, c = s.camera
        scene[s.activeID]!.transform = Transform(position: c.position - c.back * 4, scale: Vec3(repeating: 0.4))
        s.document.perform(.scene(scene))
        func spot() -> Vec2 { s.camera.project(s.bounds { _ in true }.center, s.viewport)! }
        let was = spot()
        c = s.camera
        s.touchBegan(.init(id: 1, point: Vec2(40, 260), time: 0))
        for i in 1...30 { s.touchMoved(.init(id: 1, point: Vec2(40 + Float(i) * 8, 260), time: Double(i) * 0.02)) }
        s.touchEnded(.init(id: 1, point: Vec2(280, 260), time: 0.7))
        #expect(abs(s.camera.yaw - c.yaw) > 0.5)
        #expect((spot() - was).length < 20, "\(was) \(spot())")
        // Nor does it drift when that is off to one side and the view goes all the way round.
        for isFlat in [false, true] {
            if isFlat { s.look(yaw: 0, pitch: 0); for i in 0..<60 { s.tick(time: 1000 + Double(i) * 0.016) } }
            s.camera.target += s.camera.right * 2
            let start = spot(), distance = (s.camera.position - s.bounds { _ in true }.center).length / s.camera.lens
            for i in 0..<200 { s.turn(by: Vec2(12, 0)); s.tick(time: 2000 + Double(i) * 0.016) }
            for i in 0..<60 { s.tick(time: 3000 + Double(i) * 0.016) }
            #expect(abs((s.camera.position - s.bounds { _ in true }.center).length - distance) < 0.4 * distance, "\(distance) \(s.camera)")
            #expect((spot() - start).length < 60, "\(isFlat) \(start) \(spot())")
        }
    }
}
