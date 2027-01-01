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
    private(set) var hasArt = false
    private(set) var isPicked = false
    private(set) var isMoving = false
    private(set) var canJoin = false
    /// How many shapes are chosen to join with the one in hand. Nil when not joining.
    private(set) var joinCount: Int?
    private(set) var activeName = ""
    private(set) var handles: [Handle] = []
    private(set) var measure: SculptSession.Measure?
    private(set) var snapCount = 0
    private(set) var mirror = true

    /// What is about to be sent, and what is being looked at in the room.
    var outgoing: Outgoing?
    var preview: URL?
    var showsGallery = false

    struct Readout: Equatable {
        var framesPerSecond: Int
        var milliseconds: Double
        var graphicsMilliseconds: Double
        var heat: String
    }

    var kind: BrushKind = .build {
        didSet {
            session.kind = kind
            if explained.insert(kind).inserted { tell(kind.explanation) }
        }
    }
    /// Brushes that have already said what they do since the app opened.
    @ObservationIgnored private var explained: Set<BrushKind> = [.build]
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
    var mode = SculptSession.Mode.sculpt {
        didSet {
            guard mode != oldValue else { return }
            session.mode = mode
            refresh()
            wake()
        }
    }
    var tool = MoveTool.move {
        didSet {
            session.tool = tool
            if tool != .move { learn(.turnAndSize) }
            refresh()
            wake()
        }
    }
    var sticks = true {
        didSet {
            session.sticks = sticks
            tell(sticks ? "Stick on: shapes settle on what they touch" : "Stick off: shapes slide freely")
        }
    }
    var showsBubble = true
    var raisesBrush = false {
        didSet {
            session.raise = raisesBrush ? 76 : 0
            tell(raisesBrush ? "The brush now works just above your finger" : "The brush is back under your finger")
        }
    }
    var showsSpeed = false {
        // A resting picture has to start drawing again to have a speed.
        didSet { wake() }
    }
    /// What has been tried so far. Lessons end by doing them, in any order.
    private(set) var learned: Set<Lesson> = Lesson.remembered
    /// A short line that confirms what a button just did.
    private(set) var notice: String?
    @ObservationIgnored private var noticeTimer: Task<Void, Never>?

    /// The size ring shown while the brush dial is turned.
    var isAdjustingBrush = false

    /// Set by the canvas: starts drawing again after a rest.
    @ObservationIgnored var wake: () -> Void = {}

    /// Set by the canvas: makes a finished picture of the piece.
    @ObservationIgnored var takePicture: (_ width: Int, _ height: Int) -> CGImage? = { _, _ in nil }

    let library: Library
    private(set) var pieceID = UUID()
    @ObservationIgnored private var store = ArtStore(folder: .temporaryDirectory)
    @ObservationIgnored private var savedRevision = 0
    @ObservationIgnored private var seenRevision = 0
    @ObservationIgnored private var saveTimer: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?

    private static let lastPieceKey = "lastPiece"

    init() {
        let isFresh = ProcessInfo.processInfo.arguments.contains("-startFresh")
        library = Library(isFresh: isFresh)
        // Tests start from a clean ball.
        if isFresh {
            Lesson.forget()
            learned = []
        }
    }

    // MARK: Opening and saving

    /// Picks up where the person left off.
    func open() async {
        guard !isOpen else { return }
        let last = UserDefaults.standard.string(forKey: Self.lastPieceKey).flatMap(UUID.init(uuidString:))
        if let piece = library.pieces.first(where: { $0.id == last }) ?? library.pieces.first {
            await open(piece.id)
        } else {
            await openNew()
        }
    }

    func open(_ id: UUID) async {
        await putAway()
        store = ArtStore(folder: library.folder(of: id))
        do {
            guard let loaded = try await store.load() else { throw CocoaError(.fileNoSuchFile) }
            use(SculptSession(
                document: ArtDocument(scene: loaded.scene, meshes: loaded.meshes), camera: loaded.camera), as: id)
        } catch {
            // Keep the file for later rather than saving over it.
            library.setAside(id)
            message = "That piece couldn't be opened. It was set aside, not deleted."
            await openNew()
        }
    }

    /// A new piece, which starts as a ball of clay.
    func openNew() async {
        await putAway()
        let id = library.add()
        store = ArtStore(folder: library.folder(of: id))
        let mesh = await Self.make(.ball)
        let object = SceneObject(name: "Ball", content: .mesh)
        use(SculptSession(document: ArtDocument(
            scene: ArtCore.Scene(objects: [object]), meshes: [object.id: mesh])), as: id)
        mode = .sculpt
        savedRevision = -1
        save()
    }

    /// Finishes with the piece on screen before another one takes its place.
    private func putAway() async {
        guard isOpen else { return }
        session.touchesCancelled()
        session.finishStroke()
        saveTimer?.cancel()
        updatePicture()
        save()
        await saving?.value
        isOpen = false
    }

    /// The small picture the gallery shows.
    func updatePicture() {
        guard isOpen, let image = takePicture(480, 480),
            let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.85)
        else { return }
        library.setPicture(data, of: pieceID)
    }

    func showGallery() {
        session.finishStroke()
        updatePicture()
        showsGallery = true
    }

    /// Takes a piece away for good. The one on screen gives way to the newest of the rest.
    func delete(_ id: UUID) async {
        guard id == pieceID else { return library.delete(id) }
        saveTimer?.cancel()
        await saving?.value
        isOpen = false
        library.delete(id)
        if let next = library.pieces.first { await open(next.id) } else { await openNew() }
    }

    private func use(_ new: SculptSession, as id: UUID) {
        new.viewport = session.viewport
        new.kind = kind
        new.mode = mode
        new.tool = tool
        new.sticks = sticks
        new.raise = session.raise
        new.brushes = session.brushes
        session = new
        pieceID = id
        UserDefaults.standard.set(id.uuidString, forKey: Self.lastPieceKey)
        savedRevision = new.document.revision
        seenRevision = new.document.revision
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
        let store = store
        let before = saving
        saving = Task {
            await before?.value
            do {
                try await store.save(snapshot)
                if !library.pieces.contains(where: { $0.id == pieceID }) { library.reload() }
            } catch {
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
        updatePicture()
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
        update(\.hasArt, session.mesh != nil)
        update(\.isPicked, session.isPicked)
        update(\.isMoving, session.isMoving)
        update(\.canJoin, session.canJoin)
        update(\.joinCount, session.joining?.count)
        update(\.activeName, session.activeObject?.name ?? "")
        update(\.mirror, session.mirror)
        update(\.measure, session.measure)
        update(\.snapCount, session.snapCount)
        update(\.handles, session.isMoving && session.heldHandle == nil ? [] : session.handles)
        if mode != session.mode { mode = session.mode }
        if tool != session.tool { tool = session.tool }
        for skill in session.practiced { learn(Lesson(skill)) }
        if session.document.revision != seenRevision {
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

    // MARK: Explaining

    /// The next thing to show someone, or nil once they have tried everything.
    var lesson: Lesson? {
        guard isOpen, !showsGallery, joinCount == nil else { return nil }
        return lessons.first { !learned.contains($0) }
    }

    /// The ones for what is being done now.
    var lessons: [Lesson] { Lesson.allCases.filter { $0.mode == mode } }

    func learn(_ lesson: Lesson) {
        guard !learned.contains(lesson) else { return }
        withAnimation(.snappy) { _ = learned.insert(lesson) }
        Lesson.remember(learned)
        guard lessons.allSatisfy(learned.contains) else { return }
        switch mode {
        case .sculpt: tell("That's all of it. Tap Shapes below to add arms, ears or a hat.", for: 7)
        case .shapes: tell("That's all of it. Tap Sculpt below to shape what you built.", for: 6)
        }
    }

    func skipLessons() {
        withAnimation(.snappy) { learned.formUnion(lessons) }
        Lesson.remember(learned)
    }

    func startLessons() {
        session.forgetPractice()
        withAnimation(.snappy) { learned = [] }
        Lesson.remember(learned)
    }

    func tell(_ text: String, for seconds: Double = 2.6) {
        withAnimation(.snappy) { notice = text }
        noticeTimer?.cancel()
        noticeTimer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { withAnimation(.easeOut) { notice = nil } }
        }
    }

    // MARK: Commands

    func undo() {
        learn(.undo)
        command { $0.undo() }
    }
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

    func toggleMirror() {
        let isOn = !session.mirror
        command { $0.mirror = isOn }
        tell(isOn ? "Mirror on: both sides change together" : "Mirror off: only the side you touch changes")
    }

    func add(_ shape: StartingShape) {
        work {
            let mesh = await Self.make(shape)
            self.session.add(shape, mesh: mesh)
            self.learn(.addShape)
        }
    }

    func copyActive() {
        guard let mesh = session.mesh else { return }
        let snapshot = mesh.snapshot(), id = session.activeID
        work {
            let copy = await Self.copy(snapshot)
            self.session.addCopy(of: id, mesh: copy)
            self.tell("Copied. Drag the new one into place.")
        }
    }

    func deleteActive() {
        let name = session.activeObject?.name ?? "It"
        command { $0.deleteActive() }
        tell("\(name) is gone. Undo brings it back.")
    }

    func beginJoining() { command { $0.beginJoining() } }
    func cancelJoining() { command { $0.cancelJoining() } }

    /// Makes the chosen shapes one piece of clay.
    func join() {
        guard let plan = session.planJoin() else { return }
        work {
            guard let mesh = await Self.build(plan) else {
                self.session.cancelJoining()
                self.tell("Those couldn't be joined. Shapes need an inside, like a ball has.", for: 4)
                return
            }
            guard self.session.finishJoin(plan, with: mesh) else { return }
            self.learn(.join)
            self.tell("Joined. Tap Sculpt to smooth over the seams.", for: 4)
        }
    }

    enum Angle { case front, side, top }

    func look(from angle: Angle) {
        command { session in
            switch angle {
            case .front: session.look(yaw: 0, pitch: 0)
            case .side: session.look(yaw: .pi / 2, pitch: 0)
            case .top: session.look(yaw: 0, pitch: .pi / 2)
            }
        }
    }

    // MARK: Sending

    func sendModel() { makeModel { self.outgoing = Outgoing(url: $0) } }

    /// Shows the model standing in the room, through the camera.
    func showInRoom() { makeModel { self.preview = $0 } }

    private func makeModel(then use: @escaping (URL) -> Void) {
        session.finishStroke()
        let parts = USDWriter.parts(of: session.document), title = library.title(of: pieceID)
        guard !parts.isEmpty else { return tell("There is nothing to send yet.") }
        work {
            do { use(try await Sending.model(parts, title: title)) } catch {
                self.message = "The model couldn't be made: \(error.localizedDescription)"
            }
        }
    }

    func sendPicture() {
        session.finishStroke()
        guard let image = takePicture(1500, 1500) else { return tell("There is nothing to send yet.") }
        do { outgoing = Outgoing(url: try Sending.picture(image, title: library.title(of: pieceID))) } catch {
            message = "The picture couldn't be made: \(error.localizedDescription)"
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
            guard self.session.replaceMesh(old, revision: revision, with: finer) else { return }
            self.tell(self.session.canAddDetail
                ? "Finer clay: brushes can now make smaller marks"
                : "Finer clay: this is as fine as it goes for now")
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

    @concurrent nonisolated private static func copy(_ snapshot: SculptMesh.Snapshot) async -> SculptMesh {
        SculptMesh(snapshot.makeMesh())
    }

    @concurrent nonisolated private static func build(_ plan: SculptSession.JoinPlan) async -> SculptMesh? {
        plan.build()
    }

    @concurrent nonisolated private static func refine(_ snapshot: SculptMesh.Snapshot) async -> SculptMesh {
        SculptMesh(snapshot.makeMesh().subdivided())
    }
}
