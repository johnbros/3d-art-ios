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
            piece: piece, title: "Test", floor: 0.5, objects: d.scene.objects.map { ($0, d.meshes[$0.id]!.snapshot()) }))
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
        var e = try send(d)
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
            var e = try send(d)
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
        var e = try send(d)
        let gone = e.items.remove(at: 1)
        e.removed[horn] = gone.sent
        e.items.append(.init(
            id: UUID(), name: "Ball", transform: .identity, mirrors: false,
            mesh: StartingShape.block.makeMesh(detail: 3), sent: nil))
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
        let gone = e.items.remove(at: 1)
        e.removed[horn] = gone.sent
        nudge(d, horn)
        let plan = d.planMerge(e)
        #expect(plan.conflicts.first?.isGoneInBlender == true && plan.conflicts.first?.keep == .phone)
        d.merge(plan)
        #expect(d.meshes[horn] != nil)
    }

    @Test func damagedAndStrangeFilesAreRefused() throws {
        let d = document()
        let data = try Exchange.file(
            piece: piece, title: "T", objects: d.scene.objects.map { ($0, d.meshes[$0.id]!.snapshot()) })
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
