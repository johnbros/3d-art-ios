import Testing

@testable import ArtCore

/// Near and far: where a pull goes, how it is steered, and how it is seen from the side.
@Suite struct DepthTests {
    private func session(yaw: Float = 0, pitch: Float = 0, tool: BrushKind = .grab) -> SculptSession {
        let ball = SceneObject(name: "Ball", mirrors: false, content: .mesh)
        let s = SculptSession(
            document: ArtDocument(
                scene: Scene(objects: [ball]), meshes: [ball.id: SculptMesh(StartingShape.ball.makeMesh(detail: 24))]),
            camera: OrbitCamera(distance: 7, yaw: yaw, pitch: pitch))
        s.viewport = phone
        s.kind = tool
        return s
    }

    private func drag(_ s: SculptSession, _ a: Vec2, _ b: Vec2, lift: Bool = true) {
        s.touchBegan(.init(id: 1, point: a, time: 1))
        for i in 1...20 {
            let t = 1 + Double(i) * 0.016
            s.touchMoved(.init(id: 1, point: a + (b - a) * (Float(i) / 20), time: t))
            s.tick(time: t)
        }
        guard lift else { return }
        s.touchEnded(.init(id: 1, point: b, time: 1.4))
        s.tick(time: 1.4)
    }

    private func screen(_ s: SculptSession, _ p: Vec3) -> Vec2 { s.camera.project(p, phone)! }

    /// How the point that moved the most moved.
    private func pull(_ before: Mesh, _ s: SculptSession) -> Vec3 {
        zip(before.positions, s.mesh!.makeMesh().positions).map { $1 - $0 }.max { $0.length < $1.length }!
    }

    @Test(arguments: [Float(0), 0.25, 0.6]) func pullingDownGoesStraightDownHoweverTheViewIsTilted(pitch: Float) {
        let s = session(yaw: 0.5, pitch: pitch), before = s.mesh!.makeMesh()
        // From the lower half, where nothing of the ball is in the way.
        let spot = screen(s, Vec3(0.3, -0.5, 0.8).normalized())
        drag(s, spot, spot + Vec2(0, 70))
        let way = pull(before, s)
        #expect(way.y < -0.4 && abs(way.x) < 0.02 && abs(way.z) < 0.02, "\(way)")
    }

    @Test func pullingDownTheFrontSlidesOverTheBulgeInsteadOfIntoIt() {
        let s = session(yaw: 0.5, pitch: 0.25)
        let spot = screen(s, Vec3(0.3, 0.6, 0.75).normalized())
        drag(s, spot, spot + Vec2(0, 110), lift: false)
        #expect(abs(s.hold!.tip.length - 1) < 0.02, "\(s.hold!.tip.length)")
        // Nothing was pressed in.
        #expect(s.mesh!.makeMesh().positions.map(\.length).min()! > 0.85, "\(s.mesh!.makeMesh().positions.map(\.length).min()!)")
        // Told to, it does go in.
        s.steer(by: 50)
        s.tick(time: 2)
        #expect(s.hold!.tip.length < 0.9)
    }

    @Test func fromHighAboveDownComesCloserAndStaysLevel() {
        let s = session(pitch: 1.2), before = s.mesh!.makeMesh()
        let spot = screen(s, Vec3(0, 1, 0))
        drag(s, spot, spot + Vec2(0, 60))
        let way = pull(before, s)
        #expect(way.z > 0.3 && abs(way.y) < 0.02, "\(way)")
    }

    @Test func theOtherThumbPushesAPullFartherAndTheFingerKeepsIt() {
        let s = session(), before = s.mesh!.makeMesh()
        let spot = screen(s, Vec3(0, 0, 1)), to = spot + Vec2(0, 50)
        drag(s, spot, to, lift: false)
        #expect(s.canSteer && s.sideView != nil)
        s.steer(by: -60)
        s.tick(time: 1.5)
        let tip = s.hold!.tip
        #expect(tip.z > 1.3 && (screen(s, tip) - to).length < 0.5)
        s.touchEnded(.init(id: 1, point: to, time: 1.6))
        s.tick(time: 1.6)
        #expect(pull(before, s).z > 0.3 && s.document.stepCount == 1)
        s.undo()
        #expect(s.mesh!.makeMesh() == before)
    }

    @Test func aPullCanBeSteeredAfterTheFingerLifts() {
        let s = session(), before = s.mesh!.makeMesh()
        let spot = screen(s, Vec3(0, 0, 1))
        drag(s, spot, spot + Vec2(0, 50))
        let down = pull(before, s)
        #expect(s.canSteer && abs(down.z) < 0.01)
        for _ in 0..<10 { s.steer(by: -5); s.tick(time: 2) }
        #expect(s.isStroking)
        s.endSteering()
        let both = pull(before, s)
        #expect(both.z > 0.25 && abs(both.y - down.y) < 0.02 && !s.isStroking)
        // Still one step, and still there to push again.
        #expect(s.document.stepCount == 1 && !s.document.canRedo && s.canSteer)
        s.steer(by: 50)
        s.endSteering()
        #expect(abs(pull(before, s).z) < 0.02 && s.document.stepCount == 1)
        s.undo()
        #expect(s.mesh!.makeMesh() == before && !s.canSteer)
    }

    @Test func aTapChoosesASpotToPushOrPull() {
        let s = session(), before = s.mesh!.makeMesh()
        let spot = screen(s, Vec3(0.2, 0.1, 0.97))
        s.touchBegan(.init(id: 1, point: spot, time: 1))
        s.touchEnded(.init(id: 1, point: spot, time: 1.05))
        #expect(s.canSteer && s.lastPulled != nil && !s.canUndo)
        s.steer(by: 40)
        s.endSteering()
        #expect(pull(before, s).z < -0.2 && s.document.stepCount == 1)
        s.undo()
        #expect(s.mesh!.makeMesh() == before)
    }

    @Test func holdingStillChangesNothingButChoosesTheSpot() {
        let s = session(), before = s.mesh!.makeMesh()
        s.touchBegan(.init(id: 1, point: phone.center, time: 1))
        s.tick(time: 1.5)
        s.touchEnded(.init(id: 1, point: phone.center, time: 2))
        s.tick(time: 2)
        #expect(!s.canUndo && s.canSteer && s.mesh!.makeMesh() == before)
    }

    @Test func turningTheViewDoesNotMoveWhatIsHeld() {
        let s = session()
        let spot = screen(s, Vec3(0, 0, 1)), to = spot + Vec2(20, 30)
        drag(s, spot, to, lift: false)
        let tip = s.hold!.tip
        for i in 0..<30 { s.turn(by: Vec2(6, 0)); s.tick(time: 1.5 + Double(i) * 0.01) }
        #expect((s.hold!.tip - tip).length < 1e-3)
        // From the new side, the same finger now moves it near and far.
        s.touchMoved(.init(id: 1, point: to + Vec2(40, 0), time: 2))
        s.tick(time: 2)
        let way = s.hold!.tip - tip
        #expect(way.length > 0.2 && abs(way.z) > abs(way.x) && abs(way.y) < 0.02, "\(way)")
    }

    @Test func turningFarAroundDoesNotThrowTheClayThroughTheModel() {
        let s = session(), spot = screen(s, Vec3(0, 0, 1)), to = spot + Vec2(10, 20)
        drag(s, spot, to, lift: false)
        let tip = s.hold!.tip
        for i in 0..<65 { s.turn(by: Vec2(6, 0)); s.tick(time: 1.5 + Double(i) * 0.01) }
        s.touchMoved(.init(id: 1, point: to + Vec2(1, 0), time: 3))
        s.tick(time: 3)
        #expect((s.hold!.tip - tip).length < 0.03)
    }

    @Test func aPullWithoutAFingerEndsWithTheBrush() {
        let s = session()
        drag(s, phone.center, phone.center + Vec2(0, 50))
        s.steer(by: 20)
        #expect(s.isStroking)
        s.kind = .build
        s.tick(time: 2)
        s.tick(time: 5)
        #expect(!s.isStroking && s.sideView == nil && s.document.stepCount == 1)
    }

    @Test func aSteeredPullOutlivesASecondFinger() {
        let s = session(), before = s.mesh!.makeMesh()
        s.touchBegan(.init(id: 1, point: phone.center, time: 1))
        s.tick(time: 1.3)
        s.steer(by: -60)
        s.tick(time: 1.4)
        s.touchBegan(.init(id: 2, point: phone.center + Vec2(80, 0), time: 1.5))
        #expect(pull(before, s).z > 0.2 && s.document.stepCount == 1)
    }

    @Test func sizeStillCountsForASpotThatWasOnlyTapped() {
        func moved(_ size: Float) -> Int {
            let s = session(), before = s.mesh!.makeMesh()
            s.touchBegan(.init(id: 1, point: phone.center, time: 1))
            s.touchEnded(.init(id: 1, point: phone.center, time: 1.05))
            s.brush.screenRadius = size
            s.steer(by: -20)
            s.endSteering()
            return zip(before.positions, s.mesh!.makeMesh().positions).count { $0 != $1 }
        }
        #expect(moved(100) > moved(40) * 2)
    }

    @Test func aPullOnAStretchedShapeIsTakenUpAgainWhereItWas() {
        let s = session()
        var scene = s.document.scene
        scene.objects[0].transform.scale = Vec3(1, 2, 1)
        s.document.perform(.scene(scene))
        let steps = s.document.stepCount, spot = screen(s, Vec3(0, 1, 0.866))
        drag(s, spot, spot + Vec2(0, 30))
        let pulled = s.sceneBounds
        s.steer(by: -10)
        s.steer(by: 10)
        s.endSteering()
        #expect(s.document.stepCount == steps + 1)
        #expect((s.sceneBounds.max - pulled.max).length < 1e-3 && (s.sceneBounds.min - pulled.min).length < 1e-3)
        s.undo()
        #expect(s.document.scene == scene)
    }

    @Test func somethingElseInBetweenLetsGoOfThePull() {
        let s = session()
        drag(s, phone.center, phone.center + Vec2(0, 50))
        #expect(s.canSteer)
        s.kind = .build
        #expect(!s.canSteer)
        drag(s, phone.center + Vec2(30, 0), phone.center + Vec2(60, 20))
        s.kind = .grab
        let steps = s.document.stepCount
        #expect(!s.canSteer)
        s.steer(by: 50)
        #expect(!s.isStroking && s.document.stepCount == steps)
    }

    @Test func fromTheSideNearIsLeftAndFarIsRight() {
        let s = session(yaw: 0.7)
        drag(s, phone.center, phone.center + Vec2(0, 40), lift: false)
        let side = s.sideView!
        let near = side.place(side.tip + side.pane.normal * 0.3, inWindow: 132)!, far = side.place(side.tip - side.pane.normal * 0.3, inWindow: 132)!
        #expect(near.x < far.x && abs(near.y - far.y) < 2)
        for p in [side.start!, side.tip] {
            let at = side.place(p, inWindow: 132)!
            #expect((at - Vec2(66, 66)).length < 66, "\(at)")
        }
        // It stays a moment after the finger lifts, and then goes away.
        s.touchEnded(.init(id: 1, point: phone.center + Vec2(0, 40), time: 2))
        #expect(s.tick(time: 2) && s.tick(time: 2.5) && s.sideView != nil)
        s.tick(time: 4)
        #expect(s.sideView == nil && !s.tick(time: 4.1))
    }

    @Test func aWallIsLeftOutOfTheSideView() {
        let s = SculptSession(
            document: ArtDocument(scene: Scene(floor: 0)), camera: OrbitCamera(target: Vec3(0, 1, 0), distance: 9, yaw: 0, pitch: 0.3))
        s.viewport = phone
        s.add(.ball, mesh: SculptMesh(StartingShape.ball.makeMesh(detail: 24)))
        let ball = s.activeID
        s.addRoom(
            floor: SculptMesh(StartingShape.slab.makeMesh(detail: 4)), back: SculptMesh(StartingShape.wall.makeMesh(detail: 4)),
            side: SculptMesh(StartingShape.wall.makeMesh(detail: 4)))
        s.mode = .sculpt
        s.kind = .grab
        // Looked at from where the side wall stands between.
        let wall = s.document.scene.objects.max { a, b in
            abs(s.bounds { $0 == a.id }.center.x) < abs(s.bounds { $0 == b.id }.center.x)
        }!
        let x = s.bounds { $0 == wall.id }.center.x
        s.camera.yaw = x > 0 ? 0 : .pi
        s.camera.target = s.bounds { $0 == ball }.center
        let at = screen(s, s.bounds { $0 == ball }.center)
        drag(s, at, at + Vec2(0, 30), lift: false)
        #expect(s.activeID == ball && s.sideView!.hidden.contains(wall.id) && !s.sideView!.hidden.contains(ball))
    }
}
