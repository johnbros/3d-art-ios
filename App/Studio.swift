import ArtCore
import SwiftUI

/// What the controls show and do. The session holds the art; this copies out the few facts
/// the controls need, and only when they change, so drawing at full speed doesn't rebuild
/// them.
@Observable
final class Studio {
    private(set) var session = SculptSession(document: ArtDocument())
    private(set) var isOpen = false
    /// Busy making a new mesh. Sculpting waits, so no stroke can be lost to it.
    private(set) var isWorking = false
    var message: String?

    // Copied from the session.
    private(set) var canUndo = false
    private(set) var canRedo = false
    private(set) var isStroking = false
    private(set) var triangleCount = 0
    private(set) var bubble: Renderer.Bubble?
    private(set) var readout: Readout?

    struct Readout: Equatable {
        var framesPerSecond: Int
        var milliseconds: Double
        var graphicsMilliseconds: Double
        var heat: String
    }

    var kind: BrushKind = .build {
        didSet { session.kind = kind }
    }
    /// The brush in hand.
    var brush: Brush {
        get {
            // Changes when a different brush is picked up, too.
            _ = kind
            access(keyPath: \.brush)
            return session.brush
        }
        set { withMutation(keyPath: \.brush) { session.brush = newValue } }
    }
    var mirror = true {
        didSet { session.mirror = mirror }
    }
    var showsBubble = true
    var raisesBrush = false {
        didSet { session.raise = raisesBrush ? 76 : 0 }
    }
    var showsSpeed = false {
        // A resting picture has to start drawing again to have a speed.
        didSet { wake() }
    }
    /// The size ring shown while the brush dial is turned.
    var isAdjustingBrush = false

    /// Set by the canvas: starts drawing again after a rest.
    @ObservationIgnored var wake: () -> Void = {}

    @ObservationIgnored private let store: ArtStore
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var savedRevision = 0
    @ObservationIgnored private var seenRevision = 0
    @ObservationIgnored private var saveTimer: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?

    init() {
        folder = URL.applicationSupportDirectory.appending(path: "Current.art3d")
        // Tests start from a clean ball.
        if ProcessInfo.processInfo.arguments.contains("-startFresh") {
            try? FileManager.default.removeItem(at: folder)
            UserDefaults.standard.removeObject(forKey: "hasSculpted")
        }
        store = ArtStore(folder: folder)
    }

    // MARK: Opening and saving

    func open() async {
        guard !isOpen else { return }
        do {
            if let loaded = try await store.load(), !loaded.meshes.isEmpty {
                use(SculptSession(
                    document: ArtDocument(scene: loaded.scene, meshes: loaded.meshes),
                    camera: loaded.camera))
                return
            }
        } catch {
            // Keep the file for later rather than saving over it.
            let aside = folder.deletingLastPathComponent()
                .appending(path: "Could not open \(Date.now.formatted(.iso8601.dateSeparator(.omitted).timeSeparator(.omitted))).art3d")
            try? FileManager.default.moveItem(at: folder, to: aside)
            message = "Your last piece couldn't be opened. It was set aside, not deleted."
        }
        let mesh = await Self.make(.ball)
        let object = SceneObject(name: "Ball", content: .mesh)
        use(SculptSession(document: ArtDocument(
            scene: ArtCore.Scene(objects: [object]), meshes: [object.id: mesh])))
    }

    private func use(_ new: SculptSession) {
        new.viewport = session.viewport
        new.kind = kind
        new.mirror = mirror
        new.raise = session.raise
        new.brushes = session.brushes
        session = new
        isOpen = true
        refresh()
        wake()
    }

    private func scheduleSave() {
        saveTimer?.cancel()
        saveTimer = Task {
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { save() }
        }
    }

    private func save() {
        guard isOpen, !session.isStroking, session.document.revision != savedRevision else { return }
        savedRevision = session.document.revision
        let snapshot = ArtStore.snapshot(of: session.document, camera: session.camera)
        let before = saving
        saving = Task {
            await before?.value
            do { try await store.save(snapshot) } catch {
                savedRevision = -1
                message = "Saving didn't work: \(error.localizedDescription)"
            }
        }
    }

    /// Asks the system for the few seconds a save may need after the app is put away.
    func saveBeforeLeaving() {
        guard isOpen else { return }
        session.touchesCancelled()
        session.finishStroke()
        refresh()
        saveTimer?.cancel()
        save()
        guard let saving else { return }
        let time = UIApplication.shared.beginBackgroundTask(withName: "Save")
        Task {
            await saving.value
            UIApplication.shared.endBackgroundTask(time)
        }
    }

    // MARK: After every frame

    /// Copies out what changed. Assigning only on a difference keeps the controls still.
    func refresh() {
        func update<T: Equatable>(_ path: ReferenceWritableKeyPath<Studio, T>, _ value: T) {
            if self[keyPath: path] != value { self[keyPath: path] = value }
        }
        update(\.canUndo, session.canUndo)
        update(\.canRedo, session.document.canRedo)
        update(\.isStroking, session.isStroking)
        update(\.triangleCount, session.mesh?.triangleCount ?? 0)
        update(\.bubble, makeBubble())
        if session.document.revision != seenRevision {
            trace("TRACE revision \(session.document.revision) undo=\(session.canUndo) redo=\(session.document.canRedo)")
            seenRevision = session.document.revision
            if isOpen { scheduleSave() }
        }
    }

    func show(_ readout: Readout?) { self.readout = readout }

    static let bubbleDiameter: CGFloat = 132

    private func makeBubble() -> Renderer.Bubble? {
        // A raised brush isn't under the finger, so there is nothing to uncover.
        guard showsBubble, !raisesBrush, let cursor = session.cursor else { return nil }
        let center = BubbleLayout.center(
            finger: cursor.finger, diameter: Float(Self.bubbleDiameter), in: session.viewport)
        return Renderer.Bubble(
            center: CGPoint(x: CGFloat(center.x), y: CGFloat(center.y)),
            diameter: Self.bubbleDiameter, magnification: 1.7)
    }

    // MARK: Commands

    func undo() { trace("TRACE undo button"); command { $0.undo() } }
    func redo() { command { $0.redo() } }
    func frameAll() { command { $0.frameAll(animated: true) } }
    func turn(by drag: CGSize) {
        command { $0.turn(by: Vec2(Float(drag.width), Float(drag.height))) }
    }

    private func command(_ body: (SculptSession) -> Void) {
        guard !isWorking else { return }
        body(session)
        refresh()
        wake()
    }

    func start(from shape: StartingShape) {
        work {
            let mesh = await Self.make(shape)
            self.session.start(from: shape, mesh: mesh)
        }
    }

    var canAddDetail: Bool { triangleCount > 0 && triangleCount * 4 <= SculptSession.triangleLimit }

    /// Four times as many triangles, so the brush can make marks half the size.
    func addDetail() {
        session.finishStroke()
        guard let old = session.mesh, session.canAddDetail else { return }
        let snapshot = old.snapshot(), revision = old.revision
        work {
            let finer = await Self.refine(snapshot)
            _ = self.session.replaceMesh(old, revision: revision, with: finer)
        }
    }

    private func work(_ body: @escaping () async -> Void) {
        guard !isWorking, isOpen else { return }
        isWorking = true
        Task {
            await body()
            isWorking = false
            refresh()
            wake()
        }
    }

    @concurrent nonisolated private static func make(_ shape: StartingShape) async -> SculptMesh {
        SculptMesh(shape.makeMesh(detail: 90))
    }

    @concurrent nonisolated private static func refine(_ snapshot: SculptMesh.Snapshot) async -> SculptMesh {
        SculptMesh(snapshot.makeMesh().subdivided())
    }
}

nonisolated func trace(_ text: String) {
    guard let file = fopen("/tmp/art3d-trace", "a") else { return }
    fputs(text + "\n", file)
    fclose(file)
}
