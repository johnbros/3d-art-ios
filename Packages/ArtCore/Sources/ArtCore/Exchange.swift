import Foundation

/// A piece on its way to Blender, or on its way back.
///
/// The file carries each object under the ID it keeps for life, along with fingerprints of
/// every version that has gone across so far. Coming back, those tell which side changed what,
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
        /// What the sender knows has gone across before. Nil for something new.
        public var seen: Seen?

        var place: Place { Place(transform: transform, mirrors: mirrors) }
    }

    /// Where an object is, and whether it has a twin.
    public struct Place: Equatable, Sendable {
        public var transform: Transform
        public var mirrors: Bool

        public init(transform: Transform, mirrors: Bool) { self.transform = transform; self.mirrors = mirrors }
    }

    /// The versions of one object that have gone across, in either direction, latest last.
    /// A shape or a place that is in here is known to the other side, so nothing is lost by
    /// replacing it. One that isn't is work only this side has.
    public struct Seen: Equatable, Sendable {
        public private(set) var meshes: [UInt32] = []
        public private(set) var places: [Place] = []
        private static let limit = 24

        public init(mesh: UInt32, place: Place) { note(mesh: mesh, place: place) }

        init(meshes: [UInt32], places: [Place]) { self.meshes = meshes; self.places = places }

        public mutating func note(mesh: UInt32, place: Place) {
            meshes.removeAll { $0 == mesh }
            meshes.append(mesh)
            places.removeAll { $0 == place }
            places.append(place)
            meshes.removeFirst(max(0, meshes.count - Self.limit))
            places.removeFirst(max(0, places.count - Self.limit))
        }
    }

    /// What has gone across for every object of a piece. Each side keeps its own, outside of
    /// undo, because undoing something here doesn't unsend it.
    public struct Ledger: Equatable, Sendable {
        public internal(set) var shapes: [ObjectID: Seen] = [:]

        public init() {}

        mutating func note(_ id: ObjectID, mesh: UInt32, place: Place) {
            if shapes[id] == nil {
                shapes[id] = Seen(mesh: mesh, place: place)
            } else {
                shapes[id]!.note(mesh: mesh, place: place)
            }
        }
    }

    public var piece: UUID
    public var title: String
    /// How high the floor is, when the piece is a place.
    public var floor: Float?
    public var items: [Item]
    /// Known to the sender and since deleted there.
    public var removed: [ObjectID: Seen]

    private struct Index: Codable {
        struct Entry: Codable {
            var id: String
            var name: String
            /// Three numbers each, and four for the rotation: x, y, z, w.
            var position, rotation, scale: [Float]
            var mirrors: Bool
            var mesh: String
            var seen: Ledger.Entry?
        }
        var format: String
        var version: Int
        var piece: String
        var title: String
        var floor: Float?
        var objects: [Entry]
        var removed: [String: Ledger.Entry]?
    }

    /// A piece nobody here has yet, ready to use. There is nothing to undo in it.
    public func makeDocument() -> ArtDocument {
        var scene = Scene(floor: floor), ledger = Ledger(), meshes: [ObjectID: SculptMesh] = [:]
        for item in items {
            scene.objects.append(SceneObject(
                id: item.id, name: scene.freeName(item.name), transform: item.transform, mirrors: item.mirrors,
                content: .mesh))
            meshes[item.id] = SculptMesh(item.mesh)
            ledger.note(item.id, mesh: Self.fingerprint(item.mesh), place: item.place)
        }
        let document = ArtDocument(scene: scene, meshes: meshes)
        document.ledger = ledger
        return document
    }

    /// A short number that changes whenever the mesh does.
    public static func fingerprint(_ mesh: Mesh) -> UInt32 { Checksum.crc32(MeshFile.encode(mesh)) }

    /// Everything that shows, as a file for the Blender add-on.
    ///
    /// - Parameter ledger: what went across before. What goes now is added to it.
    public static func file(
        piece: UUID, title: String, floor: Float? = nil,
        objects: [(object: SceneObject, mesh: SculptMesh.Snapshot)], ledger: inout Ledger
    ) throws -> Data {
        var files: [(name: String, data: Data)] = []
        var entries: [Index.Entry] = []
        for (object, snapshot) in objects {
            let data = MeshFile.encode(snapshot.makeMesh()), name = "meshes/\(object.id.uuidString).mesh"
            files.append((name, data))
            let seen = ledger.shapes[object.id].map(Ledger.Entry.init)
            let place = Place(transform: object.transform, mirrors: object.mirrors), flat = Ledger.Entry.Spot(place)
            entries.append(Index.Entry(
                id: object.id.uuidString, name: object.name, position: flat.position, rotation: flat.rotation,
                scale: flat.scale, mirrors: object.mirrors, mesh: name, seen: seen))
            ledger.note(object.id, mesh: Checksum.crc32(data), place: place)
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
                mirrors: entry.mirrors, mesh: try MeshFile.decode(file), seen: try entry.seen?.value)
        }
        removed = [:]
        for (key, entry) in index.removed ?? [:] {
            guard let id = UUID(uuidString: key) else { throw ArtStore.Failure.damaged("object list") }
            removed[id] = try entry.value
        }
    }

    fileprivate static func transform(_ p: [Float], _ r: [Float], _ s: [Float]) throws -> Transform {
        guard p.count == 3, r.count == 4, s.count == 3, (p + r + s).allSatisfy({ abs($0) <= Mesh.farthest }) else {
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

    /// Changed in both places since the two last agreed.
    public struct Conflict: Identifiable, Sendable {
        public var id: ObjectID
        public var name: String
        /// Deleted on this side, changed on the other.
        public var isGoneOnPhone: Bool
        public var isGoneInBlender: Bool
        public var keep: Keep
    }

    var exchange: Exchange
    /// How each shape in the file is, to note once the plan is carried out.
    var versions: [ObjectID: UInt32] = [:]
    /// Ready to use, since making them is slow.
    var built: [ObjectID: SculptMesh] = [:]
    /// Objects where only Blender's mesh changed.
    var newMeshes: Set<ObjectID> = []
    var newPlaces: Set<ObjectID> = []
    public internal(set) var added: [ObjectID] = []
    public internal(set) var removed: [ObjectID] = []
    public var conflicts: [Conflict] = []

    /// How many objects Blender's side changes without any question.
    public var changedCount: Int { newMeshes.union(newPlaces).count }
    public var isEmpty: Bool { changedCount == 0 && added.isEmpty && removed.isEmpty && conflicts.isEmpty }

    private enum Outcome { case same, take, ask }

    /// What to do about one thing both sides may have changed.
    ///
    /// - Parameters:
    ///   - mine: how it is here. Nil when it is gone.
    ///   - known: versions this side has sent or received, latest last.
    ///   - told: the same as the other side had it when it made the file.
    private static func compare<V: Equatable>(_ mine: V?, _ theirs: V, known: [V], told: [V]) -> Outcome {
        if mine == theirs { return .same }
        // They still have what this side gave them.
        if theirs == told.last, known.contains(theirs) { return .same }
        if let mine, known.contains(mine) || told.contains(mine) { return .take }
        // They still have what they gave this side.
        if theirs == known.last { return .same }
        return .ask
    }

    /// Works it all out. Slow for big shapes, so it takes nothing tied to one thread.
    public static func make(
        _ exchange: Exchange, scene: Scene, meshes: [ObjectID: SculptMesh.Snapshot], ledger: Exchange.Ledger
    ) -> MergePlan {
        var plan = MergePlan(exchange: exchange)
        for item in exchange.items {
            let version = Exchange.fingerprint(item.mesh)
            plan.versions[item.id] = version
            let known = ledger.shapes[item.id], told = item.seen
            guard let object = scene[item.id], let mesh = meshes[item.id] else {
                // Blender may have saved it before, in a file that never got here.
                guard let known else {
                    plan.added.append(item.id)
                    plan.built[item.id] = SculptMesh(item.mesh)
                    continue
                }
                // It was here once, and someone took it away.
                let outcomes = [
                    compare(nil, version, known: known.meshes, told: told?.meshes ?? []),
                    compare(nil, item.place, known: known.places, told: told?.places ?? []),
                ]
                guard outcomes.contains(.ask) else { continue }
                plan.conflicts.append(.init(
                    id: item.id, name: item.name, isGoneOnPhone: true, isGoneInBlender: false, keep: .blender))
                plan.built[item.id] = SculptMesh(item.mesh)
                continue
            }
            let shape = compare(
                Exchange.fingerprint(mesh.makeMesh()), version, known: known?.meshes ?? [], told: told?.meshes ?? [])
            let place = compare(
                Exchange.Place(transform: object.transform, mirrors: object.mirrors), item.place,
                known: known?.places ?? [], told: told?.places ?? [])
            guard shape != .same || place != .same else { continue }
            if shape != .same || place == .ask { plan.built[item.id] = SculptMesh(item.mesh) }
            if shape == .ask || place == .ask {
                plan.conflicts.append(.init(
                    id: item.id, name: object.name, isGoneOnPhone: false, isGoneInBlender: false, keep: .both))
                continue
            }
            if shape == .take { plan.newMeshes.insert(item.id) }
            if place == .take { plan.newPlaces.insert(item.id) }
        }
        for (id, told) in exchange.removed {
            guard let object = scene[id], let mesh = meshes[id] else { continue }
            let known = ledger.shapes[id]
            let place = Exchange.Place(transform: object.transform, mirrors: object.mirrors)
            let version = Exchange.fingerprint(mesh.makeMesh())
            if (known?.meshes ?? []).contains(version) || told.meshes.contains(version),
                (known?.places ?? []).contains(place) || told.places.contains(place)
            {
                plan.removed.append(id)
            } else {
                plan.conflicts.append(.init(
                    id: id, name: object.name, isGoneOnPhone: false, isGoneInBlender: true, keep: .phone))
            }
        }
        return plan
    }
}

extension ArtDocument {
    public func planMerge(_ exchange: Exchange) -> MergePlan {
        .make(exchange, scene: scene, meshes: meshes.mapValues { $0.snapshot() }, ledger: ledger)
    }

    /// Carries out a plan as one change, which one undo takes back.
    public func merge(_ plan: MergePlan) {
        for item in plan.exchange.items { ledger.note(item.id, mesh: plan.versions[item.id]!, place: item.place) }
        var scene = scene
        var changes: [Change] = []
        func put(_ item: Exchange.Item, as id: ObjectID, name: String) {
            var object = SceneObject(
                id: id, name: name, transform: item.transform, mirrors: item.mirrors, content: .mesh)
            if let old = scene[id] { object.parent = old.parent; object.isVisible = old.isVisible; object.isLocked = old.isLocked; object.source = old.source; object.sourceChanged = old.sourceChanged }
            scene[id] = object
            changes.append(.mesh(id, plan.built[item.id]!))
        }
        func remove(_ id: ObjectID) {
            scene[id] = nil
            for i in scene.objects.indices where scene.objects[i].parent == id { scene.objects[i].parent = nil }
            changes.append(.mesh(id, nil))
        }
        let items = Dictionary(uniqueKeysWithValues: plan.exchange.items.map { ($0.id, $0) })
        for id in plan.newMeshes where scene[id] != nil {
            changes.append(.mesh(id, plan.built[id]!))
            // Whatever it was before, what comes back is points and faces.
            scene[id]!.content = .mesh
        }
        for id in plan.newPlaces {
            scene[id]?.transform = items[id]!.transform
            scene[id]?.mirrors = items[id]!.mirrors
        }
        for id in plan.added { put(items[id]!, as: id, name: scene.freeName(items[id]!.name)) }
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

// MARK: The ledger in files

extension Exchange.Ledger: Codable {
    /// One shape's history, in the form both the exchange file and the saved piece use.
    struct Entry: Codable {
        struct Spot: Codable {
            /// Three numbers each, and four for the rotation: x, y, z, w.
            var position, rotation, scale: [Float]
            var mirrors: Bool

            init(_ p: Exchange.Place) {
                let t = p.transform
                position = [t.position.x, t.position.y, t.position.z]
                rotation = [t.rotation.x, t.rotation.y, t.rotation.z, t.rotation.w]
                scale = [t.scale.x, t.scale.y, t.scale.z]
                mirrors = p.mirrors
            }
        }
        var meshes: [UInt32]
        var places: [Spot]

        init(_ seen: Exchange.Seen) {
            meshes = seen.meshes
            places = seen.places.map(Spot.init)
        }

        var value: Exchange.Seen {
            get throws {
                Exchange.Seen(meshes: meshes, places: try places.map {
                    Exchange.Place(
                        transform: try Exchange.transform($0.position, $0.rotation, $0.scale), mirrors: $0.mirrors)
                })
            }
        }
    }

    public init(from decoder: any Decoder) throws {
        for (key, entry) in try decoder.singleValueContainer().decode([String: Entry].self) {
            if let id = UUID(uuidString: key) { shapes[id] = try entry.value }
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(Dictionary(uniqueKeysWithValues: shapes.map { ($0.key.uuidString, Entry($0.value)) }))
    }
}
