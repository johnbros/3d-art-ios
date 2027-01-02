import Foundation

/// How a piece of art is kept on disk: a folder with `index.json` and one file per mesh.
///
/// Saving writes only meshes that changed, under new names, then replaces the index in one
/// step, then clears out files that are no longer mentioned. Stopping at any moment leaves
/// either the old version or the new one, never a mix.
///
/// The version before the last one is kept as well. Should a battery run out at the worst moment
/// and leave a file half written, that one opens instead.
public actor ArtStore {
    public static let formatName = "art3d"
    public static let formatVersion = 1

    public enum Failure: Error, Equatable {
        case notThisFormat
        /// Made by a later version of the app.
        case tooNew(Int)
        case damaged(String)
        /// More than a phone can hold.
        case tooBig
    }

    /// A moment of the document, safe to hand to another thread.
    public struct Snapshot: Sendable {
        var scene: Scene
        var camera: OrbitCamera
        var time: Double
        var ledger: Exchange.Ledger
        var meshes: [ObjectID: (instance: UUID, revision: UInt64, content: SculptMesh.Snapshot)]
    }

    public struct Loaded: Sendable {
        public var scene: Scene
        public var camera: OrbitCamera
        /// The moment that was being shown, for what moves.
        public var time: Double
        public var meshes: [ObjectID: SculptMesh]
        public var ledger: Exchange.Ledger
        /// Whether the last version was damaged and this is the one before it.
        public var isEarlier = false

        public func makeDocument() -> ArtDocument {
            let document = ArtDocument(scene: scene, meshes: meshes)
            document.ledger = ledger
            return document
        }
    }

    private struct Index: Codable {
        var format: String
        var version: Int
        var scene: Scene
        var camera: OrbitCamera
        var time: Double?
        /// File name for each object that has a mesh.
        var meshFiles: [String: String]
        /// What has gone to Blender and come back.
        var exchanged: Exchange.Ledger?
    }

    private let folder: URL
    private var meshFolder: URL { folder.appendingPathComponent("meshes", isDirectory: true) }
    private var indexFile: URL { folder.appendingPathComponent("index.json") }
    /// The index as it was before the last save.
    private var earlierIndexFile: URL { folder.appendingPathComponent("earlier.json") }
    /// What is already on disk, so an unchanged mesh is not written again.
    private var onDisk: [ObjectID: (instance: UUID, revision: UInt64, file: String)] = [:]
    /// Whether the index on disk opened, or was written here, and so is worth going back to.
    private var isSound = false

    public init(folder: URL) { self.folder = folder }

    public static func snapshot(of document: ArtDocument, camera: OrbitCamera, time: Double = 0) -> Snapshot {
        var scene = document.scene.atRest
        // There is never a shape without its points. If there were, the file wouldn't open, so
        // better to lose the empty name than the piece.
        scene.objects.removeAll { $0.content == .mesh && document.meshes[$0.id] == nil }
        return Snapshot(
            scene: scene, camera: camera, time: time, ledger: document.ledger,
            // What can be made again from something smaller isn't saved.
            meshes: document.meshes.filter { scene[$0.key]?.content == .mesh }
                .mapValues { ($0.instance, $0.revision, $0.snapshot()) })
    }

    /// Returns how many mesh files were written.
    @discardableResult
    public func save(_ snapshot: Snapshot) throws -> Int {
        let files = FileManager.default
        try files.createDirectory(at: meshFolder, withIntermediateDirectories: true)
        var written: [String] = [], isDone = false
        // On a phone that is nearly full, what a save that didn't work leaves behind would take the
        // room the next one needs.
        defer {
            if !isDone { for name in written { try? files.removeItem(at: meshFolder.appendingPathComponent(name)) } }
        }
        var current: [ObjectID: (instance: UUID, revision: UInt64, file: String)] = [:]
        for (id, mesh) in snapshot.meshes {
            if let known = onDisk[id], known.instance == mesh.instance, known.revision == mesh.revision {
                current[id] = known
                continue
            }
            let name = "\(id.uuidString)-\(UUID().uuidString.prefix(8)).mesh"
            try Self.write(MeshFile.encode(mesh.content.makeMesh()), to: meshFolder.appendingPathComponent(name))
            current[id] = (mesh.instance, mesh.revision, name)
            written.append(name)
        }
        let index = Index(
            format: Self.formatName, version: Self.formatVersion, scene: snapshot.scene,
            camera: snapshot.camera, time: snapshot.time == 0 ? nil : snapshot.time,
            meshFiles: Dictionary(uniqueKeysWithValues: current.map { ($0.key.uuidString, $0.value.file) }),
            exchanged: snapshot.ledger.shapes.isEmpty ? nil : snapshot.ledger)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if isSound, let last = try? Data(contentsOf: indexFile) { try Self.write(last, to: earlierIndexFile) }
        let wanted = Set((Array(current.values) + Array(onDisk.values)).map(\.file))
        try Self.write(encoder.encode(index), to: indexFile)
        isDone = true
        onDisk = current
        isSound = true
        for file in (try? files.contentsOfDirectory(atPath: meshFolder.path)) ?? []
        where file.hasSuffix(".draft") || file.hasSuffix(".mesh") && !wanted.contains(file) {
            try? files.removeItem(at: meshFolder.appendingPathComponent(file))
        }
        return written.count
    }

    /// Puts a file in place in one step, and only once all of it has reached the disk.
    static func write(_ data: Data, to place: URL) throws {
        let draft = place.appendingPathExtension("draft")
        do { try data.write(to: draft) } catch {
            try? FileManager.default.removeItem(at: draft)
            throw error
        }
        let file = open(draft.path, O_RDWR)
        guard file >= 0 else { throw CocoaError(.fileWriteUnknown) }
        #if canImport(Darwin)
        let isSafe = fcntl(file, F_FULLFSYNC) == 0 || fsync(file) == 0
        #else
        let isSafe = fsync(file) == 0
        #endif
        close(file)
        guard isSafe, rename(draft.path, place.path) == 0 else {
            try? FileManager.default.removeItem(at: draft)
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// Nil when nothing has been saved here yet.
    public func load() throws -> Loaded? {
        let files = FileManager.default
        guard files.fileExists(atPath: indexFile.path) || files.fileExists(atPath: earlierIndexFile.path) else { return nil }
        do {
            let loaded: Loaded
            do { loaded = try load(indexFile) } catch let error as CocoaError {
                // The phone couldn't read it just now, which says nothing about what is in it.
                guard error.code != .fileReadCorruptFile, let again = try? load(indexFile) else { throw error }
                loaded = again
            }
            isSound = true
            return loaded
        } catch Failure.tooNew(let version) {
            throw Failure.tooNew(version)
        } catch {
            // The next save leaves the one that opened in place, and not the damaged one.
            isSound = false
            guard var loaded = try? load(earlierIndexFile) else { throw error }
            loaded.isEarlier = true
            return loaded
        }
    }

    private func load(_ indexFile: URL) throws -> Loaded {
        let data = try Data(contentsOf: indexFile)
        struct Header: Decodable { var format: String; var version: Int }
        guard let header = try? JSONDecoder().decode(Header.self, from: data),
            header.format == Self.formatName
        else { throw Failure.notThisFormat }
        guard header.version <= Self.formatVersion else { throw Failure.tooNew(header.version) }
        let index: Index
        do { index = try JSONDecoder().decode(Index.self, from: data) } catch {
            throw Failure.damaged("index")
        }

        var meshes: [ObjectID: SculptMesh] = [:]
        onDisk = [:]
        for object in index.scene.objects where object.content == .mesh {
            guard let name = index.meshFiles[object.id.uuidString],
                !name.contains("/"), !name.contains("..")
            else { throw Failure.damaged("mesh list") }
            let mesh = SculptMesh(try MeshFile.decode(
                Data(contentsOf: meshFolder.appendingPathComponent(name))))
            meshes[object.id] = mesh
            onDisk[object.id] = (mesh.instance, mesh.revision, name)
        }
        for object in index.scene.objects {
            if case .drawing(let drawing) = object.content { meshes[object.id] = SculptMesh(drawing.makeMesh()) }
            if object.light != nil { meshes[object.id] = .bulb() }
        }
        return Loaded(
            scene: index.scene, camera: index.camera, time: index.time ?? 0, meshes: meshes, ledger: index.exchanged ?? Exchange.Ledger())
    }
}

/// When to save: in the next short pause, and never long after the first change that isn't
/// saved yet, for someone who works without pausing.
public struct SaveClock: Sendable {
    public static let pause = 1.5, limit = 10.0
    private var since: Double?

    public init() {}

    /// How long to wait after a change, unless another one comes first.
    public mutating func changed(at now: Double) -> Double {
        let first = since ?? now
        since = first
        return max(0, min(Self.pause, Self.limit - (now - first)))
    }

    public mutating func saved() { since = nil }
}

/// One mesh as bytes: a short header, then named blocks. A new kind of data, such as bone
/// weights, becomes a new block, so older files keep opening.
public enum MeshFile {
    static let magic = Array("A3DM".utf8)
    static let version: UInt32 = 1

    private enum Kind: UInt32 { case float = 1, index = 2, byte = 3 }

    public static func encode(_ mesh: Mesh) -> Data {
        var data = Data(magic)
        data.append(version)
        // Only where something shines or is made of brick, so that everything else stays the file it was.
        let hasMore = mesh.surfaces.contains { $0.glow > 0 || $0.pattern > 0 || $0.wear > 0 }
        data.append(UInt32(hasMore ? 6 : 5))
        var flat = [Float]()
        flat.reserveCapacity(mesh.positions.count * 3)
        for p in mesh.positions { flat.append(p.x); flat.append(p.y); flat.append(p.z) }
        add("position", .float, 3, flat, &data)
        add("faceOffset", .index, 1, mesh.faceOffsets, &data)
        add("corner", .index, 1, mesh.corners, &data)
        add("color", .byte, 4, mesh.colors, &data)
        add("surface", .byte, 4, mesh.surfaces.map { PointColor($0.roughness, $0.metallic, $0.mask, $0.clearness) }, &data)
        if hasMore { add("surface2", .byte, 4, mesh.surfaces.map { PointColor($0.glow, $0.pattern, $0.grain, $0.wear) }, &data) }
        return data
    }

    public static func decode(_ data: Data) throws -> Mesh {
        var reader = Reader(data: data)
        guard try reader.bytes(4).elementsEqual(magic) else { throw ArtStore.Failure.notThisFormat }
        let version = try reader.value(UInt32.self)
        guard version <= Self.version else { throw ArtStore.Failure.tooNew(Int(version)) }
        var blocks: [String: Data] = [:]
        for _ in 0..<(try reader.value(UInt32.self)) {
            let name = String(decoding: try reader.bytes(16).prefix { $0 != 0 }, as: UTF8.self)
            _ = try reader.value(UInt32.self)
            _ = try reader.value(UInt32.self)
            let length = try reader.value(UInt64.self)
            let sum = try reader.value(UInt32.self)
            guard length <= UInt64(data.count) else { throw ArtStore.Failure.damaged("length") }
            let block = try reader.bytes(Int(length))
            guard Checksum.crc32(block) == sum else { throw ArtStore.Failure.damaged(name) }
            blocks[name] = block
        }
        func array<T>(_ name: String, _ type: T.Type) throws -> [T] {
            guard let block = blocks[name], block.count % MemoryLayout<T>.stride == 0 else {
                throw ArtStore.Failure.damaged(name)
            }
            return [T](unsafeUninitializedCapacity: block.count / MemoryLayout<T>.stride) { out, n in
                n = block.copyBytes(to: out) / MemoryLayout<T>.stride
            }
        }
        let flat = try array("position", Float.self)
        guard flat.count % 3 == 0 else { throw ArtStore.Failure.damaged("position") }
        var surfaces = try array("surface", PointColor.self).map {
            PointSurface(roughness: $0.x, metallic: $0.y, mask: $0.z, clearness: $0.w)
        }
        if blocks["surface2"] != nil {
            let more = try array("surface2", PointColor.self)
            guard more.count == surfaces.count else { throw ArtStore.Failure.damaged("surface2") }
            for i in more.indices { (surfaces[i].glow, surfaces[i].pattern, surfaces[i].grain, surfaces[i].wear) = (more[i].x, more[i].y, more[i].z, more[i].w) }
        }
        let mesh = Mesh(
            positions: (0..<flat.count / 3).map { Vec3(flat[$0 * 3], flat[$0 * 3 + 1], flat[$0 * 3 + 2]) },
            faceOffsets: try array("faceOffset", UInt32.self),
            corners: try array("corner", UInt32.self),
            colors: try array("color", PointColor.self),
            surfaces: surfaces)
        do { try mesh.validate() } catch { throw ArtStore.Failure.damaged("mesh: \(error)") }
        return mesh
    }

    private static func add<T>(
        _ name: String, _ kind: Kind, _ components: UInt32, _ values: [T], _ data: inout Data
    ) {
        var label = Array(name.utf8)
        label += Array(repeating: 0, count: 16 - label.count)
        data.append(contentsOf: label)
        data.append(kind.rawValue)
        data.append(components)
        values.withUnsafeBytes { raw in
            data.append(UInt64(raw.count))
            data.append(Checksum.crc32(raw))
            data.append(contentsOf: raw)
        }
    }

    private struct Reader {
        let data: Data
        var offset = 0

        mutating func bytes(_ n: Int) throws -> Data {
            guard n >= 0, data.count - offset >= n else { throw ArtStore.Failure.damaged("cut short") }
            defer { offset += n }
            return data.subdata(in: data.startIndex + offset..<data.startIndex + offset + n)
        }

        mutating func value<T: FixedWidthInteger>(_: T.Type) throws -> T {
            try bytes(MemoryLayout<T>.size).withUnsafeBytes { T(littleEndian: $0.loadUnaligned(as: T.self)) }
        }
    }
}

extension Data {
    // Every platform this runs on is little-endian, and the format is too.
    fileprivate mutating func append<T: FixedWidthInteger>(_ v: T) {
        Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) }
    }
}

enum Checksum {
    private static let table: [UInt32] = (0..<256).map { i in
        (0..<8).reduce(UInt32(i)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }

    static func crc32(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
        table.withUnsafeBufferPointer { t in
            var c = UInt32.max
            for b in bytes { c = t[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
            return ~c
        }
    }

    static func crc32(_ data: Data) -> UInt32 { data.withUnsafeBytes { crc32($0) } }
}
