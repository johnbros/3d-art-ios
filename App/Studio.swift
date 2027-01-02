import ArtCore
import SwiftUI

/// What the controls show and do. The session holds the art; this copies out the few facts
/// the controls need, and only when they change, so drawing at full speed doesn't rebuild
/// them.
@Observable
final class Studio {
    private(set) var session = SculptSession(document: ArtDocument())
    private(set) var isOpen = false
    /// Busy putting another piece on screen.
    private(set) var isChanging = false
    /// Busy making a new mesh. Sculpting waits, so no stroke can be lost to it.
    private(set) var isWorking = false
    var message: String?

    // Copied from the session.
    private(set) var canUndo = false
    private(set) var canRedo = false
    private(set) var isStroking = false
    private(set) var triangleCount = 0
    private(set) var bubble: Renderer.Bubble?
    /// What the finger is doing, seen from the side.
    private(set) var sideWindow: SideWindow?
    /// Whether there is something that can be pushed nearer or farther, and the spot on screen.
    private(set) var canSteer = false
    private(set) var steeredSpot: CGPoint?
    private(set) var hasLastMark = false
    private(set) var isLastPuff = false
    private(set) var lineFooting: LineFooting?
    /// Where the next line goes is being shown, and whether that is behind something.
    private(set) var showsNext = false
    private(set) var isNextHidden = false
    /// Goes up each time there is something else for the depth bar to move.
    private(set) var markCount = 0
    var steersNext = true {
        didSet {
            guard session.steersNext != steersNext else { return }
            session.steersNext = steersNext
            refresh()
        }
    }
    /// Whether lines follow what they touch.
    var linesStick = true {
        didSet {
            guard session.linesStick != linesStick else { return }
            session.linesStick = linesStick
            tell(linesStick
                ? "Stick on: lines follow what they touch"
                : "Stick off: lines stay as near or far as you set them below, whatever they touch", for: 4)
        }
    }
    private(set) var readout: Readout?
    private(set) var hasArt = false
    private(set) var hasSketch = false
    private(set) var hasSheet = false
    private(set) var isPicked = false
    private(set) var isMoving = false
    private(set) var canJoin = false
    /// How many shapes are chosen to join with the one in hand. Nil when not joining.
    private(set) var joinCount: Int?
    /// Whether they stay as they are, rather than melting into one piece of clay.
    private(set) var isKeepingTogether = false
    private(set) var canTakeApart = false
    /// The row or ring the picked shape stands in.
    private(set) var repeats: Repeats?
    private(set) var canRepeat = false
    /// Where to take hold to spread them out, and where that starts.
    private(set) var spread: Spread?

    struct Spread: Equatable {
        var from: Vec2
        var knob: Vec2
    }
    private(set) var activeName = ""
    private(set) var handles: [Handle] = []
    /// What the shape in hand has clicked into line with.
    private(set) var guides: [[Vec2]] = []
    private(set) var groundLine: Float?
    private(set) var canBend = false
    private(set) var canTurnArch = false
    /// Which of the ready arches the picked shape has now, if it has one of them.
    private(set) var readyArch: ReadyArch?
    /// A wall that leaves a gap under the picked arch.
    private(set) var gap: String?
    private(set) var measure: SculptSession.Measure?
    private(set) var snapCount = 0
    /// Where the view is from, in words.
    private(set) var facing = ""
    private(set) var mirror = true
    private(set) var color = Mesh.clayColor
    private(set) var isScene = false
    /// Whether the picked shape is one that fingers leave where it is.
    private(set) var isKeptStill = false
    private(set) var activeSource: Source?

    struct Source: Equatable {
        var id: UUID
        var changed: Date
    }

    /// What is about to be sent, and what is being looked at in the room.
    var outgoing: Outgoing?
    var preview: URL?
    /// A picture that was just made of a scene.
    var finished: Finished?

    struct Finished: Identifiable {
        let id = UUID()
        var image: CGImage
        var url: URL
    }

    var showsGallery = false
    /// Choosing something already made, to put in this piece.
    var isChoosingPiece = false
    var merging: Merging?
    /// Waiting to be told which project or folder it goes in.
    private(set) var arrival: Arrival?
    /// From when a file is opened until it has a place. Small menus make way for the question.
    private(set) var isBringingIn = false
    @ObservationIgnored private var hasShownArrival = false
    @ObservationIgnored private var answer: CheckedContinuation<PlacePicker.Place?, Never>?
    var showsBlender = false

    struct Readout: Equatable {
        var framesPerSecond: Int
        var milliseconds: Double
        var graphicsMilliseconds: Double
        var heat: String
    }

    var kind: BrushKind = .build {
        didSet {
            session.kind = kind
            if explained.insert(kind).inserted { tell(kind.explanation, for: kind == .protect ? 5 : 2.6) }
            refresh()
        }
    }
    /// Brushes that have already said what they do since the app opened.
    @ObservationIgnored private var explained: Set<BrushKind> = [.build]
    @ObservationIgnored private var hasExplainedTwins = false
    /// The brush in hand.
    var brush: Brush {
        get {
            // Changes when a different brush is picked up, too.
            _ = (kind, mode, paintTool)
            access(keyPath: \.brush)
            return session.brush
        }
        set { withMutation(keyPath: \.brush) { session.brush = newValue } }
    }
    var mode = SculptSession.Mode.sculpt {
        didSet {
            guard mode != oldValue else { return }
            // What was said about the last one would only confuse here.
            // Not when the session changed it, since that is often what was just told.
            if notice != nil, session.mode != mode { withAnimation(.easeOut) { notice = nil } }
            session.mode = mode
            refresh()
            wake()
        }
    }
    @ObservationIgnored private var hasExplainedBend = false
    var tool = MoveTool.move {
        didSet {
            // Not when the session picked it up itself, and is about to say more.
            if tool == .bend, session.tool != tool, !hasExplainedBend {
                hasExplainedBend = true
                tell("Pull the arrow and the middle bends out. The ends stay where they are.", for: 4)
            }
            session.tool = tool
            if tool != .move { learn(.turnAndSize) }
            refresh()
            wake()
        }
    }
    var pen = Pen.line {
        didSet {
            session.pen = pen
            if explainedPens.insert(pen).inserted { tell(pen.explanation, for: 4) }
        }
    }
    @ObservationIgnored private var explainedPens: Set<Pen> = [.line]
    var penRadius: Float = 5 { didSet { session.penRadius = penRadius } }
    var penColor = PointColor(236, 233, 226, 255) { didSet { session.penColor = penColor } }
    /// Whether brushes add points where the clay is too coarse for them.
    var addsDetail = true { didSet { session.addsDetail = addsDetail } }
    var hidesProtected = false {
        didSet {
            session.hidesProtected = hidesProtected
            wake()
        }
    }
    private(set) var hasProtection = false
    private(set) var hiddenCount = 0
    /// What the brush lays on.
    var paint = Paint(color: PointColor(232, 124, 44, 255)) {
        didSet { if session.paint != paint { session.paint = paint } }
    }
    var paintTool = PaintTool.brush {
        didSet {
            session.paintTool = paintTool
            if explainedPaints.insert(paintTool).inserted { tell(paintTool.explanation, for: 3) }
        }
    }
    @ObservationIgnored private var explainedPaints: Set<PaintTool> = [.brush]
    private(set) var finish = Finish.clay
    private(set) var pattern = Pattern.plain
    private(set) var grain = Pattern.usualGrain

    // Making things move.
    var animateTool = AnimateTool.move {
        didSet {
            guard animateTool != oldValue else { return }
            if session.animateTool != animateTool { session.animateTool = animateTool }
            if mode == .animate, explainedMoves.insert(animateTool).inserted, let text = animateTool.explanation { tell(text, for: 4) }
            refresh()
            wake()
        }
    }
    @ObservationIgnored private var explainedMoves: Set<AnimateTool> = []
    @ObservationIgnored private var hasExplainedPoses = false
    @ObservationIgnored private var hasExplainedBending = false
    private(set) var time = 0.0
    private(set) var duration = 2.0
    private(set) var isPlaying = false
    private(set) var keyTimes: [Double] = []
    private(set) var hasPoseHere = false
    private(set) var hasMotion = false
    private(set) var jumpsAtTheEnd = false
    private(set) var hasBones = false
    private(set) var isBonePicked = false
    private(set) var boneLines: [BoneLine] = []
    /// How many shapes would have to become one to give them bones, while that is being asked.
    var gathering: Int?
    private(set) var gatheringLosesMotion = false
    @ObservationIgnored private var isSkinning = false

    // Setting up a picture.
    private(set) var look = Look()
    private(set) var lamp: Light?
    private(set) var shots: [Shot] = []
    private(set) var viewYaw: Float = 0
    /// How big the scene is, to know what bright means for a lamp in it.
    var size: Float {
        let box = session.sceneBounds
        return box.isEmpty ? 2 : max(box.radius, 0.1)
    }
    var pictureShape = PictureShape.tall
    /// How far along a finished picture is, while one is being made.
    private(set) var pictureProgress: Double?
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

    @ObservationIgnored private var receiving: Task<Void, Never>?
    /// Set by the canvas: makes a finished picture of the piece.
    @ObservationIgnored var takePicture: (_ width: Int, _ height: Int) -> CGImage? = { _, _ in nil }
    @ObservationIgnored var finishPicture: (PictureShape, (Double) -> Void) async -> CGImage? = { _, _ in nil }
    @ObservationIgnored var takeVideoPicture: (_ side: Int, _ moment: Float) -> CGImage? = { _, _ in nil }

    let library: Library
    private(set) var pieceID = UUID()
    @ObservationIgnored private var store = ArtStore(folder: .temporaryDirectory)
    @ObservationIgnored private var savedRevision = 0
    @ObservationIgnored private var savedTime = 0.0
    @ObservationIgnored private var seenRevision = 0
    @ObservationIgnored private var saveTimer: Task<Void, Never>?
    @ObservationIgnored private var saveClock = SaveClock()
    @ObservationIgnored private var retryTimer: Task<Void, Never>?
    @ObservationIgnored private var savesAfterStroke = false
    /// The last save didn't work, which shows until one does.
    private(set) var isUnsaved = false
    @ObservationIgnored private var saving: Task<Bool, Never>?
    @ObservationIgnored private var working: Task<Void, Never>?

    private static let lastPieceKey = "lastPiece"

    init() {
        let isFresh = ProcessInfo.processInfo.arguments.contains("-startFresh")
        library = Library(isFresh: isFresh)
        // Tests start from a clean ball.
        if isFresh {
            Lesson.forget()
            learned = ProcessInfo.processInfo.arguments.contains("-noLessons") ? Set(Lesson.allCases) : []
        }
    }

    // MARK: Opening and saving

    /// Picks up where the person left off.
    func open() async {
        guard !isOpen else { return }
        let last = UserDefaults.standard.string(forKey: Self.lastPieceKey).flatMap(UUID.init(uuidString:))
        if let piece = library.shelf.pieces.first(where: { $0.id == last }) ?? library.shelf.pieces.first {
            await open(piece.id)
        } else {
            await openNew()
        }
    }

    func open(_ id: UUID) async { await change { await self.load(id) } }

    /// A new piece: a ball of clay to sculpt, or an empty floor to set things out on.
    func openNew(isScene: Bool = false, in folder: UUID? = nil) async {
        await change { await self.make(isScene: isScene, in: folder) }
    }

    /// A new scene that starts with a room, beside the piece that was open.
    func startSceneWithRoom() {
        let folder = library.shelf.piece(pieceID)?.folder
        Task {
            await openNew(isScene: true, in: folder)
            if session.document.scene.floor != nil { addRoom() }
        }
    }

    /// Changes which piece is on screen: one change at a time, and only once the piece there
    /// now is safely saved.
    private func change(_ body: () async -> Void) async {
        guard !isChanging else { return }
        isChanging = true
        defer { isChanging = false }
        guard await putAway() else { return }
        await body()
    }

    private func load(_ id: UUID) async {
        let store = ArtStore(folder: library.shelf.place(of: id))
        do {
            guard let loaded = try await store.load() else { throw CocoaError(.fileNoSuchFile) }
            use(SculptSession(
                document: loaded.makeDocument(), camera: loaded.camera, time: loaded.time),
                as: id, savedIn: store)
            // A scene is for arranging. Clay opens in whatever was being done last.
            if loaded.scene.floor != nil { mode = .shapes }
            if loaded.isEarlier { tell("The last save was cut short, so this is from just before it.", for: 7) }
        } catch ArtStore.Failure.tooNew {
            message = "That piece was made with a newer version of this app. Update the app to open it."
            await make(isScene: false, in: nil)
        } catch {
            // Keep the file for later rather than saving over it.
            library.setAside(id)
            message = "That piece couldn't be opened. It was set aside, not deleted."
            await make(isScene: false, in: nil)
        }
    }

    private func make(isScene: Bool, in folder: UUID?) async {
        let id = library.change { $0.addPiece(in: folder, isScene: isScene) }
        let store = ArtStore(folder: library.shelf.place(of: id))
        if isScene {
            var scene = ArtCore.Scene(floor: 0)
            scene.look = .fresh
            use(SculptSession(
                document: ArtDocument(scene: scene),
                camera: nil, startingAt: .overAPlace), as: id, savedIn: store)
            mode = .shapes
        } else {
            let mesh = await Self.make(.ball)
            let object = SceneObject(name: "Ball", content: .mesh)
            use(SculptSession(document: ArtDocument(
                scene: ArtCore.Scene(objects: [object]), meshes: [object.id: mesh])), as: id, savedIn: store)
            mode = .sculpt
        }
        savedRevision = -1
        save()
    }

    /// Finishes with the piece on screen before another one takes its place. Returns false if
    /// it couldn't be saved, and then it stays.
    private func putAway() async -> Bool {
        guard isOpen else { return true }
        await working?.value
        session.touchesCancelled()
        session.finishTouch()
        // An outline that was just finished still has to fill up.
        refresh()
        await working?.value
        updatePicture()
        repeat {
            guard await saveNow() else {
                message = "This piece couldn't be saved, so it stays open. The phone may be full. Make some room, then try again."
                return false
            }
            // Something may have changed while that was being written.
        } while session.document.revision != savedRevision
        isOpen = false
        return true
    }

    /// Saves anything not saved yet, and waits for it. Returns whether it is all safe.
    private func saveNow() async -> Bool {
        saveTimer?.cancel()
        save()
        return await saving?.value ?? true
    }

    /// The small picture the gallery shows.
    func updatePicture() {
        guard isOpen, let image = takePicture(480, 480),
            let data = UIImage(cgImage: image).jpegData(compressionQuality: 0.85)
        else { return }
        library.setPicture(data, of: pieceID)
    }

    func showGallery() {
        session.finishTouch()
        if session.isPlaying { togglePlay() }
        updatePicture()
        showsGallery = true
    }

    /// Deletes pieces, which can be brought back for a month. If the one on screen goes, the
    /// newest of the rest takes its place.
    ///
    /// - Parameter includesOpen: whether the one on screen is among them.
    func delete(includesOpen: Bool, _ body: (PieceShelf) -> Void) async {
        guard !isChanging else { return }
        // Save first, so what can be brought back is the latest.
        if includesOpen {
            guard await saveNow() else {
                message = "The latest changes couldn't be saved, so nothing was deleted. The phone may be full. Make some room, then try again."
                return
            }
        }
        library.change(body)
        guard library.shelf.piece(pieceID)?.deleted != nil else { return }
        await change {
            if let next = self.library.shelf.pieces.first { await self.load(next.id) } else { await self.make(isScene: false, in: nil) }
        }
    }

    func duplicate(_ id: UUID) async {
        // The copy is made from what is on disk.
        if id == pieceID {
            guard await saveNow() else {
                message = "The latest changes couldn't be saved, so there is no copy. The phone may be full. Make some room, then try again."
                return
            }
        }
        library.change { _ = $0.copy(piece: id) }
    }

    // MARK: Using one piece in another

    /// Adds a piece made elsewhere to this one, as a copy that remembers where it came from.
    func place(_ piece: PieceShelf.Piece) {
        let folder = library.shelf.place(of: piece.id)
        let changed = library.shelf.piece(piece.id)?.changed ?? piece.changed
        work {
            do {
                guard let mesh = try await Self.gather(folder).first else {
                    self.tell("\(piece.title) has nothing in it yet.")
                    return
                }
                self.session.place(mesh, name: piece.title, from: piece.id, changed: changed)
                self.learn(.addShape)
                self.tell("\(piece.title) is in. Drag it into place.")
            } catch {
                self.message = "\(piece.title) couldn't be read, so it wasn't added."
            }
        }
    }

    /// The original of the picked shape, when it has changed since it was copied.
    var newerOriginal: PieceShelf.Piece? {
        guard isPicked, let activeSource, let piece = library.shelf.piece(activeSource.id), piece.deleted == nil,
            piece.changed.timeIntervalSince(activeSource.changed) > 1
        else { return nil }
        return piece
    }

    func updateFromOriginal() {
        guard let piece = newerOriginal else { return }
        let folder = library.shelf.place(of: piece.id)
        let count = session.document.scene.objects.count { $0.source == piece.id }
        work {
            do {
                // Each copy needs a mesh of its own to sculpt on.
                var meshes = try await Self.gather(folder, copies: count)
                guard !meshes.isEmpty else {
                    self.tell("\(piece.title) is empty now, so this was left as it is.", for: 4)
                    return
                }
                self.session.update(from: piece.id, changed: piece.changed) { meshes.removeLast() }
                self.tell("Updated from \(piece.title)")
            } catch {
                self.message = "\(piece.title) couldn't be read, so nothing was changed."
            }
        }
    }

    /// Everything in a saved piece as one mesh, as many times as asked. None when it is empty.
    @concurrent nonisolated private static func gather(_ folder: URL, copies: Int = 1) async throws -> [SculptMesh] {
        guard let loaded = try await ArtStore(folder: folder).load() else { return [] }
        guard let mesh = USDWriter.gatheredAsPosed(ArtDocument(scene: loaded.scene, meshes: loaded.meshes)) else { return [] }
        return (0..<copies).map { _ in SculptMesh(mesh) }
    }

    private func use(_ new: SculptSession, as id: UUID, savedIn store: ArtStore) {
        self.store = store
        new.viewport = session.viewport
        new.kind = kind
        new.mode = mode
        new.tool = tool
        new.sticks = sticks
        new.linesStick = linesStick
        new.addsDetail = addsDetail
        new.paint = paint
        new.paintTool = paintTool
        hidesProtected = false
        new.pen = pen
        new.penRadius = penRadius
        new.penColor = penColor
        new.raise = session.raise
        new.brushes = session.brushes
        session = new
        pieceID = id
        UserDefaults.standard.set(id.uuidString, forKey: Self.lastPieceKey)
        savedRevision = new.document.revision
        savedTime = new.chosenTime
        seenRevision = new.document.revision
        isOpen = true
        refresh()
        wake()
    }

    /// Saves in the next short pause, and after ten seconds without one between two strokes.
    private func scheduleSave() {
        saveTimer?.cancel()
        let wait = saveClock.changed(at: ProcessInfo.processInfo.systemUptime)
        saveTimer = Task {
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { save() }
        }
    }

    /// Older steps of undo go first when the phone runs short of memory.
    func freeMemory() {
        session.document.forgetUndo(past: 48 << 20)
        refresh()
    }

    /// A test can't fill up a phone, so it says when to act as if it were.
    private static let actsFull = ProcessInfo.processInfo.arguments.contains("-actsFull")

    func save() {
        guard isOpen else { return }
        retryTimer?.cancel()
        // Right after this stroke, then.
        if session.isStroking { return savesAfterStroke = true }
        guard session.document.revision != savedRevision || session.chosenTime != savedTime else { return saveClock.saved() }
        savedRevision = session.document.revision
        savedTime = session.chosenTime
        saveClock.saved()
        let snapshot = ArtStore.snapshot(of: session.document, camera: session.camera, time: savedTime)
        let store = store
        let before = saving
        saving = Task {
            _ = await before?.value
            do {
                if Self.actsFull, FileManager.default.fileExists(atPath: "/tmp/art3d-full") { throw CocoaError(.fileWriteOutOfSpace) }
                try await store.save(snapshot)
                library.change { $0.reload() }
                isUnsaved = false
                return true
            } catch {
                savedRevision = -1
                // Goes on trying by itself. After being told once, a line on the screen is enough.
                if !isUnsaved { message = "Saving didn't work: \(error.localizedDescription)" }
                isUnsaved = true
                retryTimer?.cancel()
                retryTimer = Task {
                    try? await Task.sleep(for: .seconds(20))
                    if !Task.isCancelled { save() }
                }
                return false
            }
        }
    }

    /// Asks the system for the few seconds a save may need after the app is put away.
    ///
    /// - Parameter takesPicture: false once the app is out of sight, when drawing isn't allowed.
    func saveBeforeLeaving(takesPicture: Bool) {
        guard isOpen else { return }
        // What is under the finger counts, rather than being lost.
        session.finishTouch()
        session.touchesCancelled()
        refresh()
        if takesPicture { updatePicture() }
        let time = TimeAway()
        Task {
            _ = await saveNow()
            // What was still being worked out, such as two shapes being joined, comes after.
            while isWorking {
                await working?.value
                _ = await saveNow()
            }
            time.end()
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
        update(\.isStroking, session.isStroking || session.isDrawing)
        update(\.triangleCount, session.mesh?.triangleCount ?? 0)
        update(\.bubble, makeBubble())
        update(\.sideWindow, makeSideWindow())
        update(\.canSteer, session.canSteer)
        update(\.hasLastMark, session.hasLastMark)
        update(\.isLastPuff, session.isLastPuff)
        update(\.lineFooting, session.lineFooting)
        if steersNext != session.steersNext { steersNext = session.steersNext }
        if linesStick != session.linesStick {
            linesStick = session.linesStick
        }
        update(\.showsNext, session.showsNext)
        update(\.isNextHidden, session.isNextHidden)
        update(\.markCount, session.document.revision)
        update(\.steeredSpot, session.steeredPlace.flatMap { session.camera.project($0, session.viewport) }
            .map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
        update(\.hasArt, session.document.scene.objects.contains { $0.light == nil && session.document.meshes[$0.id] != nil })
        update(\.hasSketch, session.hasSketch)
        // Only asked for while it shows, since it looks at every point.
        if kind == .protect || hidesProtected, !session.isStroking {
            update(\.hasProtection, session.hasProtection)
            // Nothing left to hide, or something else is in hand: there would be no way back.
            if hidesProtected, !hasProtection { hidesProtected = false }
        }
        update(\.hiddenCount, session.hiddenCount)
        update(\.look, session.look)
        update(\.lamp, session.lamp)
        update(\.shots, session.document.scene.shots)
        if mode == .scene { update(\.viewYaw, session.camera.yaw) }
        if mode == .animate || isPlaying {
            update(\.time, session.time)
            update(\.duration, session.motion.duration)
            update(\.isPlaying, session.isPlaying)
            update(\.keyTimes, session.keyTimes)
            update(\.hasPoseHere, session.hasPoseHere)
            update(\.hasMotion, session.motion.moves)
            update(\.jumpsAtTheEnd, session.jumpsAtTheEnd)
            update(\.hasBones, session.activeObject?.skeleton != nil)
            update(\.isBonePicked, session.pickedBone != nil)
            if animateTool != session.animateTool { animateTool = session.animateTool }
            if !hasExplainedPoses, session.keyTimes.count == 2, session.practiced.contains(.secondPose), !session.isMoving {
                hasExplainedPoses = true
                tell("Each dot on the time bar is a pose. Tap Play to see it go from one to the next.", for: 5)
            }
            if !hasExplainedBending, session.practiced.contains(.bend), session.keyTimes.count == 1, !session.isStroking, !session.isMoving {
                hasExplainedBending = true
                tell("Bent. The time bar has a dot for it. Go to another time and bend it again to make it move.", for: 6)
            }
        }
        update(\.boneLines, session.boneLines)
        if mode == .animate || mode == .scene { bendInBackground() }
        update(\.hasSheet, session.sheet != nil)
        if !isWorking, let plan = session.takePuff() { fill(plan) }
        update(\.isPicked, session.isPicked)
        update(\.isMoving, session.isMoving)
        update(\.canJoin, session.canJoin)
        update(\.joinCount, session.joining?.count)
        update(\.canTakeApart, session.canTakeApart)
        update(\.repeats, mode == .shapes && session.isPicked ? session.repeats : nil)
        update(\.canRepeat, session.canRepeat)
        update(\.spread, session.spreadKnob.flatMap { knob in session.spreadStart.map { Spread(from: $0, knob: knob) } })
        update(\.activeName, session.activeObject?.name ?? "")
        update(\.mirror, session.mirror)
        update(\.color, session.color)
        update(\.finish, session.finish)
        update(\.pattern, session.pattern)
        update(\.grain, session.grain)
        if paint != session.paint { paint = session.paint }
        if mode == .paint, paintTool == .soften, session.practiced.contains(.paint), session.isStroking { learn(.soften) }
        update(\.isKeptStill, session.isPicked && session.mode == .shapes && session.isKeptStill)
        update(\.isScene, session.document.scene.floor != nil)
        update(\.activeSource, session.activeObject.flatMap { object in
            object.source.map { Source(id: $0, changed: object.sourceChanged ?? .distantPast) }
        })
        // The first time one shape turns into two, say why.
        if !hasExplainedTwins, mode == .shapes || mode == .animate, !session.isMoving, session.canUndo, session.document.scene.isPair(session.activeID) {
            hasExplainedTwins = true
            tell(mode == .animate
                ? "Mirror made one for the other side too. For just one, tap Mirror in Shapes."
                : "Mirror made one for the other side too. Tap Mirror for just one.", for: 5)
        }
        update(\.measure, session.measure)
        update(\.snapCount, session.snapCount)
        update(\.facing, Self.words(for: session.camera))
        update(\.guides, session.guides)
        let isBending = mode == .shapes && session.tool == .bend
        update(\.canBend, session.canBend)
        if isBending {
            update(\.canTurnArch, session.canTurnArch)
            update(\.readyArch, session.readyArch)
        }
        if !session.isMoving {
            update(\.gap, mode == .shapes && session.isPicked ? session.gaps.first.flatMap { session.document.scene[$0]?.name } : nil)
        }
        update(\.groundLine, session.groundLine)
        update(\.handles, session.isMoving && session.heldHandle == nil ? [] : session.handles)
        if mode != session.mode { mode = session.mode }
        if tool != session.tool { tool = session.tool }
        for skill in session.practiced { if let lesson = Lesson(skill) { learn(lesson) } }
        if session.document.revision != seenRevision {
            seenRevision = session.document.revision
            if isOpen { scheduleSave() }
        }
        if savesAfterStroke, !session.isStroking {
            savesAfterStroke = false
            save()
        }
        noticeSteps()
    }

    func show(_ readout: Readout?) { self.readout = readout }

    static let bubbleDiameter: CGFloat = 132

    private static func words(for camera: OrbitCamera) -> String {
        let yaw = camera.yaw.remainder(dividingBy: 2 * .pi)
        guard camera.isFlat else { return "At an angle" }
        if camera.pitch > 1.4 { return "From above" }
        if abs(yaw) < 0.05 { return "From the front" }
        return abs(yaw - .pi / 2) < 0.05 ? "From the side" : "At an angle"
    }

    private func makeBubble() -> Renderer.Bubble? {
        // A raised brush isn't under the finger, so there is nothing to uncover.
        guard showsBubble, !raisesBrush, let cursor = session.cursor else { return nil }
        // A big pull is watched from the side, and two windows are one too many.
        if kind == .grab, mode == .sculpt, session.brush.screenRadius >= 40 || session.sideView != nil { return nil }
        let center = BubbleLayout.center(
            finger: cursor.finger, diameter: Float(Self.bubbleDiameter), in: session.viewport)
        return Renderer.Bubble(
            center: CGPoint(x: CGFloat(center.x), y: CGFloat(center.y)),
            diameter: Self.bubbleDiameter, magnification: 1.7)
    }

    private func makeSideWindow() -> SideWindow? {
        guard let view = session.sideView else { return nil }
        let finger = session.cursor?.finger ?? session.camera.project(view.tip, session.viewport) ?? .zero
        return SideWindow(view, finger: finger, seenFrom: session.camera, before: sideWindow, in: session.viewport)
    }

    /// Pushes what is in hand farther away, or nearer when negative.
    func steer(by points: CGFloat) { command { $0.steer(by: Float(points)) } }

    /// Shows where the next line goes. Asked again with nothing else to choose, it stops showing it.
    func aimNext() { command { $0.steersNext = $0.hasLastMark || !$0.showsNext } }

    func endSteering(isLearned: Bool = true) {
        command { $0.endSteering() }
        if isLearned { learn(mode == .draw ? .lineDepth : .steer) }
    }

    // MARK: Explaining

    /// The next thing to show someone, or nil once they have tried everything.
    var lesson: Lesson? {
        guard isOpen, !showsGallery, joinCount == nil else { return nil }
        if mode == .sculpt, kind == .grab, !learned.contains(.steer), !passedOver.contains(.steer) { return .steer }
        let left = lessons.filter { !learned.contains($0) }
        return left.first { !passedOver.contains($0) } ?? left.first
    }

    /// Lessons that were up while someone was happily doing other things. They wait their turn
    /// behind the rest.
    private var passedOver: Set<Lesson> = []
    @ObservationIgnored private var stepsInLesson: (lesson: Lesson?, steps: Int) = (nil, 0)

    /// Gives way to the next lesson once this one has been ignored a few times.
    private func noticeSteps() {
        let steps = session.document.stepCount
        if stepsInLesson.lesson != lesson {
            stepsInLesson = (lesson, steps)
        } else if let lesson, steps >= stepsInLesson.steps + 3 {
            withAnimation(.snappy) { _ = passedOver.insert(lesson) }
            // Once all have been passed over, they come round again.
            if lessons.allSatisfy({ learned.contains($0) || passedOver.contains($0) }) { passedOver = [] }
            stepsInLesson = (self.lesson, steps)
        }
    }

    /// The ones for what is being done now. Joining is for building one thing, not for furniture.
    var lessons: [Lesson] { Lesson.allCases.filter { $0.modes.contains(mode) && !(isScene && $0 == .join) } }

    func learn(_ lesson: Lesson) {
        guard !learned.contains(lesson) else { return }
        withAnimation(.snappy) { _ = learned.insert(lesson) }
        Lesson.remember(learned)
        // Said when the last of the basics is done, which a lesson about one tool isn't.
        guard lessons.contains(lesson), lessons.allSatisfy(learned.contains) else { return }
        switch mode {
        case .sculpt: tell("Those are the basics. Tap Shapes below to add arms, ears or a hat.", for: 7)
        case .animate: tell("Those are the basics. Tap Play to watch it, or Send to give friends the moving model or a video.", for: 6)
        case .scene: tell("Those are the basics. Tap Keep view to come back to one you like.", for: 5)
        case .paint: tell("Those are the basics. Fill colors a whole shape with one tap.", for: 5)
        case .draw: tell("Those are the basics. Tap Make clay when you want to sculpt what you drew.", for: 6)
        case .shapes: tell("Those are the basics. Tap Sculpt below to shape what you built.", for: 6)
        }
    }

    func skipLessons() {
        withAnimation(.snappy) { learned.formUnion(lessons + (lesson.map { [$0] } ?? [])) }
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
    /// Back to the view a piece opens in, however far it was turned.
    func resetView() {
        command { $0.resetView() }
        // The lesson about the dial is done only by turning it.
        if lesson != .turn { tell("Back to the usual view") }
    }
    func turn(by drag: CGSize) {
        command { $0.turn(by: Vec2(Float(drag.width), Float(drag.height))) }
        if mode == .draw { learn(.lookAround) }
    }

    /// Returns false when something slow is under way, and nothing was done.
    @discardableResult
    private func command(_ body: (SculptSession) -> Void) -> Bool {
        guard !isWorking else { return false }
        body(session)
        refresh()
        wake()
        return true
    }

    func toggleMirror() {
        let isOn = !session.mirror
        guard command({ $0.mirror = isOn }) else { return }
        tell(isOn ? "Mirror on: both sides change together" : "Mirror off: only the side you touch changes")
    }

    func add(_ shape: StartingShape) {
        work {
            // A scene holds many things, so each starts lighter. Finer adds detail to any of them.
            let mesh = await Self.make(shape, detail: self.isScene ? 24 : 90)
            self.session.add(shape, mesh: mesh)
            self.learn(.addShape)
        }
    }

    /// A floor and two walls, to put things in.
    func addRoom() {
        work {
            let floor = await Self.make(.slab, detail: 36)
            let back = await Self.make(.wall, detail: 36), side = await Self.make(.wall, detail: 36)
            self.session.addRoom(floor: floor, back: back, side: side)
            self.learn(.addShape)
            self.tell("The room stays put. Tap Add again for a ceiling or furniture.", for: 4)
        }
    }

    /// A ceiling that fits the walls there are.
    func addCeiling() {
        work {
            guard self.session.addCeiling(await Self.make(.slab, detail: 72)) else {
                return self.tell("A ceiling goes on top of walls. Add a room or a wall first.", for: 4)
            }
            self.learn(.addShape)
            self.hasExplainedBend = true
            self.tell("It fits your walls. To arch it, pull the green arrow up or tap Half circle.", for: 7)
        }
    }

    func bend(to arch: ReadyArch) { command { $0.bend(to: arch) } }
    func turnArch() { command { $0.turnArch() } }

    func fillGaps() {
        guard command({ $0.fillGaps() }) else { return }
        tell("Filled. It goes on following the arch.", for: 3)
    }

    /// The color and finish of the picked shape.
    /// Covers all of the picked shape with a color, a finish, or both.
    func paint(color: PointColor? = nil, finish: Finish? = nil, isTrial: Bool = false) {
        command { $0.paintActive(color: color, finish: finish, isTrial: isTrial) }
    }

    /// What the picked shape is made of.
    var surface: SurfaceChoice {
        SurfaceChoice(pattern: pattern, grain: grain) { pattern in
            self.command { $0.makeActive(of: pattern) }
        } size: { grain, isTrial in
            guard grain != self.grain || !isTrial else { return }
            self.command { $0.paintActive(color: nil, grain: grain, isTrial: true) }
        }
    }

    func keepStill(_ isOn: Bool) {
        guard command({ $0.isKeptStill = isOn }) else { return }
        tell(isOn ? "\(activeName) now stays put" : "\(activeName) can be moved again")
    }

    /// An outline was drawn. Filling it takes a moment.
    private func fill(_ plan: PuffPlan) {
        work {
            guard let built = await Self.build(plan) else {
                self.tell("Draw all the way around something to fill it.", for: 4)
                return
            }
            self.session.finishPuff(plan, with: built)
            self.learn(.puff)
        }
    }

    func toggleSheet() {
        let isOn = !hasSheet
        guard command({ $0.showSheet(isOn) }) else { return }
        tell(isOn ? "Flat paper: lines stay on it. Tap Paper again when you're done." : "Paper away: lines follow what they touch", for: 4)
    }

    /// Turns the lines in hand into one skin that can be sculpted.
    func makeClay() {
        guard let plan = session.planClay() else { return }
        work {
            guard let mesh = await Self.build(plan), self.session.finishJoin(plan, with: mesh) else {
                self.tell("Those lines are too thin for how big the drawing is. Draw them thicker first.", for: 5)
                return
            }
            self.mode = .sculpt
            self.tell("Your lines are clay now. Push and pull them like any clay.", for: 4)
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

    func repeatInRow() {
        guard command({ $0.repeatInRow() }) else { return }
        explainRepeats()
    }

    func repeatInRing() {
        guard command({ $0.repeatInRing() }) else { return }
        explainRepeats()
    }

    /// A lesson says what to do itself.
    var isInLesson: Bool { false }
    @ObservationIgnored private var hasExplainedRepeats = false
    private func explainRepeats() {
        guard !hasExplainedRepeats, !isInLesson else { return }
        hasExplainedRepeats = true
        tell("Drag the orange knob to spread them out. Change one and they all change.", for: 6)
    }

    func setRepeatCount(_ count: Int) { command { $0.setRepeatCount(count) } }
    func setUneven(_ isOn: Bool) { command { $0.setUneven(isOn) } }
    func shuffle() { command { $0.throwDice() } }
    func splitUp() {
        guard command({ $0.splitUp() }) else { return }
        tell("Each is a shape of its own now")
    }

    func takeApart() {
        let count = session.activeObject?.parts?.count ?? 0
        guard command({ $0.takeApart() }) else { return }
        tell("\(count) shapes of their own again")
    }

    func deleteActive() {
        let name = session.activeObject?.name ?? "It"
        guard command({ $0.deleteActive() }) else { return }
        tell("\(name) is gone. Undo brings it back.")
    }

    func beginJoining(keepingTogether: Bool = false) {
        isKeepingTogether = keepingTogether
        command { $0.beginJoining(isTogether: keepingTogether) }
    }
    func cancelJoining() { command { $0.cancelJoining() } }

    /// Makes the chosen shapes one thing that moves as one, each as it was.
    private func keepTogether() {
        guard let plan = session.planTogether() else { return }
        work {
            guard self.session.finishTogether(plan, with: await Self.build(plan)) else {
                self.tell("Something changed meanwhile. Try again.")
                return
            }
            if !self.isInLesson { self.tell("They move as one now. Join, then Take apart, splits them up again.", for: 5) }
        }
    }

    @concurrent nonisolated private static func build(_ plan: SculptSession.TogetherPlan) async -> SculptSession.TogetherPlan.Built {
        plan.build()
    }

    /// Makes the chosen shapes one piece of clay.
    func join() {
        if isKeepingTogether { return keepTogether() }
        guard let plan = session.planJoin() else { return }
        let losesMotion = session.joiningLosesMotion(plan)
        work {
            guard let mesh = await Self.build(plan) else {
                self.session.cancelJoining()
                self.tell("Those couldn't be joined. One is too thin next to the rest. Make it thicker first.", for: 5)
                return
            }
            guard self.session.finishJoin(plan, with: mesh) else {
                self.tell("Something changed while joining. Try again.")
                return
            }
            self.learn(.join)
            self.tell(losesMotion
                ? "Joined, without all of the bones and movement they had. Undo brings those back."
                : "Joined. Tap Sculpt to smooth over the seams.", for: losesMotion ? 6 : 4)
        }
    }

    enum Angle: CaseIterable {
        case front, side, top, usual

        var title: String {
            switch self {
            case .front: "Front"
            case .side: "Side"
            case .top: "Top"
            case .usual: "3D"
            }
        }

        var facing: String {
            switch self {
            case .front: "From the front"
            case .side: "From the side"
            case .top: "From above"
            case .usual: "At an angle"
            }
        }
    }

    func look(from angle: Angle) {
        command { session in
            switch angle {
            case .front: session.look(yaw: 0, pitch: 0)
            case .side: session.look(yaw: .pi / 2, pitch: 0)
            case .top: session.look(yaw: 0, pitch: .pi / 2)
            case .usual: session.resetView()
            }
        }
    }

    // MARK: Sending

    func sendModel() { makeModel { self.outgoing = Outgoing(url: $0) } }

    /// Shows the model standing in the room, through the camera.
    func showInRoom() { makeModel { self.preview = $0 } }

    private func makeModel(then use: @escaping (URL) -> Void) {
        session.finishTouch()
        guard hasArt else { return tell("There is nothing to send yet.") }
        let title = title
        work {
            let skins = await self.finishedSkins()
            let parts = USDWriter.parts(of: self.session.document, skins: skins)
            guard !parts.isEmpty else { return self.tell("There is nothing to send yet.") }
            do { use(try await Sending.model(parts, title: title)) } catch {
                self.message = "The model couldn't be made: \(error.localizedDescription)"
            }
        }
    }

    /// Whether anything in the piece has bones or moves.
    var hasLife: Bool { !session.motion.isEmpty || session.document.scene.objects.contains { $0.skeleton != nil } }

    /// Saves the piece as a file for Blender. Its add-on updates what is already there.
    func fileForBlender() async -> URL? {
        session.finishTouch()
        let document = session.document
        // As it was made, whatever moment is being shown.
        let objects = document.scene.atRest.objects.filter { $0.isVisible && $0.light == nil }.compactMap { object in
            document.meshes[object.id].map { (object: object, mesh: $0.snapshot()) }
        }
        do {
            let made = try await Sending.exchange(
                piece: pieceID, title: library.title(of: pieceID), floor: document.scene.floor, objects: objects,
                hidden: document.scene.objects.filter { !$0.isVisible }.map(\.id), ledger: document.ledger)
            document.ledger = made.ledger
            scheduleSave()
            return made.url
        } catch {
            message = "The file couldn't be made: \(error.localizedDescription)"
            return nil
        }
    }

    /// A file arrived, from Blender or from someone else's phone.
    ///
    /// Files that arrive together take turns.
    func receive(_ url: URL) async {
        let before = receiving
        let now = Task {
            await before?.value
            await bringIn(url)
        }
        receiving = now
        await now.value
    }

    private func bringIn(_ url: URL) async {
        // Opening the app with a file can come before the first piece is on screen.
        while !isOpen { try? await Task.sleep(for: .milliseconds(50)) }
        await working?.value
        if let merging {
            message = "Choose what to keep in \(merging.title) first, then open the other file."
            return
        }
        let mayRead = url.startAccessingSecurityScopedResource()
        defer { if mayRead { url.stopAccessingSecurityScopedResource() } }
        let arrived: Exchange
        do { arrived = try await Self.read(url) } catch {
            message = switch error as? ArtStore.Failure {
            case .tooNew: "That file comes from a newer version of the app. Update this one to open it."
            case .tooBig: "That file is too big for this phone."
            default: "That file couldn't be opened. It may be damaged, or not a 3D Art piece."
            }
            return
        }
        showsGallery = false
        showsBlender = false
        isChoosingPiece = false
        if library.shelf.piece(arrived.piece)?.deleted != nil { library.change { $0.restore(piece: arrived.piece) } }
        guard library.shelf.piece(arrived.piece) != nil else {
            // Nothing here to match it with, so it becomes a piece of its own, wherever it is wanted.
            guard let place = await place(for: arrived) else {
                tell("\(arrived.title) wasn't brought in. Open the file again any time.", for: 5)
                return
            }
            await change { await self.load(arrived, in: place.folder) }
            return
        }
        if pieceID != arrived.piece { await open(arrived.piece) }
        // It stays closed if the piece on screen couldn't be saved first.
        guard isOpen, pieceID == arrived.piece else { return }
        // Something else may have started meanwhile.
        while isWorking { await working?.value }
        // What is posed or playing has to stand where it was made.
        if mode == .animate || mode == .scene { mode = .shapes }
        session.finishTouch()
        let document = session.document, revision = document.revision
        work {
            let plan = await Self.plan(
                arrived, document.scene, document.meshes.mapValues { $0.snapshot() }, document.ledger)
            guard self.pieceID == arrived.piece, self.session.document === document, document.revision == revision else {
                self.message = "\(arrived.title) changed while the file was being read. Open the file once more."
                return
            }
            if plan.conflicts.isEmpty {
                self.carryOut(plan)
                if plan.isEmpty { self.tell("\(arrived.title) is already up to date.", for: 4) }
            } else {
                self.merging = Merging(piece: arrived.piece, plan: plan, title: arrived.title, revision: revision)
            }
        }
        await working?.value
    }

    /// A piece that came from elsewhere and needs a place in My art.
    struct Arrival: Identifiable {
        let id = UUID()
        var title: String
        /// Where to start: beside the piece that is open.
        var folder: UUID?
    }

    /// Something is up already, and only one screen can be at a time.
    private var hasScreenUp: Bool {
        showsGallery || showsBlender || isChoosingPiece || outgoing != nil || preview != nil || finished != nil
            || merging != nil || message != nil
    }

    /// Asks where a piece goes. Nil when it isn't wanted.
    private func place(for arrived: Exchange) async -> PlacePicker.Place? {
        isBringingIn = true
        defer { isBringingIn = false }
        while arrival == nil {
            // What is being looked at is looked at first. Then it needs a moment to slide away.
            while hasScreenUp { try? await Task.sleep(for: .milliseconds(200)) }
            try? await Task.sleep(for: .milliseconds(700))
            guard !hasScreenUp else { continue }
            hasShownArrival = false
            arrival = Arrival(title: arrived.title, folder: library.shelf.piece(pieceID)?.folder)
            for _ in 0..<30 where !hasShownArrival { try? await Task.sleep(for: .milliseconds(100)) }
            // Something got in the way. Nobody could answer, so ask again.
            if !hasShownArrival { arrival = nil }
        }
        return await withCheckedContinuation { answer = $0 }
    }

    func arrivalIsShown() { hasShownArrival = true }

    func settle(_ arrival: Arrival, in place: PlacePicker.Place?) {
        // Only the first answer counts.
        guard self.arrival?.id == arrival.id, let answer else { return }
        self.arrival = nil
        self.answer = nil
        answer.resume(returning: place)
    }

    @concurrent nonisolated private static func plan(
        _ arrived: Exchange, _ scene: ArtCore.Scene, _ meshes: [ObjectID: SculptMesh.Snapshot], _ ledger: Exchange.Ledger
    ) async -> MergePlan {
        .make(arrived, scene: scene, meshes: meshes, ledger: ledger)
    }

    /// Blender's changes and this phone's, with questions about shapes changed in both.
    struct Merging: Identifiable {
        let id = UUID()
        var piece: UUID
        var plan: MergePlan
        var title: String
        /// How the document was when the plan was made.
        var revision: Int
    }

    /// Carries out what was chosen in the merge sheet.
    func finishMerge(_ plan: MergePlan) {
        guard !isWorking, let merging else { return }
        self.merging = nil
        guard merging.piece == pieceID, merging.revision == session.document.revision else {
            message = "\(merging.title) changed meanwhile. Open the file once more."
            return
        }
        carryOut(plan)
    }

    private func carryOut(_ plan: MergePlan) {
        session.finishTouch()
        session.document.merge(plan)
        session.refreshAfterMerge()
        refresh()
        wake()
        guard !plan.isEmpty else { return }
        mode = .shapes
        func count(_ n: Int, _ what: String) -> String? { n == 0 ? nil : "\(n) \(n == 1 ? "shape" : "shapes") \(what)" }
        let changed = plan.changedCount + plan.conflicts.count { $0.keep != .phone }
        let parts = [
            count(plan.added.count, "added"), count(changed, "updated"), count(plan.removed.count, "removed"),
        ].compactMap(\.self)
        tell(parts.isEmpty ? "Kept this phone's version" : "From Blender: " + parts.joined(separator: ", ") + ". Undo takes it back.", for: 7)
    }

    private func load(_ arrived: Exchange, in folder: UUID?) async {
        library.change { $0.addPiece(arrived.piece, title: arrived.title, in: folder) }
        use(SculptSession(document: await Self.build(arrived)), as: arrived.piece,
            savedIn: ArtStore(folder: library.shelf.place(of: arrived.piece)))
        mode = .shapes
        savedRevision = -1
        save()
        // Only then does My art know it, should the same file be opened again.
        await saving?.value
        let path = library.shelf.path(to: folder).map(\.name)
        tell("\(arrived.title) is in \(path.isEmpty ? "My art" : path.joined(separator: ", "))", for: 4)
    }

    @concurrent nonisolated private static func build(_ arrived: Exchange) async -> sending ArtDocument {
        arrived.makeDocument()
    }

    @concurrent nonisolated private static func read(_ url: URL) async throws -> Exchange {
        try Exchange(reading: Data(contentsOf: url))
    }

    func sendPicture() {
        session.finishTouch()
        let title = title
        work {
            _ = await self.finishedSkins()
            guard let image = self.takePicture(1500, 1500) else { return self.tell("There is nothing to send yet.") }
            do { self.outgoing = Outgoing(url: try Sending.picture(image, title: title)) } catch {
                self.message = "The picture couldn't be made: \(error.localizedDescription)"
            }
        }
    }

    /// The piece turning around once. Plays anywhere, also where models don't open.
    func sendVideo() {
        session.finishTouch()
        guard hasArt else { return tell("There is nothing to send yet.") }
        let title = title
        tell("Making a short video")
        work {
            do {
                _ = await self.finishedSkins()
                // What moves is shown a few times over, and always to its end.
                let motion = self.session.motion, length = motion.duration
                let seconds = !motion.moves ? 6 : max(1, (6 / length).rounded()) * length
                self.outgoing = Outgoing(url: try await Sending.video(title: title, seconds: seconds) { moment in
                    guard !motion.isEmpty else { return self.takeVideoPicture(Sending.videoSide, moment) }
                    // One pose alone is how it stands, as it is in the model that is sent.
                    let t = motion.moves ? (Double(moment) * seconds).truncatingRemainder(dividingBy: length) : 0
                    return self.session.showing(moment: t) { self.takeVideoPicture(Sending.videoSide, moment) }
                })
            } catch { self.message = "The video couldn't be made: \(error.localizedDescription)" }
        }
    }

    var title: String { library.title(of: pieceID) }

    var canAddDetail: Bool { triangleCount > 0 && triangleCount * 4 <= SculptSession.triangleLimit }

    /// Four times as many triangles, so the brush can make marks half the size.
    func addDetail() {
        session.finishTouch()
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

    /// Spreads the points evenly again, after a lot of pulling.
    func evenOut() {
        guard !isWorking, let plan = session.planEvenOut() else { return }
        work {
            let mesh = await Self.build(plan)
            self.tell(self.session.finishEvenOut(plan, with: mesh)
                ? "Evened out, with your fine marks kept."
                : "That one is too thin to even out.", for: 3)
        }
    }

    func hideProtected() {
        hidesProtected.toggle()
        if hidesProtected { tell("Out of the way, not gone. Show blue brings it back.", for: 4) }
    }

    func swapProtection() { command { $0.swapProtection() } }

    func clearProtection() {
        hidesProtected = false
        command { $0.clearProtection() }
    }

    func hideActive() {
        command { $0.hideActive() }
        tell("Hidden. Bring it back from More.", for: 3)
    }

    func showHidden() { command { $0.showHidden() } }

    // MARK: Lights, views and finished pictures

    func choose(_ sky: Sky) {
        command { $0.choose(sky) }
        learn(.sky)
    }

    func turnSun(by drag: CGSize) {
        command { $0.turnSun(by: Vec2(Float(drag.width), Float(drag.height))) }
        learn(.sun)
    }

    func setBrightness(_ v: Float) { command { $0.setBrightness(v) } }
    func setHaze(_ v: Float) { command { $0.setHaze(v) } }
    func setLamp(_ change: (inout Light) -> Void) { command { $0.setLamp(change) } }
    func finishAdjusting() { command { $0.finishAdjusting() } }

    // MARK: Making things move

    func setTime(_ t: Double) { command { $0.setTime(t) } }

    func togglePlay() {
        guard hasMotion || isPlaying else {
            return tell("Nothing moves yet. Tap Ready-made, or drag the orange bar to another time and move the shape.", for: 5)
        }
        command { $0.togglePlay() }
    }

    func setDuration(_ seconds: Double) { command { $0.setDuration(seconds) } }

    func addPose() {
        guard command({ $0.addPose() }) else { return }
        tell("It stays like this at this moment. Hold it again later to make it wait.", for: 4)
    }

    func removePose() { command { $0.removePose() } }

    func endAsItBegan() { command { $0.endAsItBegan() } }

    func clearMotion() { command { $0.clearMotion() } }

    func removeBone() { command { $0.removeBone() } }

    func add(_ move: ReadyMove) {
        var isAdded = false
        guard command({ isAdded = $0.add(move) }) else { return }
        guard isAdded else { return tell("It stays put, so nothing was added. Tap it in Shapes to let it move.", for: 4) }
        if !learned.contains(.readyMove) { tell("Each dot on the time bar is a pose in the \(move.title.lowercased()). Tap Pause to change one.", for: 5) }
        learn(.readyMove)
    }

    /// Picks up a tool, unless bones would move only one of several shapes. Then it asks first.
    func choose(_ tool: AnimateTool) {
        if tool == .bones, session.needsGathering, let plan = session.planGather() {
            gathering = plan.count
            gatheringLosesMotion = session.gatheringLosesMotion
        } else if tool == .pose, !hasBones {
            tell("Only something with bones can bend. Tap Bones to put some in.", for: 4)
        } else {
            animateTool = tool
        }
    }

    /// Makes everything one body as it is, and starts putting bones in it.
    func gatherForBones() {
        guard !isWorking, let plan = session.planGather() else { return }
        work {
            let mesh = await Self.build(plan)
            if self.session.finishGather(plan, with: mesh) { self.animateTool = .bones }
        }
    }

    /// Works out how bones move a shape as soon as either has changed, without holding up the
    /// screen.
    private func bendInBackground() {
        guard !isSkinning, let plan = session.planSkin() else { return }
        isSkinning = true
        let session = session
        Task {
            session.finishSkin(plan, with: await Self.build(plan))
            isSkinning = false
            refresh()
            wake()
        }
    }

    /// How every shape with bones is moved by them, for sending.
    private func finishedSkins() async -> [ObjectID: BoneSkin] {
        let session = session
        while let plan = session.planSkin() { session.finishSkin(plan, with: await Self.build(plan)) }
        var skins: [ObjectID: BoneSkin] = [:]
        for object in session.document.scene.objects { skins[object.id] = session.skin(of: object.id) }
        return skins
    }

    func addLamp() {
        var isAdded = false
        guard command({ isAdded = $0.addLamp() }) else { return }
        tell(isAdded ? "Drag the lamp where you want it" : "That's as many lamps as a scene can have", for: 3)
        if isAdded { learn(.lamp) }
    }

    func keepShot() {
        guard command({ $0.keepShot(pictureShape) }) else { return }
        tell("Kept. Tap Keep view again to come back to it.", for: 3)
    }

    func show(_ shot: Shot) {
        command { if let shape = $0.show(shot: shot.id) { pictureShape = shape } }
    }

    func delete(_ shot: Shot) { command { $0.deleteShot(shot.id) } }

    /// Makes a finished picture of what is inside the frame, and shows it.
    func makePicture() {
        session.finishTouch()
        let title = title, shape = pictureShape
        work {
            self.pictureProgress = 0
            defer { self.pictureProgress = nil }
            _ = await self.finishedSkins()
            guard let image = await self.finishPicture(shape, { self.pictureProgress = $0 }) else {
                if UIApplication.shared.applicationState == .active {
                    self.tell("The picture couldn't be made. Try again with fewer things in the scene.", for: 5)
                } else {
                    // Waits until someone is back to read it.
                    self.message = "Leaving the app stopped the picture. Tap Picture to make it again."
                }
                return
            }
            do { self.finished = Finished(image: image, url: try Sending.picture(image, title: title)) } catch {
                self.message = "The picture couldn't be saved: \(error.localizedDescription)"
            }
            self.learn(.picture)
        }
    }

    /// The time the system gives to finish something once the app is put away.
    private final class TimeAway {
        private var id = UIBackgroundTaskIdentifier.invalid

        init() {
            // Out of time, the version before is still there. Not letting go would end the app.
            id = UIApplication.shared.beginBackgroundTask(withName: "Save") { [weak self] in self?.end() }
        }

        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }

    private func work(_ body: @escaping () async -> Void) {
        guard !isWorking, isOpen else { return }
        isWorking = true
        working = Task {
            await body()
            isWorking = false
            refresh()
            wake()
        }
    }

    @concurrent nonisolated private static func make(_ shape: StartingShape, detail: Int = 90) async -> SculptMesh {
        SculptMesh(shape.makeMesh(detail: detail))
    }

    @concurrent nonisolated private static func copy(_ snapshot: SculptMesh.Snapshot) async -> SculptMesh {
        SculptMesh(snapshot.makeMesh())
    }

    @concurrent nonisolated private static func build(_ plan: SculptSession.JoinPlan) async -> SculptMesh? {
        plan.build()
    }

    @concurrent nonisolated private static func build(_ plan: SkinPlan) async -> BoneSkin { plan.build() }

    @concurrent nonisolated private static func build(_ plan: GatherPlan) async -> SculptMesh { plan.build() }

    @concurrent nonisolated private static func build(_ plan: SculptSession.EvenPlan) async -> SculptMesh? {
        plan.build()
    }

    @concurrent nonisolated private static func build(_ plan: PuffPlan) async -> (mesh: SculptMesh, transform: Transform)? {
        plan.build()
    }

    @concurrent nonisolated private static func refine(_ snapshot: SculptMesh.Snapshot) async -> SculptMesh {
        SculptMesh(snapshot.makeMesh().subdivided())
    }
}
