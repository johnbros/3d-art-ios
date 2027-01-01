import Foundation

/// A piece on its way to Blender, or on its way back.
///
/// The file carries each object under the ID it keeps for life, along with a fingerprint of
/// how it was when it was sent. Coming back, the fingerprint tells which side changed what,
/// so an edit on one side never silently replaces an edit on the other.
public struct Exchange: Sendable {
    public static let formatName = "art3d-exchange"
    public static let formatVersion = 1

    public struct Item: Sendable {
        public var id: ObjectID
        public var name: String
        public var transform: Transform
        public var mirrors: Bool
        public var mesh: Mesh
        /// How it was when it left the phone. Nil for something made in Blender.
        public var sent: Sent?
    }

    /// Enough to tell whether an object changed.
    public struct Sent: Equatable, Codable, Sendable {
        public var mesh: UInt32
        public var transform: Transform

        public init(mesh: UInt32, transform: Transform) { self.mesh = mesh; self.transform = transform }
    }

    public var piece: UUID
    public var title: String
    /// How high the floor is, when the piece is a place.
    public var floor: Float?
    public var items: [Item]
    /// Sent from the phone and since deleted in Blender, with how each was when sent.
    public var removed: [ObjectID: Sent]

    private struct Index: Codable {
        struct Entry: Codable {
            var id: String
            var name: String
            /// Three numbers each, and four for the rotation: x, y, z, w.
            var position, rotation, scale: [Float]
            var mirrors: Bool
            var mesh: String
            var sent: Origin?
        }
        struct Origin: Codable {
            var mesh: UInt32
            var position, rotation, scale: [Float]
        }
        var format: String
        var version: Int
        var piece: String
        var title: String
        var floor: Float?
        var objects: [Entry]
        var removed: [String: Origin]?
    }

    /// The same file as if everything in it had just been made, for opening it where nothing
    /// of it exists yet.
    public var asNew: Exchange {
        var copy = self
        for i in copy.items.indices { copy.items[i].sent = nil }
        copy.removed = [:]
        return copy
    }

    /// A short number that changes whenever the mesh does.
    public static func fingerprint(_ mesh: Mesh) -> UInt32 { Checksum.crc32(MeshFile.encode(mesh)) }

    /// Everything that shows, as a file for the Blender add-on.
    public static func file(
        piece: UUID, title: String, floor: Float? = nil,
        objects: [(object: SceneObject, mesh: SculptMesh.Snapshot)]
    ) throws -> Data {
        var files: [(name: String, data: Data)] = []
        var entries: [Index.Entry] = []
        for (object, snapshot) in objects {
            let data = MeshFile.encode(snapshot.makeMesh()), name = "meshes/\(object.id.uuidString).mesh"
            files.append((name, data))
            let origin = origin(Sent(mesh: Checksum.crc32(data), transform: object.transform))
            entries.append(Index.Entry(
                id: object.id.uuidString, name: object.name, position: origin.position,
                rotation: origin.rotation, scale: origin.scale, mirrors: object.mirrors, mesh: name, sent: origin))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let index = Index(
            format: formatName, version: formatVersion, piece: piece.uuidString, title: title, floor: floor,
            objects: entries, removed: nil)
        return Archive.pack([("exchange.json", try encoder.encode(index))] + files)
    }

    public init(reading data: Data) throws {
        let files = try Archive.unpack(data)
        struct Header: Decodable { var format: String; var version: Int }
        guard let json = files["exchange.json"],
            let header = try? JSONDecoder().decode(Header.self, from: json), header.format == Self.formatName
        else { throw ArtStore.Failure.notThisFormat }
        guard header.version <= Self.formatVersion else { throw ArtStore.Failure.tooNew(header.version) }
        guard let index = try? JSONDecoder().decode(Index.self, from: json),
            let piece = UUID(uuidString: index.piece)
        else { throw ArtStore.Failure.damaged("index") }
        self.piece = piece
        title = index.title
        floor = index.floor
        var seen = Set<ObjectID>()
        items = try index.objects.map { entry in
            guard let id = UUID(uuidString: entry.id), seen.insert(id).inserted, let file = files[entry.mesh]
            else { throw ArtStore.Failure.damaged("object list") }
            return Item(
                id: id, name: entry.name,
                transform: try Self.transform(entry.position, entry.rotation, entry.scale),
                mirrors: entry.mirrors, mesh: try MeshFile.decode(file), sent: try entry.sent.map(Self.sent))
        }
        removed = [:]
        for (key, origin) in index.removed ?? [:] {
            guard let id = UUID(uuidString: key) else { throw ArtStore.Failure.damaged("object list") }
            removed[id] = try Self.sent(origin)
        }
    }

    private static func origin(_ s: Sent) -> Index.Origin {
        let t = s.transform
        return Index.Origin(
            mesh: s.mesh, position: [t.position.x, t.position.y, t.position.z],
            rotation: [t.rotation.x, t.rotation.y, t.rotation.z, t.rotation.w],
            scale: [t.scale.x, t.scale.y, t.scale.z])
    }

    private static func sent(_ o: Index.Origin) throws -> Sent {
        Sent(mesh: o.mesh, transform: try transform(o.position, o.rotation, o.scale))
    }

    private static func transform(_ p: [Float], _ r: [Float], _ s: [Float]) throws -> Transform {
        guard p.count == 3, r.count == 4, s.count == 3, (p + r + s).allSatisfy(\.isFinite) else {
            throw ArtStore.Failure.damaged("position")
        }
        return Transform(
            position: Vec3(p[0], p[1], p[2]), rotation: Quat(x: r[0], y: r[1], z: r[2], w: r[3]),
            scale: Vec3(s[0], s[1], s[2]))
    }
}

// MARK: Coming back

/// What bringing a file back would do, worked out before anything changes.
public struct MergePlan: Sendable {
    public enum Keep: Sendable { case phone, blender, both }

    /// Changed in both places since it was sent.
    public struct Conflict: Identifiable, Sendable {
        public var id: ObjectID
        public var name: String
        /// Deleted on this side, changed on the other.
        public var isGoneOnPhone: Bool
        public var isGoneInBlender: Bool
        public var keep: Keep
    }

    var exchange: Exchange
    /// Objects where only Blender's mesh changed.
    var newMeshes: Set<ObjectID> = []
    var newTransforms: Set<ObjectID> = []
    public internal(set) var added: [ObjectID] = []
    public internal(set) var removed: [ObjectID] = []
    public var conflicts: [Conflict] = []

    /// How many objects Blender's side changes without any question.
    public var changedCount: Int { newMeshes.union(newTransforms).count }
    public var isEmpty: Bool { changedCount == 0 && added.isEmpty && removed.isEmpty && conflicts.isEmpty }
}

extension ArtDocument {
    public func planMerge(_ exchange: Exchange) -> MergePlan {
        var plan = MergePlan(exchange: exchange)
        for item in exchange.items {
            guard let sent = item.sent else {
                plan.added.append(item.id)
                continue
            }
            let meshChanged = Exchange.fingerprint(item.mesh) != sent.mesh
            let moved = item.transform != sent.transform
            guard let object = scene[item.id], let mesh = meshes[item.id] else {
                if meshChanged || moved {
                    plan.conflicts.append(.init(
                        id: item.id, name: item.name, isGoneOnPhone: true, isGoneInBlender: false, keep: .blender))
                }
                continue
            }
            let meshChangedHere = Exchange.fingerprint(mesh.makeMesh()) != sent.mesh
            let movedHere = object.transform != sent.transform
            if (meshChanged && meshChangedHere) || (moved && movedHere) {
                plan.conflicts.append(.init(
                    id: item.id, name: object.name, isGoneOnPhone: false, isGoneInBlender: false, keep: .both))
                continue
            }
            if meshChanged { plan.newMeshes.insert(item.id) }
            if moved { plan.newTransforms.insert(item.id) }
        }
        for (id, sent) in exchange.removed {
            guard let object = scene[id], let mesh = meshes[id] else { continue }
            if Exchange.fingerprint(mesh.makeMesh()) == sent.mesh, object.transform == sent.transform {
                plan.removed.append(id)
            } else {
                plan.conflicts.append(.init(
                    id: id, name: object.name, isGoneOnPhone: false, isGoneInBlender: true, keep: .phone))
            }
        }
        return plan
    }

    /// Carries out a plan as one change, which one undo takes back.
    public func merge(_ plan: MergePlan) {
        var scene = scene
        var changes: [Change] = []
        func put(_ item: Exchange.Item, as id: ObjectID, name: String) {
            var object = SceneObject(
                id: id, name: name, transform: item.transform, mirrors: item.mirrors, content: .mesh)
            if let old = scene[id] { object.parent = old.parent; object.isVisible = old.isVisible; object.isLocked = old.isLocked; object.source = old.source; object.sourceChanged = old.sourceChanged }
            scene[id] = object
            changes.append(.mesh(id, SculptMesh(item.mesh)))
        }
        func remove(_ id: ObjectID) {
            scene[id] = nil
            for i in scene.objects.indices where scene.objects[i].parent == id { scene.objects[i].parent = nil }
            changes.append(.mesh(id, nil))
        }
        let items = Dictionary(uniqueKeysWithValues: plan.exchange.items.map { ($0.id, $0) })
        for id in plan.newMeshes { changes.append(.mesh(id, SculptMesh(items[id]!.mesh))) }
        for id in plan.newTransforms { scene[id]?.transform = items[id]!.transform }
        for id in plan.added {
            // The same file opened twice brings nothing new the second time.
            put(items[id]!, as: id, name: scene[id]?.name ?? scene.freeName(items[id]!.name))
        }
        plan.removed.forEach(remove)
        for conflict in plan.conflicts {
            switch (conflict.keep, items[conflict.id]) {
            case (.phone, _): break
            case (.blender, let item?): put(item, as: item.id, name: conflict.name)
            case (.blender, nil): remove(conflict.id)
            case (.both, let item?):
                if conflict.isGoneOnPhone {
                    put(item, as: item.id, name: conflict.name)
                } else {
                    put(item, as: ObjectID(), name: scene.freeName("\(conflict.name) from Blender"))
                }
            case (.both, nil): break
            }
        }
        guard !changes.isEmpty || scene != self.scene else { return }
        perform(.group(changes + [.scene(scene)]))
    }
}
