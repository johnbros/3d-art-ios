#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// One shape shown many times, in a row or around a circle.
///
/// There is only one of it, so whatever is done to any of them happens to all: a column that is
/// carved once is carved all along the hall.
public struct Repeats: Equatable, Codable, Sendable {
    public enum Way: Equatable, Codable, Sendable {
        /// Each stands this much farther on than the one before it.
        case row(step: Vec3)
        /// All the way around an upright line. This is the way to that line from the shape itself.
        case ring(toCenter: Vec3)
    }

    public static let limit = 60

    public var count: Int
    public var way: Way
    /// Each a little different in size, turn and place, the way things are that nobody measured.
    public var isUneven = false
    /// Which way they differ. Another number is another throw of the dice.
    public var dice: UInt32 = 1
    /// What the shape stands on, in its own points, so that a smaller one doesn't float.
    var foot: Vec3

    init(count: Int, way: Way, foot: Vec3) {
        self.count = clamp(count, 1, Self.limit); self.way = way; self.foot = foot
    }

    public var isRing: Bool { if case .ring = way { true } else { false } }

    /// How far the first one is from the one after it.
    public var spacing: Float {
        switch way {
        case .row(let step): step.length
        case .ring(let c): 2 * Vec2(c.x, c.z).length * sin(.pi / Float(max(count, 2)))
        }
    }

    /// The turn that takes the first one to another.
    func turn(_ copy: Int) -> Quat {
        guard case .ring = way, copy != 0 else { return .identity }
        return Quat(angle: 2 * .pi * Float(copy) / Float(count), axis: Vec3(0, 1, 0))
    }

    /// Numbers from 0 to 1 that are always the same for the same one.
    private func chance(_ copy: Int, _ k: UInt32) -> Float {
        var h = UInt32(copy) &* 0x9E37_79B1 ^ dice &* 0x85EB_CA77 ^ k &* 0xC2B2_AE3D
        h = (h ^ h >> 15) &* 0x2C1B_3C6D
        h = (h ^ h >> 12) &* 0x297A_2D39
        return Float((h ^ h >> 15) & 0xFFFF) / 65535
    }

    /// Where one of them stands, given the first.
    func transform(_ copy: Int, of t: Transform) -> Transform {
        var out = t
        let q = turn(copy)
        switch way {
        case .row(let step): out.position += step * Float(copy)
        case .ring(let way):
            let center = t.position + way
            out.position = center + q.rotate(t.position - center)
            out.rotation = (q * t.rotation).normalized
        }
        guard isUneven, copy != 0 else { return out }
        // Size and turn change about its foot, and it steps aside by a part of the gap.
        let still = out.matrix.transformPoint(foot), size = 0.78 + 0.44 * chance(copy, 1)
        let lean = Quat(angle: (chance(copy, 2) - 0.5) * 1.5, axis: Vec3(0, 1, 0))
        let aside = Vec3(chance(copy, 3) - 0.5, 0, chance(copy, 4) - 0.5) * (spacing * 0.28)
        out.rotation = (lean * out.rotation).normalized
        out.scale *= size
        out.position = still + aside - out.rotation.rotate(foot * out.scale)
        return out
    }
}

extension Scene {
    /// One of the places an object shows up in.
    public struct Placing: Equatable, Sendable {
        public var matrix: Mat4
        /// On the other side of the mirror.
        public var isTwin: Bool
        /// Which of a row or a ring, counted from the one that is really there.
        public var copy: Int
    }

    /// Everywhere an object shows up: itself, its row or ring, and the twins of all of those.
    public func placings(of id: ObjectID, at time: Double? = nil) -> [Placing] {
        guard let object = self[id] else { return [Placing(matrix: .identity, isTwin: false, copy: 0)] }
        var all = [Placing(matrix: worldMatrix(of: id, at: time), isTwin: false, copy: 0)]
        if let repeats = object.repeats, repeats.count > 1 {
            let around = object.parent.map { worldMatrix(of: $0, at: time) } ?? .identity
            let t = time.map { motion.transform(of: id, at: $0, rest: object.transform) } ?? object.transform
            for copy in 1..<repeats.count {
                all.append(Placing(matrix: around * repeats.transform(copy, of: t).matrix, isTwin: false, copy: copy))
            }
        }
        if isPair(id) { all += all.map { Placing(matrix: .mirrorX * $0.matrix, isTwin: true, copy: $0.copy) } }
        return all
    }

    /// Where an object shows up, without saying which is which.
    public func places(of id: ObjectID) -> [Mat4] {
        // Nearly everything shows up once, and this is asked all the time.
        guard self[id]?.repeats != nil else {
            let matrix = worldMatrix(of: id)
            return isPair(id) ? [matrix, .mirrorX * matrix] : [matrix]
        }
        return placings(of: id).map(\.matrix)
    }
}

extension SculptSession {
    public var repeats: Repeats? { activeObject?.repeats }

    /// Whether the picked shape can be put in a row or a ring.
    public var canRepeat: Bool { canCopy && activeObject?.light == nil && !isKeptStill }

    /// The transform of the one that was touched, as if it stood there by itself.
    func transformInHand(_ object: SceneObject) -> Transform {
        object.repeats.map { $0.transform(activeCopy, of: object.transform) } ?? object.transform
    }

    /// The box around all of a row or a ring.
    func extentOfAll(_ id: ObjectID) -> Bounds {
        guard let object = document.scene[id] else { return .empty }
        guard let repeats = object.repeats else { return extent(id, object.transform) }
        var box = Bounds.empty
        for copy in 0..<repeats.count { box.add(extent(id, repeats.transform(copy, of: object.transform))) }
        return box
    }

    /// Puts the picked shape in a row, beside itself as seen from here.
    public func repeatInRow() {
        guard let (object, box) = startRepeating() else { return }
        // The way that looks most sideways, and to the right.
        let right = camera.right
        let axis = abs(right.x) >= abs(right.z) ? Vec3(right.x < 0 ? -1 : 1, 0, 0) : Vec3(0, 0, right.z < 0 ? -1 : 1)
        let size = abs(box.size.dot(axis))
        put(Repeats(count: 3, way: .row(step: axis * (size * 1.5)), foot: foot), on: object)
    }

    /// Puts the picked shape in a ring: around the middle of what it stands on, and otherwise
    /// around where it stood.
    public func repeatInRing() {
        guard let (started, box) = startRepeating() else { return }
        var object = started
        let wide = max(box.size.x, box.size.z)
        let below = Ray(origin: box.center, direction: Vec3(0, -1, 0))
        var center = box.center, radius = wide * 1.6
        if let under = sceneHit(below, skipping: activeID), document.scene[under.object]?.isLocked != true {
            let support = bounds { $0 == under.object }
            if support.max.y < box.center.y, max(support.size.x, support.size.z) > wide * 1.2 {
                center = support.center
                radius = max(min(support.size.x, support.size.z) / 2 - wide * 0.55, wide * 0.6)
            }
        }
        var out = Vec3(box.center.x - center.x, 0, box.center.z - center.z)
        if out.length < wide * 0.5 {
            // It was in the middle, so it steps out, toward the viewer's right.
            let way = abs(camera.right.x) >= abs(camera.right.z) ? Vec3(camera.right.x < 0 ? -1 : 1, 0, 0) : Vec3(0, 0, camera.right.z < 0 ? -1 : 1)
            object.transform.position += way * radius - out
            out = way * radius
        }
        // Measured from the shape's own point, which needn't be in its middle.
        let middle = Vec3(center.x, 0, center.z), from = Vec3(object.transform.position.x, 0, object.transform.position.z)
        put(Repeats(count: 6, way: .ring(toCenter: middle - from), foot: foot), on: object)
    }

    private var foot: Vec3 {
        guard let b = mesh?.bounds else { return .zero }
        return Vec3(b.center.x, b.min.y, b.center.z)
    }

    private func startRepeating() -> (SceneObject, Bounds)? {
        finishTouch()
        guard canRepeat, var object = activeObject else { return nil }
        // One in the middle that is alike on both sides would have a twin of every other one.
        if object.mirrors, !document.scene.isPair(activeID) { object.mirrors = false }
        object.repeats = nil
        return (object, extent(activeID, object.transform))
    }

    private func put(_ repeats: Repeats, on object: SceneObject) {
        var scene = document.scene
        scene[object.id] = object
        scene[object.id]!.repeats = repeats
        document.perform(.scene(scene))
        activeCopy = 0
        isOnTwin = false
        tool = .move
        if !fits(object.id) { frameAll(animated: true) }
    }

    /// Whether all of a row can be seen.
    private func fits(_ id: ObjectID) -> Bool {
        document.scene.places(of: id).allSatisfy { m in
            guard let b = document.meshes[id]?.bounds, let p = camera.project(m.transformPoint(b.center), viewport) else { return false }
            return p.x > 24 && p.x < viewport.size.x - 24 && p.y > viewport.topInset && p.y < viewport.size.y - viewport.bottomInset
        }
    }

    /// Changes a row or a ring, as one step to undo.
    private func change(_ body: (inout Repeats) -> Void) {
        finishTouch()
        guard var repeats = activeObject?.repeats else { return }
        let before = repeats
        body(&repeats)
        guard repeats != before else { return }
        var scene = document.scene
        scene[activeID]!.repeats = repeats
        document.perform(.scene(scene))
        if activeCopy >= repeats.count { activeCopy = 0 }
        if repeats.count > before.count, !fits(activeID) { frameAll(animated: true) }
    }

    /// More of them, or fewer. A row grows at its end, and a ring closes up.
    public func setRepeatCount(_ count: Int) { change { $0.count = clamp(count, 2, Repeats.limit) } }

    /// Makes them differ a little, or all alike again.
    public func setUneven(_ isOn: Bool) { change { $0.isUneven = isOn; $0.foot = foot } }

    /// Makes them differ in another way.
    public func throwDice() { change { $0.isUneven = true; $0.dice = $0.dice &* 1_103_515_245 &+ 12345; $0.foot = foot } }

    /// Makes every one of them a shape of its own, so that one alone can be changed.
    public func splitUp() {
        finishTouch()
        guard let object = activeObject, let repeats = object.repeats, let mesh else { return }
        var scene = document.scene, changes: [ArtDocument.Change] = []
        scene[activeID]!.repeats = nil
        for copy in 1..<max(2, repeats.count) where copy < repeats.count {
            var new = SceneObject(
                name: scene.freeName(object.name), parent: object.parent, transform: repeats.transform(copy, of: object.transform),
                mirrors: object.mirrors, content: object.content)
            (new.source, new.sourceChanged, new.stretch) = (object.source, object.sourceChanged, object.stretch)
            (new.skeleton, new.arch, new.parts) = (object.skeleton, object.arch, object.parts)
            scene.objects.append(new)
            changes.append(.mesh(new.id, SculptMesh(copying: mesh)))
        }
        document.perform(.group(changes + [.scene(scene)]))
        activeCopy = 0
    }

    // MARK: The handle that spreads them out

    /// The one whose place decides how far apart they are, and where the middle of it is.
    private var farthestCopy: (copy: Int, middle: Vec3)? {
        guard let object = activeObject, let repeats = object.repeats, repeats.count > 1, let b = mesh?.bounds else { return nil }
        // Of a ring, the one across from the one in hand, so that its handles are out of the way.
        let copy = repeats.isRing ? (activeCopy + repeats.count / 2) % repeats.count : repeats.count - 1
        var even = object
        even.repeats!.isUneven = false
        let p = even.repeats!.transform(copy, of: object.transform).matrix.transformPoint(b.center)
        return (copy, isOnTwin && document.scene.isPair(object.id) ? p.mirroredX : p)
    }

    /// Where to take hold to spread a row or a ring, on screen.
    public var spreadKnob: Vec2? {
        guard mode == .shapes, isPicked, tool == .move, joining == nil, !isKeptStill, let end = farthestCopy,
            let p = camera.project(end.middle, viewport), p.x > 8, p.x < viewport.size.x - 8, p.y > viewport.topInset + 8,
            p.y < lowestHandle - 20
        else { return nil }
        return p
    }

    /// Where that way of spreading starts, on screen: at the first of a row, or the middle of a ring.
    public var spreadStart: Vec2? {
        guard let object = activeObject, let repeats = object.repeats, let b = mesh?.bounds else { return nil }
        var p = object.transform.matrix.transformPoint(b.center)
        if case .ring(let way) = repeats.way {
            let c = object.transform.position + way
            p = Vec3(c.x, p.y, c.z)
        }
        return camera.project(isOnTwin && document.scene.isPair(object.id) ? p.mirroredX : p, viewport)
    }

    func beginSpreading(_ finger: Vec2) {
        guard let end = farthestCopy, let knob = camera.project(end.middle, viewport), let object = activeObject else { return }
        spreading = Spreading(
            object: object.id, copy: end.copy, before: document.scene, middle: end.middle, offset: knob - finger,
            isTwin: isOnTwin && document.scene.isPair(object.id))
        document.preview(document.scene)
    }

    func continueSpreading(_ finger: Vec2) {
        guard var s = spreading, var object = s.before[s.object], var repeats = object.repeats, let b = mesh?.bounds else { return }
        // Seen from above, things stay on the ground. Seen from the side, a row can climb.
        let isLevel = abs(camera.back.y) > 0.2
        let plane = isLevel ? Vec3(0, 1, 0) : abs(camera.back.x) > abs(camera.back.z) ? Vec3(1, 0, 0) : Vec3(0, 0, 1)
        guard var place = place(under: finger + s.offset, on: plane, through: s.middle) else { return }
        if (place - s.middle).length > 40 * max(1, camera.distance) { return }
        if s.isTwin { place = place.mirroredX }
        let first = object.transform.matrix.transformPoint(b.center)
        let box = extent(object.id, object.transform)
        switch repeats.way {
        case .row:
            var way = place - first
            if isLevel, abs(camera.back.y) < 0.9, case .row(let old) = repeats.way { way.y = old.y * Float(repeats.count - 1) }
            // Nearly straight is meant to be straight.
            for axis in 0..<3 where abs(way[axis]) < 0.1 * way.length { way[axis] = 0 }
            var step = way / Float(repeats.count - 1)
            // Side by side, with no gap and nothing inside anything else.
            let sizes = (0..<3).filter { abs(step[$0]) > 0.7 * step.length }.map { box.size[$0] / abs(step[$0]) }
            s.isSideBySide = false
            if sticks, let fit = sizes.first, abs(fit - 1) < 0.06 { step = step * fit; s.isSideBySide = true }
            repeats.way = .row(step: step)
        case .ring(let old):
            // Straight away from the middle, which stays where it is.
            let center = object.transform.position + old, from = Vec3(first.x - center.x, 0, first.z - center.z)
            let out = (repeats.turn(s.copy).inverse.rotate(place - Vec3(center.x, place.y, center.z))).dot(from.normalized(or: Vec3(1, 0, 0)))
            let much = max(out, max(box.size.x, box.size.z) * 0.1) - from.length
            let move = from.normalized(or: Vec3(1, 0, 0)) * much
            object.transform.position += move
            repeats.way = .ring(toCenter: old - move)
        }
        object.repeats = repeats
        var scene = s.before
        scene[object.id] = object
        document.preview(scene)
        let click = s.isSideBySide && spreading?.isSideBySide == false
        measure = s.isSideBySide ? .sideBySide : .spread(repeats.spacing)
        if click { snapCount += 1 }
        spreading = s
    }

    func endSpreading() {
        guard let s = spreading else { return }
        spreading = nil
        measure = nil
        document.keepPreview(since: s.before)
        if document.scene != s.before { practiced.insert(.spread) }
    }

    func cancelSpreading() {
        guard let s = spreading else { return }
        spreading = nil
        measure = nil
        document.preview(s.before)
    }
}

/// A finger spreading a row or a ring.
struct Spreading {
    var object: ObjectID
    var copy: Int
    var before: Scene
    /// The middle of the one being dragged, when the finger landed.
    var middle: Vec3
    var offset: Vec2
    var isTwin: Bool
    var isSideBySide = false
}
