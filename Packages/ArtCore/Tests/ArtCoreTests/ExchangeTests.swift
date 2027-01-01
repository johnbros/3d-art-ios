import Foundation
import Testing

@testable import ArtCore

@Suite struct ExchangeTests {
    private let piece = UUID()

    private func document() -> ArtDocument {
        let d = ArtDocument(shape: .ball, detail: 8)
        var scene = d.scene
        let horn = SceneObject(
            name: "Horn", transform: Transform(
                position: Vec3(0.5, 1.1, 0), rotation: Quat(angle: 0.3, axis: Vec3(1, 2, 3)), scale: Vec3(0.2, 0.4, 0.2)),
            content: .mesh)
        scene.objects.append(horn)
        d.perform(.group([.mesh(horn.id, SculptMesh(StartingShape.cone.makeMesh(detail: 6))), .scene(scene)]))
        return d
    }

    private func send(_ d: ArtDocument) throws -> Exchange {
        try Exchange(reading: Exchange.file(
            piece: piece, title: "Test", floor: 0.5, objects: d.scene.objects.map { ($0, d.meshes[$0.id]!.snapshot()) },
            ledger: &d.ledger))
    }

    /// What Blender would send back, having opened what was sent: everything it knows has
    /// gone across.
    private func blender(_ e: Exchange) -> Exchange {
        var e = e
        for i in e.items.indices {
            let item = e.items[i], mesh = Exchange.fingerprint(item.mesh)
            let place = Exchange.Place(transform: item.transform, mirrors: item.mirrors)
            if e.items[i].seen == nil { e.items[i].seen = .init(mesh: mesh, place: place) }
            else { e.items[i].seen!.note(mesh: mesh, place: place) }
        }
        return e
    }

    private func nudge(_ d: ArtDocument, _ id: ObjectID) {
        var mesh = d.meshes[id]!.makeMesh()
        mesh.positions[3].y += 0.25
        d.perform(.mesh(id, SculptMesh(mesh)))
    }

    @Test func aFileComesBackExactlyAndChangesNothing() throws {
        let d = document()
        let e = blender(try send(d))
        #expect(e.floor == 0.5)
        #expect(e.piece == piece && e.title == "Test" && e.items.count == 2 && e.removed.isEmpty)
        for item in e.items {
            #expect(item.mesh == d.meshes[item.id]!.makeMesh())
            #expect(item.transform == d.scene[item.id]!.transform)
        }
        let plan = d.planMerge(e)
        #expect(plan.isEmpty)
        let revision = d.revision
        d.merge(plan)
        #expect(d.revision == revision)
    }

    @Test func changesOnDifferentObjectsAreBothKept() throws {
        let d = document(), ball = d.scene.objects[0].id, horn = d.scene.objects[1].id
        var e = blender(try send(d))
        e.items[1].mesh.positions[0].x += 1
        e.items[1].transform.position.y = 4
        nudge(d, ball)
        let mine = d.meshes[ball]!.makeMesh()
        let plan = d.planMerge(e)
        #expect(plan.conflicts.isEmpty && plan.changedCount == 1)
        d.merge(plan)
        #expect(d.meshes[ball]!.makeMesh() == mine)
        #expect(d.meshes[horn]!.makeMesh() == e.items[1].mesh && d.scene[horn]!.transform.position.y == 4)
        d.undo()
        #expect(d.scene[horn]!.transform.position.y == 1.1 && d.meshes[ball]!.makeMesh() == mine)
    }

    @Test func aMoveHereAndAShapeThereFitTogether() throws {
        let d = document(), ball = d.scene.objects[0].id
        var e = blender(try send(d))
        e.items[0].mesh.positions[0].x += 1
        var scene = d.scene
        scene.objects[0].transform.position.z = 3
        d.perform(.scene(scene))
        let plan = d.planMerge(e)
        #expect(plan.conflicts.isEmpty)
        d.merge(plan)
        #expect(d.scene[ball]!.transform.position.z == 3 && d.meshes[ball]!.makeMesh() == e.items[0].mesh)
    }

    @Test func theSameShapeChangedTwiceKeepsBothUnlessTold() throws {
        for keep in [MergePlan.Keep.both, .phone, .blender] {
            let d = document(), ball = d.scene.objects[0].id
            var e = blender(try send(d))
            e.items[0].mesh.positions[0].x += 1
            nudge(d, ball)
            let mine = d.meshes[ball]!.makeMesh()
            var plan = d.planMerge(e)
            #expect(plan.conflicts.map(\.id) == [ball] && plan.conflicts[0].keep == .both)
            plan.conflicts[0].keep = keep
            d.merge(plan)
            #expect(d.scene.objects.count == (keep == .both ? 3 : 2))
            #expect(d.meshes[ball]!.makeMesh() == (keep == .blender ? e.items[0].mesh : mine))
            if keep == .both { #expect(d.scene.objects[2].name == "Ball from Blender") }
            // Keeping the phone's changes nothing, so there is nothing to take back.
            if keep == .phone { continue }
            d.undo()
            #expect(d.scene.objects.count == 2 && d.meshes.count == 2 && d.meshes[ball]!.makeMesh() == mine)
        }
    }

    @Test func thingsMadeAndDeletedInBlenderFollow() throws {
        let d = document(), horn = d.scene.objects[1].id
        var e = blender(try send(d))
        let gone = e.items.remove(at: 1)
        e.removed[horn] = gone.seen
        e.items.append(.init(
            id: UUID(), name: "Ball", transform: .identity, mirrors: false,
            mesh: StartingShape.block.makeMesh(detail: 3), seen: nil))
        let plan = d.planMerge(e)
        #expect(plan.added.count == 1 && plan.removed == [horn] && plan.conflicts.isEmpty)
        d.merge(plan)
        #expect(d.scene.objects.map(\.name) == ["Ball", "Ball 2"] && d.meshes.count == 2)
        d.merge(d.planMerge(e))
        #expect(d.scene.objects.count == 2)
    }

    @Test func deletingOnOneSideAndChangingOnTheOtherAsks() throws {
        let d = document(), horn = d.scene.objects[1].id
        var e = blender(try send(d))
        let gone = e.items.remove(at: 1)
        e.removed[horn] = gone.seen
        nudge(d, horn)
        let plan = d.planMerge(e)
        #expect(plan.conflicts.first?.isGoneInBlender == true && plan.conflicts.first?.keep == .phone)
        d.merge(plan)
        #expect(d.meshes[horn] != nil)
    }

    private func box(_ id: UUID = UUID()) -> Exchange.Item {
        .init(id: id, name: "Hat", transform: .identity, mirrors: false, mesh: StartingShape.block.makeMesh(detail: 3), seen: nil)
    }

    @Test func aShapeMadeInBlenderIsSafeOnceItIsSculptedHere() throws {
        let d = document(), hat = box()
        var e = blender(try send(d))
        e.items.append(hat)
        #expect(d.planMerge(e).added == [hat.id])
        d.merge(d.planMerge(e))
        nudge(d, hat.id)
        let mine = d.meshes[hat.id]!.makeMesh()
        // Blender sends again with something else changed. The hat there is as it was.
        e.items[0].mesh.positions[0].x += 1
        let again = d.planMerge(e)
        #expect(again.conflicts.isEmpty && again.added.isEmpty && again.changedCount == 1)
        d.merge(again)
        #expect(d.meshes[hat.id]!.makeMesh() == mine)
        // Now the hat changed there too.
        e.items[2].mesh.positions[0].x += 1
        #expect(d.planMerge(e).conflicts.map(\.id) == [hat.id])
        // Deleted here, it stays away until it changes there.
        var scene = d.scene
        scene[hat.id] = nil
        d.perform(.group([.mesh(hat.id, nil), .scene(scene)]))
        e.items[2] = hat
        #expect(d.planMerge(e).isEmpty)
    }

    @Test func secondAndThirdTripsAskNothingWhenOnlyBlenderChanged() throws {
        let d = document(), ball = d.scene.objects[0].id
        var e = blender(try send(d))
        for _ in 0..<3 {
            e.items[0].mesh.positions[0].x += 1
            let plan = d.planMerge(e)
            #expect(plan.conflicts.isEmpty && plan.changedCount == 1)
            d.merge(plan)
            #expect(d.meshes[ball]!.makeMesh() == e.items[0].mesh)
            #expect(d.planMerge(e).isEmpty)
        }
        // Undone here, the same file brings it in again.
        d.undo()
        #expect(d.planMerge(e).changedCount == 1)
    }

    @Test func aConflictAnsweredOnceIsNotAskedAgain() throws {
        let d = document(), ball = d.scene.objects[0].id
        var e = blender(try send(d))
        e.items[0].mesh.positions[0].x += 1
        nudge(d, ball)
        var plan = d.planMerge(e)
        plan.conflicts[0].keep = .phone
        d.merge(plan)
        #expect(d.planMerge(e).isEmpty)
    }

    @Test func blenderWorkThatIsOlderThanThePhonesIsLeftAlone() throws {
        let d = document(), ball = d.scene.objects[0].id
        let e = blender(try send(d))
        nudge(d, ball)
        _ = try send(d)
        // Blender never opened the second one, and changed nothing.
        #expect(d.planMerge(e).isEmpty)
    }

    @Test func theLedgerIsSavedAndANewPieceStartsWithNothingToUndo() async throws {
        let d = document()
        let e = try send(d)
        let new = e.makeDocument()
        #expect(!new.canUndo && new.scene.objects.count == 2 && new.planMerge(blender(e)).isEmpty)
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try await ArtStore(folder: folder).save(ArtStore.snapshot(of: d, camera: OrbitCamera()))
        #expect(try await ArtStore(folder: folder).load()!.makeDocument().ledger == d.ledger)
    }

    @Test func hugeNumbersAndSharedBytesAreRefused() throws {
        let d = document(), id = d.scene.objects[0].id
        var mesh = d.meshes[id]!.makeMesh()
        mesh.positions[0].x = 1e20
        #expect(throws: (any Error).self) { try MeshFile.decode(MeshFile.encode(mesh)) }
        // Two names for the same bytes.
        let zip = Archive.pack([("a", Data(repeating: 1, count: 4000)), ("b", Data(repeating: 1, count: 4000))])
        #expect(try Archive.unpack(zip).count == 2)
        var bad = zip
        let second = bad.range(of: Data([0x50, 0x4b, 1, 2]), options: .backwards)!.lowerBound
        bad.replaceSubrange(second + 42..<second + 46, with: [0, 0, 0, 0])
        bad = bad.prefix(0) + bad[..<4200] + bad[(second - 47)...]
        #expect(throws: (any Error).self) { try Archive.unpack(bad) }
    }

    @Test func damagedAndStrangeFilesAreRefused() throws {
        let d = document()
        let data = try Exchange.file(
            piece: piece, title: "T", objects: d.scene.objects.map { ($0, d.meshes[$0.id]!.snapshot()) },
            ledger: &d.ledger)
        #expect(throws: (any Error).self) { try Exchange(reading: data.prefix(data.count / 2)) }
        #expect(throws: (any Error).self) { try Exchange(reading: Data("hello".utf8)) }
        #expect(throws: (any Error).self) { try Exchange(reading: Data()) }
        var dice = Dice(state: 4)
        for _ in 0..<40 {
            var bad = data
            bad[Int.random(in: 0..<bad.count, using: &dice)] ^= 0x55
            // Either it is refused or the damage was in padding. It must never crash.
            _ = try? Exchange(reading: bad)
        }
        #expect(throws: ArtStore.Failure.notThisFormat) { try Exchange(reading: Archive.pack([("a", Data([1]))])) }
    }
}
