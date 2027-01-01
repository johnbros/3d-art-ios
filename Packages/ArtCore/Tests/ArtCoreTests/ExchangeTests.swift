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

    /// What Blender would send back after changing a shape there.
    private func reshape(_ e: inout Exchange, _ i: Int) {
        e.items[i].mesh.positions[0].x += 1
        e.items[i].meshVersion.advance()
    }

    private func remove(_ e: inout Exchange, _ i: Int) {
        let gone = e.items.remove(at: i)
        e.removed[gone.id] = .init(mesh: gone.meshVersion, place: gone.placeVersion)
    }

    private func nudge(_ d: ArtDocument, _ id: ObjectID) {
        var mesh = d.meshes[id]!.makeMesh()
        mesh.positions[3].y += 0.25
        d.perform(.mesh(id, SculptMesh(mesh)))
    }

    @Test func aFileComesBackExactlyAndChangesNothing() throws {
        let d = document()
        let e = try send(d)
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
        var e = try send(d)
        reshape(&e, 1)
        e.items[1].transform.position.y = 4
        e.items[1].placeVersion.advance()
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
        var e = try send(d)
        reshape(&e, 0)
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
            var e = try send(d)
            reshape(&e, 0)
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
        var e = try send(d)
        remove(&e, 1)
        e.items.append(.init(
            id: UUID(), name: "Ball", transform: .identity, mirrors: false,
            mesh: StartingShape.block.makeMesh(detail: 3)))
        let plan = d.planMerge(e)
        #expect(plan.added.count == 1 && plan.removed == [horn] && plan.conflicts.isEmpty)
        d.merge(plan)
        #expect(d.scene.objects.map(\.name) == ["Ball", "Ball 2"] && d.meshes.count == 2)
        d.merge(d.planMerge(e))
        #expect(d.scene.objects.count == 2)
    }

    @Test func deletingOnOneSideAndChangingOnTheOtherAsks() throws {
        let d = document(), horn = d.scene.objects[1].id
        var e = try send(d)
        remove(&e, 1)
        nudge(d, horn)
        let plan = d.planMerge(e)
        #expect(plan.conflicts.first?.isGoneInBlender == true && plan.conflicts.first?.keep == .phone)
        d.merge(plan)
        #expect(d.meshes[horn] != nil)
    }

    private func box(_ id: UUID = UUID()) -> Exchange.Item {
        .init(id: id, name: "Hat", transform: .identity, mirrors: false, mesh: StartingShape.block.makeMesh(detail: 3))
    }

    @Test func aShapeMadeInBlenderIsSafeOnceItIsSculptedHere() throws {
        let d = document(), hat = box()
        var e = try send(d)
        e.items.append(hat)
        #expect(d.planMerge(e).added == [hat.id])
        d.merge(d.planMerge(e))
        nudge(d, hat.id)
        let mine = d.meshes[hat.id]!.makeMesh()
        // Blender sends again with something else changed. The hat there is as it was.
        reshape(&e, 0)
        let again = d.planMerge(e)
        #expect(again.conflicts.isEmpty && again.added.isEmpty && again.changedCount == 1)
        d.merge(again)
        #expect(d.meshes[hat.id]!.makeMesh() == mine)
        // Now the hat changed there too.
        reshape(&e, 2)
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
        var e = try send(d)
        for _ in 0..<3 {
            reshape(&e, 0)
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

    /// The phone and Blender both work on, and each opens the file the other made before that.
    @Test func filesThatCrossAskAndLoseNothing() throws {
        let d = document(), ball = d.scene.objects[0].id
        var e = try send(d)
        nudge(d, ball)
        _ = try send(d)
        reshape(&e, 0)
        #expect(d.planMerge(e).conflicts.map(\.id) == [ball])
        // Deleted there, without having seen the newest.
        var f = e
        remove(&f, 0)
        #expect(d.planMerge(f).conflicts.map(\.isGoneInBlender) == [true] && d.planMerge(f).removed.isEmpty)
    }

    @Test func workThatOnlyReachedTheOtherSideIsSafe() throws {
        // Blender was closed without saving after it made a file, and went on from before.
        let d = document(), ball = d.scene.objects[0].id
        let first = try send(d)
        var lost = first, next = first
        reshape(&lost, 0)
        d.merge(d.planMerge(lost))
        for _ in 0..<2 { reshape(&next, 0) }
        #expect(d.planMerge(next).conflicts.map(\.id) == [ball])
    }

    @Test func goingBackToAnEarlierShapeIsAChangeLikeAnyOther() throws {
        let d = document(), ball = d.scene.objects[0].id, was = d.meshes[ball]!.makeMesh()
        var e = try send(d)
        reshape(&e, 0)
        d.merge(d.planMerge(e))
        e.items[0].mesh = was
        e.items[0].meshVersion.advance()
        #expect(d.planMerge(e).changedCount == 1)
        d.merge(d.planMerge(e))
        #expect(d.meshes[ball]!.makeMesh() == was)
        // And from here: nothing in an older file brings back what was undone.
        nudge(d, ball)
        let old = try send(d)
        d.undo()
        _ = try send(d)
        #expect(d.planMerge(old).isEmpty)
    }

    @Test func manyFilesThatNobodyOpenedChangeNothing() throws {
        let d = document(), ball = d.scene.objects[0].id
        let e = try send(d)
        for _ in 0..<60 { nudge(d, ball); _ = try send(d) }
        #expect(d.planMerge(e).isEmpty)
    }

    @Test func anAnswerAboutADeletionHolds() throws {
        let d = document(), horn = d.scene.objects[1].id
        var e = try send(d)
        remove(&e, 1)
        nudge(d, horn)
        d.merge(d.planMerge(e))
        #expect(d.meshes[horn] != nil && d.planMerge(e).isEmpty)
        // Deleted here, changed there, and left out.
        let p = document(), ball = p.scene.objects[0].id
        var f = try send(p)
        var scene = p.scene
        scene[ball] = nil
        p.perform(.group([.mesh(ball, nil), .scene(scene)]))
        reshape(&f, 0)
        var plan = p.planMerge(f)
        #expect(plan.conflicts.map(\.isGoneOnPhone) == [true])
        plan.conflicts[0].keep = .phone
        p.merge(plan)
        #expect(p.meshes[ball] == nil && p.planMerge(f).isEmpty)
    }

    @Test func whatWasUndoneHereStaysUndoneOnceItIsSent() throws {
        let d = document(), ball = d.scene.objects[0].id, horn = d.scene.objects[1].id
        let was = d.meshes[ball]!.makeMesh()
        var e = try send(d)
        reshape(&e, 0)
        remove(&e, 1)
        e.items.append(box())
        d.merge(d.planMerge(e))
        #expect(d.scene.objects.count == 2 && d.meshes[horn] == nil)
        d.undo()
        #expect(d.meshes[ball]!.makeMesh() == was && d.scene.objects.count == 2)
        // The same file again brings it all in again.
        let again = d.planMerge(e)
        #expect(again.changedCount == 1 && again.added.count == 1 && again.removed == [horn] && again.conflicts.isEmpty)
        d.redo()
        #expect(d.planMerge(e).isEmpty)
        d.undo()
        // Once the phone has sent how it is without them, that is the newest.
        let back = try send(d)
        #expect(back.items[0].meshVersion.includes(e.items[0].meshVersion.id))
        #expect(back.items[1].meshVersion.includes(e.removed[horn]!.gone))
        #expect(back.removed.keys.first == e.items[1].id)
        #expect(d.planMerge(e).isEmpty)
    }

    @Test func deletionsGoAcrossButHiddenShapesDont() throws {
        let d = document(), ball = d.scene.objects[0].id, horn = d.scene.objects[1].id
        _ = try send(d)
        var scene = d.scene
        scene[horn] = nil
        d.perform(.group([.mesh(horn, nil), .scene(scene)]))
        #expect(try Array(send(d).removed.keys) == [horn])
        let data = try Exchange.file(piece: piece, title: "T", objects: [], hidden: [ball], ledger: &d.ledger)
        #expect(try Array(Exchange(reading: data).removed.keys) == [horn])
        d.undo()
        let e = try send(d)
        #expect(e.removed.isEmpty && e.items.count == 2)
    }

    @Test func aFileCantNameTheSameMeshTwice() throws {
        let d = document()
        let data = try Exchange.file(
            piece: piece, title: "T", objects: d.scene.objects.map { ($0, d.meshes[$0.id]!.snapshot()) }, ledger: &d.ledger)
        var files = try Archive.unpack(data)
        let ids = d.scene.objects.map(\.id.uuidString)
        files["exchange.json"] = Data(String(decoding: files["exchange.json"]!, as: UTF8.self)
            .replacing("meshes\\/\(ids[1])", with: "meshes\\/\(ids[0])").utf8)
        #expect(throws: (any Error).self) { try Exchange(reading: Archive.pack(files.map { ($0.key, $0.value) })) }
    }

    @Test func aConflictAnsweredOnceIsNotAskedAgain() throws {
        let d = document(), ball = d.scene.objects[0].id
        var e = try send(d)
        reshape(&e, 0)
        nudge(d, ball)
        var plan = d.planMerge(e)
        plan.conflicts[0].keep = .phone
        d.merge(plan)
        #expect(d.planMerge(e).isEmpty)
    }

    @Test func blenderWorkThatIsOlderThanThePhonesIsLeftAlone() throws {
        let d = document(), ball = d.scene.objects[0].id
        let e = try send(d)
        nudge(d, ball)
        _ = try send(d)
        // Blender never opened the second one, and changed nothing.
        #expect(d.planMerge(e).isEmpty)
    }

    @Test func theLedgerIsSavedAndANewPieceStartsWithNothingToUndo() async throws {
        let d = document()
        let e = try send(d)
        let new = e.makeDocument()
        #expect(!new.canUndo && new.scene.objects.count == 2 && new.planMerge(e).isEmpty)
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
