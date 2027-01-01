import ArtCore
import Foundation
import Observation

/// The shelf of pieces and projects, for views: reading it here redraws them when it changes.
@Observable
final class Library {
    /// Goes up with every change, pictures included.
    private(set) var revision = 0
    @ObservationIgnored private let store: PieceShelf

    /// - Parameter isFresh: start with nothing, for tests.
    init(isFresh: Bool) {
        let root = URL.applicationSupportDirectory.appending(path: "Pieces", directoryHint: .isDirectory)
        let old = URL.applicationSupportDirectory.appending(path: "Current.art3d", directoryHint: .isDirectory)
        if isFresh {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: old)
        }
        store = PieceShelf(root: root, oldPiece: old)
    }

    /// For looking only. Changes go through `change`.
    var shelf: PieceShelf {
        _ = revision
        return store
    }

    @discardableResult
    func change<T>(_ body: (PieceShelf) -> T) -> T {
        defer { revision += 1 }
        return body(store)
    }

    func title(of id: UUID) -> String { shelf.piece(id)?.title ?? "Untitled" }

    func setPicture(_ jpeg: Data, of id: UUID) {
        try? jpeg.write(to: store.picture(of: id), options: .atomic)
        change { $0.reload() }
    }

    /// Keeps a piece that can't be opened, out of the way of the ones that can.
    func setAside(_ id: UUID) {
        let from = store.place(of: id)
        let to = from.deletingLastPathComponent().appending(path: "Could not open \(id.uuidString)")
        try? FileManager.default.moveItem(at: from, to: to)
        change { $0.reload() }
    }
}
