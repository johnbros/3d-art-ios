import Foundation
import Testing

@testable import ArtCore

@Suite struct ArrangingTests {
    /// A ball in the middle, seen from the front, in shapes mode.
    private func session() -> SculptSession {
        let s = SculptSession(
            document: ArtDocument(shape: .ball, detail: 24), camera: OrbitCamera(distance: 7, yaw: 0, pitch: 0))
        s.viewport = phone
        s.mode = .shapes
        return s
    }

    private func mesh(_ shape: StartingShape = .ball) -> SculptMesh { SculptMesh(shape.makeMesh(detail: 16)) }

    private func settle(_ s: SculptSession) {
        s.tick(time: 100)
        s.tick(time: 200)
    }

    private func drag(_ s: SculptSession, from a: Vec2, to b: Vec2, lift: Bool = true) {
        s.touchBegan(.init(id: 1, point: a, time: 0))
        for i in 1...20 {
            s.touchMoved(.init(id: 1, point: a + (b - a) * (Float(i) / 20), time: Double(i) * 0.01))
            s.tick(time: Double(i) * 0.01)
        }
        if lift { s.touchEnded(.init(id: 1, point: b, time: 0.3)) }
    }

    private func tap(_ s: SculptSession, _ p: Vec2) {
        s.touchBegan(.init(id: 1, point: p, time: 50))
        s.touchEnded(.init(id: 1, point: p, time: 50.05))
    }

    private func screen(_ s: SculptSession, _ p: Vec3) -> Vec2 { s.camera.project(p, phone)! }

    private func position(_ s: SculptSession) -> Vec3 { s.activeObject!.transform.position }

    @Test func aNewShapeStandsOnTopAndIsPicked() {
        let s = session()
        s.add(.ball, mesh: mesh())
        #expect(s.document.scene.objects.map(\.name) == ["Ball", "Ball 2"])
        let object = s.activeObject!
        #expect(object.name == "Ball 2" && s.isPicked && object.transform.position.x == 0)
        let size = object.transform.scale.x
        // It overlaps the first ball, and most of it is above.
        #expect(object.transform.position.y > 1 && object.transform.position.y < 1 + size)
        s.undo()
        #expect(s.document.scene.objects.count == 1 && s.document.meshes.count == 1)
        #expect(s.activeObject?.name == "Ball" && s.mesh != nil)
    }

    @Test func draggingOverAnotherShapeSticksToIt() {
        let s = session()
        s.add(.ball, mesh: mesh())
        settle(s)
        let size = s.activeObject!.transform.scale.x
        // Carried by its foot, the spot where it touches follows the finger.
        drag(s, from: screen(s, position(s)), to: screen(s, Vec3(0.5, 0.2, 0.84)), lift: false)
        #expect(s.measure == .stuck)
        #expect(abs(position(s).length - (1 + size * 0.65)) < 0.05)
        #expect(s.document.scene.isPair(s.activeID))
        s.touchEnded(.init(id: 1, point: .zero, time: 0.3))
        #expect(s.measure == nil && s.practiced.contains(.moveShape))
        s.undo()
        #expect(position(s).x == 0)
    }

    @Test func aConeStandsUpOnWhatItTouches() {
        let s = session()
        s.add(.cone, mesh: mesh(.cone))
        settle(s)
        drag(s, from: screen(s, position(s)), to: screen(s, position(s)) + Vec2(70, 90))
        let t = s.activeObject!.transform
        let up = t.rotation.rotate(Vec3(0, 1, 0))
        #expect(up.dot(t.position.normalized()) > 0.97)
        #expect(up.y < 0.95)
        // And again, still standing.
        drag(s, from: screen(s, t.position), to: screen(s, t.position) + Vec2(-20, 60))
        let u = s.activeObject!.transform
        #expect(u.rotation.rotate(Vec3(0, 1, 0)).dot(u.position.normalized()) > 0.97)
    }

    @Test func withStickingOffItSlidesLevelWithTheScreen() {
        let s = session()
        s.add(.ball, mesh: mesh())
        settle(s)
        s.sticks = false
        s.mirror = false
        let before = position(s), from = screen(s, before)
        drag(s, from: from, to: from + Vec2(30, 80))
        #expect(abs(position(s).z - before.z) < 1e-4)
        #expect((screen(s, position(s)) - from - Vec2(30, 80)).length < 1)
    }

    @Test func theMiddleCatchesAMirroredShape() {
        let s = session()
        s.add(.ball, mesh: mesh())
        settle(s)
        s.sticks = false
        let from = screen(s, position(s))
        drag(s, from: from, to: from + Vec2(6, -60))
        #expect(position(s).x == 0 && !s.document.scene.isPair(s.activeID))
        #expect(s.snapCount > 0)
        s.mirror = false
        let again = screen(s, position(s))
        drag(s, from: again, to: again + Vec2(6, 0))
        #expect(position(s).x > 0)
    }

    @Test func twinsThatWouldMostlyOverlapBecomeOne() {
        let s = session()
        s.add(.ball, mesh: mesh())
        settle(s)
        let size = s.activeObject!.transform.scale.x
        drag(s, from: screen(s, position(s)), to: screen(s, Vec3(size * 0.4, 0, 1)))
        #expect(position(s).x == 0)
        drag(s, from: screen(s, position(s)), to: screen(s, position(s)) + Vec2(90, 0))
        #expect(s.document.scene.isPair(s.activeID))
    }

    @Test func theTwinCanBePickedAndDragged() {
        let s = session()
        s.add(.ball, mesh: mesh())
        settle(s)
        s.sticks = false
        var from = screen(s, position(s))
        drag(s, from: from, to: from + Vec2(60, 0))
        let right = position(s)
        #expect(right.x > 0)
        from = screen(s, right.mirroredX)
        drag(s, from: from, to: from + Vec2(-40, 30))
        #expect(s.isOnTwin)
        #expect((screen(s, position(s).mirroredX) - from - Vec2(-40, 30)).length < 1)
        // Turning mirror off keeps the one in hand.
        let twin = s.activeMatrix.transformPoint(.zero)
        s.mirror = false
        #expect((position(s) - twin).length < 1e-5 && twin.x < 0)
        #expect(s.document.scene.places(of: s.activeID).count == 1)
    }

    @Test func turningOffMirrorOnATwinKeepsItsShape() {
        let s = session()
        s.add(.cone, mesh: mesh(.cone))
        settle(s)
        s.sticks = false
        drag(s, from: screen(s, position(s)), to: screen(s, position(s)) + Vec2(70, 0))
        s.tool = .turn
        drag(s, from: screen(s, position(s)), to: screen(s, position(s)) + Vec2(25, 40))
        tap(s, screen(s, position(s).mirroredX))
        #expect(s.isOnTwin)
        let p = Vec3(0.3, 0.7, 0.2)
        let seen = Set(s.mesh!.positions.map { key(s.activeMatrix.transformPoint($0)) })
        _ = p
        s.mirror = false
        let now = Set(s.mesh!.positions.map { key(s.activeMatrix.transformPoint($0)) })
        #expect(seen.symmetricDifference(now).count < seen.count / 20)
    }

    private func key(_ p: Vec3) -> SIMD3<Int> {
        SIMD3(Int((p.x * 50).rounded()), Int((p.y * 50).rounded()), Int((p.z * 50).rounded()))
    }

    @Test func arrowsMoveAlongOneDirectionOnly() {
        let s = session()
        s.turn(by: Vec2(60, 40))
        for axis in 0..<3 {
            let handle = s.handles.first { $0.axis == axis }!
            #expect(handle.kind == .arrow)
            let way = handle.line[1] - handle.line[0]
            let before = position(s)
            drag(s, from: handle.knob!, to: handle.knob! + way * (50 / way.length))
            let moved = position(s) - before
            for other in 0..<3 where other != axis { #expect(abs(moved[other]) < 1e-5) }
            #expect(abs(moved[axis]) > 0.1)
            #expect(abs((screen(s, position(s)) - screen(s, before)).length - 50) < 12)
            s.undo()
            #expect(position(s) == before)
        }
    }

    /// A finger that lifts before it has gone far enough to pull.
    @Test func tappingTheEndOfAHandleKeepsTheShapeInHand() {
        let s = session()
        s.add(.ball, mesh: mesh())
        settle(s)
        let id = s.activeID
        for handle in s.handles where handle.knob != nil {
            tap(s, handle.knob!)
            #expect(s.isPicked && s.activeID == id)
        }
        tap(s, Vec2(30, 200))
        #expect(!s.isPicked)
    }

    @Test func ringsTurnAndStopAtEvenSteps() {
        let s = session()
        s.tool = .turn
        #expect(s.handles.count == 3)
        // The ring facing the viewer. A quarter of the way around, a little off.
        let ring = s.handles[2], c = screen(s, .zero)
        let r = (ring.line[0] - c).length
        s.touchBegan(.init(id: 1, point: c + Vec2(r, 0) * 1, time: 0))
        for i in 1...45 {
            let a = Float(i) * 2.02 * .pi / 180
            s.touchMoved(.init(id: 1, point: c + Vec2(cos(a), -sin(a)) * r, time: Double(i) * 0.01))
        }
        guard case .angle(let a)? = s.measure else { Issue.record("no angle"); return }
        #expect(abs(a - .pi / 2) < 1e-4)
        let up = s.activeObject!.transform.rotation.rotate(Vec3(1, 0, 0))
        #expect((up - Vec3(0, 1, 0)).length < 1e-3)
        // The system taking the finger away keeps what came so far, as one step.
        s.touchesCancelled()
        #expect((s.activeObject!.transform.rotation.rotate(Vec3(1, 0, 0)) - up).length < 1e-5)
        s.undo()
        #expect(s.activeObject!.transform.rotation == .identity && !s.canUndo)
    }

    @Test func sizingKeepsTheMiddleStill() {
        let s = session()
        s.tool = .size
        let c = screen(s, .zero)
        drag(s, from: c + Vec2(60, 0), to: c + Vec2(120, 0))
        let t = s.activeObject!.transform
        #expect(t.scale.x > 1.3 && t.scale.x == t.scale.y && t.scale.y == t.scale.z)
        #expect(t.position == .zero)
        let up = s.handles.first { $0.axis == 1 }!
        drag(s, from: up.knob!, to: up.knob! + Vec2(0, 30))
        let u = s.activeObject!.transform
        #expect(u.scale.y < t.scale.y && u.scale.x == t.scale.x)
    }

    @Test func handlesStayOnTheScreen() {
        let s = session()
        for tool in [MoveTool.move, .size] {
            s.tool = tool
            for distance: Float in [1.5, 3, 20] {
                s.camera.distance = distance
                for handle in s.handles {
                    let k = handle.knob!
                    #expect(k.x >= 29 && k.x <= 373 && k.y >= 149 && k.y <= 655)
                }
            }
        }
    }

    @Test func atTheEdgeAHandlePointsTheOtherWayAndStillPullsTheRightWay() throws {
        let s = session()
        s.look(yaw: 0, pitch: 0)
        s.frameAll(animated: false)
        // So far over that there is no room for the arrow on that side.
        s.camera.target.x -= s.camera.worldPerPoint(at: .zero, s.viewport) * 190
        for tool in [MoveTool.move, .size] {
            s.tool = tool
            let center = screen(s, .zero), knob = try #require(s.handles.first { $0.axis == 0 }?.knob)
            #expect(center.x > 372 && knob.x < center.x - 24)
            let was = s.activeObject!.transform
            drag(s, from: knob, to: knob - Vec2(40, 0))
            let now = s.activeObject!.transform
            if tool == .move { #expect(now.position.x < was.position.x - 0.05) } else { #expect(now.scale.x > was.scale.x * 1.05) }
            s.undo()
        }
    }

    @Test func tappingPicksAndLetsGo() {
        let s = session()
        tap(s, Vec2(20, 200))
        #expect(!s.isPicked && s.handles.isEmpty)
        tap(s, phone.center)
        #expect(s.isPicked && !s.handles.isEmpty)
        #expect(!s.canUndo)
    }

    @Test func aFingerBesideShapesStillTurnsTheView() {
        let s = session()
        let yaw = s.camera.yaw
        drag(s, from: Vec2(12, 160), to: Vec2(80, 160))
        #expect(s.camera.yaw != yaw && !s.canUndo)
    }

    @Test func copiesAndDeletesUndoInOneStep() {
        let s = session()
        s.addCopy(of: s.activeID, mesh: mesh())
        #expect(s.document.scene.objects.map(\.name) == ["Ball", "Ball 2"])
        s.deleteActive()
        #expect(s.document.scene.objects.count == 1 && s.activeObject?.name == "Ball" && !s.isPicked)
        s.undo()
        #expect(s.document.scene.objects.count == 2)
        s.undo()
        #expect(s.document.scene.objects.count == 1 && s.document.meshes.count == 1)
        s.deleteActive()
        #expect(s.document.scene.objects.isEmpty && s.mesh == nil && !s.canJoin)
        s.add(.cone, mesh: mesh(.cone))
        #expect(s.activeObject?.name == "Cone" && s.activeObject?.transform.scale == .one)
    }

    @Test func joiningStartsWithWhatTouchesAndMakesOneShape() throws {
        let s = session()
        s.add(.ball, mesh: mesh())
        settle(s)
        drag(s, from: screen(s, position(s)), to: screen(s, Vec3(0.5, 0.4, 0.8)))
        #expect(s.document.scene.isPair(s.activeID))
        // A third, far away, is left out.
        s.addCopy(of: s.activeID, mesh: mesh())
        var scene = s.document.scene
        scene[s.activeID]!.transform.position = Vec3(0, 9, 0)
        s.document.perform(.scene(scene))
        tap(s, phone.center)
        #expect(s.canJoin)
        s.beginJoining()
        #expect(s.joining?.count == 1)
        let plan = try #require(s.planJoin())
        let joined = try #require(plan.build())
        #expect(s.finishJoin(plan, with: joined))
        #expect(s.document.scene.objects.count == 2 && s.document.meshes.count == 2)
        #expect(s.activeObject?.name == "Ball" && s.activeObject?.mirrors == true)
        // Both twins are in it.
        let b = joined.bounds
        #expect(abs(b.min.x + b.max.x) < 0.02 && joined.makeMesh().pieceCount == 1)
        s.undo()
        #expect(s.document.scene.objects.count == 3)
    }

    @Test func aShapeTakesAColorAndKeepsItWhenJoined() throws {
        let s = session(), red = PointColor(210, 60, 50, 255), blue = PointColor(50, 90, 200, 255)
        s.add(.ball, mesh: mesh())
        let revision = s.mesh!.revision
        s.color = red
        #expect(s.color == red && s.mesh!.revision > revision && s.mesh!.colors.allSatisfy { $0 == red })
        s.undo()
        #expect(s.color == Mesh.clayColor)
        s.redo()
        s.pick(at: screen(s, Vec3(0, -0.3, 1)))
        s.color = blue
        s.beginJoining()
        let plan = try #require(s.planJoin()), joined = try #require(plan.build())
        #expect(s.finishJoin(plan, with: joined))
        let counts = Dictionary(joined.colors.map { ($0, 1) }, uniquingKeysWith: +)
        #expect(counts[red]! + counts[blue]! > joined.pointCount * 9 / 10)
        // The top ball is the red one.
        let m = joined.makeMesh(), top = m.positions.indices.max { m.positions[$0].y < m.positions[$1].y }!
        #expect(m.colors[top] == red)
        // The seam is blended, so the colors travel as a picture.
        #expect(USDWriter.model(USDWriter.parts(of: s.document), name: "x").paint != nil)
    }

    @Test func joiningStartsWithTheWholeCharacter() {
        let s = session()
        s.add(.ball, mesh: mesh())
        s.add(.cone, mesh: mesh(.cone))
        #expect(!s.document.scene.objects.dropLast().isEmpty)
        // The cone stands on the second ball, which stands on the first.
        s.beginJoining()
        #expect(s.joining?.count == 2)
    }

    @Test func tappingWhileJoiningChoosesShapes() {
        let s = session()
        s.add(.ball, mesh: mesh())
        settle(s)
        let top = s.activeID
        s.beginJoining()
        let other = s.document.scene.objects[0].id
        #expect(s.joining == [other] && s.handles.isEmpty)
        tap(s, screen(s, Vec3(0, -0.3, 1)))
        #expect(s.joining == [] && s.activeID == top)
        tap(s, screen(s, Vec3(0, -0.3, 1)))
        #expect(s.joining == [other])
        s.cancelJoining()
        #expect(s.joining == nil)
    }

    @Test func sculptingWorksOnWhateverTheFingerLandsOn() {
        let s = session()
        s.add(.ball, mesh: mesh())
        settle(s)
        let small = s.activeID, big = s.document.scene.objects[0].id
        drag(s, from: screen(s, position(s)), to: screen(s, Vec3(0.5, 0.4, 0.8)))
        s.mode = .sculpt
        let untouched = s.document.meshes[small]!.makeMesh()
        drag(s, from: screen(s, Vec3(-0.1, -0.4, 0.9)), to: screen(s, Vec3(0.1, -0.5, 0.9)))
        s.finishStroke()
        #expect(s.activeID == big && s.document.meshes[small]!.makeMesh() == untouched)
        // The twin: the same mesh changes, so both sides do.
        let p = s.document.scene[small]!.transform.position
        drag(s, from: screen(s, p.mirroredX), to: screen(s, p.mirroredX) + Vec2(8, 0), lift: false)
        #expect(s.activeID == small && s.isOnTwin)
        #expect(s.cursor!.surface!.position.x < 0 && s.cursor!.mirrored!.position.x > 0)
        s.touchEnded(.init(id: 1, point: .zero, time: 1))
        s.finishStroke()
        #expect(s.document.meshes[small]!.makeMesh() != untouched)
    }

    @Test func aFileWithoutMirrorStillOpens() throws {
        let object = SceneObject(name: "Old", content: .mesh)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(object)) as! [String: Any]
        json["mirrors"] = nil
        let back = try JSONDecoder().decode(SceneObject.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(back == object && back.mirrors)
    }

    @Test func theShortestTurnPointsTheRightWay() {
        var dice = Dice(state: 9)
        for _ in 0..<40 {
            let a = dice.direction(), b = dice.direction()
            #expect((Quat(from: a, to: b).rotate(a) - b).length < 1e-4)
            #expect((Quat(from: a, to: a * -1).rotate(a) + a).length < 1e-4)
        }
    }
}
