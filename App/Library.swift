import Foundation
import Observation

/// Every piece of art on the phone: a folder each, with the art, a title, and a small
/// picture for the gallery.
@Observable
final class Library {
    struct Piece: Identifiable, Equatable {
        let id: UUID
        var title: String
        var changed: Date
    }

    private(set) var pieces: [Piece] = []
    /// Goes up when a picture is replaced, so the gallery shows the new one.
    private(set) var pictureRevision = 0

    @ObservationIgnored private let root: URL
    @ObservationIgnored private let files = FileManager.default

    private struct Info: Codable { var title: String }

    /// - Parameter isFresh: start with nothing, for tests.
    init(isFresh: Bool) {
        root = URL.applicationSupportDirectory.appending(path: "Pieces", directoryHint: .isDirectory)
        // Before there was a gallery, one piece was kept here.
        let old = URL.applicationSupportDirectory.appending(path: "Current.art3d")
        if isFresh {
            try? files.removeItem(at: root)
            try? files.removeItem(at: old)
        }
        try? files.createDirectory(at: root, withIntermediateDirectories: true)
        if files.fileExists(atPath: old.appending(path: "index.json").path) {
            let id = UUID()
            if (try? files.moveItem(at: old, to: folder(of: id))) != nil { setTitle("Piece 1", of: id) }
        }
        reload()
    }

    func folder(of id: UUID) -> URL { root.appending(path: "\(id.uuidString).art3d", directoryHint: .isDirectory) }
    func picture(of id: UUID) -> URL { folder(of: id).appending(path: "picture.jpg") }

    func reload() {
        let folders = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        pieces = folders.compactMap { folder in
            guard folder.pathExtension == "art3d",
                let id = UUID(uuidString: folder.deletingPathExtension().lastPathComponent),
                let changed = try? folder.appending(path: "index.json")
                    .resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            else { return nil }
            let info = (try? Data(contentsOf: folder.appending(path: "info.json")))
                .flatMap { try? JSONDecoder().decode(Info.self, from: $0) }
            return Piece(id: id, title: info?.title ?? "Untitled", changed: changed)
        }
        .sorted { $0.changed > $1.changed }
    }

    func title(of id: UUID) -> String { pieces.first { $0.id == id }?.title ?? "Untitled" }

    /// A new, empty place for a piece.
    func add() -> UUID {
        let id = UUID()
        try? files.createDirectory(at: folder(of: id), withIntermediateDirectories: true)
        let taken = Set(pieces.map(\.title))
        setTitle((1...).lazy.map { "Piece \($0)" }.first { !taken.contains($0) }!, of: id)
        return id
    }

    func setTitle(_ title: String, of id: UUID) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        try? JSONEncoder().encode(Info(title: clean))
            .write(to: folder(of: id).appending(path: "info.json"), options: .atomic)
        reload()
    }

    func setPicture(_ jpeg: Data, of id: UUID) {
        try? jpeg.write(to: picture(of: id), options: .atomic)
        pictureRevision += 1
        reload()
    }

    func copy(_ id: UUID) {
        let new = UUID()
        guard (try? files.copyItem(at: folder(of: id), to: folder(of: new))) != nil else { return }
        setTitle(title(of: id) + " copy", of: new)
    }

    func delete(_ id: UUID) {
        try? files.removeItem(at: folder(of: id))
        reload()
    }

    /// Keeps a piece that can't be opened, out of the way of the ones that can.
    func setAside(_ id: UUID) {
        let name = "Could not open \(title(of: id)) \(id.uuidString.prefix(4))"
        try? files.moveItem(at: folder(of: id), to: root.appending(path: name))
        reload()
    }
}
