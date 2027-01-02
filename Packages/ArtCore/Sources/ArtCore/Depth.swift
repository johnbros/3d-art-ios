#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// How near or far a finger is working. Glass has no depth of its own, so this decides where a
// finger is in the scene, lets the other thumb push that nearer or farther, and looks at it
// from the side so that it can be seen.

/// A flat pane standing in the scene, which a finger slides along when nothing under it says
/// how far away it is.
///
/// It stands straight up, so that down on the screen is down in the scene however the view is
/// tilted. Seen from high above it lies flat instead, and down on the screen comes closer.
public struct Pane: Equatable, Sendable {
    /// A place on it.
    public var through: Vec3
    /// Toward the viewer.
    public var normal: Vec3
    public var across: Vec3
    public var upward: Vec3 { normal.cross(across) }
    public var isLevel: Bool { abs(normal.y) > 0.5 }

    /// Looking down more steeply than this lays it flat, in radians.
    static let steep: Float = 0.8

    public init(through: Vec3, facing camera: OrbitCamera) {
        self.through = through
        across = camera.right
        normal = abs(camera.pitch) > Self.steep
            ? Vec3(0, camera.pitch > 0 ? 1 : -1, 0) : Vec3(sin(camera.yaw), 0, cos(camera.yaw))
    }

    /// Where a line of sight meets it. Nil where it only skims it.
    func meet(_ ray: Ray) -> Vec3? {
        let facing = -ray.direction.dot(normal)
        guard facing > 0.1 else { return nil }
        let distance = (ray.origin - through).dot(normal) / facing
        return distance > 0 ? ray.at(distance) : nil
    }

    /// Farther from the viewer, or nearer when negative.
    mutating func push(_ distance: Float) { through -= normal * distance }
}

/// Something a finger has taken hold of and carries along a pane.
struct Hold {
    /// Where it was taken, and where it is now.
    let start: Vec3
    /// Which way the clay faced there.
    let normal: Vec3
    private(set) var tip: Vec3
    /// How much the way over the clay rises above a straight one, halfway along.
    private(set) var lift: Vec3
    private(set) var pane: Pane
    /// Nil once the finger has lifted and only the depth is being changed.
    var finger: Vec2?
    /// The place on screen `tip` was last worked out for.
    private var met: Vec2
    /// From the finger to what it holds. Turning the view moves one and not the other.
    private var slip = Vec2.zero
    private var view: OrbitCamera
    /// How near or far it is was set on purpose, by the other thumb or by turning the view. It no
    /// longer goes by the surface then.
    private(set) var isSteered = false
    /// The finger is on the grip, after the pull itself.
    private(set) var isNudged = false

    init(
        _ start: Vec3, _ normal: Vec3, at finger: Vec2?, tip: Vec3? = nil, lift: Vec3 = .zero, isSteered: Bool = false,
        _ camera: OrbitCamera
    ) {
        self.isSteered = isSteered
        self.normal = normal
        self.lift = lift
        self.start = start
        self.tip = tip ?? start
        self.finger = finger
        met = finger ?? .zero
        view = camera
        pane = Pane(through: self.tip, facing: camera)
    }

    /// Which way the clay slides sideways, and how far ahead of the brush it has to start moving.
    ///
    /// Skin slid by more than about half the brush folds over what lies ahead. So what is ahead is
    /// pushed along, farther ahead the longer the slide. Pulling straight out doesn't need that.
    func slide(_ radius: Float) -> (way: Vec3, ahead: Float)? {
        let way = tip - start, along = way - normal * way.dot(normal), far = along.length * 1.75
        guard far > radius else { return nil }
        return (along.normalized(), min(far, radius * 3))
    }

    /// Catches up with the finger and the view.
    ///
    /// - Parameter surface: where a line of sight meets the clay as it was before the pull. What is
    ///   held slides over it, or pulling down the front of a ball would press a dent into it.
    mutating func follow(_ camera: OrbitCamera, _ viewport: Viewport, over surface: (Ray) -> Vec3?) {
        if camera != view {
            // What is held stays where it is while the view turns around it.
            if let at = camera.project(tip, viewport) { slip = at - met }
            pane = Pane(through: tip, facing: camera)
            // From another side, what the finger is over has nothing to do with what it holds.
            if camera.yaw != view.yaw || camera.pitch != view.pitch { isSteered = true }
            view = camera
        }
        guard let finger, finger != met else { return }
        let ray = camera.ray(through: finger + slip, viewport)
        let flat = pane.meet(ray), above = isSteered ? nil : surface(ray)
        func away(_ p: Vec3?) -> Float { p.map { ($0 - ray.origin).length } ?? .infinity }
        if let p = away(above) < away(flat) ? above : flat { tip = p }
        met = finger
        guard !isSteered, let from = camera.project(start, viewport) else { return }
        let halfway = camera.ray(through: (from + finger + slip) / 2, viewport), straight = (start + tip) / 2
        let rise = surface(halfway).map { $0 - straight } ?? .zero
        lift = rise.dot(halfway.direction) < 0 ? rise : .zero
    }

    /// Moves it on screen from where it is, with a finger that is somewhere else.
    mutating func nudge(by way: Vec2, _ camera: OrbitCamera, _ viewport: Viewport) {
        if !isNudged || finger == nil {
            guard let at = camera.project(tip, viewport) else { return }
            isNudged = true
            finger = at
            met = at
            slip = .zero
            view = camera
            pane = Pane(through: tip, facing: camera)
        }
        finger! += way
    }

    mutating func push(_ distance: Float, _ viewport: Viewport) {
        // From where it is now, which may be out in front of the pane.
        pane.through = tip
        pane.push(distance)
        isSteered = true
        if let finger, let p = pane.meet(view.ray(through: finger + slip, viewport)) { tip = p } else { tip -= pane.normal * distance }
    }
}

/// A look at what the finger is doing from the viewer's right, where near is on the left and far
/// is on the right.
public struct SideView: Equatable, Sendable {
    public var camera: OrbitCamera
    /// Where the finger took hold, when it is pulling something.
    public var start: Vec3?
    public var tip: Vec3
    public var pane: Pane
    /// Things that would be in the way, such as a wall.
    public var hidden: Set<ObjectID>

    /// Where a place shows in a window this big, or nil when it is behind the view.
    public func place(_ p: Vec3, inWindow diameter: Float) -> Vec2? {
        camera.project(p, Viewport(size: Vec2(diameter, diameter)))
    }
}

/// What the side view needs to keep between frames.
struct SideWatch {
    /// Where it was looked at from when it was set up.
    var camera: OrbitCamera
    var center: Vec3
    /// How much of the scene it shows, from its middle to its edge.
    var radius: Float
    var hidden: Set<ObjectID>
    /// It stays a moment after the finger lifts, to be looked at.
    var until: Double?
}

/// What was drawn last.
struct LastMark {
    enum What: Equatable {
        /// Where it is in the world.
        case line(Drawing.Line)
        case puff(ObjectID)
    }
    var what: What
    var center: Vec3
    /// Nothing else may have happened since.
    var revision: Int
    /// What came nearer together with it.
    var approach: Approach?
    /// It was pushed nearer or farther, so it no longer lies or stands on anything.
    var isLoose = false
}

/// The depth bar is moving what was drawn last, or nothing but where the next line goes.
struct MarkSteering {
    var before: Scene
    var what: LastMark.What?
    /// The line is out of the sketch while it moves.
    var isTakenBack = false
    var approach: Approach?
    var isLoose = false
}

extension Drawing.Line {
    var center: Vec3 {
        var box = Bounds.empty
        for p in points { box.add(p.position) }
        return box.isEmpty ? .zero : box.center
    }
}

extension SculptSession {
    // MARK: Nearer and farther

    /// Whether there is anything to push nearer or farther: what a finger is pulling, or has
    /// just pulled.
    public var canSteer: Bool {
        switch mode {
        case .sculpt: kind == .grab && (isHolding || hasLastPull)
        case .draw: pen != .erase
        default: false
        }
    }

    /// Pushes what is in hand farther away, or nearer when negative, in points of the screen.
    public func steer(by points: Float) {
        guard canSteer else { return }
        if mode == .sculpt { steerPull(by: points) } else { steerMark(by: points) }
    }

    /// The thumb let go of the control.
    public func endSteering() {
        endSteeringPull()
        endSteeringMark()
    }

    // MARK: Lines and puffs

    /// Whether pushing leaves what was drawn last alone, and decides where the next line goes.
    public var steersNext: Bool {
        get { wantsNext || !hasLastMark }
        set {
            endSteeringMark()
            wantsNext = newValue
        }
    }
    public var isLastPuff: Bool { if case .puff = markSteering?.what ?? lastMark?.what { true } else { false } }
    public var hasLastMark: Bool { lastMark?.revision == document.revision || markSteering?.what != nil }

    /// Whether the next line's place was chosen on purpose, and is shown until something is drawn.
    public var showsNext: Bool {
        mode == .draw && pen != .erase && sheet == nil && wantsNext && markSteering?.what == nil && (line?.places.count ?? 0) <= 3
    }
    /// Whether the next line would start out of sight behind something.
    public var isNextHidden: Bool {
        guard showsNext, !linesStick, let next = depthInQuestion?.tip, let hit = paper(under: viewport.center) else { return false }
        return (next - hit.position).dot(camera.back) < 0
    }

    /// The middle of what the depth bar would move, or where the last pull got to.
    public var steeredPlace: Vec3? {
        if mode == .sculpt { return lastPulled }
        guard canSteer, line == nil else { return nil }
        if showsNext { return depthInQuestion?.tip }
        guard hasLastMark else { return nil }
        switch markSteering?.what ?? lastMark?.what {
        case .line(let line): return line.points.count == 2 ? line.center : line.points.isEmpty ? nil : line.points[line.points.count / 2].position
        case .puff(let id): return document.scene[id]?.transform.position
        case nil: return nil
        }
    }

    /// What the line under the finger goes by, once it is more than a dot.
    public var lineFooting: LineFooting? {
        guard let line, line.pen != .erase, line.places.count > 3, sheet == nil else { return nil }
        return line.footing
    }

    private func steerMark(by points: Float) {
        func size(at p: Vec3) -> Float { points * camera.worldPerPoint(at: p, viewport) }
        if let sheet, line != nil || steersNext {
            let isFromBehind = (camera.position - sheet.center).dot(sheet.normal) < 0
            self.sheet!.center -= sheet.normal * (isFromBehind ? -size(at: sheet.center) : size(at: sheet.center))
            return
        }
        if let l = line { return steerLine(by: size(at: l.places.last?.position ?? l.anchor)) }
        if markSteering == nil { beginSteeringMark() }
        markSteering!.isLoose = true
        nudge?.mark = nil
        switch markSteering?.what {
        case .line(var moved):
            let away = Pane(through: .zero, facing: camera).normal * -size(at: moved.center)
            for i in moved.points.indices { moved.points[i].position += away }
            markSteering!.what = .line(moved)
            lineMesh = SculptMesh(Drawing(lines: [moved]).makeMesh())
        case .puff(let id):
            guard let place = document.scene[id]?.transform.position else { return }
            movePuff(id, to: place - Pane(through: .zero, facing: camera).normal * size(at: place))
        case nil:
            guard markSteering != nil else { return }
            let now = depthOfNext
            drawDepth = now - Pane(through: now, facing: camera).normal * size(at: now)
            // What was set on purpose counts more than whatever happens to be under the finger.
            if linesStick { linesStick = false }
            wantsNext = true
        }
    }

    /// Pushes the line under the finger on from where it has come to.
    private func steerLine(by distance: Float) {
        guard let l = line, l.pen != .erase else { return }
        // From where it has come to, which may be out in front of the pane.
        if !l.isSteered, l.pen == .line, let last = l.places.last { line!.pane = Pane(through: last.position, facing: camera) }
        line!.pane.push(distance)
        line!.isSteered = true
        line!.footing = .air
        line!.followsSurface = false
        line!.touches = []
        line!.pushed += distance
        line!.needsMesh = true
        if l.pen == .puff {
            // An outline is flat, so all of it goes along.
            let pane = line!.pane
            line!.places = l.trail.compactMap { at in
                pane.meet(camera.ray(through: at, viewport)).map { .init(position: $0, radius: l.radius) }
            }
            line!.settled = []
            line!.settledCount = 0
        } else if l.isStraight {
            line!.needsStraightening = true
        } else if abs(line!.pushed) > l.radius, let at = l.trail.last, let p = line!.pane.meet(camera.ray(through: at, viewport)) {
            line!.trail.append(at)
            line!.places.append(.init(position: p, radius: l.radius))
            line!.pushed = 0
        }
    }

    func beginSteeringMark() {
        guard !steersNext, let mark = lastMark else {
            markSteering = MarkSteering(before: document.scene)
            return
        }
        markSteering = MarkSteering(before: document.scene, what: mark.what, isLoose: mark.isLoose)
        if case .line = mark.what {
            markSteering!.isTakenBack = true
            markSteering!.approach = mark.approach
            document.undo()
            // Shown as if it were under a finger until it is put back.
            keepActiveObject()
        }
    }

    func endSteeringMark() {
        guard let steering = markSteering else { return }
        markSteering = nil
        switch steering.what {
        case .line(let line):
            lineMesh = nil
            addLine(line, steering.approach)
            lastMark?.isLoose = steering.isLoose
            if linesStick { drawDepth = line.points.last?.position }
        case .puff(let id):
            if document.scene != steering.before { redoLastStep(from: steering.before) }
            if let object = document.scene[id] {
                lastMark = LastMark(what: .puff(id), center: object.transform.position, revision: document.revision, isLoose: steering.isLoose)
            }
        case nil: break
        }
    }

    // MARK: Seen from the side

    private static let sideTime = 1.1

    /// What is being moved right now, if its depth is anyone's guess.
    private var depthInQuestion: (start: Vec3?, tip: Vec3, pane: Pane)? {
        if let hold, hold.finger == nil || hold.isNudged || (hold.tip - hold.start).length > 3 * camera.worldPerPoint(at: hold.start, viewport) {
            return (hold.start, hold.tip, hold.pane)
        }
        if let line, line.pen != .erase, line.places.count > 3, !line.followsSurface, sheet == nil {
            return (nil, line.places.last!.position, line.pane)
        }
        guard markSteering != nil || showsNext else { return nil }
        let what = markSteering?.what
        let spot: Vec3 = switch what {
        case .line(let line): line.center
        case .puff(let id): document.scene[id]?.transform.position ?? depthOfNext
        case nil: depthOfNext
        }
        let pane = Pane(through: spot, facing: camera)
        // Nothing is there yet, so the middle of the screen stands for where it will be.
        let tip = what == nil ? pane.meet(camera.ray(through: viewport.center, viewport)) ?? spot : spot
        return (nil, tip, pane)
    }

    /// The pane to show while something slides along it, with the place on it.
    /// It is wide when nothing but the pane shows where the next line goes.
    public var glass: (pane: Pane, tip: Vec3, isWide: Bool)? { depthInQuestion.map { ($0.pane, $0.tip, showsNext) } }

    /// Call every frame. Returns whether there is still something to wait for.
    func watchFromTheSide(_ time: Double) -> Bool {
        guard let now = depthInQuestion else {
            guard sideView != nil else { return false }
            if let until = sideWatch?.until {
                if time >= until { sideView = nil; sideWatch = nil }
            } else {
                sideWatch?.until = time + Self.sideTime
            }
            return sideView != nil
        }
        // Each time something is taken hold of, the window is set up once and then holds still.
        let isWaiting = markSteering == nil && showsNext
        if sideWatch == nil || sideWatch?.until != nil || isWaiting && sideWatch?.camera != camera {
            sideWatch = setUp(around: now.start ?? now.tip)
        }
        guard var watch = sideWatch else { return false }
        watch.radius = max(watch.radius, (now.tip - watch.center).length * 1.2)
        sideWatch = watch
        var side = OrbitCamera(target: watch.center, yaw: camera.yaw + .pi / 2, pitch: 0)
        side.distance = clamp(
            watch.radius / tan(OrbitCamera.fieldOfView / 2), OrbitCamera.distanceRange.lowerBound,
            OrbitCamera.distanceRange.upperBound)
        let before = sideView
        sideView = SideView(camera: side, start: now.start, tip: now.tip, pane: now.pane, hidden: watch.hidden)
        // While it only waits for a line, nothing moves.
        return !isWaiting || sideView != before
    }

    private func setUp(around spot: Vec3) -> SideWatch {
        let box = sceneBounds
        // All of it, or as much as shows on the screen after moving closer.
        let shown = camera.worldPerPoint(at: spot, viewport) * viewport.size.x * 0.5
        let back = Pane(through: spot, facing: OrbitCamera(yaw: camera.yaw, pitch: 0)).normal
        let whole = max(box.size.y, abs(box.size.x * back.x) + abs(box.size.z * back.z)) * 0.5 * 1.25
        let isWhole = !box.isEmpty && whole < shown * 1.5
        let radius = isWhole ? whole : shown
        let toSide = OrbitCamera(yaw: camera.yaw + .pi / 2, pitch: 0).back
        let blocking = document.scene.objects.filter { object in
            guard object.isVisible, object.id != activeID || live == nil else { return false }
            let box = bounds { $0 == object.id }
            guard !box.isEmpty else { return false }
            let nearest = box.center.dot(toSide) - abs(box.size.x * toSide.x) / 2 - abs(box.size.z * toSide.z) / 2
            return nearest > spot.dot(toSide) + radius * 0.02
        }
        return SideWatch(camera: camera, center: isWhole ? box.center : spot, radius: radius, hidden: Set(blocking.map(\.id)))
    }
}
