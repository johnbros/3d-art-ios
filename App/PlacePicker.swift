import ArtCore
import SwiftUI

/// Chooses a project or folder for something, and can make a new one on the way.
struct PlacePicker: View {
    /// A project or folder, or nil for My art outside any project.
    struct Place { var folder: UUID? }

    let library: Library
    let title: String
    var note: String?
    /// What the button says, and the one that leaves things as they are.
    let action: String
    let cancel: String
    /// A folder can't go inside itself, so it is left out.
    let movingFolder: UUID?
    /// Called once, with nil when nothing was chosen.
    let choose: (Place?) -> Void

    @State private var chosen: UUID?
    @State private var naming: Naming?
    @State private var name = ""

    init(
        library: Library, title: String, note: String? = nil, action: String, cancel: String = "Cancel", start: UUID?,
        movingFolder: UUID? = nil,
        choose: @escaping (Place?) -> Void
    ) {
        self.library = library
        self.title = title
        self.note = note
        self.action = action
        self.cancel = cancel
        self.movingFolder = movingFolder
        self.choose = choose
        _chosen = State(initialValue: start)
    }

    /// What the next name is for: a new project, or a folder inside something.
    private struct Naming { var parent: UUID? }

    private struct Row: Identifiable {
        var id: UUID
        var name: String
        var depth: Int
        var inside: String?
    }

    private var rows: [Row] {
        let shelf = library.shelf
        func list(_ parent: UUID?, _ name: String?, _ depth: Int) -> [Row] {
            shelf.folders(in: parent).filter { $0.id != movingFolder }
                .flatMap { [Row(id: $0.id, name: $0.name, depth: depth, inside: name)] + list($0.id, $0.name, depth + 1) }
        }
        return list(nil, nil, 0)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("My art", "square.grid.2x2", nil, depth: 0)
                    ForEach(rows) { r in row(r.name, r.depth == 0 ? "folder.fill" : "folder", r.id, depth: r.depth, inside: r.inside) }
                } header: {
                    if let note { Text(note).font(.subheadline).textCase(nil).foregroundStyle(.primary) }
                }
                Section {
                    new("New project", nil)
                    if let chosen, let folder = library.shelf.folder(chosen) { new("New folder in \(folder.name)", chosen) }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(cancel) { choose(nil) } }
            }
            .safeAreaInset(edge: .bottom) {
                Button { choose(Place(folder: chosen)) } label: {
                    Text(action).font(.headline).foregroundStyle(.black).frame(maxWidth: .infinity).frame(height: 34)
                }
                .buttonStyle(.glassProminent)
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
                .accessibilityIdentifier("place-here")
            }
        }
        .alert(
            naming?.parent == nil ? "New project" : "New folder",
            isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } }), presenting: naming
        ) { naming in
            TextField(naming.parent == nil ? "What is it for?" : "Characters, props...", text: $name)
            Button("Cancel", role: .cancel) {}
            // Whoever makes one here wants it used.
            Button("Make") { chosen = library.change { $0.addFolder(name, in: naming.parent) } }
        }
        // Tall enough for a few projects and the two rows that make new ones.
        .presentationDetents([.fraction(0.7), .large])
        .interactiveDismissDisabled()
        .tint(.orange)
        .preferredColorScheme(.dark)
    }

    private func row(_ title: String, _ symbol: String, _ id: UUID?, depth: Int, inside: String? = nil) -> some View {
        Button { chosen = id } label: {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                if chosen == id { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.orange).accessibilityHidden(true) }
            }
            .padding(.leading, CGFloat(depth) * 22)
            .contentShape(.rect)
        }
        .foregroundStyle(.primary)
        // Two folders can have the same name.
        .accessibilityLabel(inside.map { "\(title), in \($0)" } ?? title)
        .accessibilityAddTraits(chosen == id ? .isSelected : [])
    }

    private func new(_ title: String, _ parent: UUID?) -> some View {
        Button(title, systemImage: "folder.badge.plus") {
            name = ""
            naming = Naming(parent: parent)
        }
    }
}
