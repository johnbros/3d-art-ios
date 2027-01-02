import ArtCore
import SwiftUI
import UniformTypeIdentifiers

/// The way to Blender and back, as three steps in the order they happen.
struct BlenderSheet: View {
    let studio: Studio
    @Environment(\.dismiss) private var dismiss
    @State private var outgoing: Outgoing?
    @State private var isMakingFile = false
    @State private var isOpening = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List {
                step(1, "Get Blender ready", "Once for each computer. Send this small file there: AirDrop it to a Mac, or email it to yourself. In Blender, open Edit, Preferences, Add-ons. The arrow at the top right has Install from Disk. Pick the file, and tick the box beside 3D Art.") {
                    Button("Send the add-on", systemImage: "puzzlepiece.extension") {
                        do { outgoing = Outgoing(url: try Sending.addOn()) } catch { problem = error.localizedDescription }
                    }
                }
                step(2, "Send this piece", "Send it to the computer the same way. In Blender, open File, Import, 3D Art piece. Sending it again later updates it there, and keeps what you added."
                    + (studio.hasLife ? " Its bones and movement stay here. To take those along, send the 3D model instead and import that." : "")) {
                    Button("Send \(studio.title)", systemImage: "square.and.arrow.up") {
                        isMakingFile = true
                        Task {
                            if let url = await studio.fileForBlender() { outgoing = Outgoing(url: url) }
                            isMakingFile = false
                        }
                    }
                    .disabled(!studio.hasArt || isMakingFile)
                }
                step(3, "Bring it back", "In Blender, open File, Export, 3D Art piece. AirDrop or email the file it saves to this phone and tap it. If it is already on the phone, open it here.") {
                    Button("Open a file", systemImage: "folder") { isOpening = true }
                }
            }
            .navigationTitle("Blender")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        .tint(.orange)
        .sheet(item: $outgoing) { ShareSheet(url: $0.url).presentationDetents([.medium, .large]).ignoresSafeArea() }
        .fileImporter(isPresented: $isOpening, allowedContentTypes: [.art3d]) { result in
            switch result {
            case .success(let url): Task { await studio.receive(url) }
            case .failure(let error): problem = error.localizedDescription
            }
        }
        // The screen behind can't show anything while this is up.
        .onChange(of: studio.message) { _, new in
            guard let new else { return }
            problem = new
            studio.message = nil
        }
        .alert("That didn't work", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: {
            Text(problem ?? "")
        }
    }

    private func step(_ number: Int, _ title: String, _ text: String, @ViewBuilder button: () -> some View) -> some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                Text("\(number)")
                    .font(.headline)
                    .foregroundStyle(.black)
                    .frame(width: 28, height: 28)
                    .background(.orange, in: .circle)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(text).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            button()
        }
    }
}

extension UTType {
    static var art3d: UTType { UTType(exportedAs: "app.art3d.piece") }
}
