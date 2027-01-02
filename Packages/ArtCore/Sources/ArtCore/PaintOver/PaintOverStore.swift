import Foundation

/// The view of a scene that a painting was made over, to be able to take the same picture again.
public struct PaintOverView: Equatable, Codable, Sendable {
    public var camera: OrbitCamera
    public var shape: PictureShape
    public var size: Vec2
    public var topInset: Float
    public var bottomInset: Float

    public init(camera: OrbitCamera, shape: PictureShape, viewport: Viewport) {
        self.camera = camera; self.shape = shape
        size = viewport.size; topInset = viewport.topInset; bottomInset = viewport.bottomInset
    }

    public var viewport: Viewport { Viewport(size: size, topInset: topInset, bottomInset: bottomInset) }
}

/// Keeps the paintings of one piece in a folder beside it. Each has a folder of its own, with one
/// file per layer, and is saved the way pieces are: new files first, then the list in one step,
/// then the old files go.
public actor PaintOverStore {
    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: UUID
        public var changed: Date
        /// A small picture of it, as a JPEG.
        public var thumbnail: URL
    }

    public struct Snapshot: Sendable {
        let state: PaintOver.State
        let view: PaintOverView?
    }

    private struct Index: Codable {
        static let latest = 1
        struct Layer: Codable {
            var id: UUID
            var name: String
            var opacity: Float
            var isVisible: Bool
            var isBrushwork: Bool
            var file: String
        }
        var version = latest
        var picture: String
        var map: String?
        var view: PaintOverView?
        var layers: [Layer]
        var current: UUID
    }

    private let folder: URL
    private var indexFile: URL { folder.appendingPathComponent("painting.json") }
    /// What is on disk already, by what it was made from, so that only what changed is written.
    private var onDisk: [ObjectIdentifier: String] = [:]
    private var layersOnDisk: [UUID: (tiles: [ObjectIdentifier?], file: String)] = [:]
    /// Keeps the things named above from making way for others with the same identity.
    private var held: PaintOver.State?

    public init(folder: URL) { self.folder = folder }

    /// Where the paintings of a piece are.
    public static func place(in piece: URL) -> URL { piece.appendingPathComponent("paintings", isDirectory: true) }

    public static func place(of id: UUID, in piece: URL) -> URL {
        place(in: piece).appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// The paintings of a piece, newest first.
    public static func list(in piece: URL) -> [Entry] {
        let files = FileManager.default
        return ((try? files.contentsOfDirectory(at: place(in: piece), includingPropertiesForKeys: nil)) ?? []).compactMap { folder in
            guard let id = UUID(uuidString: folder.lastPathComponent),
                let about = try? files.attributesOfItem(atPath: folder.appendingPathComponent("painting.json").path),
                let changed = about[.modificationDate] as? Date
            else { return nil }
            return Entry(id: id, changed: changed, thumbnail: folder.appendingPathComponent("small.jpg"))
        }
        .sorted { $0.changed > $1.changed }
    }

    /// When the picture under a painting was taken.
    public static func taken(of id: UUID, in piece: URL) -> Date? {
        struct Only: Decodable { var picture: String }
        let folder = place(of: id, in: piece)
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("painting.json")),
            let name = try? JSONDecoder().decode(Only.self, from: data).picture, !name.contains("/"),
            let about = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
        else { return nil }
        return about[.modificationDate] as? Date
    }

    public static func delete(_ id: UUID, in piece: URL) { try? FileManager.default.removeItem(at: place(of: id, in: piece)) }

    public static func snapshot(of painting: PaintOver, view: PaintOverView?) -> Snapshot {
        Snapshot(state: painting.beforeStroke ?? painting.state, view: view)
    }

    // MARK: Saving

    /// - Returns: how many files were written.
    @discardableResult
    public func save(_ snapshot: Snapshot, makesThumbnail: (@Sendable (FlatPicture) -> Data?)? = nil) throws -> Int {
        let files = FileManager.default, state = snapshot.state
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        var written: [String] = [], isDone = false
        defer {
            if !isDone { for name in written { try? files.removeItem(at: folder.appendingPathComponent(name)) } }
        }
        let size = (state.picture.width, state.picture.height), pictureID = ObjectIdentifier(state.picture)
        let known = onDisk[pictureID], picture = known ?? Self.name("picture")
        if known == nil {
            try ArtStore.write(PaintFile.encode(picture: state.picture), to: folder.appendingPathComponent(picture))
            written.append(picture)
        }
        // A picture and what it shows are always made together.
        var map: String?
        if let shown = state.map {
            let name = picture.replacingOccurrences(of: "picture", with: "map")
            if known == nil {
                try ArtStore.write(PaintFile.encode(map: shown), to: folder.appendingPathComponent(name))
                written.append(name)
            }
            map = name
        }
        var layers: [Index.Layer] = [], current: [UUID: (tiles: [ObjectIdentifier?], file: String)] = [:]
        for layer in state.layers {
            let tiles = layer.tiles.map { $0.map(ObjectIdentifier.init) }
            var file: String
            if let known = layersOnDisk[layer.id], known.tiles == tiles {
                file = known.file
            } else {
                file = Self.name("layer")
                try ArtStore.write(
                    PaintFile.encode(tiles: layer.tiles, width: size.0, height: size.1), to: folder.appendingPathComponent(file))
                written.append(file)
            }
            current[layer.id] = (tiles, file)
            layers.append(Index.Layer(
                id: layer.id, name: layer.name, opacity: layer.opacity, isVisible: layer.isVisible,
                isBrushwork: layer.isBrushwork, file: file))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let index = Index(picture: picture, map: map, view: snapshot.view, layers: layers, current: state.current)
        try ArtStore.write(encoder.encode(index), to: indexFile)
        isDone = true
        onDisk = [pictureID: picture]
        layersOnDisk = current
        held = state
        if let whole = PaintOver(picture: state.picture, map: nil, layers: state.layers, current: state.current),
            let thumbnail = makesThumbnail?(whole.flattened())
        {
            try? thumbnail.write(to: folder.appendingPathComponent("small.jpg"), options: .atomic)
        }
        let wanted = Set(layers.map(\.file) + [picture] + (map.map { [$0] } ?? []))
        for file in (try? files.contentsOfDirectory(atPath: folder.path)) ?? []
        where file.hasSuffix(".draft") || file.hasSuffix(".paint") && !wanted.contains(file) {
            try? files.removeItem(at: folder.appendingPathComponent(file))
        }
        return written.count
    }

    private static func name(_ kind: String) -> String { "\(kind)-\(UUID().uuidString.prefix(8)).paint" }

    // MARK: Opening

    public func load() throws -> sending (painting: PaintOver, view: PaintOverView?) {
        struct Header: Decodable { var version: Int }
        let data = try Data(contentsOf: indexFile)
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else { throw ArtStore.Failure.damaged("painting") }
        guard header.version <= Index.latest else { throw ArtStore.Failure.tooNew(header.version) }
        guard let index = try? JSONDecoder().decode(Index.self, from: data) else { throw ArtStore.Failure.damaged("painting") }
        func read(_ name: String) throws -> Data {
            guard !name.contains("/"), !name.contains("..") else { throw ArtStore.Failure.damaged("list") }
            return try Data(contentsOf: folder.appendingPathComponent(name))
        }
        let picture = try PaintFile.picture(read(index.picture))
        // Without it, brushes don't know where one thing ends. Everything else still works.
        let map = index.map.flatMap { name in (try? read(name)).flatMap { try? PaintFile.map($0) } }
            .flatMap { $0.width == picture.width && $0.height == picture.height ? $0 : nil }
        var layers: [PaintLayer] = []
        for layer in index.layers {
            layers.append(PaintLayer(
                id: layer.id, name: layer.name, opacity: clamp(layer.opacity, 0, 1), isVisible: layer.isVisible,
                isBrushwork: layer.isBrushwork,
                tiles: try PaintFile.tiles(read(layer.file), width: picture.width, height: picture.height)))
        }
        guard let painting = PaintOver(picture: picture, map: map, layers: layers, current: index.current) else {
            throw ArtStore.Failure.damaged("layers")
        }
        onDisk = [ObjectIdentifier(picture): index.picture]
        layersOnDisk = [:]
        for (layer, entry) in zip(layers, index.layers) {
            layersOnDisk[layer.id] = (layer.tiles.map { $0.map(ObjectIdentifier.init) }, entry.file)
        }
        held = painting.state
        return (painting, index.view)
    }
}

/// Pictures, maps and layers as bytes: a short header, then the dots, squeezed where the system
/// can do that.
enum PaintFile {
    private static let magic = Array("A3DP".utf8)
    private static let version: UInt32 = 1
    /// More dots than any picture the app makes.
    private static let sizeLimit = 8192

    private enum Kind: UInt32 { case picture = 1, map, tiles }

    private static func pack(_ kind: Kind, _ width: Int, _ height: Int, _ body: Data) -> Data {
        var packed = body, isPacked: UInt32 = 0
        #if canImport(Darwin)
        if let small = try? (body as NSData).compressed(using: .lzfse) as Data, small.count < body.count {
            packed = small
            isPacked = 1
        }
        #endif
        var out = Data(magic)
        for v in [version, kind.rawValue, UInt32(width), UInt32(height), isPacked, Checksum.crc32(packed), UInt32(body.count)] {
            withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) }
        }
        out.append(packed)
        return out
    }

    private static func unpack(_ data: Data, _ kind: Kind) throws -> (width: Int, height: Int, body: Data) {
        guard data.count >= 32, data.prefix(4).elementsEqual(magic) else { throw ArtStore.Failure.notThisFormat }
        let head = (0..<7).map { i in
            data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4 + i * 4, as: UInt32.self)) }
        }
        guard head[0] <= version else { throw ArtStore.Failure.tooNew(Int(head[0])) }
        let width = Int(head[2]), height = Int(head[3]), body = data.subdata(in: data.startIndex + 32..<data.endIndex)
        guard head[1] == kind.rawValue, (1...sizeLimit).contains(width), (1...sizeLimit).contains(height),
            Checksum.crc32(body) == head[5]
        else { throw ArtStore.Failure.damaged("paint") }
        if head[4] == 0 {
            guard body.count == Int(head[6]) else { throw ArtStore.Failure.damaged("paint") }
            return (width, height, body)
        }
        #if canImport(Darwin)
        if let out = try? (body as NSData).decompressed(using: .lzfse) as Data, out.count == Int(head[6]) {
            return (width, height, out)
        }
        #endif
        throw ArtStore.Failure.damaged("paint")
    }

    static func encode(picture: FlatPicture) -> Data {
        pack(.picture, picture.width, picture.height, picture.read { Data(UnsafeRawBufferPointer($0)) })
    }

    static func picture(_ data: Data) throws -> FlatPicture {
        let (width, height, body) = try unpack(data, .picture)
        guard body.count == width * height * 4 else { throw ArtStore.Failure.damaged("picture") }
        return FlatPicture(width: width, height: height) { body.copyBytes(to: UnsafeMutableRawBufferPointer($0)) }
    }

    static func encode(map: PictureMap) -> Data {
        pack(.map, map.width, map.height, Data(map.parts) + map.distances.withUnsafeBytes { Data($0) })
    }

    static func map(_ data: Data) throws -> PictureMap {
        let (width, height, body) = try unpack(data, .map), count = width * height
        guard body.count == count * 3 else { throw ArtStore.Failure.damaged("map") }
        let distances = [UInt16](unsafeUninitializedCapacity: count) { out, n in
            body.copyBytes(to: UnsafeMutableRawBufferPointer(out), from: body.startIndex + count..<body.endIndex)
            n = count
        }
        return PictureMap(width: width, height: height, parts: [UInt8](body.prefix(count)), distances: distances)
    }

    private static let tileBytes = PaintTile.side * PaintTile.side * 4

    static func encode(tiles: [PaintTile?], width: Int, height: Int) -> Data {
        var body = Data(tiles.map { $0 == nil ? 0 : 1 })
        body.reserveCapacity(tiles.count + tiles.count { $0 != nil } * tileBytes)
        for tile in tiles { if let tile { body.append(Data(bytes: tile.dots, count: tileBytes)) } }
        return pack(.tiles, width, height, body)
    }

    static func tiles(_ data: Data, width: Int, height: Int) throws -> [PaintTile?] {
        let (w, h, body) = try unpack(data, .tiles), side = PaintTile.side
        let count = (width + side - 1) / side * ((height + side - 1) / side)
        guard w == width, h == height, body.count >= count else { throw ArtStore.Failure.damaged("layer") }
        let used = [UInt8](body.prefix(count))
        guard body.count == count + used.count(where: { $0 != 0 }) * tileBytes else { throw ArtStore.Failure.damaged("layer") }
        var at = body.startIndex + count
        return used.map { isUsed in
            guard isUsed != 0 else { return nil }
            let tile = PaintTile()
            body.copyBytes(to: UnsafeMutableRawBufferPointer(start: tile.dots, count: tileBytes), from: at..<at + tileBytes)
            at += tileBytes
            return tile
        }
    }
}
