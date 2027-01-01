import Foundation

/// Ties fingers, camera, brush and document together. The app's screen only forwards touches
/// and draws what this holds, so the whole path from finger to clay can be tested without a
/// phone.
public final class SculptSession {
    public private(set) var document: ArtDocument
    /// The object being sculpted.
    public private(set) var activeID: ObjectID

    public var viewport: Viewport {
        didSet {
            // Nothing sensible can be framed before the screen has a size.
            if oldValue.size == .zero, viewport.size != .zero, !hasFramed { frameAll(animated: false) }
        }
    }
    public private(set) var camera: OrbitCamera
    private var hasFramed = false

    public var brushes: [BrushKind: Brush]
    public var kind: BrushKind = .build
    public var mirror = true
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
    public enum Skill: String, CaseIterable, Sendable { case sculpt, turn, moveView, undo }
    public private(set) var practiced: Set<Skill> = []

    private var touches = TouchInterpreter()
    private var live: LiveStroke?
    private struct LiveStroke {
        var stroke: SculptStroke
        var kind: BrushKind
        var mirrors: Bool
        var mesh: SculptMesh
        var path: StrokePath
        var waiting: [Vec2]
        var ended = false
        var toObject: Mat4
        var toWorld: Mat4
        /// Object size of one world unit.
        var scale: Float
        var grab: (anchor: Vec3, finger: Vec2)?
    }

    private var flight: (from: OrbitCamera, to: OrbitCamera, start: Double?)?
    static let flightTime = 0.3

    public init(document: ArtDocument, camera: OrbitCamera? = nil) {
        self.document = document
        activeID = document.scene.objects.first { document.meshes[$0.id] != nil }?.id ?? ObjectID()
        viewport = Viewport(size: .zero)
        self.camera = camera ?? OrbitCamera()
        hasFramed = camera != nil
        brushes = Dictionary(uniqueKeysWithValues: BrushKind.allCases.map { ($0, .standard($0)) })
    }

    public var mesh: SculptMesh? { document.meshes[activeID] }
    public var isStroking: Bool { live != nil }
    public var canUndo: Bool { document.canUndo || live?.stroke.hasChanges == true }

    // MARK: Fingers

    public func touchBegan(_ s: TouchSample) {
        flight = nil
        handle(touches.began(s) { self.isOnModel(self.raised($0)) })
    }
    public func touchMoved(_ s: TouchSample) { handle(touches.moved(s)) }
    public func touchEnded(_ s: TouchSample) { handle(touches.ended(s)) }
    public func touchesCancelled() { handle(touches.cancelled()) }

    /// Turns the model from a control outside the picture. Works during a stroke too, so one
    /// thumb can hold the brush while the other turns.
    public func turn(by drag: Vec2) {
        flight = nil
        practiced.insert(.turn)
        camera.orbit(by: drag)
    }

    private func handle(_ actions: [TouchAction]) {
        for action in actions {
            switch action {
            case .strokeBegan(let p): beginStroke(p)
            case .strokeMoved(let p): moveStroke(p)
            case .strokeEnded: endStroke()
            case .strokeCancelled: cancelStroke()
            case .orbit(let d):
                practiced.insert(.turn)
                camera.orbit(by: d)
            case .panZoom(let drag, let scale, let center):
                practiced.insert(.moveView)
                camera.pan(by: drag, viewport)
                camera.zoom(by: scale, around: center, viewport)
            case .doubleTap(let p):
                if let hit = worldHit(raised(p)) {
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

    private func raised(_ p: Vec2) -> Vec2 { Vec2(p.x, p.y - raise) }

    // MARK: Hit testing

    private func worldHit(_ point: Vec2) -> (position: Vec3, normal: Vec3)? {
        guard let mesh else { return nil }
        let matrix = document.scene.worldMatrix(of: activeID)
        return Self.hit(
            mesh, camera.ray(through: point, viewport), toObject: matrix.affineInverse, toWorld: matrix
        ).map { ($0.world, $0.worldNormal) }
    }

    private func isOnModel(_ point: Vec2) -> Bool { worldHit(point) != nil }

    private static func hit(_ mesh: SculptMesh, _ ray: Ray, toObject: Mat4, toWorld: Mat4)
        -> (local: SculptMesh.Hit, world: Vec3, worldNormal: Vec3)?
    {
        let local = Ray(
            origin: toObject.transformPoint(ray.origin),
            direction: toObject.transformVector(ray.direction).normalized())
        guard let hit = mesh.hit(by: local) else { return nil }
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
        guard let mesh, document.scene[activeID]?.isLocked == false else { return }
        let toWorld = document.scene.worldMatrix(of: activeID)
        let toObject = toWorld.affineInverse
        let b = brush
        var new = LiveStroke(
            stroke: SculptStroke(on: mesh, brush: b, mirror: mirror), kind: kind,
            mirrors: mirror, mesh: mesh,
            path: StrokePath(start: finger, spacing: b.screenRadius * SculptStroke.spacing),
            waiting: [], toObject: toObject, toWorld: toWorld,
            scale: toObject.transformVector(Vec3(1, 1, 1).normalized()).length)
        cursor = Cursor(finger: finger, point: raised(finger))
        if b.kind == .grab {
            guard let dab = dab(at: finger, new) else {
                cursor = nil
                return
            }
            new.stroke.beginGrab(dab)
            new.grab = (toWorld.transformPoint(dab.center), finger)
        } else {
            new.waiting = [finger]
        }
        live = new
    }

    private func moveStroke(_ finger: Vec2) {
        guard live != nil else { return }
        cursor?.finger = finger
        cursor?.point = raised(finger)
        if live!.grab != nil {
            live!.grab!.finger = finger
        } else {
            live!.waiting += live!.path.move(to: finger)
        }
    }

    private func endStroke() {
        guard live != nil else { return }
        if live!.grab == nil { live!.waiting += live!.path.finish() }
        live!.ended = true
    }

    private func cancelStroke() {
        live?.stroke.cancel()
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

    /// The press the brush makes at a place on the screen, and the cursor to go with it.
    private func dab(at finger: Vec2, _ live: LiveStroke) -> SculptStroke.Dab? {
        let ray = camera.ray(through: raised(finger), viewport)
        guard let hit = Self.hit(live.mesh, ray, toObject: live.toObject, toWorld: live.toWorld) else {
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
        if let grab = current.grab {
            let tip = camera.unproject(raised(grab.finger), facingPlaneThrough: grab.anchor, viewport)
            current.stroke.moveGrab(to: current.toObject.transformVector(tip - grab.anchor))
            showCursor(
                Cursor.Spot(
                    position: tip, normal: camera.back,
                    radius: brushRadius(current.kind, at: grab.anchor)), current)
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
            if let delta = current.stroke.finish() {
                practiced.insert(.sculpt)
                document.record(delta, on: activeID)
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
        workOnStroke(budget: strokeBudget)
        if var f = flight {
            let start = f.start ?? time
            f.start = start
            let t = Float(min(1, (time - start) / Self.flightTime))
            camera = .blend(f.from, f.to, smoothstep(0, 1, t))
            flight = t < 1 ? f : nil
        }
        return live != nil || flight != nil || !touches.isIdle
    }

    private func fly(to destination: OrbitCamera) { flight = (camera, destination, nil) }

    // MARK: Commands

    public func frameAll(animated: Bool) {
        guard let mesh, viewport.size != .zero else { return }
        hasFramed = true
        // Good enough for one object near the origin; scenes will gather every object.
        let matrix = document.scene.worldMatrix(of: activeID)
        var box = Bounds.empty
        let b = mesh.bounds
        for i in 0..<8 {
            box.add(matrix.transformPoint(Vec3(
                i & 1 == 0 ? b.min.x : b.max.x, i & 2 == 0 ? b.min.y : b.max.y,
                i & 4 == 0 ? b.min.z : b.max.z)))
        }
        let destination = camera.framing(box, viewport)
        if animated { fly(to: destination) } else { camera = destination }
    }

    public func undo() {
        finishStroke()
        document.undo()
        keepActiveObject()
    }

    public func redo() {
        finishStroke()
        document.redo()
        keepActiveObject()
    }

    /// Starts over from a different shape. Undo brings the old work back.
    public func start(from shape: StartingShape, mesh: SculptMesh) {
        finishStroke()
        let object = SceneObject(name: shape.rawValue.capitalized, content: .mesh)
        document.perform(.group([
            .mesh(activeID, nil), .mesh(object.id, mesh), .scene(Scene(objects: [object])),
        ]))
        activeID = object.id
        frameAll(animated: true)
    }

    /// The most triangles the "more detail" command will make. A cautious first limit, until
    /// a phone has been measured.
    public static let triangleLimit = 2_000_000

    public var canAddDetail: Bool { (mesh?.triangleCount ?? .max) * 4 <= Self.triangleLimit }

    /// Swaps in a finer version made from `snapshot`, unless the mesh changed meanwhile.
    public func replaceMesh(_ old: SculptMesh, revision: UInt64, with new: SculptMesh) -> Bool {
        finishStroke()
        guard mesh === old, old.revision == revision else { return false }
        document.perform(.mesh(activeID, new))
        return true
    }

    /// Forgets what has been practiced, to explain it all again.
    public func forgetPractice() { practiced = [] }

    private func keepActiveObject() {
        if document.meshes[activeID] == nil,
            let other = document.scene.objects.first(where: { document.meshes[$0.id] != nil })
        {
            activeID = other.id
            frameAll(animated: true)
        }
    }
}

extension Duration {
    var seconds: Double {
        let (s, a) = components
        return Double(s) + Double(a) * 1e-18
    }
}
