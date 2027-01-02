import Foundation

/// What one finger does in animate mode.
public enum AnimateTool: String, CaseIterable, Sendable {
    /// Bends a shape that has bones.
    case pose
    case move, turn, size
    /// Puts bones in.
    case bones

    var moveTool: MoveTool? {
        switch self {
        case .move: .move
        case .turn: .turn
        case .size: .size
        case .pose, .bones: nil
        }
    }
}

/// Ready-made movement, to start from or to keep.
public enum ReadyMove: String, CaseIterable, Sendable {
    case spin, float, sway, hop
}

/// A bone as it shows on screen.
public struct BoneLine: Equatable, Sendable, Identifiable {
    public var id: UUID
    public var head, tail: Vec2
    public var isPicked: Bool
    /// Still being put in.
    public var isNew: Bool
}

/// A finger on a bone.
struct BoneDrag {
    var object: ObjectID
    var isTwin: Bool
    /// The one being bent. Nil while a new one is being put in.
    var bone: UUID?
    var before: Scene
    /// Keeps the joint as far away as it was.
    var anchor: Vec3
    var start: Vec2
    /// From the finger to the joint, so that the joint doesn't jump to the finger.
    var offset: Vec2 = .zero
    var new: Skeleton.Bone?
    /// Where a new one that starts anywhere may still start, along the line of sight.
    var start3D: (ray: Ray, inside: ClosedRange<Float>)?
}

/// Everything needed to work out how bones move a shape, away from the screen.
public struct SkinPlan: Sendable {
    var object: ObjectID
    var instance: UUID
    var revision: UInt64
    var skeleton: Skeleton
    var snapshot: SculptMesh.Snapshot

    /// The slow part.
    public func build() -> BoneSkin { BoneSkin(snapshot, skeleton) }
}

/// Everything needed to put several shapes together as they are, without melting them into one.
public struct GatherPlan: Sendable {
    var objects: [ObjectID]
    var parts: [USDWriter.Part]
    var revision: Int

    public var count: Int { objects.count }

    /// The slow part.
    public func build() -> SculptMesh { SculptMesh(USDWriter.gathered(parts)) }
}

extension SculptSession {
    // MARK: Time

    /// Moments are this far apart, which is as fine as anyone can tell.
    private static let step = 1.0 / 20

    public var motion: Motion { document.scene.motion }

    /// When the shape in hand was posed.
    public var keyTimes: [Double] { motion[activeID]?.keys.map(\.time) ?? [] }

    /// Goes to a moment. Close to a pose it goes to that pose.
    public func setTime(_ t: Double) {
        finishTouch()
        isPlaying = false
        let t = clamp(t, 0, motion.duration)
        let near = keyTimes.min { abs($0 - t) < abs($1 - t) }
        if let near, abs(near - t) < motion.duration * 0.02 { time = near } else { time = (t / Self.step).rounded() * Self.step }
        time = min(time, motion.duration)
        poseNow()
    }

    /// The moment that was chosen, and not one that playing has come by.
    public var chosenTime: Double { isPlaying ? playedFrom : time }

    public func togglePlay() {
        finishTouch()
        guard !isPlaying else {
            isPlaying = false
            time = (time / Self.step).rounded() * Self.step
            poseNow()
            return
        }
        guard motion.moves else { return }
        // While bones go in, things are shown at rest.
        if animateTool == .bones { animateTool = activeObject?.skeleton == nil ? .move : .pose }
        if time >= motion.duration - 0.001 { time = 0 }
        isPlaying = true
        playedFrom = time
        lastTick = nil
        practiced.insert(.play)
        makeRoomForMotion()
    }

    /// Steps back when something all in view would move out of it. Up close on purpose stays
    /// up close.
    func makeRoomForMotion() {
        func isInView(_ box: Bounds) -> Bool {
            guard !box.isEmpty, viewport.size != .zero else { return true }
            return (0..<8).allSatisfy { i in
                let corner = Vec3(
                    i & 1 == 0 ? box.min.x : box.max.x, i & 2 == 0 ? box.min.y : box.max.y, i & 4 == 0 ? box.min.z : box.max.z)
                guard let p = camera.project(corner, viewport) else { return false }
                return p.x > -12 && p.x < viewport.size.x + 12 && p.y > viewport.topInset - 12
                    && p.y < viewport.size.y - viewport.bottomInset + 12
            }
        }
        let all = motionBounds
        guard isInView(sceneBounds), !isInView(all) else { return }
        fly(to: camera.framing(all, viewport, isWide: true))
    }

    func play(_ now: Double) {
        guard isPlaying else { return }
        // A long gap means the app was away, not that time went by in the picture.
        if let lastTick { time += min(0.1, max(0, now - lastTick)) }
        lastTick = now
        while time >= motion.duration { time -= motion.duration }
        poseNow()
    }

    /// Shows everything as it is at this moment, to animate it or to make a picture of it. For
    /// working on its shape it is how it was made.
    func poseNow() {
        // Undoing a longer or shorter length can leave this past the end.
        time = min(time, motion.duration)
        if isPlaying, !motion.moves {
            isPlaying = false
            time = (time / Self.step).rounded() * Self.step
        }
        let isBuilding = animateTool == .bones, isPosed = mode == .scene || mode == .animate && !isBuilding
        document.pose(isPosed ? document.scene.posed(at: time) : document.scene.atRest)
        if mode == .animate, isBuilding || activeObject?.skeleton == nil, animateTool == .pose { animateTool = .move }
    }

    /// Shows everything as it is at a moment, only for as long as it takes to make a picture.
    public func showing<T>(moment: Double, _ body: () -> T) -> T {
        let now = document.scene
        document.pose(now.posed(at: moment))
        defer { document.pose(now) }
        return body()
    }

    /// Changes things as they are at rest, such as by what comes from Blender, whatever moment is
    /// being shown. The motion follows what is moved.
    public func changingAtRest<T>(_ body: () throws -> T) rethrows -> T {
        finishTouch()
        document.pose(document.scene.atRest)
        document.isAnimating = false
        defer {
            document.isAnimating = mode == .animate || mode == .scene
            poseNow()
        }
        return try body()
    }

    /// Call when animating begins or ends.
    func settleTime() {
        isPlaying = false
        pickedBone = nil
        document.isAnimating = mode == .animate || mode == .scene
        if mode == .animate {
            animateTool = activeObject?.skeleton == nil ? .move : .pose
            if mesh != nil, activeObject?.isVisible == true { isPicked = true }
        }
        poseNow()
    }

    public func setDuration(_ seconds: Double) {
        finishTouch()
        isPlaying = false
        var scene = document.scene
        let new = clamp(seconds, Motion.durations.lowerBound, Motion.durations.upperBound), share = new / scene.motion.duration
        guard new != scene.motion.duration else { return }
        scene.motion.duration = new
        for i in scene.motion.tracks.indices { scene.motion.tracks[i].change { $0.time *= share } }
        document.perform(.scene(scene))
        time = min(time * share, new)
        poseNow()
    }

    // MARK: Poses

    /// Writes down how an object is now as its pose at this moment.
    ///
    /// - Parameter before: how things were until now. Without any poses yet, that becomes the one
    ///   it starts from.
    private func keep(_ id: ObjectID, in scene: inout Scene, since before: Scene) {
        writeDown(id, in: &scene, since: before)
        practiced.insert(time > Motion.Track.close ? .secondPose : .pose)
    }

    /// The same while a finger is still deciding, so that what is shown is what it will be.
    func writeDown(_ id: ObjectID, in scene: inout Scene, since before: Scene) {
        guard let object = scene[id], let was = before[id] else { return }
        var track = scene.motion[id] ?? Motion.Track(object: id, keys: [])
        if track.keys.isEmpty, time > Motion.Track.close {
            track.set(.init(time: 0, transform: was.transform, turns: was.skeleton?.turns ?? [:]))
        }
        track.set(.init(time: time, transform: object.transform, turns: object.skeleton?.turns ?? [:]))
        scene.motion[id] = track
    }

    /// Ends a move or a bend with a pose at this moment.
    func keepPose(_ id: ObjectID, since before: Scene) {
        var scene = document.scene
        guard scene != before else { return }
        keep(id, in: &scene, since: before)
        document.preview(scene)
        document.keepPreview(since: before)
    }

    public var hasPoseHere: Bool { motion[activeID]?.key(at: time) != nil }

    /// Takes away the pose at this moment. The ones around it then decide.
    public func removePose() {
        finishTouch()
        guard hasPoseHere else { return }
        var scene = document.scene
        let wasPair = scene.isPair(activeID)
        scene.motion[activeID]?.remove(at: time)
        if scene.motion[activeID]?.keys.isEmpty == true { scene.motion[activeID] = nil }
        // Something that stood in the middle and now begins beside it is still one thing.
        if !wasPair, scene.isPair(activeID) { scene[activeID]?.mirrors = false }
        document.perform(.scene(scene))
        poseNow()
    }

    /// Holds the shape as it is for a moment of its own, such as to keep still for a while.
    public func addPose() {
        finishTouch()
        guard activeObject != nil, mesh != nil, activeObject?.isVisible == true else { return }
        let before = document.scene
        var scene = before
        keep(activeID, in: &scene, since: before)
        document.perform(.scene(scene))
    }

    /// Ends the way it began, so that it plays over and over without a jump.
    public func endAsItBegan() {
        finishTouch()
        guard var first = motion[activeID]?.keys.first else { return }
        var scene = document.scene
        first.time = motion.duration
        scene.motion[activeID]?.set(first)
        document.perform(.scene(scene))
        poseNow()
    }

    /// Whether the shape in hand jumps when the end goes over into the beginning.
    public var jumpsAtTheEnd: Bool {
        guard let track = motion[activeID], track.keys.count > 1, let last = track.pose(at: motion.duration) else { return false }
        let a = track.keys[0], b = last
        return (a.transform.position - b.transform.position).length > 1e-3
            || abs(abs(a.transform.rotation.dot(b.transform.rotation)) - 1) > 1e-4
            || (a.transform.scale - b.transform.scale).length > 1e-3
            || Set(a.turns.keys).union(b.turns.keys).contains {
                abs(abs((a.turns[$0] ?? .identity).dot(b.turns[$0] ?? .identity)) - 1) > 1e-4
            }
    }

    /// Makes the shape in hand hold still again.
    public func clearMotion() {
        finishTouch()
        guard motion[activeID] != nil else { return }
        var scene = document.scene.posed(at: 0)
        scene.motion[activeID] = nil
        document.perform(.scene(scene))
        poseNow()
    }

    /// Returns false when there is nothing that may be moved.
    @discardableResult
    public func add(_ move: ReadyMove) -> Bool {
        finishTouch()
        guard let mesh, var scene = Optional(document.scene.posed(at: 0)), let object = scene[activeID], object.isVisible, !object.isLocked else { return false }
        isPlaying = false
        let t = object.transform, d = scene.motion.duration, turns = object.skeleton?.turns ?? [:]
        let box = mesh.bounds.transformed(by: scene.worldMatrix(of: activeID))
        let foot = Vec3(box.center.x, box.min.y, box.center.z), tall = box.size.y
        func about(_ point: Vec3, _ q: Quat) -> Transform {
            Transform(position: point + q.rotate(t.position - point), rotation: (q * t.rotation).normalized, scale: t.scale)
        }
        func up(_ h: Float) -> Transform { Transform(position: t.position + Vec3(0, h, 0), rotation: t.rotation, scale: t.scale) }
        /// Flatter and wider, or taller and thinner, with its foot where it was.
        func squash(_ s: Float, _ h: Float = 0) -> Transform {
            let w = 1 / s.squareRoot(), k = Vec3(w, s, w)
            // Only as far as the shape stands straight. Otherwise it is sized evenly.
            let straight = abs(t.rotation.rotate(Vec3(0, 1, 0)).y) > 0.999
            return Transform(
                position: foot + (t.position - foot) * k + Vec3(0, h, 0), rotation: t.rotation, scale: straight ? t.scale * k : t.scale * s)
        }
        let poses: [(Double, Transform)]
        switch move {
        case .spin: poses = (0...4).map { (Double($0) / 4, about(box.center, Quat(angle: Float($0) * .pi / 2, axis: Vec3(0, 1, 0)))) }
        case .float: poses = [(0, t), (0.5, up(tall * 0.16)), (1, t)]
        case .sway:
            let way = Vec3(0, 0, 1)
            poses = [(0, t), (0.25, about(foot, Quat(angle: 0.16, axis: way))), (0.75, about(foot, Quat(angle: -0.16, axis: way))), (1, t)]
        case .hop:
            poses = [(0, t), (0.18, squash(0.8)), (0.34, squash(1.12, tall * 0.25)), (0.5, up(tall * 0.5)),
                     (0.66, squash(1.12, tall * 0.25)), (0.8, squash(0.8)), (1, t)]
        }
        var track = Motion.Track(
            object: activeID, keys: poses.map { .init(time: $0.0 * d, transform: $0.1, turns: turns) },
            pace: move == .spin ? .steady : .smooth)
        // Bends that were posed by hand go on as they were, now while it moves.
        if let old = scene.motion[activeID], old.keys.contains(where: { $0.turns != turns }) {
            let way = track
            for t in old.keys.map(\.time) { if let key = way.pose(at: t) { track.set(.init(time: t, transform: key.transform)) } }
            track.change { $0.turns = old.pose(at: $0.time)?.turns ?? turns }
        }
        scene.motion[activeID] = track
        document.perform(.scene(scene))
        time = 0
        poseNow()
        togglePlay()
        return true
    }

    // MARK: Fingers

    func beginPose(_ finger: Vec2) {
        if isPlaying { togglePlay() }
        switch animateTool {
        case .move, .turn, .size: beginMove(finger)
        case .pose: beginBend(finger)
        case .bones: beginBone(finger)
        }
    }

    func continuePose(_ finger: Vec2) {
        if move != nil { continueMove(finger) } else { continueBone(finger) }
    }

    func endPose() {
        endMove()
        endBone()
    }

    func cancelPose() {
        cancelMove()
        guard let drag = boneDrag else { return }
        boneDrag = nil
        document.preview(drag.before)
        document.dropPrepared()
    }

    func pickPose(at point: Vec2) {
        if animateTool == .pose || animateTool == .bones, let near = bone(near: point) {
            pickedBone = near.bone
            isOnTwin = near.isTwin
            isPicked = true
            return
        }
        pickedBone = nil
        if isOnKnob(point) { return }
        let hit = shownHit(point)
        // Its bones stay up, so it stays in hand.
        if hit == nil, animateTool == .pose || animateTool == .bones, activeObject?.skeleton != nil { return }
        isPicked = hit != nil
        if let hit {
            activeID = hit.object
            isOnTwin = hit.isTwin
            activeCopy = hit.copy
        }
        if animateTool == .pose, activeObject?.skeleton == nil { animateTool = .move }
    }

    // MARK: Bones on screen

    private func places(_ id: ObjectID) -> [(matrix: Mat4, isTwin: Bool)] {
        document.scene.placings(of: id).filter { $0.copy == 0 }.map { ($0.matrix, $0.isTwin) }
    }

    /// The bones of the shape in hand, to draw and to catch fingers with.
    public var boneLines: [BoneLine] {
        guard mode == .animate, !isPlaying, animateTool == .pose || animateTool == .bones, let object = activeObject,
            viewport.size != .zero
        else { return [] }
        var lines: [BoneLine] = []
        for place in places(activeID) {
            func line(_ b: Skeleton.Bone, _ m: Mat4, isNew: Bool) {
                guard let head = camera.project(place.matrix.transformPoint(m.transformPoint(b.head)), viewport),
                    let tail = camera.project(place.matrix.transformPoint(m.transformPoint(b.tail)), viewport)
                else { return }
                lines.append(BoneLine(
                    id: place.isTwin ? UUID(uuidString: b.id.uuidString.replacing("-4", with: "-5", maxReplacements: 1)) ?? UUID() : b.id,
                    head: head, tail: tail, isPicked: b.id == pickedBone && place.isTwin == isOnTwin, isNew: isNew))
            }
            if let skeleton = object.skeleton {
                for (b, m) in zip(skeleton.bones, skeleton.matrices) { line(b, m, isNew: false) }
            }
            if let new = boneDrag?.new, new.tail != new.head {
                line(new, .identity, isNew: true)
                if let twin = mirrored(new, in: object) { line(twin, .identity, isNew: true) }
            }
        }
        return lines
    }

    /// The joint, or else the bone, under a finger.
    private func bone(near point: Vec2) -> (bone: UUID, isTwin: Bool, tail: Vec3, head: Vec3)? {
        guard let skeleton = activeObject?.skeleton else { return nil }
        var best: (bone: UUID, isTwin: Bool, tail: Vec3, head: Vec3)?, nearest: Float = 1
        for place in places(activeID) {
            for (b, m) in zip(skeleton.bones, skeleton.matrices) {
                let head = place.matrix.transformPoint(m.transformPoint(b.head)), tail = place.matrix.transformPoint(m.transformPoint(b.tail))
                guard let h = camera.project(head, viewport), let t = camera.project(tail, viewport) else { continue }
                let ht = t - h, l = ht.dot(ht), s = l > 0 ? clamp((point - h).dot(ht) / l, 0, 1) : 0
                // Joints win over the lines between them.
                let d = min((point - t).length / 30, 0.35 + (h + ht * s - point).length / 30)
                if d < nearest { nearest = d; best = (b.id, place.isTwin, tail, head) }
            }
        }
        return best
    }

    /// Whether a finger here takes hold of something, so that it doesn't turn the view.
    func canPose(at point: Vec2) -> Bool {
        switch animateTool {
        case .move, .turn, .size: handle(at: point) != nil || isFree(point)
        case .pose: bone(near: point) != nil
        case .bones: bone(near: point) != nil || isFree(point)
        }
    }

    /// Whether there is something here that isn't kept still.
    private func isFree(_ point: Vec2) -> Bool {
        shownHit(point).map { document.scene[$0.object]?.isLocked != true } ?? false
    }

    /// What is under a finger, with everything bent the way it shows.
    func shownHit(_ point: Vec2) -> (object: ObjectID, isTwin: Bool, copy: Int, position: Vec3)? {
        let ray = camera.ray(through: point, viewport)
        let bent = document.scene.objects.filter { $0.isVisible && $0.skeleton.map { $0 != $0.atRest } == true && skin(of: $0.id) != nil }
        var best = sceneHit(ray, skippingAll: Set(bent.map(\.id))).map { (object: $0.object, isTwin: $0.isTwin, copy: $0.copy, distance: $0.distance) }
        for object in bent {
            guard let mesh = document.meshes[object.id], let skin = skin(of: object.id), let matrices = object.skeleton?.matrices else { continue }
            let positions = mesh.positions
            let posed = positions.indices.map { skin.move(positions[$0], $0, by: matrices) }
            for place in document.scene.placings(of: object.id) {
                let inside = place.matrix.affineInverse
                let from = inside.transformPoint(ray.origin), way = inside.transformVector(ray.direction)
                for t in 0..<mesh.triangleCount {
                    let (a, b, c) = mesh.corners(t)
                    let p = posed[Int(a)], ab = posed[Int(b)] - p, ac = posed[Int(c)] - p
                    let h = way.cross(ac), det = ab.dot(h)
                    guard abs(det) > 1e-20 else { continue }
                    let s = from - p, u = s.dot(h) / det
                    guard u >= 0, u <= 1 else { continue }
                    let q = s.cross(ab), v = way.dot(q) / det, d = ac.dot(q) / det
                    guard v >= 0, u + v <= 1, d > 0, d < best?.distance ?? .infinity else { continue }
                    if hidesProtected, mesh.isHidden(t) { continue }
                    best = (object.id, place.isTwin, place.copy, d)
                }
            }
        }
        return best.map { ($0.object, $0.isTwin, $0.copy, ray.at($0.distance)) }
    }

    // MARK: Bending

    private func beginBend(_ finger: Vec2) {
        guard let near = bone(near: finger), let at = camera.project(near.tail, viewport) else { return }
        pickedBone = near.bone
        isOnTwin = near.isTwin
        boneDrag = BoneDrag(
            object: activeID, isTwin: near.isTwin, bone: near.bone, before: document.scene, anchor: near.tail, start: finger,
            offset: at - finger)
    }

    private func continueBone(_ finger: Vec2) {
        guard let drag = boneDrag else { return }
        if drag.new != nil { return stretchBone(finger) }
        guard let id = drag.bone, var object = drag.before[drag.object], var skeleton = object.skeleton else { return }
        var matrix = drag.before.worldMatrix(of: drag.object)
        if drag.isTwin { matrix = .mirrorX * matrix }
        let goal = matrix.affineInverse.transformPoint(
            camera.unproject(finger + drag.offset, facingPlaneThrough: drag.anchor, viewport))
        skeleton.reach(for: goal, with: id)
        object.skeleton = skeleton
        var scene = drag.before
        scene[drag.object] = object
        writeDown(drag.object, in: &scene, since: drag.before)
        document.preview(scene)
    }

    func endBone() {
        guard let drag = boneDrag else { return }
        boneDrag = nil
        if let new = drag.new { return add(new, to: drag.object) }
        if document.scene != drag.before { practiced.insert(.bend) }
        keepPose(drag.object, since: drag.before)
    }

    // MARK: Putting bones in

    /// Whether the shape in hand can get bones as it is. Several shapes have to be put together
    /// first, or the bones would move only one of them.
    public var needsGathering: Bool {
        document.scene.floor == nil && document.scene.objects.filter {
            $0.isVisible && $0.light == nil && document.meshes[$0.id] != nil
        }.count > 1
    }

    /// Whether putting everything together would lose bones or movement that were put in.
    public var gatheringLosesMotion: Bool {
        let shown = document.scene.objects.filter { $0.isVisible && $0.light == nil && document.meshes[$0.id] != nil }
        let kept = shown.filter { $0.skeleton != nil }
        let carried = kept.count == 1 ? document.scene.carried(from: kept[0].id) : nil
        return shown.contains { $0.skeleton != nil || motion[$0.id] != nil } && (carried == nil || shown.contains { $0.id != kept[0].id && motion[$0.id] != nil })
    }

    /// Everything that shows, to be put together as one shape.
    public func planGather() -> GatherPlan? {
        finishTouch()
        let parts = USDWriter.parts(of: document)
        guard needsGathering, !parts.isEmpty else { return nil }
        var seen = Set<ObjectID>()
        return GatherPlan(
            objects: parts.map(\.id).filter { seen.insert($0).inserted }, parts: parts, revision: document.revision)
    }

    /// The bones and motion for what is made out of several shapes: those of the only one that
    /// has bones, such as a creature that gets a hat, or else the motion of the one in hand.
    func carriedOver(_ ids: [ObjectID], orFrom first: ObjectID? = nil) -> (skeleton: Skeleton?, track: Motion.Track?)? {
        let boned = ids.filter { document.scene[$0]?.skeleton != nil }
        guard boned.isEmpty else { return boned.count == 1 ? document.scene.carried(from: boned[0]) : nil }
        // The one in hand, or else the only one that moves.
        let moving = ids.filter { motion[$0] != nil }
        return first.flatMap { f in moving.contains(f) ? f : moving.count == 1 ? moving[0] : nil }.flatMap(document.scene.carried)
    }

    /// Whether joining these leaves out bones or movement that some of them have.
    public func joiningLosesMotion(_ plan: JoinPlan) -> Bool {
        let has = plan.objects.filter { document.scene[$0]?.skeleton != nil || motion[$0] != nil }
        return has.count > 1 || !has.isEmpty && carriedOver(plan.objects, orFrom: plan.objects.first) == nil
    }

    public func finishGather(_ plan: GatherPlan, with mesh: SculptMesh) -> Bool {
        finishTouch()
        guard plan.revision == document.revision else { return false }
        let gone = Set(plan.objects)
        var scene = document.scene
        let isMirrored = plan.objects.allSatisfy(isAlikeOnBothSides)
        let carried = carriedOver(plan.objects)
        scene.objects.removeAll { gone.contains($0.id) }
        scene.motion.tracks.removeAll { gone.contains($0.object) }
        var object = SceneObject(name: scene.freeName("Figure"), mirrors: isMirrored, content: .mesh)
        object.skeleton = carried?.skeleton
        if var track = carried?.track {
            track.object = object.id
            scene.motion[object.id] = track
        }
        scene.objects.append(object)
        document.perform(.group(plan.objects.map { .mesh($0, nil) } + [.mesh(object.id, mesh), .scene(scene)]))
        activeID = object.id
        isOnTwin = false
        isPicked = true
        poseNow()
        return true
    }

    /// Halfway through the shape at a place on screen, in the shape's own space. Bones belong
    /// inside, and nobody can point there.
    private func inside(_ point: Vec2, _ object: ObjectID) -> Vec3? {
        document.meshes[object]?.middle(along: sight(point, object))
    }

    /// Where the one of a pair that is in hand stands.
    private func matrixInHand(_ object: ObjectID) -> Mat4 {
        let matrix = document.scene.worldMatrix(of: object)
        return isOnTwin ? .mirrorX * matrix : matrix
    }

    private func sight(_ point: Vec2, _ object: ObjectID) -> Ray {
        let toObject = matrixInHand(object).affineInverse, ray = camera.ray(through: point, viewport)
        return Ray(origin: toObject.transformPoint(ray.origin), direction: toObject.transformVector(ray.direction).normalized())
    }

    private func beginBone(_ finger: Vec2) {
        if let near = bone(near: finger), let skeleton = activeObject?.skeleton, let b = skeleton[near.bone],
            let h = camera.project(near.head, viewport), let t = camera.project(near.tail, viewport)
        {
            // From one of its ends a new one grows.
            pickedBone = b.id
            isOnTwin = near.isTwin
            let fromHead = (finger - h).length < (finger - t).length
            guard min((finger - h).length, (finger - t).length) < 30, skeleton.bones.count < Skeleton.limit - 1 else { return }
            boneDrag = BoneDrag(
                object: activeID, isTwin: near.isTwin, before: document.scene, anchor: fromHead ? near.head : near.tail, start: finger,
                new: .init(parent: fromHead ? b.parent : b.id, head: fromHead ? b.head : b.tail, tail: fromHead ? b.head : b.tail))
            return
        }
        guard let hit = sceneHit(finger) else { return }
        activeID = hit.object
        isOnTwin = hit.isTwin
        isPicked = true
        guard activeObject?.isLocked != true, activeObject?.skeleton?.bones.count ?? 0 < Skeleton.limit - 1 else { return }
        // In something stretched, a turning bone would stretch and squeeze what it moves.
        if activeObject?.skeleton == nil {
            // A drawing is made again from its lines, which don't know that they were stretched.
            if unevenScale(activeID) != nil, let scene = sceneWithClay(activeID) { document.prepare(.scene(scene)) }
            evenOutScale()
        }
        let ray = sight(finger, hit.object)
        guard let depth = document.meshes[hit.object]?.inside(along: ray) else { return document.dropPrepared() }
        let start = centered(ray.at((depth.lowerBound + depth.upperBound) / 2), hit.object)
        boneDrag = BoneDrag(
            object: hit.object, isTwin: hit.isTwin, before: document.scene,
            anchor: matrixInHand(hit.object).transformPoint(start), start: finger,
            new: .init(parent: nearestBone(to: start, hit.object), head: start, tail: start), start3D: (ray, depth))
    }

    /// What a leg that is drawn on its own hangs on, so that it goes along with the body.
    private func nearestBone(to p: Vec3, _ id: ObjectID) -> UUID? {
        document.scene[id]?.skeleton?.bones.min { a, b in
            BoneSkin.distance(p, a.head, a.tail) < BoneSkin.distance(p, b.head, b.tail)
        }?.id
    }

    /// Close to the middle of something alike on both sides is meant to be the middle.
    private func centered(_ p: Vec3, _ id: ObjectID) -> Vec3 {
        guard let object = document.scene[id], object.mirrors, !document.scene.isPair(id), let mesh = document.meshes[id],
            abs(p.x) < mesh.bounds.radius * 0.07
        else { return p }
        return Vec3(0, p.y, p.z)
    }

    private func stretchBone(_ finger: Vec2) {
        guard var drag = boneDrag, var new = drag.new else { return }
        let toObject = matrixInHand(drag.object).affineInverse
        let flat = toObject.transformPoint(camera.unproject(finger, facingPlaneThrough: drag.anchor, viewport))
        new.tail = centered(inside(finger, drag.object) ?? flat, drag.object)
        if let start = drag.start3D, inside(finger, drag.object) != nil {
            // A leg that is drawn from the hip down starts as deep in the body as the leg is, not
            // halfway through the whole body.
            let half = (start.inside.upperBound - start.inside.lowerBound) / 2, middle = start.inside.lowerBound + half
            let off = (new.tail - start.ray.origin).dot(start.ray.direction) - middle
            let depth = abs(off) > half * 0.5 ? clamp(off, -half * 0.7, half * 0.7) : 0
            new.head = centered(start.ray.at(middle + depth), drag.object)
            new.parent = nearestBone(to: new.head, drag.object)
        } else if (new.tail - flat).length > (flat - new.head).length * 0.9 + 1e-3 {
            // Short of the other parts of the shape: a leg in front of the body is not in the body.
            new.tail = centered(flat, drag.object)
        }
        drag.new = new
        boneDrag = drag
    }

    private func mirrored(_ b: Skeleton.Bone, in object: SceneObject) -> Skeleton.Bone? {
        guard object.mirrors, !document.scene.isPair(object.id), let mesh = document.meshes[object.id],
            max(abs(b.tail.x), abs(b.head.x)) > mesh.bounds.radius * 0.07
        else { return nil }
        let parent = b.parent.flatMap { object.skeleton?[$0] }
        return .init(parent: parent?.twin ?? b.parent, head: b.head.mirroredX, tail: b.tail.mirroredX)
    }

    private func add(_ new: Skeleton.Bone, to id: ObjectID) {
        guard var object = document.scene[id], let mesh = document.meshes[id],
            (new.tail - new.head).length > mesh.bounds.radius * 0.04
        else { return document.dropPrepared() }
        var skeleton = object.skeleton ?? Skeleton(), new = new
        if var twin = mirrored(new, in: object) {
            new.twin = twin.id
            twin.twin = new.id
            skeleton.bones += [new, twin]
        } else {
            skeleton.bones.append(new)
        }
        object.skeleton = skeleton
        var scene = document.scene
        scene[id] = object
        document.perform(.scene(scene))
        pickedBone = new.id
        practiced.insert(.bone)
    }

    /// Takes out the picked bone, its twin, and what hangs on them.
    public func removeBone() {
        finishTouch()
        guard let pickedBone, var object = activeObject, let bone = object.skeleton?[pickedBone] else { return }
        object.skeleton?.remove(bone.id)
        if let twin = bone.twin { object.skeleton?.remove(twin) }
        if object.skeleton?.bones.isEmpty == true { object.skeleton = nil }
        var scene = document.scene
        scene[activeID] = object
        document.perform(.scene(scene))
        self.pickedBone = nil
        poseNow()
    }

    // MARK: Skins

    /// How bones move an object's points, once that has been worked out for how it is now.
    public func skin(of id: ObjectID) -> BoneSkin? {
        guard let known = skins[id], let mesh = document.meshes[id], let skeleton = document.scene[id]?.skeleton,
            known.instance == mesh.instance, known.revision == mesh.revision, known.skeleton == skeleton.atRest
        else { return nil }
        return known.skin
    }

    /// Work to do before something with bones can be shown posed. Nil when there is none.
    public func planSkin() -> SkinPlan? {
        guard boneDrag == nil, !isStroking else { return nil }
        for object in document.scene.objects {
            guard let skeleton = object.skeleton, !skeleton.bones.isEmpty, let mesh = document.meshes[object.id], skin(of: object.id) == nil
            else { continue }
            return SkinPlan(
                object: object.id, instance: mesh.instance, revision: mesh.revision, skeleton: skeleton.atRest, snapshot: mesh.snapshot())
        }
        return nil
    }

    public func finishSkin(_ plan: SkinPlan, with skin: BoneSkin) {
        skins[plan.object] = (plan.instance, plan.revision, plan.skeleton, skin)
        document.looksDifferent()
    }
}

extension Skeleton {
    /// Turns a bone so that its end comes as near as it can to a place in the shape's space. A
    /// lower arm takes the upper arm along, the way a pulled hand does.
    mutating func reach(for goal: Vec3, with id: UUID) {
        guard let i = bones.firstIndex(where: { $0.id == id }) else { return }
        func index(_ id: UUID?) -> Int? { id.flatMap { id in bones.firstIndex { $0.id == id } } }
        var chain = [i]
        // Up to one more, and only along a limb: a bone with a parent of its own and nothing else
        // hanging on it.
        if let p = index(bones[i].parent), bones[p].parent != nil, bones.filter({ $0.parent == bones[p].id }).count == 1 { chain.append(p) }
        for _ in 0..<(chain.count == 1 ? 1 : 24) {
            for j in chain {
                let m = matrices
                let head = m[j].transformPoint(bones[j].head), tip = m[i].transformPoint(bones[i].tail)
                let from = tip - head, to = goal - head
                guard from.length > 1e-6, to.length > 1e-6 else { continue }
                var above = Quat.identity, next = index(bones[j].parent)
                var ancestors: [Int] = []
                while let k = next { ancestors.append(k); next = index(bones[k].parent) }
                for k in ancestors.reversed() { above = above * bones[k].turn }
                let q = Quat(from: from.normalized(), to: to.normalized())
                bones[j].turn = (above.inverse * q * above * bones[j].turn).normalized
            }
        }
    }
}

extension SculptMesh {
    /// Halfway between where a line goes into the shape and where it comes out again.
    func middle(along ray: Ray) -> Vec3? { inside(along: ray).map { ray.at(($0.lowerBound + $0.upperBound) / 2) } }

    /// From where a line goes into the shape to where it comes out again.
    func inside(along ray: Ray) -> ClosedRange<Float>? {
        var crossings: [(distance: Float, goesIn: Bool)] = []
        for chunk in chunks where !chunk.triangles.isEmpty && ray.entry(into: chunk.bounds) != nil {
            for t in chunk.triangles {
                let c = corners(t)
                let a = positions[Int(c.0)], e1 = positions[Int(c.1)] - a, e2 = positions[Int(c.2)] - a
                let h = ray.direction.cross(e2), det = e1.dot(h)
                guard abs(det) > 1e-20 else { continue }
                let s = ray.origin - a, u = s.dot(h) / det
                guard u >= 0, u <= 1 else { continue }
                let q = s.cross(e1), v = ray.direction.dot(q) / det
                guard v >= 0, u + v <= 1 else { continue }
                let d = e2.dot(q) / det
                if d >= 0 { crossings.append((d, det > 0)) }
            }
        }
        crossings.sort { $0.distance < $1.distance }
        guard let first = crossings.first(where: \.goesIn) else { return nil }
        // Parts that overlap are gone through as one.
        var depth = 0, last: (distance: Float, goesIn: Bool)?
        for c in crossings where c.distance >= first.distance {
            // Right on an edge, which is where the middle of a shape usually is, both faces are hit.
            if let last, last.goesIn == c.goesIn, c.distance - last.distance < bounds.radius * 1e-4 { continue }
            last = c
            depth += c.goesIn ? 1 : -1
            if depth <= 0 { return first.distance...c.distance }
        }
        return first.distance...first.distance
    }
}
