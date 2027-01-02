import SwiftUI

@main
struct ArtApp: App {
    @State private var studio = Studio()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            StudioScreen(studio: studio)
                .task { await studio.open() }
                .onOpenURL { url in Task { await studio.receive(url) } }
                .onChange(of: phase) {
                    if phase != .active { studio.saveBeforeLeaving(takesPicture: phase == .inactive) }
                }
        }
    }
}
