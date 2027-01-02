import Foundation

/// What dragging a shape does.
public enum MoveTool: String, CaseIterable, Sendable {
    case move, turn, size
    /// Bows it into an arch.
    case bend
}

/// Something to drag, drawn around the picked shape.
public struct Handle: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Moves along one direction only.
        case arrow
        /// Turns around one direction.
        case ring
        /// Stretches along one direction.
        case stretch
    }
    public var kind: Kind
    /// 0, 1 or 2 for x, y and z.
    public var axis: Int
    /// The line to draw on screen. A ring's last point meets its first.
    public var line: [Vec2]
    /// For a ring, which of its points are on the near side.
    public var isNear: [Bool]
    /// The part to take hold of. Nil for rings, which can be held anywhere.
    public var knob: Vec2?
    /// For one that stretches, whether the far side goes as well, to keep left and right alike.
    public var isTwoSided = false
    /// The way a straight one points, in the world.
    var direction = Vec3.zero
    /// Set for one that points almost straight at the viewer, where there would be nothing to drag
    /// along. It is drawn slanting, and this is the way on screen that means nearer.
    var slant: Vec2?
    /// Whether it is drawn slanting, because it points at the viewer.
    public var isSlanting: Bool { slant != nil }
}

/// A move, turn or change of size that a finger is in the middle of.
struct LiveMove {
    var object: ObjectID
    /// Which of a row or a ring is in hand. Everything below is about that one, as if it stood there
    /// by itself, until `first` says what it means for the one they all follow.
    var copy = 0
    var isTwin: Bool
    var tool: MoveTool
    var handle: (kind: Handle.Kind, axis: Int)?
    var before: Scene
    var start: Transform
    /// Where it has come to.
    var now: Transform?
    var finger: Vec2

    /// The middle of the shape when the finger landed.
    var pivot: Vec3
    /// Along the handle, in the world.
    var direction = Vec3.zero
    /// How the handle's direction looks on screen, for each unit in the world.
    var screenDirection = Vec2.zero
    /// Added up from the finger's moves around a ring.
    var turned: Float = 0

    // Sticking.
    /// From the finger to where the shape touches, and to its middle, on screen.
    var reach = Vec2.zero
    var reachToMiddle = Vec2.zero
    /// Whether the shape may be turned to stand on what it touches.
    var mayStand = false
    /// The way the shape is turned relative to standing straight up.
    var lean = Quat.identity
    var isStuck = false
    /// What it has hopped onto the middle of.
    var perch: String?
    /// The height of what it stood on to begin with, so turning and sizing leave it there.
    var footing: Float?
    /// The plane a drag without a handle stays in, by the direction that never changes.
    var plane: Vec3?
    /// Where such a drag goes on from: the view, the finger, and how far it had come. It starts
    /// again when the other thumb turns the view.
    var slideFrom: (camera: OrbitCamera, finger: Vec2, offset: Vec3)?
    /// The handle points at the viewer.
    var isSlanting = false
    /// Whether pulling a side leaves the other one where it is. What is alike on both sides of the
    /// middle has to grow both ways.
    var isOneSided = true
    /// The box around the shape when the finger landed, and around everything else.
    var box = Bounds.empty
    var neighbors: [Neighbor] = []
    /// How high the arch was when the finger landed.
    var bentFrom: Float = 0
    /// What it is in line with now, as corners in the world.
    var lines: [[Vec3]] = []
    var snaps: Set<String> = []
}

extension SculptSession {
    /// What a move in progress has come to, for showing next to the finger.
    public enum Measure: Equatable, Sendable {
        case angle(Float)
        case size(Float)
        case middle
        case stuck
        case lined(Lineup)
        /// Nearer to the viewer, or farther when below zero.
        case nearer(Float)
        /// The same seen from above.
        case higher(Float)
        /// How far apart the shapes of a row or a ring are.
        case spread(Float)
        /// A row with no gaps.
        case sideBySide
        /// Being bowed, and into which of the ready arches if it is one.
        case arch(ReadyArch?)
    }

    /// Whether a finger is dragging a shape or a handle.
    public var isMoving: Bool { move != nil || spreading != nil }

    /// Which handle is being dragged.
    public var heldHandle: (kind: Handle.Kind, axis: Int)? { move?.handle }

    public var activeObject: SceneObject? { document.scene[activeID] }

    /// Keeps left and right alike for the active object. Changing it can be undone.
    public var mirror: Bool {
        get { mode == .draw ? mirrorsLines : activeObject?.mirrors ?? (document.scene.floor == nil) }
        set {
            finishTouch()
            if mode == .draw {
                mirrorsLines = newValue
                return
            }
            guard var object = activeObject, object.mirrors != newValue else { return }
            var changes: [ArtDocument.Change] = [], flips = false
            // Keep the one that was touched.
            if !newValue, isOnTwin, document.scene.isPair(activeID), let mesh {
                if case .drawing(var drawing) = object.content {
                    for i in drawing.lines.indices {
                        for k in drawing.lines[i].points.indices {
                            drawing.lines[i].points[k].position = drawing.lines[i].points[k].position.mirroredX
                        }
                    }
                    object.content = .drawing(drawing)
                }
                // A mirrored turn can't be made by turning alone, so the points are mirrored too.
                flips = true
                changes.append(.mesh(activeID, SculptMesh(mesh.makeMesh().transformed(by: .mirrorX))))
            }
            object.mirrors = newValue
            var scene = document.scene
            scene[activeID] = object
            if flips { scene.swapSides(of: activeID) }
            document.perform(.group(changes + [.scene(scene)]))
            isOnTwin = false
        }
    }

    /// Keeps the active object from being moved or sculpted by accident, like a room's walls.
    /// Fingers that land on it turn the view instead. Changing it can be undone.
    public var isKeptStill: Bool {
        get { activeObject?.isLocked ?? false }
        set {
            finishTouch()
            guard activeObject != nil, isKeptStill != newValue else { return }
            var scene = document.scene
            scene[activeID]?.isLocked = newValue
            document.perform(.scene(scene))
        }
    }

    /// The color most of the active object has. Setting it colors all of it, and can be undone.
    public var color: PointColor {
        get { mesh?.colors.first ?? Mesh.clayColor }
        set {
            paintActive(color: newValue)
        }
    }

    // MARK: Picking

    func pick(at point: Vec2) {
        let hit = sceneHit(point)
        if joining != nil {
            guard let hit, hit.object != activeID else { return }
            if joining!.remove(hit.object) == nil { joining!.insert(hit.object) }
            return
        }
        if isOnSpreadKnob(point) { return }
        // A tap on the end of a handle was going to pull it, not to reach what is behind it.
        if isOnKnob(point) { return }
        guard let hit, mode != .scene || document.scene[hit.object]?.light != nil else {
            isPicked = false
            return
        }
        activeID = hit.object
        isOnTwin = hit.isTwin
        activeCopy = hit.copy
        isPicked = true
    }

    // MARK: Handles

    /// The middle of the active shape, on the side that was touched.
    var pivot: Vec3 {
        guard let b = mesh?.bounds else { return .zero }
        return activeMatrix.transformPoint(b.center)
    }

    /// How far down the screen there is room for handles, above the rows of buttons that come up over
    /// the tools.
    var lowestHandle: Float {
        let rows: Float = mode != .shapes ? 0
            : (document.scene.floor != nil ? 1 : 0) + (toolInUse == .bend || activeObject?.repeats != nil ? 1 : 0)
        return viewport.size.y - viewport.bottomInset - (rows == 0 ? 0 : 46 * rows - 10)
    }

    /// Lamps are round and shine every way, so moving is all there is to do.
    private var toolInUse: MoveTool {
        activeObject?.light != nil ? .move : mode == .animate ? animateTool.moveTool ?? .move : tool
    }

    /// The handles to draw, and to catch fingers with.
    public var handles: [Handle] {
        guard mode == .shapes || lamp != nil || mode == .animate && animateTool.moveTool != nil && !isPlaying, isPicked, !isKeptStill, joining == nil, let mesh, viewport.size != .zero,
            camera.project(pivot, viewport) != nil
        else { return [] }
        let matrix = activeMatrix, middle = pivot
        let point = camera.worldPerPoint(at: middle, viewport)
        let center = camera.project(middle, viewport)!
        let box = mesh.bounds.transformed(by: matrix)

        func straight(_ kind: Handle.Kind, _ axis: Int, _ direction: Vec3, _ half: Float) -> Handle? {
            // One in hand stays as it was.
            if let move, let held = move.handle, held == (kind, axis),
                kind == .arrow || growsBothWays(along: direction) || direction.dot(move.direction) > 0
            {
                return straight(kind, axis, toward: move.direction, half)
            }
            // At the edge of the screen there is only room on the other side.
            return straight(kind, axis, toward: direction, half)
                ?? (kind == .stretch && !growsBothWays(along: direction) ? nil : straight(kind, axis, toward: direction * -1, half))
        }

        // The buttons for straight views lie over the lower edge of a place, and those for arches
        // over them.
        let low = lowestHandle

        /// Nearer is down and to the left, the way a third direction is drawn on paper.
        func slanting(_ kind: Handle.Kind, _ axis: Int, toward direction: Vec3) -> Handle? {
            let way = Vec2(-0.77, 0.64) * (direction.dot(camera.back) < 0 ? -1 : 1), knob = center + way * 78
            guard knob.x > 30, knob.x < viewport.size.x - 30, knob.y > viewport.topInset + 30,
                knob.y < low - 20
            else { return nil }
            return Handle(
                kind: kind, axis: axis, line: [center, knob], isNear: [true, true], knob: knob, direction: direction, slant: way)
        }

        func straight(_ kind: Handle.Kind, _ axis: Int, toward direction: Vec3, _ half: Float) -> Handle? {
            guard let ahead = camera.project(middle + direction * (point * 40), viewport) else { return nil }
            // Pointing almost straight at the viewer, there is nothing to drag along.
            guard (ahead - center).length > 9 else { return slanting(kind, axis, toward: direction) }
            let length = max(half + 34 * point, 70 * point)
            guard var knob = camera.project(middle + direction * length, viewport) else { return nil }
            // Close up, the end would be off the screen. Bring it back along its own line.
            let way = knob - center, margin: Float = 30
            var share: Float = 1
            func fit(_ w: Float, _ from: Float, _ lo: Float, _ hi: Float) {
                if w > 0 { share = min(share, max(0, hi - from) / w) }
                if w < 0 { share = min(share, max(0, from - lo) / -w) }
            }
            fit(way.x, center.x, margin, viewport.size.x - margin)
            fit(way.y, center.y, viewport.topInset + margin, low - margin)
            knob = center + way * share
            guard (knob - center).length > 24 else { return nil }
            return Handle(kind: kind, axis: axis, line: [center, knob], isNear: [true, true], knob: knob, direction: direction)
        }

        switch toolInUse {
        case .bend:
            guard let bow = bendHandle else { return [] }
            return [straight(.arrow, bow.axis, bow.direction, bow.half)].compactMap(\.self)
        case .move:
            return (0..<3).compactMap { axis in
                straight(.arrow, axis, arrowDirection(axis), box.size[axis] / 2)
            }
        case .size:
            // Every side has a handle of its own, since pulling one leaves the others where they are.
            let isStanding = isStanding
            return (0..<3).flatMap { axis -> [Handle] in
                let column = [matrix.c0, matrix.c1, matrix.c2][axis]
                let long = Vec3(column.x, column.y, column.z)
                var direction = long.normalized()
                if axis != 1, direction.dot(camera.back) < 0 { direction = direction * -1 }
                let half = mesh.bounds.size[axis] / 2 * long.length
                let isTwoSided = growsBothWays(along: direction)
                var near = straight(.stretch, axis, direction, half)
                near?.isTwoSided = isTwoSided
                // What is alike on both sides of the middle grows both ways anyway, and what stands on
                // something grows upward.
                if isTwoSided || isStanding && direction.y > 0.7 { return [near].compactMap(\.self) }
                return [near, straight(.stretch, axis, direction * -1, half)].compactMap(\.self)
            }
        case .turn:
            let radius = clamp(box.radius * 0.8, 62 * point, 150 * point)
            return (0..<3).map { axis in
                let u = Self.axis((axis + 1) % 3), v = Self.axis((axis + 2) % 3)
                var line: [Vec2] = [], near: [Bool] = []
                for i in 0...64 {
                    let a = Float(i) / 64 * 2 * .pi
                    let way = u * cos(a) + v * sin(a)
                    line.append(camera.project(middle + way * radius, viewport) ?? center)
                    near.append(way.dot(camera.back) >= -0.05)
                }
                return Handle(kind: .ring, axis: axis, line: line, isNear: near, knob: nil)
            }
        }
    }

    /// Whether the active object rests on the ground or on something below its middle.
    var isStanding: Bool {
        guard document.scene.floor != nil, let object = activeObject else { return false }
        return abs(bottom(activeID, object.transform) - ground(under: activeID, pivot)) < 0.03
    }

    /// Whether both ends move when one is pulled, to keep left and right alike.
    func growsBothWays(along way: Vec3) -> Bool {
        activeObject?.mirrors == true && !document.scene.isPair(activeID) && abs(way.x) > 0.5
    }

    static func axis(_ i: Int) -> Vec3 { Vec3(i == 0 ? 1 : 0, i == 1 ? 1 : 0, i == 2 ? 1 : 0) }

    /// Up always points up. The other two point at the viewer's side, where they are easier
    /// to reach.
    private func arrowDirection(_ axis: Int) -> Vec3 {
        let a = Self.axis(axis)
        return axis != 1 && a.dot(camera.back) < 0 ? a * -1 : a
    }

    /// Right on the end of a handle, closer than a finger has to be to pull it, so that what
    /// stands beside it can still be picked.
    func isOnKnob(_ point: Vec2) -> Bool { handle(at: point)?.knob.map { ($0 - point).length < 19 } ?? false }

    func isOnSpreadKnob(_ point: Vec2) -> Bool { spreadKnob.map { ($0 - point).length < 26 } ?? false }

    /// The handle under a finger.
    func handle(at point: Vec2) -> Handle? {
        var best: (handle: Handle, distance: Float)?
        for handle in handles {
            var distance = Float.infinity
            if let knob = handle.knob {
                distance = (knob - point).length - 26
            } else {
                for i in 1..<handle.line.count where handle.isNear[i] {
                    distance = min(distance, Self.distance(point, handle.line[i - 1], handle.line[i]) - 16)
                }
                // Where two rings cross, the one seen more face on is the one meant.
                distance = min(distance, 16) + 6 * (1 - abs(Self.axis(handle.axis).dot(camera.back)))
            }
            if distance < 0, distance < best?.distance ?? .infinity { best = (handle, distance) }
        }
        return best?.handle
    }

    private static func distance(_ p: Vec2, _ a: Vec2, _ b: Vec2) -> Float {
        let ab = b - a, l = ab.dot(ab)
        let t = l > 0 ? clamp((p - a).dot(ab) / l, 0, 1) : 0
        return (a + ab * t - p).length
    }

    // MARK: Dragging

    func beginMove(_ finger: Vec2) {
        guard joining == nil else { return pick(at: finger) }
        finishAdjusting()
        moveStart = finger
        // The arrows of the one in hand come first where they cross.
        if isOnSpreadKnob(finger), handle(at: finger) == nil { return beginSpreading(finger) }
        let held = handle(at: finger)
        if held == nil {
            guard let hit = shownHit(finger) else { return }
            activeID = hit.object
            isOnTwin = hit.isTwin
            activeCopy = hit.copy
            isPicked = true
        }
        guard let object = activeObject, !object.isLocked else { return }
        let isTwin = isOnTwin && document.scene.isPair(activeID), start = transformInHand(object)
        var new = LiveMove(
            object: activeID, isTwin: isTwin, tool: toolInUse, handle: held.map { ($0.kind, $0.axis) },
            before: document.scene, start: start, finger: finger, pivot: pivot)
        if object.repeats != nil { new.copy = activeCopy }
        if document.scene.floor != nil {
            // All of a row lines up with what is near, and only the one in hand is sized.
            new.box = new.tool == .move ? extentOfAll(activeID) : extent(activeID, start)
            if isTwin { new.box = new.box.mirroredX }
            // Measuring everything else is work, and turning never asks.
            if sticks, mode == .shapes, new.tool != .turn { new.neighbors = neighbors(of: activeID) }
        }
        if document.scene.floor != nil, !isTwin {
            let low = bottom(activeID, start), ground = ground(under: activeID, pivot)
            if abs(low - ground) < 0.03 { new.footing = ground }
        }
        if new.tool == .bend {
            guard canBend, let live = beginBend() else { return }
            bending = live
            new.bentFrom = live.arch.height
        }
        if let held, held.kind != .ring {
            new.direction = held.direction
            let point = camera.worldPerPoint(at: new.pivot, viewport), unit = point * 40
            let from = camera.project(new.pivot, viewport)!
            new.screenDirection = (camera.project(new.pivot + new.direction * unit, viewport)! - from) / unit
            new.isOneSided = !growsBothWays(along: new.direction)
            if let slant = held.slant {
                new.screenDirection = slant / point
                new.isSlanting = true
            }
        } else if held == nil, toolInUse == .move {
            new.plane = planeForDragging(new)
            if new.plane == nil { prepareToStick(&new, finger) }
        }
        move = new
    }

    func continueMove(_ finger: Vec2) {
        if spreading != nil { return continueSpreading(finger) }
        guard var m = move else { return }
        let last = m.finger
        var next = m.start
        let landed = moveStart ?? finger
        let drag = finger - landed
        switch (m.tool, m.handle?.kind) {
        case (.bend, _):
            return bow(&m, drag, finger)
        case (.move, .arrow?):
            let along = drag.dot(m.screenDirection) / max(m.screenDirection.dot(m.screenDirection), 1e-12)
            let axis = m.handle!.axis
            measure = nil
            let wanted = linedUp(m.direction * along, along: [axis], &m)
            var offset = stoppedByWalls(wanted, m)
            if offset != wanted {
                measure = nil
                m.lines = []
            }
            if m.isSlanting, measure == nil {
                measure = axis == 1 ? .higher(offset.y) : .nearer(offset.dot(camera.back))
            }
            if m.isTwin { offset = offset.mirroredX }
            next.position += offset
            centerIfClose(&next, &m)
        case (.move, _) where m.plane != nil:
            slide(&next, &m, finger)
        case (.move, _):
            place(&next, &m, finger)
            if camera.isFlat { lineUpOnPlan(&next, &m) }
        case (.turn, .ring?):
            m.turned += turn(from: last, to: finger, m)
            let angle = settle(m.turned, every: .pi / 12, within: 0.045, &m)
            next = spun(m.start, by: Quat(angle: angle, axis: Self.axis(m.handle!.axis)), m)
            measure = .angle(angle)
        case (.turn, _):
            // Roll it like a ball under the finger.
            let q = Quat(angle: drag.x * 0.01, axis: camera.up) * Quat(angle: drag.y * 0.01, axis: camera.right)
            next = spun(m.start, by: q, m)
        case (.size, .stretch?):
            // The side that is pulled keeps up with the finger.
            var half = (mesh?.bounds.size[m.handle!.axis] ?? 1) / 2 * m.start.scale[m.handle!.axis]
            let middle = m.pivot, far = middle - m.direction * half
            if m.isOneSided { half *= 2 }
            let along = drag.dot(m.screenDirection) / max(m.screenDirection.dot(m.screenDirection), 1e-12)
            var share = settle(max(0.05, 1 + along / max(half, 1e-6)), to: 1, within: 0.03)
            measure = .size(share)
            if share != 1 { share = linedUp(stretch: share, &m) } else { m.lines = [] }
            var scale = Vec3.one
            scale[m.handle!.axis] = share
            next = scaled(m.start, by: scale, m, about: m.isOneSided ? far : middle)
        case (.size, _):
            // Away from the middle is bigger. From the middle itself, up is bigger.
            let center = camera.project(m.pivot, viewport) ?? landed
            let out = landed - center
            let way = out.length > 36 ? out / out.length : Vec2(0, -1)
            let share = settle(exp(drag.dot(way) / 130), to: 1, within: 0.03)
            next = scaled(m.start, by: Vec3(repeating: share), m, about: m.pivot)
            measure = .size(share)
        }
        if m.tool != .move, let footing = m.footing {
            next.position.y += footing - bottom(m.object, next)
        }
        m.finger = finger
        m.now = next
        move = m
        var scene = m.before
        scene[m.object]?.transform = first(next, m)
        if mode == .animate { writeDown(m.object, in: &scene, since: m.before) }
        // Outside of animating, where it starts is what moves, and its whole way with it.
        document.preview(document.isAnimating ? scene : scene.followed())
        // Crossing the middle swaps which side is the twin's, but not what is in hand.
        isOnTwin = m.isTwin && document.scene.isPair(m.object)
    }

    /// What a move of one in a row or a ring means for the first, which all of them follow.
    private func first(_ next: Transform, _ m: LiveMove) -> Transform {
        guard m.copy != 0, let object = m.before[m.object], let repeats = object.repeats else { return next }
        var out = object.transform
        let move = next.position - m.start.position
        // A whole ring moves the way the finger does. Turned or sized, each does so on the spot, and
        // the first one faces another way.
        let back = repeats.turn(m.copy).inverse
        out.position += m.tool == .move ? move : back.rotate(move)
        let turn = (next.rotation * m.start.rotation.inverse).normalized
        if turn != .identity { out.rotation = (back * turn * back.inverse * out.rotation).normalized }
        out.scale = out.scale * (next.scale / m.start.scale)
        return out
    }

    /// Bowing follows the finger the way pulling an arrow does. The points move once for every
    /// picture, however often the finger does.
    private func bow(_ m: inout LiveMove, _ drag: Vec2, _ finger: Vec2) {
        guard var arch = bending?.arch, let handle = bendHandle else { return }
        // Anywhere on the shape is as good as the handle.
        if m.handle == nil, m.screenDirection == .zero {
            m.direction = handle.direction
            let point = camera.worldPerPoint(at: m.pivot, viewport)
            let from = camera.project(m.pivot, viewport) ?? finger, to = camera.project(m.pivot + m.direction * (point * 40), viewport) ?? from
            let way = (to - from) / (point * 40)
            m.screenDirection = (to - from).length > 9 ? way : Vec2(0, -1) / point
        }
        let along = drag.dot(m.screenDirection) / max(m.screenDirection.dot(m.screenDirection), 1e-12)
        let sign: Float = worldRise(arch).dot(m.direction) < 0 ? -1 : 1, slack = 8 * camera.worldPerPoint(at: m.pivot, viewport)
        var height = m.bentFrom + along * sign, ready: ReadyArch?
        for (at, kind) in [(Float(0), ReadyArch.flat), (arch.halfCircle, .round), (-arch.halfCircle, .round)] where abs(height - at) < slack {
            height = at
            ready = kind
        }
        arch.height = clamp(height, -arch.limit, arch.limit)
        note("arch", ready.map { "\($0)\(height)" }, &m)
        measure = .arch(ready)
        bending!.arch = arch
        m.finger = finger
        move = m
    }

    private func worldRise(_ arch: Arch) -> Vec3 { activeMatrix.transformVector(Self.axis(arch.rise)).normalized() }

    /// Shows what the finger has asked for since the last picture.
    func showBend() {
        guard var live = bending, let m = move else { return }
        guard live.shown != live.arch.height else { return }
        show(&live)
        stand(m.object, on: m.footing, before: m.before)
        bending = live
    }

    func endMove() {
        if spreading != nil { return endSpreading() }
        guard let m = move else { return }
        if let live = bending {
            showBend()
            bending = nil
            move = nil
            moveStart = nil
            measure = nil
            finishBend(live)
            if document.scene != m.before { practiced.insert(.moveShape) }
            return
        }
        move = nil
        moveStart = nil
        measure = nil
        if mode == .animate {
            keepPose(m.object, since: m.before)
        } else {
            document.keepPreview(since: m.before, meshes: document.scene == m.before ? [:] : document.followArches(around: m.object))
        }
        // Let go of something half behind the controls, and the view backs up to show it.
        if mode != .animate, document.scene.floor == nil, document.scene != m.before, isCovered(m.object) { frameAll(animated: true) }
        if document.scene != m.before { practiced.insert(.moveShape) }
    }

    func cancelMove() {
        if spreading != nil { return cancelSpreading() }
        guard let m = move else { return }
        if let live = bending { cancelBend(live) }
        bending = nil
        document.preview(m.before)
        move = nil
        moveStart = nil
        measure = nil
    }

    /// A mirrored shape standing in the middle doesn't drift off it by being turned or sized.
    private func stayInTheMiddle(_ t: inout Transform, _ start: Transform, _ m: LiveMove) {
        if m.before[m.object]?.mirrors == true, abs(start.position.x) <= Scene.middle { t.position.x = start.position.x }
    }

    /// Spins an object about its middle, in the world.
    private func spun(_ t: Transform, by q: Quat, _ m: LiveMove) -> Transform {
        // The twin turns the other way.
        let q = m.isTwin ? Quat(x: q.x, y: -q.y, z: -q.z, w: q.w) : q
        let middle = m.isTwin ? m.pivot.mirroredX : m.pivot
        var out = t
        out.rotation = (q * t.rotation).normalized
        out.position = middle + q.rotate(t.position - middle)
        stayInTheMiddle(&out, t, m)
        return out
    }

    /// - Parameter still: the place that stays where it is.
    private func scaled(_ t: Transform, by s: Vec3, _ m: LiveMove, about still: Vec3) -> Transform {
        let middle = m.isTwin ? still.mirroredX : still
        var out = t
        out.scale = t.scale * s
        let local = t.rotation.inverse.rotate(t.position - middle)
        out.position = middle + t.rotation.rotate(local * s)
        stayInTheMiddle(&out, t, m)
        return out
    }

    /// How far a finger went around a ring, seen from where the ring is.
    private func turn(from a: Vec2, to b: Vec2, _ m: LiveMove) -> Float {
        let axis = Self.axis(m.handle!.axis)
        let center = camera.project(m.pivot, viewport) ?? a
        let facing = axis.dot(camera.back)
        if abs(facing) > 0.35 {
            // Face on: follow the angle around the middle.
            let u = a - center, v = b - center
            guard u.length > 4, v.length > 4 else { return 0 }
            let angle = atan2(u.x * v.y - u.y * v.x, u.dot(v))
            return facing > 0 ? -angle : angle
        }
        // Edge on: the near side slides past like the rim of a wheel.
        let rim = axis.cross(camera.back).normalized()
        let point = camera.worldPerPoint(at: m.pivot, viewport)
        let way = (camera.project(m.pivot + rim * (point * 40), viewport) ?? center) - center
        return (b - a).dot(way / max(way.length, 1e-3)) / 90
    }

    // MARK: Settling

    /// Pulls a value to the nearest step once it is close, so straight is easy to hit.
    private func settle(_ v: Float, every step: Float, within slack: Float, _ m: inout LiveMove) -> Float {
        let nearest = (v / step).rounded() * step
        let isClose = abs(v - nearest) < slack
        // Except where it started, so the smallest turns are possible too.
        guard isClose, nearest != 0 else {
            note("step", nil, &m)
            return v
        }
        note("step", "\(nearest)", &m)
        return nearest
    }

    private func settle(_ v: Float, to target: Float, within slack: Float) -> Float {
        abs(v - target) < slack ? target : v
    }

    /// Counts moments worth a tap on the fingertip.
    func note(_ kind: String, _ value: String?, _ m: inout LiveMove) {
        let tag = value.map { kind + $0 }
        m.snaps = m.snaps.filter { !$0.hasPrefix(kind) || $0 == tag }
        if let tag, m.snaps.insert(tag).inserted { snapCount += 1 }
    }

    /// How near the middle counts as meaning the middle. Any closer and a shape and its twin
    /// would mostly be inside each other, which is never what anyone is after.
    private func middleSlack(_ id: ObjectID, _ t: Transform, at place: Vec3) -> Float {
        max(9 * camera.worldPerPoint(at: place, viewport), 0.55 * reach(id, t, along: Vec3(1, 0, 0)))
    }

    /// The middle plane holds on to a mirrored shape that comes near it.
    private func centerIfClose(_ t: inout Transform, _ m: inout LiveMove) {
        guard m.before[m.object]?.mirrors == true else { return }
        // An arrow is for small, careful moves, so it is held only when nearly there. And what
        // steps aside for a moment doesn't get a twin by that.
        let isLater = mode == .animate && !m.before.isPair(m.object) && time > Motion.Track.close
        let slack = m.handle != nil || isLater ? 9 * camera.worldPerPoint(at: m.pivot, viewport)
            : middleSlack(m.object, t, at: m.pivot)
        let isClose = abs(t.position.x) < slack
        if isClose { t.position.x = 0 }
        note("middle", isClose ? "" : nil, &m)
        if isClose { measure = .middle } else if measure == .middle { measure = nil }
    }

    // MARK: Sticking

    /// Half the shape's height and width in the world, when it stands up straight.
    private func halfSize(_ id: ObjectID, _ scale: Vec3) -> Vec3 {
        (document.meshes[id]?.bounds.size ?? .one) * scale * 0.5
    }

    /// How far the middle of a shape sits from what it stands on. A little is sunk in, so
    /// the two always overlap.
    private func standoff(_ half: Vec3) -> Float { half.y - 0.35 * min(half.y, min(half.x, half.z)) }

    private func prepareToStick(_ m: inout LiveMove, _ finger: Vec2) {
        m.reachToMiddle = (camera.project(m.pivot, viewport) ?? finger) - finger
        let half = halfSize(m.object, m.start.scale)
        let up = m.start.rotation.rotate(Vec3(0, 1, 0))
        let worldUp = m.isTwin ? up.mirroredX : up
        if document.scene.floor != nil {
            // In a place, things keep the way they face and are carried by what they rest on.
            m.isStuck = true
            let foot = Vec3(m.pivot.x, bottom(m.object, m.start), m.pivot.z)
            m.reach = (camera.project(foot, viewport) ?? finger) - finger
            return
        }
        // Already standing on something? Then carry it by its foot.
        let down = Ray(origin: m.pivot, direction: worldUp * -1)
        if let under = sceneHit(down, skipping: m.object),
            abs(under.distance - standoff(half)) < standoff(half) * 0.35, under.normal.dot(worldUp) > 0.7
        {
            m.mayStand = true
            m.isStuck = true
            m.reach = (camera.project(under.position, viewport) ?? finger) - finger
            m.lean = Quat(from: under.normal, to: worldUp)
        } else {
            m.mayStand = m.start.rotation == .identity
            m.reach = m.reachToMiddle
        }
    }

    /// Puts a shape where the finger points: on the surface there, or level with where it
    /// was.
    private func place(_ t: inout Transform, _ m: inout LiveMove, _ finger: Vec2) {
        let point = finger + m.reach
        let half = halfSize(m.object, m.start.scale)
        // From the object's own origin to its middle, which differ once it has been sculpted.
        func offset(_ q: Quat) -> Vec3 {
            q.rotate((document.meshes[m.object]?.bounds.center ?? .zero) * m.start.scale)
        }
        if sticks, mode != .animate, activeObject?.light == nil, let rest = restingPlace(under: point, half, &m) {
            var position = rest.position, normal = rest.normal
            if m.isTwin { position = position.mirroredX; normal = normal.mirroredX }
            if m.before[m.object]?.mirrors == true {
                let slack = middleSlack(m.object, t, at: rest.position)
                let isClose = abs(position.x) < slack
                if isClose { position.x = 0; normal = Vec3(0, normal.y, normal.z).normalized() }
                note("middle", isClose ? "" : nil, &m)
                measure = isClose ? .middle : .stuck
            } else {
                measure = m.perch.map { .lined(Lineup(kind: .middle, name: $0)) } ?? .stuck
            }
            if m.mayStand {
                t.rotation = (m.lean * Quat(from: Vec3(0, 1, 0), to: normal)).normalized
                t.position = position + normal * standoff(half) - offset(t.rotation)
            } else {
                // Keep the way it was turned, and set its nearest side against the surface.
                let q = t.rotation
                let extent = reach(m.object, t, along: normal * -1)
                // Clay parts sink in a little, to be joined. Furniture doesn't.
                let isPlace = m.before.floor != nil
                t.position = position + normal * (extent * (isPlace ? 1 : 0.6)) - offset(q)
                if isPlace, abs(normal.y) < 0.5 {
                    // Against a wall, it still stands on the floor if the finger points low.
                    let low = ground(under: m.object, t.position + offset(q))
                    t.position.y = max(t.position.y, t.position.y + low - bottom(m.object, t))
                } else if isPlace, !m.isTwin, m.perch == nil {
                    let step = roomBeside(m.object, t, middle: t.position + offset(q))
                    if step != .zero {
                        t.position += step
                        t.position.y += ground(under: m.object, t.position + offset(q)) - bottom(m.object, t)
                    }
                }
            }
            if position.x == 0, normal.x == 0 { t.position.x = 0 }
            if !m.isStuck { note("stuck", "", &m) }
            m.isStuck = true
            return
        }
        // Over nothing. Stay as far from the viewer as it is now.
        if m.isStuck { note("stuck", nil, &m) }
        m.isStuck = false
        let now = m.now ?? m.start
        t.rotation = now.rotation
        let middleNow = now.position + offset(now.rotation)
        let anchor = m.isTwin ? middleNow.mirroredX : middleNow
        var middle = camera.unproject(finger + m.reachToMiddle, facingPlaneThrough: anchor, viewport)
        if m.isTwin { middle = middle.mirroredX }
        t.position = middle - offset(t.rotation)
        measure = nil
        centerIfClose(&t, &m)
    }

    /// Straight from above is where things are put exactly in line, so what stands there clicks
    /// into line too, and goes on standing on what is then below it.
    private func lineUpOnPlan(_ t: inout Transform, _ m: inout LiveMove) {
        guard !m.isTwin, t.rotation == m.start.rotation else { return }
        let was = measure, offset = t.position - m.start.position
        measure = nil
        // In the middle it stays there, or it would become two.
        let isCentered = m.before[m.object]?.mirrors == true && t.position.x == 0
        let new = linedUp(offset, along: isCentered ? [2] : [0, 2], &m)
        if measure == nil { measure = was }
        guard new != offset else { return }
        t.position = m.start.position + new
        t.position.y += ground(under: m.object, m.pivot + new) - bottom(m.object, t)
    }

    /// Slides a shape in a flat plane under the finger, so that only what can be seen changes.
    private func slide(_ t: inout Transform, _ m: inout LiveMove, _ finger: Vec2) {
        let now = m.now ?? m.start
        if m.slideFrom?.camera != camera {
            let sofar = now.position - t.position
            m.slideFrom = (camera, m.slideFrom == nil ? moveStart ?? finger : m.finger, m.isTwin ? sofar.mirroredX : sofar)
            m.plane = planeForDragging(m) ?? m.plane
        }
        // Past the edge of what the plane reaches, it stays where it got to.
        guard let plane = m.plane, let start = m.slideFrom, let from = place(under: start.finger, on: plane, through: m.pivot + start.offset),
            let to = place(under: finger, on: plane, through: m.pivot + start.offset)
        else {
            t = now
            return
        }
        measure = nil
        let wanted = linedUp(start.offset + to - from, along: (0..<3).filter { plane[$0] == 0 }, &m)
        var offset = Vec3(0, wanted.y, 0)
        for way in [Vec3(wanted.x, 0, 0), Vec3(0, 0, wanted.z)] { offset += stoppedByWalls(way, m) }
        if offset != wanted {
            measure = nil
            m.lines = []
        }
        if sticks, let floor = m.before.floor, m.box.min.y > floor - 1e-3 { offset.y = max(offset.y, floor - m.box.min.y) }
        if m.isTwin { offset = offset.mirroredX }
        t.position += offset
        centerIfClose(&t, &m)
    }

    /// Where a shape being dragged comes to rest.
    private func restingPlace(under point: Vec2, _ half: Vec3, _ m: inout LiveMove) -> (position: Vec3, normal: Vec3)? {
        let perch = perch(near: point, half, m)
        m.perch = perch?.name
        note("perch", perch?.name, &m)
        if let perch { return (perch.place, Vec3(0, 1, 0)) }
        guard var hit = supportHit(camera.ray(through: point, viewport), skipping: m.object) else { return nil }
        guard let floor = m.before.floor, hit.object != Self.floorID else {
            return (hit.position, steadyNormal(around: point, hit, skipping: m.object))
        }
        let support = bounds { $0 == hit.object }
        // Near the top of something's side means on top of it, which is easier than having to
        // hit the top itself.
        if abs(hit.normal.y) < 0.5, m.before[hit.object]?.isLocked != true {
            for step: Float in [10, 20, 30] {
                guard let above = sceneHit(camera.ray(through: point - Vec2(0, step), viewport), skipping: m.object),
                    above.object == hit.object, above.normal.y > 0.7
                else { continue }
                hit = above
                break
            }
        }
        // Something bigger than what holds it up, such as a table top on its leg, goes in the
        // middle of it.
        let isCentered = hit.normal.y > 0.7 && support.max.y - floor > 0.05
            && support.size.x < half.x * 2 && support.size.z < half.z * 2
        note("leg", isCentered ? "" : nil, &m)
        return isCentered ? (Vec3(support.center.x, support.max.y, support.center.z), Vec3(0, 1, 0))
            : (hit.position, steadyNormal(around: point, hit, skipping: m.object))
    }

    /// The middle of the top of something, when the foot of what is dragged comes near it on screen.
    ///
    /// A finger is far too thick to put a flame on a candle. Near it is enough, and the thinner the
    /// candle the farther off that may be.
    private func perch(near point: Vec2, _ half: Vec3, _ m: LiveMove) -> (place: Vec3, name: String)? {
        guard m.before.floor != nil, !m.isTwin else { return nil }
        var best: (place: Vec3, name: String, off: Float)?
        for other in m.neighbors where !other.isLocked {
            let box = other.box, top = Vec3(box.center.x, box.max.y, box.center.z)
            guard let at = camera.project(top, viewport) else { continue }
            let wide = max(box.size.x, box.size.z), onScreen = wide / 2 / camera.worldPerPoint(at: top, viewport)
            let off = (at - point).length
            guard off < clamp(38 - 0.35 * onScreen, 11, 30), off < best?.off ?? .infinity else { continue }
            // Only what can be seen, and not what is behind something.
            let way = top - camera.position, far = way.length
            if let hit = sceneHit(Ray(origin: camera.position, direction: way / far), skipping: m.object), hit.distance < far - wide * 0.8 { continue }
            // A ring or a bowl has nothing in the middle of its top.
            let drop = sceneHit(Ray(origin: top + Vec3(0, box.size.y * 0.01 + 1e-3, 0), direction: Vec3(0, -1, 0)), skipping: m.object)
            let height = drop.map(\.position.y) ?? -.infinity
            if height > box.max.y - box.size.y * 0.2 {
                best = (Vec3(top.x, height, top.z), other.name, off)
            } else if min(half.x, half.z) * 2 > wide * 0.6 {
                best = (top, other.name, off)
            }
        }
        return best.map { ($0.place, $0.name) }
    }

    /// The nearest thing that could hold a shape up: another shape, or the floor.
    func supportHit(_ ray: Ray, skipping id: ObjectID) -> SceneHit? {
        let object = sceneHit(ray, skipping: id)
        guard let floor = floorHit(ray), floor.distance < object?.distance ?? .infinity else { return object }
        return floor
    }

    /// Where a line of sight meets the floor, if there is one.
    func floorHit(_ ray: Ray) -> SceneHit? {
        guard let floor = document.scene.floor, ray.direction.y < -1e-4, ray.origin.y > floor else { return nil }
        let distance = (floor - ray.origin.y) / ray.direction.y
        // Near the horizon the floor runs off to nowhere useful.
        guard distance < camera.distance * (camera.lens + 2) else { return nil }
        let place = ray.at(distance), up = Vec3(0, 1, 0)
        return SceneHit(
            object: Self.floorID, isTwin: false, local: .init(position: place, normal: up, distance: distance),
            position: place, normal: up, distance: distance)
    }

    /// The height of whatever is straight below a place: a slab, a table top or the floor.
    private func ground(under id: ObjectID, _ middle: Vec3) -> Float {
        let floor = document.scene.floor ?? -.infinity
        let below = sceneHit(Ray(origin: middle, direction: Vec3(0, -1, 0)), skipping: id)
        return max(floor, below?.position.y ?? floor)
    }

    /// How far to step aside so a shape on the floor stands against what is next to it, such as
    /// a wall, and not through it.
    private func roomBeside(_ id: ObjectID, _ t: Transform, middle: Vec3) -> Vec3 {
        var step = Vec3.zero
        for way in [Vec3(1, 0, 0), Vec3(-1, 0, 0), Vec3(0, 0, 1), Vec3(0, 0, -1)] {
            let half = reach(id, t, along: way)
            guard let hit = sceneHit(Ray(origin: middle, direction: way), skipping: id),
                hit.distance < half, hit.normal.dot(way) < -0.7
            else { continue }
            step += way * (hit.distance - half)
        }
        return step
    }

    /// How far of a move along an arrow there is before a wall or something else kept still.
    private func stoppedByWalls(_ offset: Vec3, _ m: LiveMove) -> Vec3 {
        guard sticks, m.before.floor != nil, !m.isTwin, offset.y == 0, offset.lengthSquared > 0,
            let bounds = document.meshes[m.object]?.bounds
        else { return offset }
        let way = offset.normalized(), middle = m.copy == 0 ? m.before.worldMatrix(of: m.object).transformPoint(bounds.center) : m.start.matrix.transformPoint(bounds.center)
        guard let hit = sceneHit(Ray(origin: middle, direction: way), skipping: m.object, onlyLocked: true),
            hit.normal.dot(way) < -0.7
        else { return offset }
        let room = hit.distance - reach(m.object, m.start, along: way)
        // What goes through it already isn't held back by it.
        return room < -0.02 ? offset : way * min(offset.length, max(0, room))
    }

    /// Stands for the floor where an object is expected. Never in a scene.
    private static let floorID = ObjectID()

    /// How far a shape reaches from its middle in one direction, as it is turned and sized.
    func reach(_ id: ObjectID, _ t: Transform, along way: Vec3) -> Float {
        guard let mesh = document.meshes[id] else { return 0 }
        let local = t.rotation.inverse.rotate(way) * t.scale
        if let known = reaches.first(where: { $0.mesh === mesh && $0.revision == mesh.revision && $0.local == local }) {
            return known.reach
        }
        let reach = Self.reach(mesh, t, along: way)
        reaches.insert((mesh, mesh.revision, local, reach), at: 0)
        // What was only shown for a moment isn't kept in memory by this.
        reaches.removeAll { known in !document.meshes.values.contains { $0 === known.mesh } }
        if reaches.count > 16 { reaches.removeLast() }
        return reach
    }

    private static func reach(_ mesh: SculptMesh, _ t: Transform, along way: Vec3) -> Float {
        // Turning the direction once is cheaper than turning every point.
        let local = t.rotation.inverse.rotate(way) * t.scale
        let middle = mesh.bounds.center
        return mesh.positions.reduce(0) { max($0, ($1 - middle).dot(local)) }
    }

    /// The height of a shape's lowest point.
    func bottom(_ id: ObjectID, _ t: Transform) -> Float {
        guard let mesh = document.meshes[id] else { return t.position.y }
        return t.matrix.transformPoint(mesh.bounds.center).y - reach(id, t, along: Vec3(0, -1, 0))
    }

    /// The general direction of a surface, so a shape doesn't wobble over small bumps.
    private func steadyNormal(around point: Vec2, _ hit: SceneHit, skipping id: ObjectID) -> Vec3 {
        var sum = hit.normal * 2
        guard hit.object != Self.floorID else { return hit.normal }
        for step in [Vec2(14, 0), Vec2(-14, 0), Vec2(0, 14), Vec2(0, -14)] {
            guard let other = sceneHit(camera.ray(through: point + step, viewport), skipping: id),
                other.object == hit.object, other.normal.dot(hit.normal) > 0.3
            else { continue }
            sum += other.normal
        }
        return sum.normalized(or: hit.normal)
    }

    // MARK: Adding and taking away

    /// Adds a shape standing on top of what is there, ready to be dragged into place.
    public func add(_ shape: StartingShape, mesh: SculptMesh) {
        finishTouch()
        joining = nil
        let box = sceneBounds
        var object = SceneObject(name: document.scene.freeName(shape.rawValue.capitalized), content: .mesh)
        if let floor = document.scene.floor {
            object.mirrors = false
            object.transform.position = freeSpot(for: mesh.bounds, on: floor)
        } else if !box.isEmpty {
            let size = max(box.radius * 0.22, 0.02)
            object.transform.scale = Vec3(repeating: size)
            let half = mesh.bounds.size * size * 0.5
            let above = Ray(
                origin: Vec3(0, box.max.y + 1, box.center.z), direction: Vec3(0, -1, 0))
            let top = sceneHit(above)?.position.y ?? box.max.y
            object.transform.position = Vec3(0, top + standoff(half), box.center.z)
        }
        var scene = document.scene
        scene.objects.append(object)
        document.perform(.group([.mesh(object.id, mesh), .scene(scene)]))
        mode = .shapes
        tool = .move
        activeID = object.id
        isOnTwin = false
        isPicked = true
        // Work goes on from one view. Only move it if the new shape or its handles don't fit.
        if !isInView(object.id) { frameAll(animated: true) }
    }

    /// Whether a shape is on screen with room around it for its handles.
    private func isInView(_ id: ObjectID) -> Bool {
        let box = bounds { $0 == id }
        guard !box.isEmpty, let middle = camera.project(box.center, viewport) else { return false }
        let half = box.size.y / 2 / camera.worldPerPoint(at: box.center, viewport)
        return middle.x > 50 && middle.x < viewport.size.x - 50
            && middle.y - half > viewport.topInset + Self.handleRoom
            && middle.y < viewport.size.y - viewport.bottomInset
    }

    /// Whether a shape is partly off the screen or behind the controls, though it would fit.
    private func isCovered(_ id: ObjectID) -> Bool {
        let box = bounds { $0 == id }
        guard !box.isEmpty, let middle = camera.project(box.center, viewport) else { return true }
        let half = box.radius * 0.7 / camera.worldPerPoint(at: box.center, viewport)
        let low = viewport.size.y - viewport.bottomInset
        guard half * 2 < low - viewport.topInset else { return false }
        return middle.y + half > low || middle.x - half < 0 || middle.x + half > viewport.size.x
    }

    /// Space above a shape for the handle that lifts it, in points.
    static let handleRoom: Float = 48

    /// Where a new shape can stand on the floor: in the middle of the view, or beside what is
    /// already there.
    private func freeSpot(for shape: Bounds, on floor: Float) -> Vec3 {
        let ray = camera.ray(through: viewport.center, viewport)
        var middle = Vec3.zero
        if ray.direction.y < -0.05, ray.origin.y > floor {
            let far = (floor - ray.origin.y) / ray.direction.y
            // In front of a wall, not behind it.
            let p = ray.at(min(far, sceneHit(ray)?.distance ?? far))
            if p.length < 60 { middle = p }
        }
        let half = shape.size * 0.5
        let taken = document.scene.objects.filter(\.isVisible).map { object in bounds { $0 == object.id } }
        func isFree(_ p: Vec3) -> Bool {
            !taken.contains { b in
                // Something thin and flat underneath, such as a rug or a floor, is no obstacle.
                b.max.y - floor > 0.25 && abs(p.x - b.center.x) < half.x + b.size.x / 2
                    && abs(p.z - b.center.z) < half.z + b.size.z / 2
            }
        }
        func isSeen(_ p: Vec3) -> Bool {
            let way = Vec3(p.x, floor + half.y, p.z) - camera.position
            guard let hit = sceneHit(Ray(origin: camera.position, direction: way.normalized())) else { return true }
            return hit.distance > way.length
        }
        // A shape made off to one side still lands with its middle on the spot.
        func stood(_ p: Vec3, on height: Float) -> Vec3 {
            Vec3(p.x - shape.center.x, height + half.y - shape.center.y, p.z - shape.center.z)
        }
        // Looking at a wall, the nearest place is in front of it, and not off to one side.
        let near = atan2(camera.back.z, camera.back.x)
        for ring in 0..<12 {
            for turn in 0..<(ring == 0 ? 1 : ring * 6) {
                // This way and that by turns, starting nearest to the viewer.
                let side = Float(turn % 2 == 0 ? turn / 2 : -(turn + 1) / 2)
                let a = near + side / Float(max(ring * 6, 1)) * 2 * .pi, r = Float(ring) * 0.8
                let p = Vec3(middle.x + cos(a) * r, 0, middle.z + sin(a) * r)
                guard isFree(p), isSeen(p) else { continue }
                // On top of a rug or a floor slab, if there is one.
                let down = sceneHit(Ray(origin: Vec3(p.x, floor + 0.3, p.z), direction: Vec3(0, -1, 0)))
                return stood(p, on: down?.position.y ?? floor)
            }
        }
        return stood(middle, on: floor)
    }

    /// The corner of a room: a floor with two walls. They are three shapes like any others, but
    /// kept still, so that furniture can be dragged around without the walls coming along.
    public func addRoom(floor slab: SculptMesh, back: SculptMesh, side: SculptMesh) {
        finishTouch()
        joining = nil
        let ground = document.scene.floor ?? sceneBounds.min.y
        // Half the width, half the height, and half of how thick the walls are.
        let w: Float = 3.5, h: Float = 1.5, d: Float = 0.1
        // The top of the floor slab is a hair above the floor, so what stood there already still does.
        let top = ground + 0.01, upright = top + h
        let parts: [(String, SculptMesh, Transform)] = [
            ("Floor", slab, Transform(position: Vec3(0, top - d / 2, 0), scale: Vec3(w, 0.5, w))),
            ("Back wall", back, Transform(position: Vec3(0, upright, d - w), scale: Vec3(w, h, 1))),
            ("Side wall", side, Transform(
                position: Vec3(d - w, upright, d), rotation: Quat(angle: .pi / 2, axis: Vec3(0, 1, 0)),
                scale: Vec3(w - d, h, 1))),
        ]
        var scene = document.scene, changes: [ArtDocument.Change] = []
        for (name, mesh, transform) in parts {
            var object = SceneObject(name: scene.freeName(name), transform: transform, mirrors: false, content: .mesh)
            object.isLocked = true
            scene.objects.append(object)
            changes.append(.mesh(object.id, mesh))
        }
        document.perform(.group(changes + [.scene(scene)]))
        mode = .shapes
        tool = .move
        activeID = scene.objects.last!.id
        isOnTwin = false
        isPicked = false
        frameAll(animated: true)
    }

    /// Adds a whole piece made elsewhere as one object, at the size it was made.
    public func place(_ mesh: SculptMesh, name: String, from piece: UUID, changed: Date) {
        finishTouch()
        joining = nil
        var object = SceneObject(
            name: document.scene.freeName(name), mirrors: document.scene.floor == nil, content: .mesh)
        object.source = piece
        object.sourceChanged = changed
        if let floor = document.scene.floor {
            object.transform.position = freeSpot(for: mesh.bounds, on: floor)
        } else if !sceneBounds.isEmpty {
            object.transform.position.y = sceneBounds.max.y - mesh.bounds.min.y
        }
        var scene = document.scene
        scene.objects.append(object)
        document.perform(.group([.mesh(object.id, mesh), .scene(scene)]))
        mode = .shapes
        tool = .move
        activeID = object.id
        isOnTwin = false
        isPicked = true
        if !isInView(object.id) { frameAll(animated: true) }
    }

    /// The piece the active object was copied from.
    public var activeSource: UUID? { activeObject?.source }

    /// Swaps in the newest version of every object copied from a piece. Each stays where it
    /// stands, turned and sized as it was.
    public func update(from piece: UUID, changed: Date, with mesh: () -> SculptMesh) {
        changingAtRest { updateAtRest(from: piece, changed: changed, with: mesh) }
    }

    private func updateAtRest(from piece: UUID, changed: Date, with mesh: () -> SculptMesh) {
        var scene = document.scene, changes: [ArtDocument.Change] = []
        for object in scene.objects where object.source == piece {
            let new = mesh()
            var t = object.transform
            if let stretch = object.stretch {
                // The new points aren't stretched, so the object is again, bones and all.
                scene.movePoints(of: object.id, by: .one / stretch)
                t = scene[object.id]!.transform
            }
            // In a place, its feet stay where they were.
            if scene.floor != nil {
                let low = t.matrix.transformPoint(new.bounds.center).y
                    - Self.reach(new, t, along: Vec3(0, -1, 0))
                t.position.y += bottom(object.id, t) - low
            }
            scene[object.id]?.transform = t
            scene[object.id]?.sourceChanged = changed
            scene[object.id]?.stretch = nil
            (scene[object.id]!.arch, scene[object.id]!.meets, scene[object.id]!.filling) = (nil, nil, nil)
            scene[object.id]!.parts = nil
            scene[object.id]?.content = .mesh
            changes.append(.mesh(object.id, new))
        }
        guard !changes.isEmpty else { return }
        document.perform(.group(changes + [.scene(scene)]))
    }

    public var canCopy: Bool { mode == .shapes && isPicked && mesh != nil }

    /// Adds a second one of the active shape, a step to the side. `mesh` is a copy of its
    /// mesh, which can take a while to make.
    public func addCopy(of id: ObjectID, mesh: SculptMesh) {
        finishTouch()
        // Animate may have been opened while it was being made.
        if document.isAnimating { return changingAtRest { addCopy(of: id, mesh: mesh) } }
        guard let original = document.scene[id] else { return }
        var object = SceneObject(
            name: document.scene.freeName(original.name), parent: original.parent,
            transform: original.transform, mirrors: original.mirrors, content: original.content)
        object.source = original.source
        object.sourceChanged = original.sourceChanged
        object.stretch = original.stretch
        object.skeleton = original.skeleton
        object.arch = original.arch
        object.repeats = original.repeats
        object.parts = original.parts
        let size = mesh.bounds.transformed(by: original.transform.matrix).size
        object.transform.position += document.scene.floor != nil
            ? Vec3(size.x * 1.1, 0, 0) : original.mirrors && !document.scene.isPair(id)
            ? Vec3(0, size.y * 0.6, 0) : Vec3(0, 0, size.z * 0.6)
        var scene = document.scene
        scene.objects.append(object)
        if let track = scene.motion[id] { scene.motion[object.id] = .init(object: object.id, keys: track.keys, pace: track.pace) }
        document.perform(.group([.mesh(object.id, mesh), .scene(scene)]))
        activeID = object.id
        isPicked = true
        isOnTwin = false
    }

    /// Takes the active shape away, twin and all.
    public func deleteActive() {
        finishTouch()
        guard document.scene[activeID] != nil else { return }
        var scene = document.scene
        scene[activeID] = nil
        for i in scene.objects.indices where scene.objects[i].parent == activeID { scene.objects[i].parent = nil }
        // Walls that reached up to it are level again, for the next ceiling.
        let walls = document.lower(scene.objects.filter { $0.meets == activeID }.map(\.id), in: &scene)
        document.perform(.group([.mesh(activeID, nil)] + walls.map { .mesh($0.key, $0.value) } + [.scene(scene)]))
        isPicked = false
        isOnTwin = false
        if let other = scene.objects.last(where: { document.meshes[$0.id] != nil && $0.light == nil }) { activeID = other.id }
    }

    // MARK: Joining

    public var canJoin: Bool {
        guard mode == .shapes, isPicked, mesh != nil, activeObject?.light == nil else { return false }
        return document.scene.objects.filter { $0.isVisible && $0.light == nil && document.meshes[$0.id] != nil }.count > 1
    }

    /// Starts choosing what to join the active shape with. To begin with that is every shape it
    /// touches, and what those touch, which is nearly always the whole character. In a place
    /// things touch just by standing there, so only its own neighbors are chosen.
    ///
    /// - Parameter isTogether: to keep them as they are. Then all of a stack is meant, in a place too.
    public func beginJoining(isTogether: Bool = false) {
        finishTouch()
        guard canJoin else { return }
        let isPlace = document.scene.floor != nil
        var left = document.scene.objects.filter { $0.id != activeID && $0.light == nil && !(isPlace && $0.isLocked) }.map(\.id)
        var chosen: Set<ObjectID> = [], edge = [activeID]
        while let next = edge.popLast() {
            let found = left.filter { touches($0, next) }
            left.removeAll(where: found.contains)
            chosen.formUnion(found)
            if !isPlace || isTogether { edge += found }
        }
        joining = chosen
    }

    public func cancelJoining() { joining = nil }

    /// Whether one object is partly inside another, or right up against it.
    private func touches(_ a: ObjectID, _ b: ObjectID) -> Bool {
        guard let first = document.meshes[a], let second = document.meshes[b],
            document.scene[a]?.isVisible == true
        else { return false }
        // Long rows make for many pairs, and most of them are far apart.
        func box(_ mesh: SculptMesh, _ m: Mat4) -> Bounds {
            let b = mesh.bounds.transformed(by: m), hair = Vec3(repeating: b.radius * 0.02)
            return Bounds(min: b.min - hair, max: b.max + hair)
        }
        /// Whether any point of one mesh, pushed out by a hair, is inside the other.
        func reaches(_ mesh: SculptMesh, into other: SculptMesh, by matrix: Mat4) -> Bool {
            let box = other.bounds, hair = box.radius * 0.01
            for v in stride(from: 0, to: mesh.pointCount, by: max(1, mesh.pointCount / 4000)) {
                let p = matrix.transformPoint(mesh.positions[v])
                guard box.distanceSquared(to: p) <= hair * hair else { continue }
                let out = matrix.transformVector(mesh.normals[v]).normalized(or: .zero)
                if other.contains(p) || other.contains(p + out * hair) { return true }
            }
            return false
        }
        let others = document.scene.places(of: b).map { ($0, box(second, $0)) }
        for m in document.scene.places(of: a) {
            let here = box(first, m)
            for (n, there) in others where here.intersects(there) {
                if reaches(first, into: second, by: n.affineInverse * m)
                    || reaches(second, into: first, by: m.affineInverse * n)
                { return true }
            }
        }
        return false
    }

    /// Everything joining needs, safe to hand to another thread.
    public struct JoinPlan: Sendable {
        public var objects: [ObjectID]
        var parts: [(SculptMesh.Snapshot, [Mat4])]
        var revision: Int

        /// The slow part. Nil when a part is too thin to keep at the size of the whole.
        public func build() -> SculptMesh? {
            let sources = parts.flatMap { snapshot, places -> [Fuse.Source] in
                let mesh = snapshot.makeMesh()
                return places.map { Fuse.Source(mesh: mesh, matrix: $0) }
            }
            guard let size = Fuse.cellSize(for: sources, triangleLimit: 600_000) else { return nil }
            return Fuse.fuse(sources, cell: size).map { Fuse.restoringDetail($0, of: sources, cell: size, triangleLimit: 1_000_000) }
        }
    }

    public func planJoin() -> JoinPlan? {
        finishTouch()
        guard let joining, !joining.isEmpty else { return nil }
        let objects = [activeID] + document.scene.objects.map(\.id).filter(joining.contains)
        return JoinPlan(
            objects: objects,
            parts: objects.compactMap { id in
                document.meshes[id].map { ($0.snapshot(), document.scene.places(of: id)) }
            },
            revision: document.revision)
    }

    func isAlikeOnBothSides(_ id: ObjectID) -> Bool {
        guard let object = document.scene[id] else { return false }
        if case .drawing(let drawing) = object.content { return drawing.lines.allSatisfy(\.isMirrored) }
        return object.mirrors
    }

    /// Puts the joined shape in place of the ones it was made from, unless the art changed
    /// meanwhile.
    public func finishJoin(_ plan: JoinPlan, with mesh: SculptMesh) -> Bool {
        finishTouch()
        joining = nil
        guard plan.revision == document.revision, let first = document.scene[plan.objects[0]] else { return false }
        // The new shape is already where it belongs, so its origin is the middle of the world
        // and it stays its own twin.
        var object = SceneObject(
            name: first.name,
            mirrors: document.scene.floor == nil && plan.objects.allSatisfy(isAlikeOnBothSides), content: .mesh)
        var scene = document.scene
        let carried = carriedOver(plan.objects, orFrom: first.id)
        object.skeleton = carried?.skeleton
        scene.motion.tracks.removeAll { plan.objects.contains($0.object) }
        if var track = carried?.track {
            track.object = object.id
            scene.motion[object.id] = track
        }
        let gone = Set(plan.objects)
        let place = scene.objects.firstIndex { gone.contains($0.id) } ?? scene.objects.count
        scene.objects.removeAll { gone.contains($0.id) }
        scene.objects.insert(object, at: min(place, scene.objects.count))
        for i in scene.objects.indices where scene.objects[i].parent.map(gone.contains) == true {
            scene.objects[i].parent = nil
        }
        document.perform(.group(
            plan.objects.map { .mesh($0, nil) } + [.mesh(object.id, mesh), .scene(scene)]))
        activeID = object.id
        isPicked = mode == .shapes
        isOnTwin = false
        return true
    }
}

extension SculptMesh {
    /// Whether a place is inside, counting the surfaces between it and far away.
    func contains(_ p: Vec3) -> Bool {
        // An odd direction, so the line rarely runs along an edge.
        let way = Vec3(0.5377, 0.7231, 0.4339).normalized()
        var turns = 0
        let ray = Ray(origin: p, direction: way)
        for chunk in chunks where !chunk.triangles.isEmpty && ray.entry(into: chunk.bounds) != nil {
            for t in chunk.triangles {
                let a = positions[Int(triangleIndices[t * 3])]
                let e1 = positions[Int(triangleIndices[t * 3 + 1])] - a
                let e2 = positions[Int(triangleIndices[t * 3 + 2])] - a
                let h = way.cross(e2), det = e1.dot(h)
                guard abs(det) > 1e-20 else { continue }
                let s = p - a, u = s.dot(h) / det
                guard u >= 0, u <= 1 else { continue }
                let q = s.cross(e1), v = way.dot(q) / det
                guard v >= 0, u + v <= 1, e2.dot(q) / det > 0 else { continue }
                turns += det > 0 ? -1 : 1
            }
        }
        return turns > 0
    }
}
