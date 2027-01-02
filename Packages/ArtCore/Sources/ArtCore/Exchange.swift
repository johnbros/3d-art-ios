import Foundation

/// A piece on its way to Blender, or on its way back.
///
/// The file carries each object under the ID it keeps for life. Every version of its shape and
/// of its place has a name of its own and lists the versions it was made from. A version can be
/// replaced only by one that was made from it, so an edit on one side never silently replaces
/// an edit on the other, however the files cross.
public struct Exchange: Sendable {
    public static let formatName = "art3d-exchange"
    public static let formatVersion = 1
    /// For a whole file. One shape has a limit of its own.
    static let triangleLimit = 8_000_000

    public struct Item: Sendable {
        public var id: ObjectID
        public var name: String
        public var transform: Transform
        public var mirrors: Bool
        public var mesh: Mesh
        public var meshVersion = Version()
        public var placeVersion = Version()

        var place: Place { Place(transform: transform, mirrors: mirrors) }
    }

    /// Where an object is, and whether it has a twin.
    public struct Place: Equatable, Sendable {
        public var transform: Transform
        public var mirrors: Bool

        public init(transform: Transform, mirrors: Bool) { self.transform = transform; self.mirrors = mirrors }
    }

    /// The name of one version of something, and of the ones it was made from.
    public struct Version: Equatable, Codable, Sendable {
        public private(set) var id: String
        /// Latest last. The oldest are forgotten after a long time, which can lead to a
        /// question too many but never to one too few.
        public private(set) var seen: [String] = []
        private static let limit = 200

        public init(id: String = Self.newName()) { self.id = id }

        public static func newName() -> String {
            String(UInt64.random(in: 0...UInt64.max), radix: 36)
        }

        func includes(_ other: String) -> Bool { id == other || seen.contains(other) }

        /// Call after a change.
        public mutating func advance() {
            let old = id
            id = Self.newName()
            add([old])
        }

        /// From here on this counts as made from the other, too.
        mutating func join(_ other: Version) { add(other.seen + [other.id]) }

        mutating func add(_ names: [String]) {
            let new = Set(names)
            seen = seen.filter { !new.contains($0) } + names.filter { $0 != id }
            seen.removeFirst(max(0, seen.count - Self.limit))
        }
    }

    /// One shape as it was when it last went across or was last compared, in either direction.
    public struct Known: Equatable, Sendable {
        public internal(set) var mesh: Version
        public internal(set) var place: Version
        var print: UInt32
        var spot: Place
        /// The name of its deletion, once it is gone from here.
        var gone: String?
        /// Names of versions that came here and were taken back with undo. What is here now
        /// counts as made after them once it is sent, and not before, so that opening the same
        /// file again still brings them in.
        var undone = Undone()
        /// All of it was undone, so it was never here.
        var isUndone = false

        struct Undone: Equatable, Codable, Sendable { var mesh: [String] = [], place: [String] = [] }

        init(mesh: Version = Version(), place: Version = Version(), print: UInt32, spot: Place) {
            self.mesh = mesh; self.place = place; self.print = print; self.spot = spot
        }

        init(_ item: Item, print: UInt32) {
            self.init(mesh: item.meshVersion, place: item.placeVersion, print: print, spot: item.place)
        }

        /// Gives what changed since a new name.
        mutating func update(print new: UInt32, spot newSpot: Place) {
            if new != print { mesh.advance(); print = new }
            if newSpot != spot { place.advance(); spot = newSpot }
            // It was deleted and came back.
            if let gone { mesh.add([gone]); place.add([gone]) }
            gone = nil
            isUndone = false
        }

        /// Call when it is about to be sent.
        mutating func outdateUndone() {
            if !undone.mesh.isEmpty { mesh.advance(); mesh.add(undone.mesh) }
            if !undone.place.isEmpty { place.advance(); place.add(undone.place) }
            undone = Undone()
        }

        /// What undo leaves, given what was known before undoing.
        mutating func takeBack(_ later: Known) {
            func lost(_ now: Version, _ later: Version) -> [String] { (later.seen + [later.id]).filter { !now.includes($0) } }
            let gone = later.gone == self.gone ? [] : [later.gone].compactMap(\.self)
            undone.mesh = later.undone.mesh + lost(mesh, later.mesh) + gone
            undone.place = later.undone.place + lost(place, later.place) + gone
        }

        mutating func join(_ other: (mesh: Version, place: Version)) { mesh.join(other.mesh); place.join(other.place) }
    }

    /// What this side knows about every shape of a piece that ever went across.
    public struct Ledger: Equatable, Sendable {
        public internal(set) var shapes: [ObjectID: Known] = [:]

        public init() {}

        /// What to go back to when a merge is undone.
        func takingBack(_ later: Ledger) -> Ledger {
            var result = self
            for (id, known) in later.shapes where known != shapes[id] {
                if result.shapes[id] == nil {
                    result.shapes[id] = known
                    result.shapes[id]!.isUndone = true
                } else {
                    result.shapes[id]!.takeBack(known)
                }
            }
            return result
        }

        /// Starts from a version with a name of one's own, for tests.
        public mutating func begin(_ id: ObjectID, mesh: Mesh, place: Place, version: String) {
            shapes[id] = Known(
                mesh: Version(id: version), place: Version(id: version), print: Exchange.fingerprint(mesh), spot: place)
        }

        mutating func update(_ id: ObjectID, print: UInt32, spot: Place) -> Known {
            if shapes[id] == nil { shapes[id] = Known(print: print, spot: spot) } else { shapes[id]!.update(print: print, spot: spot) }
            return shapes[id]!
        }
    }

    /// A shape the sender deleted, and the last it knew of it.
    public struct Removal: Codable, Sendable {
        public var mesh, place: Version
        public var gone: String

        public init(mesh: Version, place: Version, gone: String = Version.newName()) {
            self.mesh = mesh; self.place = place; self.gone = gone
        }
    }

    public var piece: UUID
    public var title: String
    /// How high the floor is, when the piece is a place.
    public var floor: Float?
    public var items: [Item]
    /// Known to the sender and since deleted there.
    public var removed: [ObjectID: Removal]

    private struct Index: Codable {
        struct Entry: Codable {
            var id: String
            var name: String
            /// Three numbers each, and four for the rotation: x, y, z, w.
            var position, rotation, scale: [Float]
            var mirrors: Bool
            var mesh: String
            var meshVersion, placeVersion: Version
        }
        var format: String
        var version: Int
        var piece: String
        var title: String
        var floor: Float?
        var objects: [Entry]
        var removed: [String: Removal]?
    }

    /// A piece nobody here has yet, ready to use. There is nothing to undo in it.
    public func makeDocument() -> ArtDocument {
        var scene = Scene(floor: floor), ledger = Ledger(), meshes: [ObjectID: SculptMesh] = [:]
        for item in items {
            scene.objects.append(SceneObject(
                id: item.id, name: scene.freeName(item.name), transform: item.transform, mirrors: item.mirrors,
                content: .mesh))
            meshes[item.id] = SculptMesh(item.mesh)
            ledger.shapes[item.id] = Known(item, print: Self.fingerprint(item.mesh))
        }
        let document = ArtDocument(scene: scene, meshes: meshes)
        document.ledger = ledger
        return document
    }

    /// A short number that changes whenever the mesh does.
    public static func fingerprint(_ mesh: Mesh) -> UInt32 { Checksum.crc32(MeshFile.encode(mesh)) }

    /// Everything that shows, as a file for the Blender add-on.
    ///
    /// - Parameter hidden: shapes that are still here, but not sent.
    /// - Parameter ledger: what went across before. Whatever changed since gets a new name in it.
    public static func file(
        piece: UUID, title: String, floor: Float? = nil,
        objects: [(object: SceneObject, mesh: SculptMesh.Snapshot)], hidden: [ObjectID] = [], ledger: inout Ledger
    ) throws -> Data {
        var files: [(name: String, data: Data)] = []
        var entries: [Index.Entry] = []
        for (object, snapshot) in objects {
            let data = MeshFile.encode(snapshot.makeMesh()), name = "meshes/\(object.id.uuidString).mesh"
            files.append((name, data))
            let place = Place(transform: object.transform, mirrors: object.mirrors), flat = Ledger.Entry.Spot(place)
            _ = ledger.update(object.id, print: Checksum.crc32(data), spot: place)
            ledger.shapes[object.id]!.outdateUndone()
            let known = ledger.shapes[object.id]!
            entries.append(Index.Entry(
                id: object.id.uuidString, name: object.name, position: flat.position, rotation: flat.rotation,
                scale: flat.scale, mirrors: object.mirrors, mesh: name, meshVersion: known.mesh, placeVersion: known.place))
        }
        var removed: [String: Removal] = [:]
        for id in Set(ledger.shapes.keys).subtracting(objects.map(\.object.id)).subtracting(hidden) {
            let gone = ledger.shapes[id]!.gone ?? Version.newName()
            ledger.shapes[id]!.gone = gone
            ledger.shapes[id]!.isUndone = false
            removed[id.uuidString] = Removal(mesh: ledger.shapes[id]!.mesh, place: ledger.shapes[id]!.place, gone: gone)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let index = Index(
            format: formatName, version: formatVersion, piece: piece.uuidString, title: title, floor: floor,
            objects: entries, removed: removed)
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
        var seen = Set<ObjectID>(), used = Set<String>(), triangles = 0
        items = try index.objects.map { entry in
            guard let id = UUID(uuidString: entry.id), seen.insert(id).inserted, used.insert(entry.mesh).inserted,
                let file = files[entry.mesh]
            else { throw ArtStore.Failure.damaged("object list") }
            let mesh = try MeshFile.decode(file)
            triangles += mesh.triangleCount
            guard triangles <= Self.triangleLimit else { throw ArtStore.Failure.tooBig }
            return Item(
                id: id, name: entry.name,
                transform: try Self.transform(entry.position, entry.rotation, entry.scale),
                mirrors: entry.mirrors, mesh: mesh, meshVersion: entry.meshVersion, placeVersion: entry.placeVersion)
        }
        removed = [:]
        for (key, entry) in index.removed ?? [:] {
            guard let id = UUID(uuidString: key), !seen.contains(id) else { throw ArtStore.Failure.damaged("object list") }
            removed[id] = entry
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
    /// What will be known once the plan is carried out, apart from the conflicts.
    var ledger: Exchange.Ledger
    /// How each shape in the file is.
    var prints: [ObjectID: UInt32] = [:]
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

    private static func compare(_ mine: Exchange.Version, _ theirs: Exchange.Version, isSame: Bool) -> Outcome {
        if isSame { return .same }
        switch (theirs.includes(mine.id), mine.includes(theirs.id)) {
        case (true, false): return .take
        // Theirs is older.
        case (false, true): return .same
        default: return .ask
        }
    }

    /// Works it all out. Slow for big shapes, so it takes nothing tied to one thread.
    public static func make(
        _ exchange: Exchange, scene: Scene, meshes: [ObjectID: SculptMesh.Snapshot], ledger: Exchange.Ledger
    ) -> MergePlan {
        var plan = MergePlan(exchange: exchange, ledger: ledger)
        for item in exchange.items {
            let id = item.id, print = Exchange.fingerprint(item.mesh)
            plan.prints[id] = print
            guard let object = scene[id], let mesh = meshes[id] else {
                if var known = ledger.shapes[id], !known.isUndone {
                    // It was here once, and someone took it away.
                    let gone = known.gone ?? Exchange.Version.newName()
                    known.gone = gone
                    plan.ledger.shapes[id] = known
                    if !item.meshVersion.includes(gone), !item.placeVersion.includes(gone) {
                        if known.mesh.includes(item.meshVersion.id), known.place.includes(item.placeVersion.id) { continue }
                        plan.conflicts.append(.init(
                            id: id, name: item.name, isGoneOnPhone: true, isGoneInBlender: false, keep: .blender))
                        plan.built[id] = SculptMesh(item.mesh)
                        continue
                    }
                }
                plan.added.append(id)
                plan.built[id] = SculptMesh(item.mesh)
                plan.ledger.shapes[id] = Exchange.Known(item, print: print)
                continue
            }
            let mine = plan.ledger.update(
                id, print: Exchange.fingerprint(mesh.makeMesh()),
                spot: Exchange.Place(transform: object.transform, mirrors: object.mirrors))
            let shape = compare(mine.mesh, item.meshVersion, isSame: mine.print == print)
            let place = compare(mine.place, item.placeVersion, isSame: mine.spot == item.place)
            if shape == .ask || place == .ask {
                plan.built[id] = SculptMesh(item.mesh)
                plan.conflicts.append(.init(
                    id: id, name: object.name, isGoneOnPhone: false, isGoneInBlender: false, keep: .both))
                continue
            }
            if shape == .take {
                plan.newMeshes.insert(id)
                plan.built[id] = SculptMesh(item.mesh)
            }
            if place == .take { plan.newPlaces.insert(id) }
            plan.settle(item, takesMesh: shape == .take, takesPlace: place == .take)
        }
        for (id, theirs) in exchange.removed {
            guard let object = scene[id], let mesh = meshes[id] else { continue }
            let mine = plan.ledger.update(
                id, print: Exchange.fingerprint(mesh.makeMesh()),
                spot: Exchange.Place(transform: object.transform, mirrors: object.mirrors))
            // Kept on purpose, after that.
            if mine.mesh.includes(theirs.gone) || mine.place.includes(theirs.gone) { continue }
            if theirs.mesh.includes(mine.mesh.id), theirs.place.includes(mine.place.id) {
                plan.removed.append(id)
                plan.ledger.shapes[id]!.gone = theirs.gone
            } else {
                plan.conflicts.append(.init(
                    id: id, name: object.name, isGoneOnPhone: false, isGoneInBlender: true, keep: .phone))
            }
        }
        return plan
    }

    /// Writes down what was made of one shape, so nobody has to be asked about it again.
    fileprivate mutating func settle(_ item: Exchange.Item, takesMesh: Bool, takesPlace: Bool) {
        guard let mine = ledger.shapes[item.id] else { return }
        var new = mine
        if takesMesh { new.mesh = item.meshVersion; new.print = prints[item.id]! }
        if takesPlace { new.place = item.placeVersion; new.spot = item.place }
        new.join(takesMesh ? (mine.mesh, takesPlace ? mine.place : item.placeVersion)
            : (item.meshVersion, takesPlace ? mine.place : item.placeVersion))
        if let gone = new.gone, takesMesh { new.mesh.add([gone]); new.place.add([gone]); new.gone = nil }
        ledger.shapes[item.id] = new
    }

    /// The same for the questions, once they are answered.
    fileprivate mutating func settleConflicts(_ items: [ObjectID: Exchange.Item]) {
        for conflict in conflicts {
            if let item = items[conflict.id] {
                let takes = conflict.keep == .blender || conflict.isGoneOnPhone && conflict.keep == .both
                settle(item, takesMesh: takes, takesPlace: takes)
            } else if let theirs = exchange.removed[conflict.id] {
                ledger.shapes[conflict.id]?.join((theirs.mesh, theirs.place))
                if conflict.keep == .blender {
                    ledger.shapes[conflict.id]?.gone = theirs.gone
                } else {
                    ledger.shapes[conflict.id]?.mesh.add([theirs.gone])
                }
            }
        }
    }
}

extension ArtDocument {
    public func planMerge(_ exchange: Exchange) -> MergePlan {
        .make(exchange, scene: scene, meshes: meshes.mapValues { $0.snapshot() }, ledger: ledger)
    }

    /// Carries out a plan as one change, which one undo takes back.
    public func merge(_ plan: MergePlan) {
        var plan = plan
        let items = Dictionary(uniqueKeysWithValues: plan.exchange.items.map { ($0.id, $0) })
        plan.settleConflicts(items)
        var scene = scene
        var changes: [Change] = []
        func put(_ item: Exchange.Item, as id: ObjectID, name: String) {
            var object = SceneObject(
                id: id, name: name, transform: item.transform, mirrors: item.mirrors, content: .mesh)
            if let old = scene[id] { object.parent = old.parent; object.isVisible = old.isVisible; object.isLocked = old.isLocked; object.source = old.source; object.sourceChanged = old.sourceChanged; object.stretch = old.stretch; object.skeleton = old.skeleton; object.repeats = old.repeats }
            scene[id] = object
            changes.append(.mesh(id, plan.built[item.id]!))
        }
        func remove(_ id: ObjectID) {
            scene[id] = nil
            for i in scene.objects.indices where scene.objects[i].parent == id { scene.objects[i].parent = nil }
            changes.append(.mesh(id, nil))
        }
        for id in plan.newMeshes where scene[id] != nil {
            changes.append(.mesh(id, plan.built[id]!))
            // Whatever it was before, what comes back is points and faces.
            scene[id]!.content = .mesh
            (scene[id]!.arch, scene[id]!.meets, scene[id]!.filling, scene[id]!.parts) = (nil, nil, nil, nil)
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
        guard !changes.isEmpty || scene != self.scene else {
            ledger = plan.ledger
            return
        }
        // Undone together, so that opening the same file again brings it all in again.
        perform(.group(changes + [.scene(scene), .ledger(plan.ledger)]))
    }
}

// MARK: The ledger in files

extension Exchange.Ledger: Codable {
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
        var mesh, place: Exchange.Version
        var print: UInt32
        var spot: Spot
        var gone: String?
        var undone: Exchange.Known.Undone?
        var isUndone: Bool?

        init(_ known: Exchange.Known) {
            undone = known.undone == .init() ? nil : known.undone
            isUndone = known.isUndone ? true : nil
            mesh = known.mesh; place = known.place; print = known.print; gone = known.gone
            spot = Spot(known.spot)
        }

        var value: Exchange.Known {
            get throws {
                var known = Exchange.Known(mesh: mesh, place: place, print: print, spot: Exchange.Place(
                    transform: try Exchange.transform(spot.position, spot.rotation, spot.scale), mirrors: spot.mirrors))
                known.gone = gone
                known.undone = undone ?? .init()
                known.isUndone = isUndone ?? false
                return known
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
