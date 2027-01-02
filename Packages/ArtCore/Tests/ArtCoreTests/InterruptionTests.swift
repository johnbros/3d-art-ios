import Foundation
import Testing

@testable import ArtCore

/// The other thumb can reach every control while a finger is at work. Nothing may be lost to
/// that, and every step has to undo as one.
@Suite struct InterruptionTests {
    private func clay() -> SculptSession {
        let s = SculptSession(
            document: ArtDocument(shape: .ball, detail: 24), camera: OrbitCamera(distance: 7, yaw: 0, pitch: 0))
        s.viewport = phone
        s.mode = .shapes
        return s
    }

    private func scene() -> SculptSession {
        let s = SculptSession(
            document: ArtDocument(scene: Scene(floor: 0)), camera: OrbitCamera(distance: 12, yaw: 0, pitch: 0.5))
        s.viewport = phone
        s.mode = .shapes
        return s
    }

    private func mesh(_ shape: StartingShape = .ball) -> SculptMesh { SculptMesh(shape.makeMesh(detail: 16)) }
    private func screen(_ s: SculptSession, _ p: Vec3) -> Vec2 { s.camera.project(p, phone)! }
    private func middle(_ s: SculptSession) -> Vec3 { s.bounds { $0 == s.activeID }.center }

    /// Puts a finger down and drags it, without letting go.
    private func begin(_ s: SculptSession, _ a: Vec2, _ b: Vec2) {
        s.touchBegan(.init(id: 1, point: a, time: 0))
        for i in 1...10 { s.touchMoved(.init(id: 1, point: a + (b - a) * (Float(i) / 10), time: Double(i) * 0.01)) }
    }

    /// Moves that finger on and lifts it.
    private func finish(_ s: SculptSession, _ b: Vec2) {
        s.touchMoved(.init(id: 1, point: b, time: 0.2))
        s.touchEnded(.init(id: 1, point: b, time: 0.3))
        s.tick(time: 100)
        s.tick(time: 200)
    }

    /// The picture stops being drawn once `tick` says there is nothing to do. Hours of looking at
    /// one thing shouldn't use up the battery.
    @Test func nothingRunsWhileNothingHappens() {
        for mode in SculptSession.Mode.allCases {
            let s = clay()
            s.mode = mode
            s.frameAll(animated: true)
            s.touchBegan(.init(id: 1, point: screen(s, middle(s)), time: 0))
            s.touchEnded(.init(id: 1, point: screen(s, middle(s)), time: 0.05))
            s.tick(time: 1)
            s.tick(time: 3)
            let revision = s.document.revision
            #expect((4...6).allSatisfy { !s.tick(time: Double($0)) } && s.document.revision == revision, "\(mode)")
        }
    }

    @Test func copyingInTheMiddleOfADragKeepsBoth() {
        let s = clay()
        s.add(.ball, mesh: mesh())
        s.frameAll(animated: false)
        let at = screen(s, middle(s))
        begin(s, at, at + Vec2(40, 0))
        s.addCopy(of: s.activeID, mesh: mesh())
        finish(s, at + Vec2(50, 0))
        #expect(s.document.scene.objects.count == 3 && s.document.meshes.count == 3)
    }

    @Test func mirrorInTheMiddleOfADragStaysChangedAndUndoesInSteps() {
        let s = clay()
        s.add(.ball, mesh: mesh())
        s.frameAll(animated: false)
        let start = s.document.scene, at = screen(s, middle(s))
        begin(s, at, at + Vec2(70, 0))
        s.mirror = false
        finish(s, at + Vec2(90, 0))
        #expect(!s.mirror)
        s.undo()
        #expect(s.mirror && s.document.scene != start)
        s.undo()
        #expect(s.document.scene == start)
    }

    @Test func keepingATwinIsOneStep() {
        let s = clay()
        s.add(.ball, mesh: mesh())
        s.frameAll(animated: false)
        s.sticks = false
        let at = screen(s, middle(s))
        begin(s, at, at + Vec2(80, 0))
        finish(s, at + Vec2(80, 0))
        s.pick(at: screen(s, s.activeMatrix.transformPoint(.zero).mirroredX))
        let twin = s.activeMatrix.transformPoint(.zero)
        #expect(s.isOnTwin)
        let before = s.document.scene
        s.mirror = false
        #expect((s.activeObject!.transform.position - twin).length < 1e-5)
        s.undo()
        #expect(s.document.scene == before)
    }

    @Test func joiningInTheMiddleOfADragSavesAFileThatOpens() async throws {
        let s = clay()
        s.add(.ball, mesh: mesh())
        s.frameAll(animated: false)
        let at = screen(s, middle(s))
        begin(s, at, at + Vec2(12, 0))
        s.beginJoining()
        let plan = try #require(s.planJoin()), joined = try #require(plan.build())
        #expect(s.finishJoin(plan, with: joined))
        finish(s, at + Vec2(50, 0))
        #expect(s.document.scene.objects.count == 1)
        let folder = temporaryFolder()
        try await ArtStore(folder: folder).save(ArtStore.snapshot(of: s.document, camera: s.camera))
        #expect(try await ArtStore(folder: folder).load()?.meshes.count == 1)
    }

    @Test func changingModeStopsChoosingWhatToJoin() {
        let s = clay()
        s.add(.ball, mesh: mesh())
        s.beginJoining()
        s.mode = .sculpt
        #expect(s.joining == nil)
    }

    @Test func changingModeLeavesARaisedBrushWhereItWas() {
        let s = clay()
        s.mode = .sculpt
        s.raise = 76
        s.kind = .grab
        let at = phone.center + Vec2(0, 76)
        begin(s, at, at + Vec2(30, 0))
        s.tick(time: 0.11)
        let before = s.mesh!.positions
        s.mode = .shapes
        let jump = zip(before, s.mesh!.positions).map { ($0 - $1).length }.max()!
        #expect(jump < 1e-4)
    }

    @Test func aJoinedShapeTurnsAndGrowsWhereItStands() throws {
        let s = scene()
        s.add(.block, mesh: mesh(.block))
        let a = s.activeID
        s.add(.block, mesh: mesh(.block))
        var scene = s.document.scene
        let height = scene[a]!.transform.position.y
        scene[a]!.transform.position = Vec3(3, height, 0)
        scene[s.activeID]!.transform.position = Vec3(3.5, height, 0)
        s.document.perform(.scene(scene))
        s.beginJoining()
        let plan = try #require(s.planJoin()), joined = try #require(plan.build())
        #expect(s.finishJoin(plan, with: joined))
        s.camera = OrbitCamera(target: Vec3(3, 1, 0), distance: 12, yaw: 0, pitch: 0.5)
        let before = middle(s), at = screen(s, before)
        for tool in [MoveTool.size, .turn] {
            s.tool = tool
            begin(s, at, at + (tool == .size ? Vec2(0, -50) : Vec2(90, 0)))
            finish(s, at + (tool == .size ? Vec2(0, -50) : Vec2(90, 0)))
            let after = middle(s)
            #expect(abs(after.x - before.x) < 0.05 && abs(after.z - before.z) < 0.05, "\(tool) \(before) \(after)")
            s.undo()
        }
    }

    @Test func thingsRestingOnEachOtherCountAsTouching() {
        let s = scene()
        s.add(.block, mesh: mesh(.block))
        let a = s.activeID, height = s.activeObject!.transform.position.y
        s.add(.block, mesh: mesh(.block))
        var scene = s.document.scene
        scene[a]!.transform.position = Vec3(0, height, 0)
        scene[s.activeID]!.transform.position = Vec3(0.3, height * 3, 0)
        s.document.perform(.scene(scene))
        s.beginJoining()
        #expect(s.joining == [a])
    }

    @Test func aRoomComesInAroundFurnitureThatIsAlreadyThere() {
        let s = scene()
        s.add(.block, mesh: mesh(.block))
        let block = s.activeID
        s.addRoom(floor: mesh(.slab), back: mesh(.wall), side: mesh(.wall))
        let top = s.bounds { $0 == s.document.scene.objects[1].id }.max.y
        #expect(abs(s.bounds { $0 == block }.min.y - top) < 0.02)
    }

    @Test func aPieceMadeOffCenterLandsOnTheSpot() {
        let s = scene()
        let far = StartingShape.block.makeMesh(detail: 16).transformed(by: Transform(position: Vec3(6, 2, 0)).matrix)
        s.place(SculptMesh(far), name: "Materials", from: UUID(), changed: .now)
        #expect(abs(middle(s).x) < 0.01 && abs(s.bounds { $0 == s.activeID }.min.y) < 1e-3)
        // The name is one the file format needs for itself.
        let text = String(decoding: USDWriter.model(USDWriter.parts(of: s.document), name: "x").text, as: UTF8.self)
        #expect(!text.contains("def Mesh \"Materials\"") && text.contains("def Scope \"Materials\""))
    }

    @Test func namesAndProjectsWaitForRoomOnAFullPhone() throws {
        let root = temporaryFolder(), shelf = PieceShelf(root: root), files = FileManager.default
        let id = shelf.addPiece(in: nil, isScene: false)
        try Data("{}".utf8).write(to: shelf.place(of: id).appendingPathComponent("index.json"))
        // A folder where a file has to go keeps it from being written, as a full phone would.
        shelf.reload()
        let inTheWay = [root.appendingPathComponent("projects.json"), shelf.place(of: id).appendingPathComponent("info.json")]
        for place in inTheWay { try? files.removeItem(at: place) }
        for place in inTheWay { try files.createDirectory(at: place.appendingPathComponent("full"), withIntermediateDirectories: true) }
        let game = shelf.addFolder("Game")
        shelf.move(piece: id, to: game)
        shelf.rename(piece: id, to: "Troll")
        shelf.reload()
        #expect(shelf.piece(id)?.title == "Troll" && shelf.piece(id)?.folder == game)
        #expect(PieceShelf(root: root).piece(id)?.title != "Troll", "None of it is on disk yet")
        for place in inTheWay { try? files.removeItem(at: place) }
        shelf.reload()
        let later = PieceShelf(root: root)
        #expect(later.piece(id)?.title == "Troll" && later.piece(id)?.folder == game && later.folder(game)?.name == "Game")
    }

    @Test func aDamagedListOfProjectsIsKept() throws {
        let root = temporaryFolder(), shelf = PieceShelf(root: root)
        shelf.addFolder("Game")
        let file = root.appendingPathComponent("projects.json"), bad = Data("{\"version\":1,\"folders\":[{".utf8)
        try bad.write(to: file)
        PieceShelf(root: root).addFolder("New")
        let kept = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix("Could not open") }
        #expect(kept.count == 1)
        #expect(try Data(contentsOf: root.appendingPathComponent(kept[0])) == bad)
    }
}
