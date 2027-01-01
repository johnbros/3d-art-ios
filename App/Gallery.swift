import ArtCore
import SwiftUI

/// Everything made so far. Projects and the folders in them open like folders do everywhere,
/// and pieces that were never sorted sit beside them.
struct Gallery: View {
    let studio: Studio
    /// Set when choosing a piece to put in a scene, instead of one to open.
    var choose: ((PieceShelf.Piece) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var path: [Place] = []

    /// Where in the gallery someone is.
    enum Place: Hashable { case folder(UUID), deleted }

    var body: some View {
        NavigationStack(path: $path) {
            ShelfPage(studio: studio, folder: nil, choose: choose, close: { dismiss() })
                .navigationDestination(for: Place.self) { place in
                    switch place {
                    case .folder(let id): ShelfPage(studio: studio, folder: id, choose: choose, close: { dismiss() })
                    case .deleted: DeletedPage(library: studio.library)
                    }
                }
        }
        .disabled(studio.isChanging)
        .overlay { if studio.isChanging { ProgressView().controlSize(.large) } }
        .preferredColorScheme(.dark)
        .tint(.orange)
        // Open on the project being worked in, which is nearly always the one wanted.
        .onAppear {
            guard choose == nil, path.isEmpty else { return }
            let shelf = studio.library.shelf
            path = shelf.path(to: shelf.piece(studio.pieceID)?.folder).map { .folder($0.id) }
        }
    }
}

/// One project, one folder, or everything at the top.
private struct ShelfPage: View {
    let studio: Studio
    let folder: UUID?
    let choose: ((PieceShelf.Piece) -> Void)?
    let close: () -> Void

    private enum Item: Identifiable {
        case piece(PieceShelf.Piece), folder(PieceShelf.Folder)
        var id: UUID {
            switch self {
            case .piece(let p): p.id
            case .folder(let f): f.id
            }
        }
        var name: String {
            switch self {
            case .piece(let p): p.title
            case .folder(let f): f.name
            }
        }
        var folderID: UUID? {
            if case .folder(let f) = self { return f.id }
            return nil
        }
    }

    @State private var naming: Item?
    @State private var isAddingFolder = false
    @State private var name = ""
    @State private var moving: Item?
    @State private var deleting: Item?

    private var library: Library { studio.library }
    private var isTop: Bool { folder == nil }

    var body: some View {
        let shelf = library.shelf
        // Nothing to choose in an empty folder.
        let folders = shelf.folders(in: folder).filter { f in
            choose == nil || shelf.allPieces(in: f.id).contains { $0.id != studio.pieceID }
        }
        let pieces = shelf.pieces(in: folder).filter { choose == nil || $0.id != studio.pieceID }
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], spacing: 20) {
                if choose == nil { newPiece }
                ForEach(folders) { folder in
                    NavigationLink(value: Gallery.Place.folder(folder.id)) {
                        let inside = shelf.allPieces(in: folder.id).filter { choose == nil || $0.id != studio.pieceID }
                        Tile(title: folder.name, detail: inside.count == 1 ? "1 piece" : "\(inside.count) pieces") {
                            FolderArt(pictures: inside.prefix(4).map { shelf.picture(of: $0.id) }, revision: library.revision)
                        }
                    }
                    .contextMenu { if choose == nil { menu(.folder(folder)) } }
                    .dropDestination(for: String.self) { ids, _ in _ = drop(ids, into: folder.id) }
                    .accessibilityIdentifier("folder")
                }
                ForEach(pieces) { piece in
                    Button { tap(piece) } label: {
                        Tile(title: piece.title, detail: piece.changed.formatted(.relative(presentation: .named))) {
                            PieceArt(url: shelf.picture(of: piece.id), revision: library.revision)
                                .overlay(alignment: .topTrailing) {
                                    if piece.id == studio.pieceID { OpenMark() }
                                }
                        }
                    }
                    .contextMenu { if choose == nil { menu(.piece(piece)) } }
                    .draggable(piece.id.uuidString)
                    .accessibilityIdentifier("piece")
                }
            }
            .buttonStyle(.plain)
            .padding(16)

            if choose != nil, folders.isEmpty, pieces.isEmpty {
                Text("Nothing here to add yet. Make something first, then bring it in.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(40)
            } else if choose == nil {
                Text("Touch and hold anything to rename, move or delete it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 24)
            }
            if isTop, choose == nil, !shelf.deletedPieces.isEmpty {
                NavigationLink(value: Gallery.Place.deleted) {
                    Label("Recently deleted (\(shelf.deletedPieces.count))", systemImage: "trash")
                        .font(.subheadline)
                }
                .foregroundStyle(.secondary)
                .padding(.vertical, 20)
            }
        }
        .navigationTitle(folder.flatMap { shelf.folder($0)?.name } ?? (choose == nil ? "My art" : "Add one of yours"))
        .toolbar {
            if choose == nil {
                ToolbarItem(placement: .primaryAction) {
                    Button(isTop ? "New project" : "New folder", systemImage: "folder.badge.plus") {
                        name = ""
                        isAddingFolder = true
                    }
                    .accessibilityIdentifier("new-folder")
                }
            }
            ToolbarItem(placement: .cancellationAction) {
                if isTop { Button("Close", systemImage: "xmark", action: close) }
            }
        }
        .alert(isTop ? "New project" : "New folder", isPresented: $isAddingFolder) {
            TextField(isTop ? "What is it for?" : "Characters, props...", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Make") { library.change { _ = $0.addFolder(name, in: folder) } }
        } message: {
            if isTop { Text("A project keeps the pieces for one thing together.") }
        }
        .alert("Rename", isPresented: isShowing($naming), presenting: naming) { item in
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                library.change { shelf in
                    switch item {
                    case .piece(let p): shelf.rename(piece: p.id, to: name)
                    case .folder(let f): shelf.rename(folder: f.id, to: name)
                    }
                }
            }
        }
        .alert("Delete \(deleting?.name ?? "")?", isPresented: isShowing($deleting), presenting: deleting) { item in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                Task {
                    await studio.delete { shelf in
                        switch item {
                        case .piece(let p): shelf.delete(piece: p.id)
                        case .folder(let f): shelf.delete(folder: f.id)
                        }
                    }
                }
            }
        } message: { item in
            switch item {
            case .piece: Text("You can bring it back for 30 days, from Recently deleted.")
            case .folder(let f):
                let count = library.shelf.allPieces(in: f.id).count
                Text(count == 0 ? "There is nothing in it."
                    : "\(count == 1 ? "The piece" : "All \(count) pieces") in it will go too. You can bring them back for 30 days, from Recently deleted.")
            }
        }
        .sheet(item: $moving) { item in
            MoveSheet(shelf: library.shelf, name: item.name, movingFolder: item.folderID) { destination in
                library.change { shelf in
                    switch item {
                    case .piece(let p): shelf.move(piece: p.id, to: destination)
                    case .folder(let f): shelf.move(folder: f.id, to: destination)
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    /// Two ways to begin: a thing, or a place.
    private var newPiece: some View {
        Menu {
            Button("Character or object", systemImage: "circle.fill") { open { await studio.openNew(in: folder) } }
            Button("Room or scene", systemImage: "square.3.layers.3d.down.left") {
                open { await studio.openNew(isScene: true, in: folder) }
            }
        } label: {
            Tile(title: "New", detail: "A character, or a place") {
                ZStack {
                    RoundedRectangle(cornerRadius: 22)
                        .strokeBorder(.orange.opacity(0.8), style: StrokeStyle(lineWidth: 2, dash: [7, 6]))
                    Image(systemName: "plus").font(.system(size: 34, weight: .medium)).foregroundStyle(.orange)
                }
            }
        }
        .accessibilityIdentifier("new-piece")
    }

    @ViewBuilder private func menu(_ item: Item) -> some View {
        Button("Rename", systemImage: "pencil") {
            name = item.name
            naming = item
        }
        Button("Move to...", systemImage: "folder") { moving = item }
        if case .piece(let piece) = item {
            Button("Duplicate", systemImage: "plus.square.on.square") { Task { await studio.duplicate(piece.id) } }
        }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { deleting = item }
    }

    private func tap(_ piece: PieceShelf.Piece) {
        if let choose {
            close()
            choose(piece)
        } else if piece.id == studio.pieceID {
            close()
        } else {
            open { await studio.open(piece.id) }
        }
    }

    private func drop(_ ids: [String], into folder: UUID) -> Bool {
        let pieces = ids.compactMap(UUID.init(uuidString:)).filter { library.shelf.piece($0) != nil }
        library.change { shelf in pieces.forEach { shelf.move(piece: $0, to: folder) } }
        return !pieces.isEmpty
    }

    private func open(_ body: @escaping () async -> Void) {
        Task {
            await body()
            close()
        }
    }

    private func isShowing(_ item: Binding<Item?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

/// Every project and folder in order, to choose where something goes.
private struct MoveSheet: View {
    let shelf: PieceShelf
    let name: String
    /// A folder can't go inside itself, so it is left out.
    let movingFolder: UUID?
    let move: (UUID?) -> Void
    @Environment(\.dismiss) private var dismiss

    private struct Row: Identifiable {
        var id: UUID
        var name: String
        var depth: Int
    }

    private var rows: [Row] {
        func list(_ parent: UUID?, _ depth: Int) -> [Row] {
            shelf.folders(in: parent).filter { $0.id != movingFolder }
                .flatMap { [Row(id: $0.id, name: $0.name, depth: depth)] + list($0.id, depth + 1) }
        }
        return list(nil, 0)
    }

    var body: some View {
        NavigationStack {
            List {
                choice("My art, outside any project", "square.grid.2x2", nil, depth: 0)
                ForEach(rows) { row in choice(row.name, "folder", row.id, depth: row.depth) }
            }
            .navigationTitle("Move \(name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func choice(_ title: String, _ symbol: String, _ id: UUID?, depth: Int) -> some View {
        Button {
            move(id)
            dismiss()
        } label: {
            Label(title, systemImage: symbol).padding(.leading, CGFloat(depth) * 22)
        }
    }
}

/// What was deleted in the last month.
private struct DeletedPage: View {
    let library: Library
    @State private var erasing: PieceShelf.Piece?

    var body: some View {
        let pieces = library.shelf.deletedPieces
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], spacing: 20) {
                ForEach(pieces) { piece in
                    Menu {
                        Button("Bring back", systemImage: "arrow.uturn.backward") { library.change { $0.restore(piece: piece.id) } }
                        Button("Delete for good", systemImage: "trash", role: .destructive) { erasing = piece }
                    } label: {
                        Tile(title: piece.title, detail: "Deleted \(piece.deleted?.formatted(.relative(presentation: .named)) ?? "")") {
                            PieceArt(url: library.shelf.picture(of: piece.id), revision: library.revision).opacity(0.6)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            .padding(16)
            Text(pieces.isEmpty ? "Nothing here." : "Tap a piece to bring it back. After 30 days it is gone for good.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .navigationTitle("Recently deleted")
        .alert(
            "Delete \(erasing?.title ?? "") for good?",
            isPresented: Binding(get: { erasing != nil }, set: { if !$0 { erasing = nil } }), presenting: erasing
        ) { piece in
            Button("Cancel", role: .cancel) {}
            Button("Delete for good", role: .destructive) { library.change { $0.erase(piece: piece.id) } }
        } message: { _ in
            Text("This can't be taken back.")
        }
    }
}

// MARK: Parts

private struct Tile<Art: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let art: () -> Art

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            art().aspectRatio(1, contentMode: .fit).padding(.bottom, 5)
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(.rect)
    }
}

private struct PieceArt: View {
    let url: URL
    let revision: Int
    var corner: CGFloat = 22
    @State private var image: UIImage?

    var body: some View {
        Color.white.opacity(0.06)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .clipShape(.rect(cornerRadius: corner))
            .task(id: revision) { image = (try? Data(contentsOf: url)).flatMap(UIImage.init(data:)) }
    }
}

/// A folder shows the first few things in it.
private struct FolderArt: View {
    let pictures: [URL]
    let revision: Int

    var body: some View {
        RoundedRectangle(cornerRadius: 22)
            .fill(.white.opacity(0.08))
            .overlay {
                if pictures.isEmpty {
                    Image(systemName: "folder").font(.system(size: 34)).foregroundStyle(.white.opacity(0.35))
                } else {
                    Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                        ForEach(0..<2, id: \.self) { row in
                            GridRow {
                                ForEach(0..<2, id: \.self) { column in
                                    let i = row * 2 + column
                                    if i < pictures.count {
                                        PieceArt(url: pictures[i], revision: revision, corner: 12)
                                    } else {
                                        Color.clear
                                    }
                                }
                            }
                        }
                    }
                    .padding(10)
                }
            }
    }
}

private struct OpenMark: View {
    var body: some View {
        Text("Editing")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.black)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(.orange, in: .capsule)
            .padding(8)
    }
}
