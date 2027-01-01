import SwiftUI

/// Every piece, newest first.
struct Gallery: View {
    let studio: Studio
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: Library.Piece?
    @State private var newTitle = ""
    @State private var deleting: Library.Piece?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], spacing: 20) {
                    Button {
                        open { await studio.openNew() }
                    } label: {
                        tile("New piece", detail: "Starts as a ball of clay") {
                            ZStack {
                                RoundedRectangle(cornerRadius: 22)
                                    .strokeBorder(.orange.opacity(0.8), style: StrokeStyle(lineWidth: 2, dash: [7, 6]))
                                Image(systemName: "plus").font(.system(size: 34, weight: .medium)).foregroundStyle(.orange)
                            }
                        }
                    }
                    .accessibilityIdentifier("new-piece")

                    ForEach(studio.library.pieces) { piece in
                        Button {
                            if piece.id == studio.pieceID { dismiss() } else { open { await studio.open(piece.id) } }
                        } label: {
                            tile(piece.title, detail: piece.changed.formatted(.relative(presentation: .named))) {
                                PieceArt(url: studio.library.picture(of: piece.id), revision: studio.library.pictureRevision)
                            }
                        }
                        .contextMenu {
                            Button("Rename", systemImage: "pencil") {
                                newTitle = piece.title
                                renaming = piece
                            }
                            Button("Duplicate", systemImage: "plus.square.on.square") { studio.library.copy(piece.id) }
                            Divider()
                            Button("Delete", systemImage: "trash", role: .destructive) { deleting = piece }
                        }
                        .accessibilityIdentifier("piece")
                    }
                }
                .buttonStyle(.plain)
                .padding(16)
                Text("Touch and hold a piece to rename, copy or delete it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 24)
            }
            .navigationTitle("My pieces")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(.orange)
        .alert("Rename", isPresented: isShowing($renaming), presenting: renaming) { piece in
            TextField("Title", text: $newTitle)
            Button("Cancel", role: .cancel) {}
            Button("Save") { studio.library.setTitle(newTitle, of: piece.id) }
        }
        .alert("Delete \(deleting?.title ?? "")?", isPresented: isShowing($deleting), presenting: deleting) { piece in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { Task { await studio.delete(piece.id) } }
        } message: { _ in
            Text("It will be gone for good.")
        }
    }

    private func open(_ body: @escaping () async -> Void) {
        Task {
            await body()
            dismiss()
        }
    }

    private func isShowing(_ piece: Binding<Library.Piece?>) -> Binding<Bool> {
        Binding(get: { piece.wrappedValue != nil }, set: { if !$0 { piece.wrappedValue = nil } })
    }

    private func tile(_ title: String, detail: String, @ViewBuilder art: () -> some View) -> some View {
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
    @State private var image: UIImage?

    var body: some View {
        Color.white.opacity(0.06)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill() }
            }
            .clipShape(.rect(cornerRadius: 22))
            .task(id: revision) { image = (try? Data(contentsOf: url)).flatMap(UIImage.init(data:)) }
    }
}
