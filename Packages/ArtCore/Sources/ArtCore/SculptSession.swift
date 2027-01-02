import Foundation

/// Ties fingers, camera, brush and document together. The app's screen only forwards touches
/// and draws what this holds, so the whole path from finger to clay can be tested without a
/// phone.
public final class SculptSession {
    public let document: ArtDocument
    /// The object being worked on. It may have been deleted since.
    public internal(set) var activeID: ObjectID { didSet { if activeID != oldValue { activeCopy = 0 } } }
    /// Whether the twin is the one that was touched, when the active object has one.
    public internal(set) var isOnTwin = false
    /// Which one of a row or a ring was touched.
    public internal(set) var activeCopy = 0

    /// What one finger on the model does.
    public enum Mode: String, CaseIterable, Sendable {
        /// Picks shapes up, and moves, turns and sizes them.
        case shapes
        case sculpt
        /// Draws lines in space and on things.
        case draw
        /// Colors things.
        case paint
        /// Makes things move.
        case animate
        /// Lights, views and finished pictures.
        case scene
    }
    public var mode = Mode.sculpt {
        // Finished while the old mode still says how, such as where a raised brush is.
        willSet { if newValue != mode { finishTouch(); joining = nil } }
        didSet {
            guard mode != oldValue else { return }
            if [.animate, .scene].contains(mode) || [.animate, .scene].contains(oldValue) { settleTime() }
            // Only Scene has anything to do with lamps.
            if mode != .scene, activeObject?.light != nil {
                activeID = document.scene.objects.last {
                    $0.light == nil && $0.isVisible && document.meshes[$0.id] != nil
                }?.id ?? ObjectID()
                isOnTwin = false
            }
            isPicked = activeObject?.isVisible == true
                && ((mode == .shapes || mode == .animate) && mesh != nil || mode == .scene && activeObject?.light != nil)
            if mode != .draw { sheet = nil }
        }
    }

    public var viewport: Viewport {
        didSet {
            // Nothing sensible can be framed before the screen has a size.
            if oldValue.size == .zero, viewport.size != .zero, !hasFramed { frameAll(animated: false) }
        }
    }
    public internal(set) var camera: OrbitCamera
    private var hasFramed = false

    public var brushes: [BrushKind: Brush]
    private var sculptKind: BrushKind = .build
    /// The brush in hand, which depends on the mode.
    public var kind: BrushKind {
        get { mode == .paint ? (paintTool == .soften ? .soften : .paint) : sculptKind }
        set {
            // The depth bar goes away with Grab, and nothing else would end a pull without a finger.
            if newValue != sculptKind { endSteeringPull() }
            sculptKind = newValue
        }
    }

    // Painting. See Painting.swift.
    public var paint = Paint(color: PointColor(232, 124, 44, 255))
    private var fillAt: Vec2?
    /// What was in hand before a finger began picking.
    var paintBefore: Paint?
    /// The last color tried out while someone is still choosing.
    var trial: (object: ObjectID, revision: Int)?
    public var paintTool: PaintTool = .brush

    // Shapes. See Arranging.swift.
    public var tool: MoveTool = .move
    /// Whether a shape being moved settles on whatever is behind it.
    public var sticks = true
    /// Whether the active object is picked in shapes mode, with its handles showing.
    public internal(set) var isPicked = false
    /// Shapes chosen so far to be joined with the active one. Nil when not joining.
    public internal(set) var joining: Set<ObjectID>?
    var move: LiveMove?
    /// The row or ring being spread out.
    var spreading: Spreading?
    /// The shape being bowed.
    var bending: LiveBend?
    /// Which way a shape is to be bowed, once someone has said so.
    var chosenWay: (object: ObjectID, way: ArchWay)?
    /// How far shapes reached when last measured, since a drag asks the same again and again.
    var reaches: [(mesh: SculptMesh, revision: UInt64, local: Vec3, reach: Float)] = []
    /// Where the finger landed.
    var moveStart: Vec2?
    public internal(set) var measure: Measure?
    /// Goes up each time a move clicks into place, for a tap on the fingertip.
    public internal(set) var snapCount = 0

    // Drawing. See Sketching.swift.
    public var pen: Pen = .line
    /// Half the thickness of a line on screen, in points.
    public var penRadius: Float = 5
    public var penColor = PointColor(236, 233, 226, 255)
    /// Whether what is drawn on one side appears on the other too.
    public internal(set) var mirrorsLines: Bool
    /// The flat sheet lines are kept to, when it is out.
    public internal(set) var sheet: Sheet?
    var line: LiveLine?
    /// The line being drawn, before it becomes part of a sketch.
    public internal(set) var lineMesh: SculptMesh?
    /// How near or far the last line was, so the next one joins it.
    var drawDepth: Vec3?
    /// Whether lines follow what they touch. Otherwise each stays on the pane, in front of things or
    /// behind them.
    public var linesStick = true { didSet { if linesStick { wantsNext = false } } }
    /// What was drawn last, for as long as it can be pushed nearer or farther.
    var lastMark: LastMark?
    /// What was drawn in a row, for as long as more may be added to it. See Sketching.swift.
    var figure: Figure?
    /// What it was before each part of it, for undo.
    var figurePast: [Figure?] = []
    var markSteering: MarkSteering?
    /// The depth bar was told to leave the last line alone.
    var wantsNext = false
    /// A finished outline, waiting to be filled.
    var puffs: [PuffPlan] = []

    /// Whether brushes add points where the clay is too coarse for them.
    public var addsDetail = true
    /// Whether parts that are protected are out of sight, to reach what is behind them.
    public var hidesProtected = false

    /// How far above the finger the brush works, in points.
    public var raise: Float = 0
    public var brush: Brush {
        get { brushes[kind]! }
        set { brushes[kind] = newValue }
    }

    /// Where the brush is, while a finger is sculpting.
    public struct Cursor: Equatable, Sendable {
        public var finger: Vec2
        /// On screen. Differs from `finger` when the brush is raised.
        public var point: Vec2
        /// On the model, in the world. Nil while the brush is off the edge.
        public var surface: Spot?
        /// The other side's brush, while mirror is on.
        public var mirrored: Spot?

        public struct Spot: Equatable, Sendable {
            public var position: Vec3
            public var normal: Vec3
            public var radius: Float
        }
    }
    public private(set) var cursor: Cursor?

    /// Things a person has now done with their fingers, so the app can stop explaining them.
    public enum Skill: String, CaseIterable, Sendable {
        case sculpt, turn, moveView, undo, moveShape, spread, together, draw, paint, pose, secondPose, play, bone, bend
    }

    // Animating. See Animating.swift.
    public var animateTool = AnimateTool.move {
        didSet { if animateTool != oldValue { finishTouch(); isPlaying = false; pickedBone = nil; poseNow() } }
    }
    /// The moment being shown, in seconds.
    public internal(set) var time = 0.0
    public internal(set) var isPlaying = false
    var lastTick: Double?
    var playedFrom = 0.0
    public internal(set) var pickedBone: UUID?
    var boneDrag: BoneDrag?
    var skins: [ObjectID: (instance: UUID, revision: UInt64, skeleton: Skeleton, skin: BoneSkin)] = [:]

    public internal(set) var practiced: Set<Skill> = []
    /// What glows in each shape, as last found.
    var glowing: [ObjectID: (instance: UUID, revision: UInt64, glows: [Glow])] = [:]

    private var touches = TouchInterpreter()
    private(set) var live: LiveStroke?
    /// The last pull, for as long as it can still be pushed nearer or farther.
    private var lastPull: LastPull?
    /// What is happening seen from the side, while how near or far it is can't be told otherwise.
    /// See Depth.swift.
    public internal(set) var sideView: SideView?
    var sideWatch: SideWatch?
    /// The scene as it was before a control started changing it.
    var adjusting: Scene?
    private var protection: (mesh: SculptMesh, revision: UInt64, isAny: Bool)?
    struct LiveStroke {
        var stroke: SculptStroke
        var kind: BrushKind
        var mirrors: Bool
        var object: ObjectID
        var mesh: SculptMesh
        var path: StrokePath
        var waiting: [Vec2]
        var ended = false
        var toObject: Mat4
        var toWorld: Mat4
        /// Object size of one world unit.
        var scale: Float
        var hold: Hold?
        /// How big the brush is in the world, for what it holds.
        var radius: Float = 0
    }
    private struct LastPull {
        var object: ObjectID
        var isTwin: Bool
        var copy: Int
        var brush: Brush
        var start: Vec3
        var normal: Vec3
        var tip: Vec3
        var lift: Vec3
        var radius: Float
        /// Nothing else may have happened since.
        var revision: Int
        /// False when a spot was only touched, and there is nothing to take back yet.
        var isRecorded: Bool
    }

    private var flight: (from: OrbitCamera, to: OrbitCamera, start: Double?)?
    static let flightTime = 0.3
    private var lensTick: Double?

    /// - Parameters:
    ///   - camera: the view to keep exactly as it is.
    ///   - angle: with no such view, where to look from before everything is framed.
    /// - Parameter time: the moment that was being shown, for what moves.
    public init(
        document: ArtDocument, camera: OrbitCamera? = nil, startingAt angle: OrbitCamera = OrbitCamera(), time: Double = 0
    ) {
        self.document = document
        mirrorsLines = document.scene.floor == nil
        activeID = document.scene.objects.first { document.meshes[$0.id] != nil && $0.light == nil }?.id ?? ObjectID()
        viewport = Viewport(size: .zero)
        self.camera = camera ?? angle
        hasFramed = camera != nil
        self.time = clamp(time, 0, document.scene.motion.duration)
        brushes = Dictionary(uniqueKeysWithValues: BrushKind.allCases.map { ($0, .standard($0)) })
    }

    public var mesh: SculptMesh? { document.meshes[activeID] }
    public var isStroking: Bool { live != nil || markSteering?.isTakenBack == true }
    public var canUndo: Bool { document.canUndo || live?.stroke.hasChanges == true }

    // MARK: Fingers

    public func touchBegan(_ s: TouchSample) {
        flight = nil
        handle(touches.began(s) { self.canWork(at: $0) })
    }
    public func touchMoved(_ s: TouchSample) { handle(touches.moved(s)) }
    public func touchEnded(_ s: TouchSample) { handle(touches.ended(s)) }
    public func touchesCancelled() { handle(touches.cancelled()) }

    /// Turns the model from a control outside the picture. Works during a stroke too, so one
    /// thumb can hold the brush while the other turns.
    public func turn(by drag: Vec2) {
        flight = nil
        practiced.insert(.turn)
        turnAroundArt()
        camera.orbit(by: drag)
    }

    private func handle(_ actions: [TouchAction]) {
        for action in actions {
            switch action {
            case .strokeBegan(let p):
                switch mode {
                case .shapes, .scene: beginMove(p)
                case .animate: beginPose(p)
                case .sculpt: beginStroke(p)
                case .paint: beginPaint(p)
                case .draw: beginLine(p)
                }
            case .strokeMoved(let p):
                switch mode {
                case .shapes, .scene: continueMove(p)
                case .animate: continuePose(p)
                case .sculpt: moveStroke(p)
                case .paint: if paintTool == .pick { pickPaint(at: raised(p)) } else { moveStroke(p) }
                case .draw: moveLine(p)
                }
            case .strokeEnded:
                switch mode {
                case .shapes, .scene: endMove()
                case .animate: endPose()
                case .sculpt: endStroke()
                case .paint: endStroke(); endPaint()
                case .draw: endLine()
                }
            case .strokeCancelled:
                switch mode {
                case .shapes, .scene: cancelMove()
                case .animate: cancelPose()
                case .sculpt: cancelStroke()
                case .paint: cancelStroke(); cancelPaint()
                case .draw: cancelLine()
                }
            case .tap(let p):
                switch mode {
                case .shapes, .scene: pick(at: p)
                case .animate: pickPose(at: p)
                case .sculpt: touchSpot(at: p)
                case .paint: touchUp(at: p)
                case .draw: dot(at: p)
                }
            case .doubleTap(let p) where mode == .draw: dot(at: p)
            case .doubleTap(let p) where mode == .paint && sceneHit(raised(p)) != nil: touchUp(at: p)
            case .orbit(let d):
                practiced.insert(.turn)
                turnAroundArt()
                camera.orbit(by: d)
            case .panZoom(let drag, let scale, let center):
                practiced.insert(.moveView)
                keepPivot(near: center)
                camera.pan(by: drag, viewport)
                camera.zoom(by: scale, around: center, viewport)
            case .doubleTap(let p) where joining != nil: pick(at: p)
            case .doubleTap(let p):
                if let hit = shownHit(raised(p)) {
                    fly(to: camera.focusing(on: hit.position))
                } else {
                    frameAll(animated: true)
                }
            case .undo:
                practiced.insert(.undo)
                undo()
            case .redo: redo()
            }
        }
    }

    func raised(_ p: Vec2) -> Vec2 { mode == .sculpt || mode == .paint ? Vec2(p.x, p.y - raise) : p }

    // MARK: Hit testing

    /// A place on one of the objects.
    struct SceneHit {
        var object: ObjectID
        var isTwin: Bool
        var copy = 0
        var local: SculptMesh.Hit
        var position: Vec3
        var normal: Vec3
        var distance: Float
    }

    /// The nearest thing a line of sight meets.
    ///
    /// - Parameter throughLines: look past anything drawn.
    /// - Parameter onlyLocked: look past anything that isn't kept still.
    func sceneHit(
        _ ray: Ray, skipping skipped: ObjectID? = nil, skippingAll others: Set<ObjectID> = [], throughLines: Bool = false,
        onlyLocked: Bool = false
    ) -> SceneHit? {
        var best: SceneHit?
        for object in document.scene.objects where object.isVisible && object.id != skipped && !others.contains(object.id) {
            if onlyLocked, !object.isLocked { continue }
            if throughLines, case .drawing = object.content { continue }
            // Lamps are there only while a picture is being set up, and never hold anything up.
            if object.light != nil, mode != .scene || skipped != nil { continue }
            guard let mesh = document.meshes[object.id] else { continue }
            let places = document.scene.placings(of: object.id), box = places.count > 2 ? mesh.bounds : .empty
            for place in places {
                let matrix = place.matrix
                // Most of a long row is nowhere near.
                if !box.isEmpty, ray.entry(into: box.transformed(by: matrix)) == nil { continue }
                guard let hit = hit(mesh, ray, toObject: matrix.affineInverse, toWorld: matrix)
                else { continue }
                let distance = (hit.world - ray.origin).length
                if distance < best?.distance ?? .infinity {
                    best = SceneHit(
                        object: object.id, isTwin: place.isTwin, copy: place.copy, local: hit.local, position: hit.world,
                        normal: hit.worldNormal, distance: distance)
                }
            }
        }
        return best
    }

    func sceneHit(_ point: Vec2) -> SceneHit? { sceneHit(camera.ray(through: point, viewport)) }

    /// Whether one finger here works on something. Anywhere else it turns the view.
    private func canWork(at point: Vec2) -> Bool {
        // A pen can start anywhere. The View dial turns things while it is out.
        if mode == .draw { return true }
        if mode == .shapes || mode == .scene, handle(at: point) != nil || isOnSpreadKnob(point) { return true }
        if mode == .animate { return canPose(at: point) }
        guard let hit = sceneHit(raised(point)) else { return false }
        // While setting up a picture only lamps move, so a finger can turn the view from
        // anywhere else.
        if mode == .scene { return document.scene[hit.object]?.light != nil }
        // Something kept still can't be moved or dented, but it can be painted.
        return mode == .paint || document.scene[hit.object]?.isLocked != true
    }

    /// Where the active object is, on the side that was touched.
    var activeMatrix: Mat4 {
        let places = document.scene.placings(of: activeID)
        return (places.first { $0.copy == activeCopy && $0.isTwin == isOnTwin } ?? places.first { $0.copy == activeCopy } ?? places[0]).matrix
    }

    private func hit(_ mesh: SculptMesh, _ ray: Ray, toObject: Mat4, toWorld: Mat4)
        -> (local: SculptMesh.Hit, world: Vec3, worldNormal: Vec3)?
    {
        let local = Ray(
            origin: toObject.transformPoint(ray.origin),
            direction: toObject.transformVector(ray.direction).normalized())
        guard let hit = mesh.hit(by: local, skipsProtected: hidesProtected) else { return nil }
        // Normals go through the inverse transpose, so uneven scaling keeps them upright.
        let n = hit.normal
        let m = toObject
        let worldNormal = Vec3(
            m.c0.x * n.x + m.c0.y * n.y + m.c0.z * n.z,
            m.c1.x * n.x + m.c1.y * n.y + m.c1.z * n.z,
            m.c2.x * n.x + m.c2.y * n.y + m.c2.z * n.z
        ).normalized()
        return (hit, toWorld.transformPoint(hit.position), worldNormal)
    }

    // MARK: Strokes

    private func beginStroke(_ finger: Vec2) {
        finishStroke()
        // Whatever the finger lands on is what gets sculpted.
        guard let hit = sceneHit(raised(finger)), let object = document.scene[hit.object],
            mode == .paint || !object.isLocked
        else { return }
        cursor = Cursor(finger: finger, point: raised(finger))
        guard var new = makeStroke(on: hit.object, isTwin: hit.isTwin, copy: hit.copy, with: brush, kind, at: finger) else { return }
        if kind == .grab {
            takeHold(
                &new, of: Hold(hit.position, hit.normal, at: raised(finger), camera), radius: brushRadius(.grab, at: hit.position))
        } else {
            new.waiting = [finger]
        }
        live = new
    }

    /// Gets an object ready to be brushed.
    private func makeStroke(
        on id: ObjectID, isTwin: Bool, copy: Int, with b: Brush, _ kind: BrushKind, at finger: Vec2
    ) -> LiveStroke? {
        guard let object = document.scene[id] else { return nil }
        activeID = id
        isOnTwin = isTwin
        activeCopy = copy
        // Once it is sculpted, a drawing is clay.
        if let scene = sceneWithClay(activeID) { document.prepare(.scene(scene)) }
        evenOutScale()
        guard let mesh = document.meshes[activeID] else { return nil }
        let toWorld = activeMatrix
        // A twin follows by itself. Only an object in the middle needs both sides brushed.
        let bothSides = object.mirrors && !document.scene.isPair(activeID)
        let toObject = toWorld.affineInverse
        return LiveStroke(
            stroke: SculptStroke(
                on: mesh, brush: b, mirror: bothSides,
                detailLimit: addsDetail ? Self.triangleLimit : 0, paint: paint),
            kind: kind,
            mirrors: object.mirrors, object: activeID, mesh: mesh,
            path: StrokePath(start: finger, spacing: b.screenRadius * SculptStroke.spacing),
            waiting: [], toObject: toObject, toWorld: toWorld,
            scale: toObject.transformVector(Vec3(1, 1, 1).normalized()).length)
    }

    // MARK: Pulling

    var hold: Hold? { live?.hold }
    var isHolding: Bool { live?.hold != nil }
    var hasLastPull: Bool { lastPull?.revision == document.revision && document.scene[lastPull!.object]?.isVisible == true }

    /// Where the last pull ended, while it can still be changed.
    public var lastPulled: Vec3? {
        guard mode == .sculpt, canSteer else { return nil }
        return live == nil ? lastPull?.tip : hold?.finger == nil ? hold?.tip : nil
    }

    private func takeHold(_ new: inout LiveStroke, of hold: Hold, radius: Float) {
        new.hold = hold
        new.radius = radius
        new.stroke.beginGrab(.init(
            center: new.toObject.transformPoint(hold.start), normal: Vec3(0, 0, 1), radius: radius * new.scale))
    }

    /// A tap with Grab chooses a spot to push or pull without dragging it first.
    private func touchSpot(at p: Vec2) {
        finishStroke()
        guard kind == .grab, let hit = sceneHit(raised(p)), document.scene[hit.object]?.isLocked != true else { return }
        lastPull = LastPull(
            object: hit.object, isTwin: hit.isTwin, copy: hit.copy, brush: brush, start: hit.position, normal: hit.normal, tip: hit.position, lift: .zero,
            radius: brushRadius(.grab, at: hit.position), revision: document.revision, isRecorded: false)
    }

    /// Takes the last pull back up where it ended, without a finger on it.
    private func reopenPull() {
        guard live == nil, hasLastPull, let pull = lastPull else { return }
        if pull.isRecorded { document.undo() }
        // Until a spot has been moved, it goes by the brush as it is now.
        let b = pull.isRecorded ? pull.brush : brushes[.grab]!
        let radius = pull.isRecorded ? pull.radius : brushRadius(.grab, at: pull.start)
        guard var new = makeStroke(on: pull.object, isTwin: pull.isTwin, copy: pull.copy, with: b, .grab, at: .zero) else { return }
        takeHold(&new, of: Hold(pull.start, pull.normal, at: nil, tip: pull.tip, lift: pull.lift, camera), radius: radius)
        live = new
    }

    func steerPull(by points: Float) {
        if live == nil { reopenPull() }
        guard let hold = live?.hold else { return }
        live!.hold!.push(points * camera.worldPerPoint(at: hold.tip, viewport), viewport)
    }

    func endSteeringPull() {
        if let hold, hold.finger == nil { finishStroke() }
    }

    /// Ends a pull. Nil when it went nowhere, which is a way to choose a spot.
    private func endPull(_ current: LiveStroke, _ hold: Hold) -> SculptDelta? {
        let isStill = (hold.tip - hold.start).length < 0.5 * camera.worldPerPoint(at: hold.start, viewport)
        if isStill { current.stroke.cancel() }
        return isStill ? nil : current.stroke.finish()
    }

    /// A shape that was stretched one way would stretch every mark made on it too. So its
    /// size goes into its points first, which looks the same.
    func evenOutScale() {
        guard let mesh = document.meshes[activeID], let s = unevenScale(activeID) else { return }
        document.prepare(.group([
            .mesh(activeID, SculptMesh(copying: mesh, scaledBy: s)), .scene(sceneWithoutStretch(activeID)),
        ]))
    }

    /// How an object is stretched, when that is more in one direction than in another.
    func unevenScale(_ id: ObjectID) -> Vec3? {
        guard let s = document.scene[id]?.transform.scale else { return nil }
        let most = max(s.x, s.y, s.z), least = min(s.x, s.y, s.z)
        return least > 0 && most / least > 1.03 ? s : nil
    }

    private func sceneWithoutStretch(_ id: ObjectID) -> Scene {
        var scene = document.scene
        guard let object = scene[id] else { return scene }
        if object.source != nil { scene[id]?.stretch = (object.stretch ?? .one) * object.transform.scale }
        scene.movePoints(of: id, by: object.transform.scale)
        return scene
    }

    /// The scene once the points of a drawing count for more than its lines. Nil when they
    /// already do.
    func sceneWithClay(_ id: ObjectID) -> Scene? {
        guard case .drawing = document.scene[id]?.content else { return nil }
        var scene = document.scene
        scene[id]?.content = .mesh
        return scene
    }

    private func beginPaint(_ p: Vec2) {
        switch paintTool {
        case .brush, .soften: beginStroke(p)
        // Only once the finger lifts, since a second one may still land to zoom.
        case .fill: fillAt = raised(p)
        case .pick: pickPaint(at: raised(p))
        }
    }

    /// A tap leaves one mark.
    private func touchUp(at p: Vec2) {
        beginPaint(p)
        finishStroke()
        endPaint()
    }

    private func endPaint() {
        if let fillAt { fill(at: fillAt) }
        fillAt = nil
        paintBefore = nil
    }

    private func cancelPaint() {
        if let paintBefore { paint = paintBefore }
        fillAt = nil
        paintBefore = nil
    }

    private func moveStroke(_ finger: Vec2) {
        guard live != nil else { return }
        cursor?.finger = finger
        cursor?.point = raised(finger)
        if live!.hold != nil {
            live!.hold!.finger = raised(finger)
        } else {
            live!.waiting += live!.path.move(to: finger)
        }
    }

    private func endStroke() {
        guard live != nil else { return }
        if live!.hold == nil { live!.waiting += live!.path.finish() }
        live!.ended = true
    }

    private func cancelStroke() {
        // A pull can come a long way by the other thumb while this finger hardly moves.
        if hold?.isSteered == true { return finishStroke() }
        live?.stroke.cancel()
        document.dropPrepared()
        live = nil
        cursor = nil
    }

    /// Completes any stroke at once. Called before anything that must not run in the middle
    /// of one, such as undo or saving.
    public func finishStroke() {
        guard live != nil else { return }
        endStroke()
        workOnStroke(budget: .infinity)
    }

    /// Completes whatever a finger is in the middle of. Every command starts with this, because
    /// the other thumb can reach the controls during a stroke or a drag. The finger has to
    /// land again to go on.
    public func finishTouch() {
        finishAdjusting()
        fillAt = nil
        paintBefore = nil
        finishStroke()
        endMove()
        endSpreading()
        endBone()
        endLine()
        endSteeringMark()
    }

    /// The press the brush makes at a place on the screen, and the cursor to go with it.
    private func dab(at finger: Vec2, _ live: LiveStroke) -> SculptStroke.Dab? {
        let ray = camera.ray(through: raised(finger), viewport)
        guard let hit = hit(live.mesh, ray, toObject: live.toObject, toWorld: live.toWorld) else {
            cursor?.surface = nil
            cursor?.mirrored = nil
            return nil
        }
        let radius = brushRadius(live.kind, at: hit.world)
        showCursor(Cursor.Spot(position: hit.world, normal: hit.worldNormal, radius: radius), live)
        return SculptStroke.Dab(
            center: hit.local.position, normal: hit.local.normal, radius: radius * live.scale)
    }

    private func showCursor(_ spot: Cursor.Spot, _ live: LiveStroke) {
        cursor?.surface = spot
        guard live.mirrors else { return }
        if document.scene.isPair(live.object) {
            cursor?.mirrored = Cursor.Spot(
                position: spot.position.mirroredX, normal: spot.normal.mirroredX, radius: spot.radius)
            return
        }
        let m = live.toWorld, back = live.toObject
        cursor?.mirrored = Cursor.Spot(
            position: m.transformPoint(back.transformPoint(spot.position).mirroredX),
            normal: m.transformVector(back.transformVector(spot.normal).mirroredX).normalized(),
            radius: spot.radius)
    }

    private func brushRadius(_ kind: BrushKind, at p: Vec3) -> Float {
        brushes[kind]!.screenRadius * camera.worldPerPoint(at: p, viewport)
    }

    /// Presses the brush at each waiting place, stopping once `budget` seconds are used so
    /// the picture keeps moving. What is left waits for the next frame.
    private func workOnStroke(budget: Double) {
        guard var current = live else { return }
        let start = ContinuousClock.now
        var done = 0
        if var hold = current.hold {
            hold.follow(camera, viewport) { ray in
                current.stroke.beforeGrab { hit(current.mesh, ray, toObject: current.toObject, toWorld: current.toWorld)?.world }
            }
            current.hold = hold
            current.stroke.slideGrab(hold.slide(current.radius).map {
                (current.toObject.transformVector($0.way).normalized(), $0.ahead * current.scale)
            })
            current.stroke.moveGrab(
                to: current.toObject.transformVector(hold.tip - hold.start), lift: current.toObject.transformVector(hold.lift))
            if cursor != nil { showCursor(.init(position: hold.tip, normal: hold.pane.normal, radius: current.radius), current) }
        } else {
            while done < current.waiting.count {
                if let dab = dab(at: current.waiting[done], current) { current.stroke.apply(dab) }
                done += 1
                if (ContinuousClock.now - start).seconds > budget { break }
            }
            current.waiting.removeFirst(done)
        }
        current.stroke.finishBatch()
        if current.ended, current.waiting.isEmpty {
            let delta = current.hold.map { endPull(current, $0) } ?? current.stroke.finish()
            if let delta {
                practiced.insert(mode == .paint ? .paint : .sculpt)
                document.record(delta, on: current.object)
            } else {
                document.dropPrepared()
            }
            if let hold = current.hold {
                lastPull = LastPull(
                    object: current.object, isTwin: isOnTwin, copy: activeCopy, brush: current.stroke.brush, start: hold.start, normal: hold.normal,
                    tip: delta == nil ? hold.start : hold.tip, lift: delta == nil ? .zero : hold.lift, radius: current.radius, revision: document.revision,
                    isRecorded: delta != nil)
            }
            live = nil
            cursor = nil
        } else {
            live = current
        }
    }

    // MARK: Every frame

    /// Moves everything along to `time`. Returns whether more frames are needed even if no
    /// finger moves.
    @discardableResult
    public func tick(time: Double, strokeBudget: Double = 0.006) -> Bool {
        handle(touches.tick(time: time))
        showBend()
        workOnStroke(budget: strokeBudget)
        workOnLine(time: time)
        play(time)
        let isWatching = watchFromTheSide(time)
        if var f = flight {
            let start = f.start ?? time
            f.start = start
            let t = Float(min(1, (time - start) / Self.flightTime))
            camera = .blend(f.from, f.to, smoothstep(0, 1, t))
            flight = t < 1 ? f : nil
        }
        easeLens(time)
        return live != nil || isWatching || markSteering != nil || isPlaying || boneDrag != nil || move != nil || line != nil || flight != nil || camera.lens != restingLens
            || !touches.isIdle
    }

    /// A straight view is flat until it is turned, and any other view never is.
    private var restingLens: Float { camera.lens > 1 && camera.isStraight ? OrbitCamera.flatLens : 1 }

    /// Lets depth come back little by little once a flat view is turned.
    private func easeLens(_ time: Double) {
        defer { lensTick = time }
        let goal = restingLens
        guard flight == nil, camera.lens != goal else { return }
        // At least one picture's worth, so that it gets there whatever the clock says.
        let step = Float(clamp(time - (lensTick ?? time), 1.0 / 120, 0.1) / Self.flightTime) * log(OrbitCamera.flatLens)
        let left = log(goal / camera.lens)
        camera.lens = abs(left) <= step ? goal : camera.lens * exp(left < 0 ? -step : step)
    }

    /// Zooming moves toward what the view turns around. Far away that is the middle of the
    /// model. Close up it has to be the surface under the fingers, or a pinch would go
    /// straight through it. The picture doesn't change when it moves.
    private func keepPivot(near point: Vec2) {
        let box = sceneBounds
        guard !box.isEmpty, let hit = sceneHit(point) else { return }
        let eye = camera.position, forward = -camera.back
        let depth = (hit.position - eye).dot(forward)
        // As near as it will be once a flat view is turned and the eye comes back.
        let near = depth - camera.distance * (camera.lens - 1)
        let goal = near < box.radius * 0.8 ? depth : (box.center - eye).dot(forward)
        guard OrbitCamera.distanceRange.contains(goal / camera.lens) else { return }
        camera.distance = goal / camera.lens
        camera.target = eye + forward * goal
    }

    /// What was made off to one side of an empty place would leave the picture once the view turns,
    /// if that went on turning around the middle of the place. It turns around something as far away
    /// as the art instead. The picture doesn't change when that moves.
    private func turnAroundArt() {
        let box = sceneBounds
        guard !box.isEmpty, box.distanceSquared(to: camera.target) > 0.1 * box.radius * box.radius else { return }
        let goal = (box.center - camera.position).dot(-camera.back)
        guard OrbitCamera.distanceRange.contains(goal / camera.lens) else { return }
        camera.target = camera.position - camera.back * goal
        camera.distance = goal / camera.lens
    }

    /// Swings round to a set angle. Straight from one side or from above, near and far look the
    /// same size, so that what is in line looks in line. Asking for the view there already is brings
    /// everything into it.
    public func look(yaw: Float, pitch: Float) {
        var destination = camera
        destination.yaw = yaw
        destination.pitch = pitch
        destination.lens = destination.isStraight ? OrbitCamera.flatLens : 1
        if flight == nil, camera.isFlat, abs((yaw - camera.yaw).remainder(dividingBy: 2 * .pi)) < 1e-3, abs(pitch - camera.pitch) < 1e-3 {
            return frameAll(animated: true)
        }
        fly(to: destination)
    }

    /// Back to where looking began: a little from above and to one side, with everything in view.
    public func resetView() {
        guard viewport.size != .zero else { return }
        let from = camera
        camera = document.scene.floor == nil ? OrbitCamera() : .overAPlace
        frameAll(animated: false)
        let home = camera
        camera = from
        fly(to: home)
    }

    /// Where things stand, in numbers, for a test that plays a finger: how many changes there have
    /// been, what is in hand, where it is and how big, and whether anything is still on its way.
    public var standing: String {
        let t = activeObject?.transform ?? Transform()
        let numbers = [t.position.x, t.position.y, t.position.z, t.scale.x, t.scale.y, t.scale.z].map { String(format: "%.3f", $0) }
        return "\(document.revision) \(document.stepCount)|\(flight == nil && camera.lens == restingLens && touches.isIdle ? "still" : "moving")|\(numbers.joined(separator: " "))"
    }

    func fly(to destination: OrbitCamera) { flight = (camera, destination, nil) }

    // MARK: Commands

    public func frameAll(animated: Bool) {
        guard viewport.size != .zero else { return }
        // While setting up a picture, lamps have to be found too.
        var box = mode == .scene ? bounds { _ in true } : sceneBounds
        let isPlace = document.scene.floor != nil
        // An empty floor is shown with room for the first few things on it.
        if isPlace, box.isEmpty { box = Bounds(min: Vec3(-2.5, 0, -2.5), max: Vec3(2.5, 1.5, 2.5)) }
        guard !box.isEmpty else { return }
        hasFramed = true
        let destination = camera.framing(
            box, viewport, isWide: isPlace, headroom: mode == .shapes ? Self.handleRoom : 0,
            // A wall is pulled wider by a handle beside it, and the finger has to have somewhere to go.
            sideroom: mode == .shapes && isPlace && camera.isFlat ? Self.handleRoom : 0)
        if animated { fly(to: destination) } else { camera = destination }
    }

    /// Everything that shows, in the world.
    /// Lamps aside, which are not part of the art.
    public var sceneBounds: Bounds { bounds { document.scene[$0]?.light == nil } }

    /// The same with nothing moving: what stays put under something that hops.
    public var restingBounds: Bounds {
        motion.isEmpty ? sceneBounds : bounds(in: document.scene.atRest) { document.scene[$0]?.light == nil }
    }

    /// Everything that is in the way at any moment.
    public var motionBounds: Bounds {
        guard !motion.isEmpty else { return sceneBounds }
        var box = Bounds.empty
        for i in 0...16 { box.add(bounds(in: document.scene.posed(at: motion.duration * Double(i) / 16)) { document.scene[$0]?.light == nil }) }
        // Nobody knows how far a bent arm reaches until it is known what each bone moves.
        if !box.isEmpty, document.scene.objects.contains(where: { $0.skeleton != nil && skin(of: $0.id) == nil }) {
            let room = Vec3(repeating: box.radius * 0.12)
            box = Bounds(min: box.min - room, max: box.max + room)
        }
        return box
    }

    func bounds(where included: (ObjectID) -> Bool) -> Bounds { bounds(in: document.scene, where: included) }

    private func bounds(in scene: Scene, where included: (ObjectID) -> Bool) -> Bounds {
        var box = Bounds.empty
        for object in scene.objects where object.isVisible && included(object.id) {
            guard var b = document.meshes[object.id]?.bounds, !b.isEmpty else { continue }
            if let skeleton = object.skeleton, skeleton != skeleton.atRest, let skin = skin(of: object.id) {
                b = skin.bounds(by: skeleton.matrices)
            }
            for matrix in scene.places(of: object.id) { box.add(b.transformed(by: matrix)) }
        }
        return box
    }

    /// The object under a place on screen, for tests and for describing the picture.
    public func object(at point: Vec2) -> ObjectID? { sceneHit(point)?.object }

    public func undo() {
        finishTouch()
        joining = nil
        let revision = document.revision
        document.undo()
        takeBackFigure(after: revision)
        keepActiveObject()
        poseNow()
    }

    public func redo() {
        finishTouch()
        joining = nil
        document.redo()
        keepActiveObject()
        poseNow()
    }

    /// The most triangles the "more detail" command will make. A cautious first limit, until
    /// a phone has been measured.
    public static let triangleLimit = 2_000_000

    public var canAddDetail: Bool { (mesh?.triangleCount ?? .max) * 4 <= Self.triangleLimit }

    // MARK: Protecting

    public var hasProtection: Bool {
        guard let mesh else { return false }
        if let seen = protection, seen.mesh === mesh, seen.revision == mesh.revision { return seen.isAny }
        let isAny = mesh.hasProtection
        protection = (mesh, mesh.revision, isAny)
        return isAny
    }

    /// Protects what isn't, and the other way round.
    public func swapProtection() { changeProtection { 255 - $0 } }

    public func clearProtection() {
        changeProtection { _ in 0 }
        hidesProtected = false
    }

    private func changeProtection(_ change: (UInt8) -> UInt8) {
        finishTouch()
        guard let mesh else { return }
        let protect = ArtDocument.Change.sculpt(activeID, mesh.protecting(change))
        document.perform(sceneWithClay(activeID).map { .group([protect, .scene($0)]) } ?? protect)
    }

    // MARK: Hiding shapes

    public var hiddenCount: Int {
        document.scene.objects.filter { !$0.isVisible && document.meshes[$0.id] != nil }.count
    }

    public func hideActive() {
        finishTouch()
        guard isPicked, mesh != nil else { return }
        var scene = document.scene
        scene[activeID]?.isVisible = false
        document.perform(.scene(scene))
        keepActiveObject()
        isPicked = false
    }

    public func showHidden() {
        finishTouch()
        guard hiddenCount > 0 else { return }
        var scene = document.scene
        for i in scene.objects.indices { scene.objects[i].isVisible = true }
        document.perform(.scene(scene))
    }

    // MARK: Evening out

    /// Everything needed to rebuild a shape with its points spread evenly.
    public struct EvenPlan: Sendable {
        public var object: ObjectID
        var snapshot: SculptMesh.Snapshot
        /// Goes into the points, so that they end up even the way it looks.
        var scale: Vec3?
        var revision: Int

        /// The slow part.
        public func build() -> SculptMesh? {
            let mesh = snapshot.makeMesh().transformed(by: Transform(scale: scale ?? .one).matrix)
            let source = [Fuse.Source(mesh: mesh)]
            // About as many points as before, where that makes sense.
            let limit = min(600_000, max(60_000, mesh.triangleCount))
            return Fuse.cellSize(for: source, triangleLimit: limit)
                .flatMap { cell in
                    Fuse.fuse(source, cell: cell).map { Fuse.restoringDetail($0, of: source, cell: cell, triangleLimit: limit * 2) }
                }
        }
    }

    public func planEvenOut() -> EvenPlan? {
        finishTouch()
        guard let mesh else { return nil }
        return EvenPlan(
            object: activeID, snapshot: mesh.snapshot(), scale: unevenScale(activeID), revision: document.revision)
    }

    public func finishEvenOut(_ plan: EvenPlan, with mesh: SculptMesh?) -> Bool {
        finishTouch()
        guard let mesh, plan.revision == document.revision else { return false }
        var scene = plan.scale == nil ? document.scene : sceneWithoutStretch(plan.object)
        scene[plan.object]?.content = .mesh
        document.perform(.group([.mesh(plan.object, mesh), .scene(scene)]))
        return true
    }

    /// Swaps in a finer version made from `snapshot`, unless the mesh changed meanwhile.
    public func replaceMesh(_ old: SculptMesh, revision: UInt64, with new: SculptMesh) -> Bool {
        finishStroke()
        guard let id = document.meshes.first(where: { $0.value === old })?.key, old.revision == revision
        else { return false }
        document.perform(sceneWithClay(id).map { .group([.mesh(id, new), .scene($0)]) } ?? .mesh(id, new))
        return true
    }

    /// Call after the document changed from outside, such as by work from Blender.
    public func refreshAfterMerge() {
        keepActiveObject()
        frameAll(animated: true)
    }

    /// Forgets what has been practiced, to explain it all again.
    public func forgetPractice() { practiced = [] }

    /// After undo, the object in hand may be gone, or one that came back may be the one to
    /// hold.
    func keepActiveObject() {
        func isThere(_ object: SceneObject) -> Bool { document.meshes[object.id] != nil && object.isVisible }
        if !(activeObject.map(isThere) ?? false) {
            isOnTwin = false
            isPicked = false
            if let other = document.scene.objects.last(where: { isThere($0) && $0.light == nil }) {
                activeID = other.id
                isPicked = mode == .shapes || mode == .animate
            }
        }
    }
}

extension Duration {
    var seconds: Double {
        let (s, a) = components
        return Double(s) + Double(a) * 1e-18
    }
}
