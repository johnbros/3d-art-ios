import Foundation
import Testing

@testable import ArtCore

@Suite struct DocumentTests {
    private func sculpt(_ document: ArtDocument, _ direction: Vec3, _ kind: BrushKind = .build) {
        let id = document.scene.objects[0].id
        let stroke = SculptStroke(on: document.meshes[id]!, brush: .standard(kind), mirror: false)
        for _ in 0..<4 { stroke.apply(dabOnBall(direction)) }
        if let delta = stroke.finish() { document.record(delta, on: id) }
    }

    private func content(_ d: ArtDocument) -> [ObjectID: Mesh] { d.meshes.mapValues { $0.makeMesh() } }

    @Test func aCopyOfACopyCountsOn() {
        var scene = Scene()
        for _ in 0..<3 { scene.objects.append(SceneObject(name: scene.freeName(scene.objects.last?.name ?? "Ball"), content: .mesh)) }
        #expect(scene.objects.map(\.name) == ["Ball", "Ball 2", "Ball 3"])
    }

    @Test func undoAndRedoWalkThroughEveryState() {
        let document = ArtDocument(shape: .ball, detail: 20)
        let id = document.scene.objects[0].id
        var dice = Dice(state: 2)
        var states = [(content(document), document.scene)]
        for i in 0..<12 {
            switch i % 4 {
            case 3:
                document.perform(.mesh(id, SculptMesh(StartingShape.egg.makeMesh(detail: 10 + i))))
            case 2:
                var scene = document.scene
                scene[id]?.name = "Name \(i)"
                document.perform(.scene(scene))
            default: sculpt(document, dice.direction())
            }
            states.append((content(document), document.scene))
        }
        for i in (0..<12).reversed() {
            document.undo()
            #expect(content(document) == states[i].0 && document.scene == states[i].1)
        }
        #expect(!document.canUndo)
        for i in 1...12 {
            document.redo()
            #expect(content(document) == states[i].0 && document.scene == states[i].1)
        }
        #expect(!document.canRedo)
    }

    @Test func aNewChangeDropsRedo() {
        let document = ArtDocument(shape: .ball, detail: 12)
        sculpt(document, Vec3(0, 0, 1))
        document.undo()
        #expect(document.canRedo)
        sculpt(document, Vec3(1, 0, 0))
        #expect(!document.canRedo)
    }

    @Test func undoMemoryHasALimit() {
        let document = ArtDocument(shape: .ball, detail: 32)
        document.undoByteLimit = 200_000
        for i in 0..<30 { sculpt(document, Vec3(Float(i % 5) - 2, 1, 1)) }
        #expect(document.undoByteCount <= 200_000)
        #expect(document.canUndo)
    }

    @Test func groupsUndoTogether() {
        let document = ArtDocument(shape: .ball, detail: 8)
        let before = (content(document), document.scene)
        let object = SceneObject(name: "Second", content: .mesh)
        document.perform(.group([
            .mesh(object.id, SculptMesh(StartingShape.block.makeMesh(detail: 4))),
            .scene(Scene(objects: document.scene.objects + [object])),
        ]))
        #expect(document.meshes.count == 2)
        document.undo()
        #expect(content(document) == before.0 && document.scene == before.1)
    }

    @Test func childrenFollowTheirParents() {
        let parent = SceneObject(
            name: "Parent",
            transform: Transform(
                position: Vec3(1, 0, 0), rotation: Quat(angle: .pi / 2, axis: Vec3(0, 1, 0)),
                scale: Vec3(2, 2, 2)), content: .group)
        let child = SceneObject(
            name: "Child", parent: parent.id, transform: Transform(position: Vec3(0, 0, 1)), content: .mesh)
        let scene = Scene(objects: [parent, child])
        let m = scene.worldMatrix(of: child.id)
        #expect((m.transformPoint(.zero) - Vec3(3, 0, 0)).length < 1e-5)
        #expect((m.affineInverse.transformPoint(Vec3(3, 0, 0))).length < 1e-5)
    }

    @Test func aLoopOfParentsEnds() {
        var a = SceneObject(name: "A", content: .group), b = SceneObject(name: "B", content: .group)
        a.parent = b.id
        b.parent = a.id
        #expect(Scene(objects: [a, b]).worldMatrix(of: a.id) == .identity)
    }

    @Test func motionEasesBetweenKeys() {
        let id = ObjectID()
        var track = Motion.Track(object: id, keys: [
            .init(time: 2, transform: Transform(position: Vec3(4, 0, 0), rotation: Quat(angle: 2, axis: Vec3(0, 1, 0)))),
            .init(time: 0, transform: .identity),
        ])
        #expect(track.transform(at: -1) == .identity)
        #expect(track.transform(at: 9)?.position.x == 4)
        let middle = track.transform(at: 1)!
        #expect(abs(middle.position.x - 2) < 1e-5)
        #expect((middle.rotation.rotate(Vec3(1, 0, 0)) - Quat(angle: 1, axis: Vec3(0, 1, 0)).rotate(Vec3(1, 0, 0))).length < 1e-4)
        #expect(track.transform(at: 0.1)!.position.x < 0.1)
        track.set(.init(time: 2, transform: .identity))
        #expect(track.keys.count == 2)
        #expect(track.transform(at: 1) == .identity)
    }
}

@Suite struct FileTests {
    private func document() -> ArtDocument {
        let document = ArtDocument(shape: .egg, detail: 12)
        var scene = document.scene
        scene.objects.append(SceneObject(
            name: "Key light", transform: Transform(position: Vec3(1, 2, 3)),
            content: .light(Light(shape: .sun, color: Vec3(1, 0.9, 0.8)))))
        scene.objects.append(SceneObject(name: "Line", content: .drawing(Drawing(lines: [
            .init(points: [.init(position: .zero, radius: 0.1)], color: PointColor(1, 2, 3, 4))
        ]))))
        scene.objects.append(SceneObject(name: "Camera", content: .camera(Lens())))
        scene.motion.tracks = [.init(object: scene.objects[0].id, keys: [.init(time: 0, transform: .identity)])]
        document.perform(.scene(scene))
        return document
    }

    @Test func savingAndOpeningKeepsEverything() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let document = document()
        let camera = OrbitCamera(target: Vec3(1, 2, 3), distance: 4, yaw: 1, pitch: 0.5)
        #expect(try await ArtStore(folder: folder).load() == nil)
        try await ArtStore(folder: folder).save(ArtStore.snapshot(of: document, camera: camera))
        let loaded = try await ArtStore(folder: folder).load()!
        #expect(loaded.scene == document.scene && loaded.camera == camera)
        // A drawing's solid is made again from its lines, and everything else comes from a file.
        let line = loaded.scene.objects.first { $0.name == "Line" }!.id
        #expect(loaded.meshes[line]?.pointCount ?? 0 > 0)
        #expect(loaded.meshes.filter { $0.key != line && loaded.scene[$0.key]?.light == nil }.mapValues { $0.makeMesh() }
            == document.meshes.mapValues { $0.makeMesh() })
    }

    private func stroke(_ document: ArtDocument, _ id: ObjectID) {
        let stroke = SculptStroke(on: document.meshes[id]!, brush: .standard(.inflate), mirror: false)
        stroke.apply(.init(center: Vec3(0, 1.1, 0), normal: Vec3(0, 1, 0), radius: 0.4))
        document.record(stroke.finish()!, on: id)
    }

    /// As when the battery runs out while saving.
    @Test(arguments: ["index", "mesh", "both gone"]) func aDamagedVersionGivesWayToTheOneBefore(what: String) async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let document = document(), id = document.scene.objects[0].id
        func save(_ store: ArtStore) async throws { try await store.save(ArtStore.snapshot(of: document, camera: OrbitCamera())) }
        func damage() throws {
            let index = folder.appendingPathComponent("index.json")
            if what == "mesh" {
                let names = try JSONSerialization.jsonObject(with: Data(contentsOf: index)) as! [String: Any]
                let name = (names["meshFiles"] as! [String: String])[id.uuidString]!
                let file = folder.appendingPathComponent("meshes/" + name)
                try Data(contentsOf: file).prefix(200).write(to: file)
            } else if what == "index" {
                try Data(contentsOf: index).prefix(300).write(to: index)
            } else {
                try FileManager.default.removeItem(at: index)
            }
        }
        let store = ArtStore(folder: folder)
        try await save(store)
        let first = document.meshes[id]!.positions
        stroke(document, id)
        #expect(document.meshes[id]!.positions != first)
        try await save(store)
        #expect(try await ArtStore(folder: folder).load()!.isEarlier == false)
        try damage()
        let second = ArtStore(folder: folder), back = try await second.load()!
        #expect(back.isEarlier && back.meshes[id]!.positions == first)
        // Carrying on from there saves over the damage, and can lose its last version in turn.
        try await save(second)
        #expect(try await ArtStore(folder: folder).load()!.isEarlier == false)
        try damage()
        #expect(try await ArtStore(folder: folder).load()!.meshes[id]!.positions == first)
    }

    @Test func undoGivesMemoryBackWhenItRunsShort() {
        let document = document(), id = document.scene.objects[0].id
        for _ in 0..<12 { stroke(document, id) }
        let all = document.undoByteCount
        document.forgetUndo(past: all / 2)
        #expect(document.undoByteCount <= all / 2 && document.stepCount > 2)
        document.forgetUndo(past: 0)
        #expect(document.stepCount == 1)
        document.undo()
        #expect(!document.canUndo && document.canRedo)
        // What could be redone takes up memory as well.
        document.forgetUndo(past: 0)
        #expect(document.undoByteCount == 0 && !document.canRedo)
    }

    @Test func aSaveThatFailsLeavesNothingBehind() async throws {
        let folder = temporaryFolder(), files = FileManager.default
        defer { try? files.removeItem(at: folder) }
        let document = document(), id = document.scene.objects[0].id, store = ArtStore(folder: folder)
        try await store.save(ArtStore.snapshot(of: document, camera: OrbitCamera()))
        // A folder in the way keeps the index from being written.
        let wall = folder.appendingPathComponent("index.json.draft")
        try files.createDirectory(at: wall, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: wall.appendingPathComponent("x"))
        let before = try files.contentsOfDirectory(atPath: folder.appendingPathComponent("meshes").path)
        stroke(document, id)
        await #expect(throws: (any Error).self) { try await store.save(ArtStore.snapshot(of: document, camera: OrbitCamera())) }
        #expect(try files.contentsOfDirectory(atPath: folder.appendingPathComponent("meshes").path) == before)
        try? files.removeItem(at: wall)
        #expect(try await store.save(ArtStore.snapshot(of: document, camera: OrbitCamera())) == 1)
        #expect(try await ArtStore(folder: folder).load()!.meshes[id]!.positions == document.meshes[id]!.positions)
    }

    @Test func onlyChangedMeshesAreWrittenAndOldFilesGo() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let document = document(), store = ArtStore(folder: folder)
        let id = document.scene.objects[0].id
        #expect(try await store.save(ArtStore.snapshot(of: document, camera: OrbitCamera())) == 1)
        #expect(try await store.save(ArtStore.snapshot(of: document, camera: OrbitCamera())) == 0)
        stroke(document, id)
        #expect(try await store.save(ArtStore.snapshot(of: document, camera: OrbitCamera())) == 1)
        let files = try FileManager.default.contentsOfDirectory(
            atPath: folder.appendingPathComponent("meshes").path)
        // The one in use, and the one from before in case this one turns out damaged.
        #expect(files.count == 2)
        for _ in 0..<2 {
            stroke(document, id)
            try await store.save(ArtStore.snapshot(of: document, camera: OrbitCamera()))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("meshes").path).count == 2)
        // A store that has just opened the file knows it is already saved.
        let second = ArtStore(folder: folder)
        let loaded = try await second.load()!
        let again = ArtDocument(scene: loaded.scene, meshes: loaded.meshes)
        #expect(try await second.save(ArtStore.snapshot(of: again, camera: loaded.camera)) == 0)
    }

    @Test func damagedFilesAreReportedNotTrusted() throws {
        let good = MeshFile.encode(StartingShape.block.makeMesh(detail: 3))
        #expect(throws: Never.self) { try MeshFile.decode(good) }
        for length in stride(from: 0, to: good.count, by: 97) {
            #expect(throws: (any Error).self) { try MeshFile.decode(good.prefix(length)) }
        }
        var dice = Dice(state: 8)
        for _ in 0..<300 {
            var bad = good
            bad[Int.random(in: 0..<bad.count, using: &dice)] ^= UInt8.random(in: 1...255, using: &dice)
            // Flipped bits in a block's label can be harmless; nothing may crash, and
            // whatever opens must be sound.
            if let mesh = try? MeshFile.decode(bad) { #expect(throws: Never.self) { try mesh.validate() } }
        }
    }

    @Test func laterVersionsAndStrangersAreRefused() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("index.json")
        try Data(#"{"format":"art3d","version":99}"#.utf8).write(to: file)
        await #expect(throws: ArtStore.Failure.tooNew(99)) { try await ArtStore(folder: folder).load() }
        try Data(#"{"hello":1}"#.utf8).write(to: file)
        await #expect(throws: ArtStore.Failure.notThisFormat) { try await ArtStore(folder: folder).load() }
    }

    @Test func meshNamesCannotLeaveTheFolder() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ArtStore(folder: folder)
        try await store.save(ArtStore.snapshot(of: document(), camera: OrbitCamera()))
        let file = folder.appendingPathComponent("index.json")
        var index = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        index["meshFiles"] = (index["meshFiles"] as! [String: String]).mapValues { _ in "../../secret" }
        try JSONSerialization.data(withJSONObject: index).write(to: file)
        await #expect(throws: ArtStore.Failure.damaged("mesh list")) { try await store.load() }
    }

    @Test func checksumMatchesTheStandard() {
        #expect(Checksum.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
    }

    @Test func someoneWhoNeverPausesIsSavedEveryTenSeconds() {
        var clock = SaveClock(), due = Double.infinity, saves: [Double] = []
        for i in 0..<3000 {
            let now = Double(i) / 60
            if now >= due { saves.append(now); clock.saved() }
            due = now + clock.changed(at: now)
        }
        #expect(saves.count == 4)
        #expect(zip([0] + saves, saves).allSatisfy { $1 - $0 < 10.1 })
        // And in the first short pause of someone who does.
        clock.saved()
        #expect(clock.changed(at: 100) == SaveClock.pause)
        #expect(clock.changed(at: 101) == SaveClock.pause)
        #expect(abs(clock.changed(at: 109.5) - 0.5) < 1e-9)
    }
}
