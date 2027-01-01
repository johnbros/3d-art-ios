import ArtCore
import QuickLook
import SwiftUI
import USDKit

/// A file on its way out of the app.
struct Outgoing: Identifiable, Equatable {
    let url: URL
    var id: URL { url }
}

nonisolated enum Sending {
    /// A fresh folder for one file, so its name can be just the title of the piece.
    private static func place(_ title: String, _ type: String) throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "Sending", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var name = title.replacing("/", with: "-").replacing(":", with: "-")
        // File names are limited in bytes, and one emoji can be many.
        while name.utf8.count > 200 { name.removeLast() }
        return folder.appending(path: name.isEmpty ? "Art" : name).appendingPathExtension(type)
    }

    /// The model as one file that Messages, Files and AR all open.
    @concurrent static func model(_ parts: [USDWriter.Part], title: String) async throws -> URL {
        let text = USDWriter.model(parts, name: title)
        let out = try place(title, "usdz")
        // USD's compact form is a fraction of the size of its text.
        let compact = out.deletingLastPathComponent().appending(path: "model.usdc")
        let stage = try USDStage(string: String(decoding: text, as: UTF8.self), loadingPayloads: .all)
        try stage.rootLayer.export(to: compact)
        try Archive.pack([("model.usdc", try Data(contentsOf: compact))]).write(to: out)
        try? FileManager.default.removeItem(at: compact)
        return out
    }

    /// The piece for the Blender add-on, with the IDs that let edits find their way back.
    @concurrent static func exchange(
        piece: UUID, title: String, floor: Float?, objects: [(object: SceneObject, mesh: SculptMesh.Snapshot)],
        hidden: [ObjectID], ledger: Exchange.Ledger
    ) async throws -> (url: URL, ledger: Exchange.Ledger) {
        var ledger = ledger
        let data = try Exchange.file(piece: piece, title: title, floor: floor, objects: objects, hidden: hidden, ledger: &ledger)
        let out = try place(title, "art3d")
        try data.write(to: out)
        return (out, ledger)
    }

    /// The Blender add-on, which comes inside the app so getting it needs no internet.
    static func addOn() throws -> URL {
        guard let inside = Bundle.main.url(forResource: "art3d_link", withExtension: "py") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let out = try place("art3d_link", "py")
        try FileManager.default.copyItem(at: inside, to: out)
        return out
    }

    static func picture(_ image: CGImage, title: String) throws -> URL {
        let out = try place(title, "png")
        guard let data = UIImage(cgImage: image).pngData() else { throw CocoaError(.fileWriteUnknown) }
        try data.write(to: out)
        return out
    }
}

/// The system's own sheet for Messages, Mail, AirDrop, Files and the rest.
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
