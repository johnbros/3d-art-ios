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

    init(_ start: Vec3, _ normal: Vec3, at finger: Vec2?, tip: Vec3? = nil, lift: Vec3 = .zero, _ camera: OrbitCamera) {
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
    var center: Vec3
    /// How much of the scene it shows, from its middle to its edge.
    var radius: Float
    var hidden: Set<ObjectID>
    /// It stays a moment after the finger lifts, to be looked at.
    var until: Double?
}

extension SculptSession {
    // MARK: Nearer and farther

    /// Whether there is anything to push nearer or farther: what a finger is pulling, or has
    /// just pulled.
    public var canSteer: Bool { mode == .sculpt && kind == .grab && (isHolding || hasLastPull) }

    /// Pushes what is in hand farther away, or nearer when negative, in points of the screen.
    public func steer(by points: Float) {
        guard mode == .sculpt, kind == .grab else { return }
        steerPull(by: points)
    }

    /// The thumb let go of the control.
    public func endSteering() { endSteeringPull() }

    // MARK: Seen from the side

    private static let sideTime = 1.1

    /// What is being moved right now, if its depth is anyone's guess.
    private var depthInQuestion: (start: Vec3?, tip: Vec3, pane: Pane)? {
        if let hold, hold.finger == nil || (hold.tip - hold.start).length > 3 * camera.worldPerPoint(at: hold.start, viewport) {
            return (hold.start, hold.tip, hold.pane)
        }
        return nil
    }

    /// The pane to show while something slides along it, with the place on it.
    public var glass: (pane: Pane, tip: Vec3)? { depthInQuestion.map { ($0.pane, $0.tip) } }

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
        if sideWatch == nil || sideWatch?.until != nil { sideWatch = setUp(around: now.start ?? now.tip) }
        guard var watch = sideWatch else { return false }
        watch.radius = max(watch.radius, (now.tip - watch.center).length * 1.2)
        sideWatch = watch
        var side = OrbitCamera(target: watch.center, yaw: camera.yaw + .pi / 2, pitch: 0)
        side.distance = clamp(
            watch.radius / tan(OrbitCamera.fieldOfView / 2), OrbitCamera.distanceRange.lowerBound,
            OrbitCamera.distanceRange.upperBound)
        sideView = SideView(camera: side, start: now.start, tip: now.tip, pane: now.pane, hidden: watch.hidden)
        return true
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
        return SideWatch(center: isWhole ? box.center : spot, radius: radius, hidden: Set(blocking.map(\.id)))
    }
}
