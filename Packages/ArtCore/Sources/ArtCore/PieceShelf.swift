import Foundation

/// Every piece on the phone, and the projects and folders they are sorted into.
///
/// Each piece is a folder on disk with its art, a small picture, and a card that says what it
/// is called and where it belongs. Projects are kept in one short list beside them. A piece
/// whose project can't be found shows up outside any project, so losing the list could cost
/// some sorting but never any art.
public final class PieceShelf {
    /// A project, or a folder inside one.
    public struct Folder: Identifiable, Equatable, Codable, Sendable {
        public let id: UUID
        public var name: String
        /// Nil for a project.
        public var parent: UUID?
        /// Kept for a while after it is deleted, so a piece that is brought back can go home.
        var deleted: Date?
    }

    public struct Piece: Identifiable, Equatable, Sendable {
        public let id: UUID
        public var title: String
        public var folder: UUID?
        public var changed: Date
        public var deleted: Date?
        public var isScene: Bool
    }

    private struct Card: Codable {
        var title: String
        var folder: UUID?
        var deleted: Date?
        var isScene: Bool?
    }

    private struct List: Codable {
        static let latest = 1
        var version = latest
        var folders: [Folder]
    }

    /// How long deleted things can still be brought back.
    public static let keepDeletedFor: TimeInterval = 30 * 24 * 3600

    private let root: URL
    private let files = FileManager.default
    private var everyFolder: [Folder] = []
    private var everyPiece: [Piece] = []

    /// - Parameter oldPiece: where the first version of the app kept its only piece. It is
    ///   moved in with the rest.
    public init(root: URL, oldPiece: URL? = nil, now: Date = .now) {
        self.root = root
        try? files.createDirectory(at: root, withIntermediateDirectories: true)
        if let oldPiece, files.fileExists(atPath: oldPiece.appendingPathComponent("index.json").path) {
            let id = UUID()
            if (try? files.moveItem(at: oldPiece, to: place(of: id))) != nil {
                write(Card(title: "Piece 1"), of: id)
            }
        }
        if let data = try? Data(contentsOf: listFile) {
            if let list = try? JSONDecoder().decode(List.self, from: data), list.version <= List.latest {
                everyFolder = list.folders
            } else {
                // Keep it, rather than saving over it. The pieces are all still there.
                try? files.moveItem(at: listFile, to: root.appendingPathComponent("Could not open projects \(UUID().uuidString).json"))
            }
        }
        reload()
        clearOut(now: now)
    }

    // MARK: Where things are

    private var listFile: URL { root.appendingPathComponent("projects.json") }

    public func place(of id: UUID) -> URL {
        root.appendingPathComponent("\(id.uuidString).art3d", isDirectory: true)
    }

    public func picture(of id: UUID) -> URL { place(of: id).appendingPathComponent("picture.jpg") }
    private func card(of id: UUID) -> URL { place(of: id).appendingPathComponent("info.json") }

    /// What a full phone had no room for. It is tried again with every look at the disk, which
    /// comes after every save that works.
    private var unwritten: [UUID: Card] = [:]
    private var isListUnwritten = false

    private func write(_ card: Card, of id: UUID) {
        let isWritten = (try? ArtStore.write(JSONEncoder().encode(card), to: self.card(of: id))) != nil
        unwritten[id] = isWritten ? nil : card
    }

    private func saveList() {
        isListUnwritten = (try? ArtStore.write(JSONEncoder().encode(List(folders: everyFolder)), to: listFile)) == nil
    }

    /// Reads the shelf again from disk.
    public func reload() {
        for (id, card) in unwritten { write(card, of: id) }
        if isListUnwritten { saveList() }
        let found = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        everyPiece = found.compactMap { folder in
            guard folder.pathExtension == "art3d",
                let id = UUID(uuidString: folder.deletingPathExtension().lastPathComponent),
                // The version before is enough to open it.
                let about = ["index.json", "earlier.json"].lazy.compactMap({ [files] name in
                    try? files.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
                }).first,
                let changed = about[.modificationDate] as? Date
            else { return nil }
            let card = unwritten[id]
                ?? (try? Data(contentsOf: self.card(of: id))).flatMap { try? JSONDecoder().decode(Card.self, from: $0) }
            return Piece(
                id: id, title: card?.title ?? "Untitled", folder: card?.folder, changed: changed,
                deleted: card?.deleted, isScene: card?.isScene ?? false)
        }
        .sorted { $0.changed > $1.changed }
    }

    // MARK: Looking

    /// Everything not deleted, newest first.
    public var pieces: [Piece] { everyPiece.filter { $0.deleted == nil } }
    public var deletedPieces: [Piece] {
        everyPiece.filter { $0.deleted != nil }.sorted { $0.deleted! > $1.deleted! }
    }
    public var projects: [Folder] { folders(in: nil) }

    public func folders(in parent: UUID?) -> [Folder] {
        everyFolder.filter { $0.deleted == nil && home(of: $0.parent) == parent }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func pieces(in folder: UUID?) -> [Piece] { pieces.filter { home(of: $0.folder) == folder } }

    /// Every piece in a folder and the folders inside it.
    public func allPieces(in folder: UUID) -> [Piece] {
        let inside = Set(tree(under: folder))
        return pieces.filter { $0.folder.map(inside.contains) ?? false }
    }

    public func piece(_ id: UUID) -> Piece? { everyPiece.first { $0.id == id } }
    public func folder(_ id: UUID) -> Folder? { everyFolder.first { $0.id == id && $0.deleted == nil } }

    /// From the project down to the folder itself.
    public func path(to folder: UUID?) -> [Folder] {
        var path: [Folder] = [], next = folder
        while let id = next, let here = self.folder(id), !path.contains(where: { $0.id == id }) {
            path.insert(here, at: 0)
            next = here.parent
        }
        return path
    }

    /// A folder that no longer exists counts as no folder.
    private func home(of folder: UUID?) -> UUID? { folder.flatMap { self.folder($0)?.id } }

    private func tree(under folder: UUID) -> [UUID] {
        var found = [folder], i = 0
        while i < found.count {
            found += everyFolder.filter { $0.parent == found[i] && !found.contains($0.id) }.map(\.id)
            i += 1
        }
        return found
    }

    // MARK: Projects and folders

    @discardableResult
    public func addFolder(_ name: String, in parent: UUID? = nil) -> UUID {
        let folder = Folder(id: UUID(), name: clean(name) ?? "Untitled", parent: home(of: parent))
        everyFolder.append(folder)
        saveList()
        return folder.id
    }

    public func rename(folder id: UUID, to name: String) {
        guard let i = everyFolder.firstIndex(where: { $0.id == id }), let name = clean(name) else { return }
        everyFolder[i].name = name
        saveList()
    }

    /// Moves a folder into another, or out to be a project. A folder can't go inside itself.
    public func move(folder id: UUID, to parent: UUID?) {
        guard let i = everyFolder.firstIndex(where: { $0.id == id }) else { return }
        if let parent, tree(under: id).contains(parent) || folder(parent) == nil { return }
        everyFolder[i].parent = parent
        saveList()
    }

    /// Deletes a folder and everything in it. The pieces can be brought back for a while, and
    /// bring their folders with them.
    public func delete(folder id: UUID, now: Date = .now) {
        let inside = tree(under: id)
        for piece in allPieces(in: id) { change(piece.id) { $0.deleted = now } }
        for i in everyFolder.indices where inside.contains(everyFolder[i].id) { everyFolder[i].deleted = now }
        saveList()
    }

    // MARK: Pieces

    /// Makes room for a new piece. It shows up once its art is saved.
    public func addPiece(in folder: UUID?, isScene: Bool) -> UUID {
        let id = UUID(), base = isScene ? "Scene" : "Piece", taken = Set(everyPiece.map(\.title))
        try? files.createDirectory(at: place(of: id), withIntermediateDirectories: true)
        let title = (1...).lazy.map { "\(base) \($0)" }.first { !taken.contains($0) }!
        write(Card(title: title, folder: home(of: folder), isScene: isScene), of: id)
        return id
    }

    /// Makes room for a piece that arrived from elsewhere and already has an ID.
    public func addPiece(_ id: UUID, title: String, in folder: UUID? = nil) {
        try? files.createDirectory(at: place(of: id), withIntermediateDirectories: true)
        write(Card(title: clean(title) ?? "Untitled", folder: home(of: folder)), of: id)
    }

    private func change(_ id: UUID, _ edit: (inout Piece) -> Void) {
        guard let i = everyPiece.firstIndex(where: { $0.id == id }) else { return }
        edit(&everyPiece[i])
        let p = everyPiece[i]
        write(Card(title: p.title, folder: p.folder, deleted: p.deleted, isScene: p.isScene), of: id)
    }

    public func rename(piece id: UUID, to title: String) {
        guard let title = clean(title) else { return }
        change(id) { $0.title = title }
    }

    public func move(piece id: UUID, to folder: UUID?) { change(id) { $0.folder = home(of: folder) } }

    @discardableResult
    public func copy(piece id: UUID) -> UUID? {
        guard let piece = piece(id) else { return nil }
        let new = UUID(), taken = Set(everyPiece.map(\.title))
        guard (try? files.copyItem(at: place(of: id), to: place(of: new))) != nil else { return nil }
        let title = ([""] + (2...99).map { " \($0)" }).map { "\(piece.title) copy\($0)" }.first { !taken.contains($0) }
        write(Card(title: title ?? piece.title, folder: piece.folder, isScene: piece.isScene), of: new)
        reload()
        return new
    }

    public func delete(piece id: UUID, now: Date = .now) { change(id) { $0.deleted = now } }

    /// Brings a deleted piece back to where it was, along with any folders it was in.
    public func restore(piece id: UUID) {
        var next = piece(id)?.folder
        while let here = next, let i = everyFolder.firstIndex(where: { $0.id == here }), everyFolder[i].deleted != nil {
            everyFolder[i].deleted = nil
            next = everyFolder[i].parent
        }
        saveList()
        change(id) { $0.deleted = nil }
    }

    /// Deletes one for good.
    public func erase(piece id: UUID) {
        guard piece(id)?.deleted != nil else { return }
        try? files.removeItem(at: place(of: id))
        unwritten[id] = nil
        everyPiece.removeAll { $0.id == id }
    }

    /// Lets go of what was deleted long ago.
    private func clearOut(now: Date) {
        let limit = now.addingTimeInterval(-Self.keepDeletedFor)
        for piece in deletedPieces where piece.deleted! < limit { erase(piece: piece.id) }
        let needed = Set(everyPiece.flatMap { piece -> [UUID] in
            var chain: [UUID] = [], next = piece.folder
            while let id = next, !chain.contains(id), let f = everyFolder.first(where: { $0.id == id }) {
                chain.append(id)
                next = f.parent
            }
            return chain
        })
        let before = everyFolder.count
        everyFolder.removeAll { $0.deleted != nil && $0.deleted! < limit && !needed.contains($0.id) }
        if everyFolder.count != before { saveList() }
    }

    private func clean(_ name: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : String(name.prefix(80))
    }
}
