import Foundation
import Testing

@testable import ArtCore

/// The grip that moves the last pull or line, under fingers that aren't precise.
@Suite struct NudgingTests {
    private func session(_ mode: SculptSession.Mode = .sculpt, pitch: Float = 0, floor: Bool = false) -> SculptSession {
        let ball = SceneObject(name: "Ball", mirrors: false, content: .mesh)
        var scene = Scene(objects: floor ? [] : [ball])
        if floor { scene.floor = 0 }
        let s = SculptSession(
            document: ArtDocument(scene: scene, meshes: floor ? [:] : [ball.id: SculptMesh(StartingShape.ball.makeMesh(detail: 24))]),
            camera: OrbitCamera(target: Vec3(0, floor ? 1 : 0, 0), distance: 7, yaw: 0.3, pitch: pitch))
        s.viewport = Viewport(size: phone.size, topInset: 180, bottomInset: 250)
        s.kind = .grab
        s.mode = mode
        s.mirror = false
        return s
    }

    private func drag(_ s: SculptSession, _ path: [Vec2], from time: Double = 1, lift: Bool = true) {
        var t = time
        s.touchBegan(.init(id: 1, point: path[0], time: t))
        for p in path.dropFirst() {
            t += 0.016
            s.touchMoved(.init(id: 1, point: p, time: t))
            s.tick(time: t)
        }
        guard lift else { return }
        s.touchEnded(.init(id: 1, point: path.last!, time: t))
        s.tick(time: t + 0.01)
    }

    private func line(_ a: Vec2, _ b: Vec2, shake: Float = 0) -> [Vec2] {
        (0...30).map { i in
            let t = Float(i) / 30
            return a + (b - a) * t + Vec2(sin(Float(i) * 2.1), cos(Float(i) * 2.9)) * (i == 0 || i == 30 ? 0 : shake)
        }
    }
    private func screen(_ s: SculptSession, _ p: Vec3) -> Vec2 { s.camera.project(p, s.viewport)! }
    private func lines(_ s: SculptSession) -> [Drawing.Line] {
        s.document.scene.objects.flatMap { object -> [Drawing.Line] in
            if case .drawing(let d) = object.content { d.lines } else { [] }
        }
    }

    // MARK: Pulls

    @Test(arguments: [Vec2(50, 0), Vec2(-50, 0), Vec2(0, -50), Vec2(40, 30)]) func thePullGoesWhereTheGripIsDragged(way: Vec2) {
        let s = session()
        let spot = screen(s, Vec3(0.3, 0.1, 0.94).normalized())
        drag(s, line(spot, spot + Vec2(40, 60)))
        let before = s.lastPulled!, grip = s.grip!
        #expect((grip.spot - screen(s, before)).length < 1 && (grip.at - grip.spot).length > 50)
        // From a little off the middle of it, with a shaky finger.
        let start = grip.at + Vec2(14, -12)
        drag(s, line(start, start + way, shake: 3), from: 3)
        let went = screen(s, s.lastPulled!) - screen(s, before)
        #expect((went - way * SculptSession.nudgeShare).length < 2, "\(went)")
        // All of it is one step.
        #expect(s.document.stepCount == 1)
        s.undo()
        #expect(!s.canUndo && s.mesh!.makeMesh().positions.allSatisfy { abs($0.length - 1) < 0.02 })
    }

    @Test func manyNudgesAreStillOneStepAndDoNotDrift() {
        let s = session()
        let spot = screen(s, Vec3(0.3, 0.1, 0.94).normalized())
        drag(s, line(spot, spot + Vec2(40, 60)))
        let before = s.lastPulled!, shape = s.mesh!.makeMesh().positions
        for i in 0..<5 {
            for way in [Vec2(30, 20), Vec2(-30, -20)] {
                let at = s.grip!.at
                drag(s, line(at, at + way), from: 3 + Double(i))
            }
        }
        #expect((s.lastPulled! - before).length < 0.01, "\(s.lastPulled! - before)")
        #expect(s.document.stepCount == 1)
        // Filling in where it is stretched may come out a point apart, so they aren't compared one by one.
        let after = s.mesh!.makeMesh().positions
        let off = stride(from: 0, to: shape.count, by: 5).map { i in after.map { ($0 - shape[i]).length }.min()! }.max()!
        #expect(off < 0.03 && abs(shape.count - after.count) < 20, "\(off) \(shape.count) \(after.count)")
    }

    @Test func aPullCanStartRightBesideTheGrip() {
        let s = session()
        let spot = screen(s, Vec3(0.2, 0.3, 0.9).normalized())
        drag(s, line(spot, spot + Vec2(30, 20)))
        // At the very end of the last pull, which the grip stands well clear of.
        let tip = s.grip!.spot
        drag(s, line(tip, tip + Vec2(40, -30)), from: 3)
        #expect(s.document.stepCount == 2)
        let beside = s.grip!.at + Vec2(0, 34)
        #expect(!s.isOnGrip(beside))
    }

    @Test func aSecondFingerPutsItBack() {
        let s = session()
        let spot = screen(s, Vec3(0.3, 0.1, 0.94).normalized())
        drag(s, line(spot, spot + Vec2(40, 60)))
        let before = s.lastPulled!, at = s.grip!.at
        drag(s, [at, at + Vec2(6, 0), at + Vec2(10, 0)], from: 3, lift: false)
        #expect(s.nudge != nil)
        s.touchBegan(.init(id: 2, point: at + Vec2(-120, 0), time: 3.2))
        s.tick(time: 3.3)
        #expect(s.nudge == nil && s.live == nil && (s.lastPulled! - before).length < 1e-3 && s.document.stepCount == 1)
    }

    @Test func aTapOnTheGripOnlyAsks() {
        let s = session()
        let spot = screen(s, Vec3(0.3, 0.1, 0.94).normalized())
        drag(s, line(spot, spot + Vec2(40, 60)))
        let before = s.lastPulled!, at = s.grip!.at
        s.touchBegan(.init(id: 1, point: at, time: 3))
        s.touchEnded(.init(id: 1, point: at, time: 3.05))
        #expect(s.gripTaps == 1 && s.lastPulled == before && s.document.stepCount == 1)
        // Resting on it changes nothing either.
        s.touchBegan(.init(id: 1, point: at, time: 4))
        s.tick(time: 4.5)
        s.touchEnded(.init(id: 1, point: at, time: 5))
        #expect(s.lastPulled == before && s.document.stepCount == 1)
    }

    @Test func bothThumbsCanMoveItAtOnce() {
        let s = session()
        let spot = screen(s, Vec3(0.3, 0.1, 0.94).normalized())
        drag(s, line(spot, spot + Vec2(40, 60)))
        let before = s.lastPulled!, at = s.grip!.at
        drag(s, line(at, at + Vec2(50, 0)), from: 3, lift: false)
        s.steer(by: -40)
        s.tick(time: 4)
        s.endSteering()
        #expect(s.nudge != nil && s.live != nil)
        s.touchMoved(.init(id: 1, point: at + Vec2(75, 0), time: 4.1))
        s.touchEnded(.init(id: 1, point: at + Vec2(75, 0), time: 4.2))
        s.tick(time: 4.3)
        #expect(s.document.stepCount == 1 && s.live == nil)
        #expect((s.lastPulled! - before).dot(s.camera.back) > 0.1)
        #expect(screen(s, s.lastPulled!).x - screen(s, before).x > 24)
    }

    @Test func afterPushingItInANudgeDoesNotBringItBackOut() {
        let s = session()
        let spot = screen(s, Vec3(0.1, 0.1, 0.98).normalized())
        drag(s, [spot, spot + Vec2(8, 0), spot + Vec2(12, 0)])
        s.steer(by: 60)
        s.endSteering()
        let depth = s.lastPulled!.length
        #expect(depth < 0.8)
        let at = s.grip!.at
        drag(s, line(at, at + Vec2(20, 0)), from: 3)
        #expect(s.lastPulled!.length < 0.85, "\(s.lastPulled!.length)")
    }

    // MARK: Lines and puffs

    @Test func aLineOnABallStaysOnTheBall() {
        let s = session(.draw)
        drag(s, line(screen(s, Vec3(-0.2, 0.3, 0.9).normalized()), screen(s, Vec3(0.3, 0.35, 0.9).normalized())))
        let before = lines(s)[0], at = s.grip!.at
        drag(s, line(at, at + Vec2(-90, 110), shake: 2), from: 3)
        let after = lines(s)[0]
        #expect(lines(s).count == 1 && s.document.stepCount == 1 && s.lineMesh == nil)
        for p in after.points { #expect(abs(p.position.length - 1) < p.radius, "\(p.position.length)") }
        let went = screen(s, after.center) - screen(s, before.center)
        #expect((went - Vec2(-36, 44)).length < 8, "\(went)")
        s.undo()
        #expect(lines(s).isEmpty)
    }

    @Test func whatSticksOutGoesAlongWithWhatIsOnTheBall() {
        let s = session(.draw)
        drag(s, line(screen(s, Vec3(0.5, 0, 0.8).normalized()), screen(s, .zero) + Vec2(185, -20)))
        let at = s.grip!.at
        drag(s, line(at, at + Vec2(0, 60)), from: 3)
        let points = lines(s)[0].points
        for (a, b) in zip(points, points.dropFirst()) {
            let step = (b.position - a.position).length, seen = (screen(s, b.position) - screen(s, a.position)).length
            #expect(step < 6 * (seen + 2) * s.camera.worldPerPoint(at: a.position, s.viewport), "\(step)")
        }
    }

    @Test func aTrunkSlidesAlongTheFloor() {
        let s = session(.draw, pitch: 0.35, floor: true)
        drag(s, line(Vec2(150, 560), Vec2(150, 380)))
        #expect(abs(lines(s)[0].points.map(\.position.y).min()!) < 0.1)
        let before = lines(s)[0], at = s.grip!.at
        drag(s, line(at, at + Vec2(60, 50)), from: 3)
        let after = lines(s)[0]
        #expect(abs(after.points.map(\.position.y).min()! - before.points.map(\.position.y).min()!) < 1e-3)
        // Down on the screen is nearer on the floor.
        #expect((after.center - before.center).dot(s.camera.back) > 0.1)
    }

    @Test func theNextLineCanBeDrawnCloseToTheLast() {
        let s = session(.draw)
        drag(s, line(Vec2(150, 380), Vec2(230, 380)))
        // Across its middle, where a branch or the other half of a plus would go.
        drag(s, line(Vec2(190, 380), Vec2(190, 330)), from: 3)
        #expect(lines(s).count == 2)
        #expect(!s.isOnGrip(s.grip!.spot))
    }

    @Test func aPuffMovesAndStaysOneStep() throws {
        let s = session(.draw)
        s.pen = .puff
        drag(s, (0...40).map { Vec2(200 + 50 * cos(Float($0) / 40 * 2 * .pi), 260 + 34 * sin(Float($0) / 40 * 2 * .pi)) })
        let plan = try #require(s.takePuff()), built = try #require(plan.build())
        s.finishPuff(plan, with: built)
        s.tick(time: 2)
        let before = screen(s, s.activeObject!.transform.position), at = s.grip!.at
        drag(s, line(at, at + Vec2(50, 25)), from: 3)
        #expect((screen(s, s.activeObject!.transform.position) - before - Vec2(20, 10)).length < 1.5)
        #expect(s.document.stepCount == 1)
    }

    @Test func aLineOnPaperStaysOnThePaper() {
        let s = session(.draw)
        s.showSheet(true)
        for i in 0..<40 { s.tick(time: 1 + Double(i) * 0.05) }
        drag(s, line(Vec2(150, 380), Vec2(230, 420)), from: 4)
        let sheet = s.sheet!, at = s.grip!.at
        drag(s, line(at, at + Vec2(-40, 50)), from: 6)
        for p in lines(s)[0].points { #expect(abs((p.position - sheet.center).dot(sheet.normal)) < 0.01) }
    }

    @Test func theGripFindsRoomAndStaysThere() {
        let s = session(.draw)
        // Close to the edge, and close to the bottom.
        for (a, b) in [(Vec2(350, 380), Vec2(390, 420)), (Vec2(60, 540), Vec2(200, 548)), (Vec2(10, 200), Vec2(20, 300))] {
            drag(s, line(a, b))
            let grip = s.grip!
            #expect(grip.at.x >= 26 && grip.at.x <= s.viewport.size.x - 26, "\(grip)")
            #expect(grip.at.y <= s.viewport.size.y - s.viewport.bottomInset - 72, "\(grip)")
            let nearest = lines(s).last!.points.map { (screen(s, $0.position) - grip.at).length }.min()!
            #expect(nearest > 25, "\(nearest)")
        }
        // Nothing to move once the next line is asked for.
        s.steersNext = true
        s.tick(time: 9)
        #expect(s.grip == nil)
    }
}
