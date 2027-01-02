import Foundation

// Lighting a scene, keeping views of it, and making finished pictures.

/// What is overhead, which decides most of how a scene feels.
public enum Sky: String, CaseIterable, Codable, Sendable {
    /// Soft and even, with light from wherever the viewer is.
    case studio
    case morning, midday, sunset, night
    /// Nothing but what the lamps give.
    case dark
}

/// The light in a scene, lamps aside.
public struct Look: Equatable, Codable, Sendable {
    public var sky: Sky
    /// Which way the sun is, turned from straight ahead, and how high.
    public var sunYaw: Float
    public var sunPitch: Float
    /// 1 is as the sky comes.
    public var brightness: Float
    /// How much there is in the air, from 0 to 1. It makes what is far away fade, and light show.
    public var haze: Float

    public init(sky: Sky = .studio, sunYaw: Float? = nil, sunPitch: Float? = nil, brightness: Float = 1, haze: Float = 0.3) {
        self.sky = sky
        self.sunYaw = sunYaw ?? 0.96
        self.sunPitch = sunPitch ?? Self.height(sky)
        self.brightness = brightness
        self.haze = haze
    }

    /// Anything added after the first version of the file has a value to fall back on.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sky = try c.decode(Sky.self, forKey: .sky)
        sunYaw = try c.decode(Float.self, forKey: .sunYaw)
        sunPitch = try c.decode(Float.self, forKey: .sunPitch)
        brightness = try c.decode(Float.self, forKey: .brightness)
        haze = try c.decodeIfPresent(Float.self, forKey: .haze) ?? 0
    }

    /// What a new scene starts with: low sun from one side, which shows every shape at its best.
    public static let fresh = Look(sky: .morning, sunYaw: 0.96, sunPitch: 0.62)

    /// How light it is, all in all.
    public var day: Float { (colors.sun * 0.5 + colors.above + colors.horizon).dot(Vec3(0.3, 0.6, 0.1)) }

    private static func height(_ sky: Sky) -> Float {
        switch sky {
        case .studio, .midday, .dark: 1.02
        case .morning: 0.5
        case .sunset: 0.2
        case .night: 0.8
        }
    }

    /// The way to the sun.
    public var toSun: Vec3 {
        Vec3(sin(sunYaw) * cos(sunPitch), sin(sunPitch), cos(sunYaw) * cos(sunPitch))
    }

    /// Linear colors, bright enough to light with.
    public struct Colors: Equatable, Sendable {
        public var sun, above, horizon, below: Vec3
    }

    public var colors: Colors {
        let c: Colors = switch sky {
        case .studio:
            Colors(sun: Vec3(1.0, 0.95, 0.88), above: Vec3(0.34, 0.37, 0.43), horizon: Vec3(0.20, 0.21, 0.24), below: Vec3(0.12, 0.11, 0.10))
        case .morning:
            Colors(sun: Vec3(1.35, 1.02, 0.72), above: Vec3(0.26, 0.42, 0.70), horizon: Vec3(0.82, 0.70, 0.58), below: Vec3(0.20, 0.17, 0.14))
        case .midday:
            Colors(sun: Vec3(1.45, 1.36, 1.20), above: Vec3(0.20, 0.42, 0.85), horizon: Vec3(0.62, 0.76, 0.92), below: Vec3(0.24, 0.22, 0.18))
        case .sunset:
            Colors(sun: Vec3(1.60, 0.62, 0.22), above: Vec3(0.13, 0.14, 0.34), horizon: Vec3(0.98, 0.42, 0.20), below: Vec3(0.12, 0.08, 0.08))
        case .night:
            Colors(sun: Vec3(0.16, 0.22, 0.36), above: Vec3(0.010, 0.018, 0.050), horizon: Vec3(0.045, 0.065, 0.130), below: Vec3(0.012, 0.014, 0.022))
        case .dark:
            Colors(sun: .zero, above: Vec3(0.012, 0.012, 0.014), horizon: Vec3(0.012, 0.012, 0.014), below: Vec3(0.008, 0.008, 0.008))
        }
        let b = max(0, brightness)
        return Colors(sun: c.sun * b, above: c.above * b, horizon: c.horizon * b, below: c.below * b)
    }
}

/// How wide a finished picture is for its height.
public enum PictureShape: String, CaseIterable, Codable, Sendable {
    case tall, square, wide

    public var ratio: Float {
        switch self {
        case .tall: 3.0 / 4
        case .square: 1
        case .wide: 16.0 / 9
        }
    }
}

/// A view worth coming back to.
public struct Shot: Equatable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var camera: OrbitCamera
    public var shape: PictureShape

    public init(id: UUID = UUID(), name: String, camera: OrbitCamera, shape: PictureShape) {
        self.id = id; self.name = name; self.camera = camera; self.shape = shape
    }
}

extension Light {
    /// A lamp bright enough to read by at this distance.
    public static func lamp(reach: Float) -> Light {
        Light(shape: .lamp, color: Vec3(1.0, 0.72, 0.42), intensity: reach * reach, size: reach * 0.06)
    }

    /// How far off a surface gets as much light from it as from the sun.
    public var reach: Float {
        get { intensity.squareRoot() }
        set { intensity = newValue * newValue }
    }
}

extension SceneObject {
    public var light: Light? {
        get { if case .light(let light) = content { light } else { nil } }
        set { if let newValue { content = .light(newValue) } }
    }
}

extension SculptMesh {
    /// What stands for a lamp in the scene, so it can be seen and picked up like anything else.
    static func bulb() -> SculptMesh { SculptMesh(StartingShape.ball.makeMesh(detail: 10)) }
}

extension Viewport {
    /// The part of the screen a finished picture of this shape shows: as large as fits between
    /// the controls.
    public func frame(_ shape: PictureShape) -> (center: Vec2, size: Vec2) {
        // A strip at the bottom is left free for the light's brightness.
        let margin: Float = 12, strip: Float = 52
        let wide = size.x - margin * 2, tall = max(1, size.y - topInset - bottomInset - strip - margin * 2)
        let w = min(wide, tall * shape.ratio)
        return (Vec2(size.x / 2, topInset + margin + tall / 2), Vec2(w, w / shape.ratio))
    }
}

extension OrbitCamera {
    /// The projection that fills a picture with one part of the screen.
    ///
    /// - Parameter nudge: moves the result by parts of a dot, to smooth edges over many tries.
    public func projection(_ viewport: Viewport, showing frame: (center: Vec2, size: Vec2), nudge: Vec2 = .zero) -> Mat4 {
        let c = Vec2(
            frame.center.x / viewport.size.x * 2 - 1, 1 - frame.center.y / viewport.size.y * 2)
        let s = Vec2(viewport.size.x / frame.size.x, viewport.size.y / frame.size.y)
        let crop = Mat4(
            Vec4(s.x, 0, 0, 0), Vec4(0, s.y, 0, 0), Vec4(0, 0, 1, 0),
            Vec4(-c.x * s.x + nudge.x, -c.y * s.y + nudge.y, 0, 1))
        return crop * projectionMatrix(viewport)
    }
}

extension SculptSession {
    public static let lampLimit = 4

    // MARK: Sky and sun

    public var look: Look { document.scene.look ?? Look() }

    /// Another time of day. The sun goes where it would be then.
    public func choose(_ sky: Sky) {
        finishTouch()
        guard sky != document.scene.look?.sky else { return }
        var scene = document.scene
        var new = Look(sky: sky, sunYaw: look.sunYaw)
        new.brightness = look.brightness
        new.haze = look.haze
        scene.look = new
        document.perform(.scene(scene))
    }

    /// Moves the sun with a thumb: sideways around, and up or down.
    public func turnSun(by drag: Vec2) {
        adjust { scene in
            var look = scene.look ?? Look()
            look.sunYaw = (look.sunYaw + drag.x * 0.012).truncatingRemainder(dividingBy: 2 * .pi)
            look.sunPitch = clamp(look.sunPitch - drag.y * 0.008, 0.05, 1.5)
            scene.look = look
        }
    }

    public func setBrightness(_ v: Float) {
        adjust { scene in
            var look = scene.look ?? Look()
            look.brightness = clamp(v, 0.1, 3)
            scene.look = look
        }
    }

    public func setHaze(_ v: Float) {
        adjust { scene in
            var look = scene.look ?? Look()
            look.haze = clamp(v, 0, 1)
            scene.look = look
        }
    }

    /// Shows a change while a control is being dragged. All of it is one step to undo, once
    /// `finishAdjusting` is called.
    private func adjust(_ change: (inout Scene) -> Void) {
        // A finger can be dragging a lamp at the same time. The newer one wins.
        if adjusting == nil || move != nil {
            finishTouch()
            adjusting = document.scene
        }
        var scene = document.scene
        change(&scene)
        document.preview(scene)
    }

    public func finishAdjusting() {
        guard let before = adjusting else { return }
        adjusting = nil
        document.keepPreview(since: before)
    }

    // MARK: Lamps

    public var lampCount: Int { document.scene.objects.filter { $0.light != nil }.count }

    /// The lamp in hand.
    public var lamp: Light? {
        guard isPicked, document.scene[activeID]?.isVisible == true else { return nil }
        return document.scene[activeID]?.light
    }

    public func setLamp(_ change: (inout Light) -> Void) {
        guard var light = lamp else { return }
        change(&light)
        adjust { $0[activeID]?.light = light }
    }

    /// Hangs a lamp over what is in the middle of the picture. Returns false when there are as
    /// many as can be shown.
    @discardableResult
    public func addLamp() -> Bool {
        finishTouch()
        guard lampCount < Self.lampLimit else { return false }
        let box = sceneBounds
        let radius = box.isEmpty ? 2 : max(box.radius, 0.1)
        let middle = viewport.frame(.square).center
        var place = camera.unproject(middle, facingPlaneThrough: box.isEmpty ? .zero : box.center, viewport)
        if let hit = sceneHit(middle) { place = hit.position + hit.normal * (radius * 0.12) }
        place.y += radius * 0.35
        let size = radius * 0.05
        let object = SceneObject(
            name: document.scene.freeName("Lamp"), transform: Transform(position: place, scale: Vec3(repeating: size)),
            mirrors: false, content: .light(.lamp(reach: radius * 0.55)))
        var scene = document.scene
        scene.objects.append(object)
        document.perform(.group([.mesh(object.id, .bulb()), .scene(scene)]))
        activeID = object.id
        isOnTwin = false
        isPicked = true
        return true
    }

    // MARK: Views worth keeping

    public func keepShot(_ shape: PictureShape) {
        finishTouch()
        var scene = document.scene
        let taken = Set(scene.shots.map(\.name))
        let name = (1...).lazy.map { "View \($0)" }.first { !taken.contains($0) }!
        scene.shots.append(Shot(name: name, camera: camera, shape: shape))
        document.perform(.scene(scene))
    }

    /// Goes back to a view. Returns the shape its picture had.
    @discardableResult
    public func show(shot id: UUID) -> PictureShape? {
        guard let shot = document.scene.shots.first(where: { $0.id == id }) else { return nil }
        fly(to: shot.camera)
        return shot.shape
    }

    public func deleteShot(_ id: UUID) {
        finishTouch()
        var scene = document.scene
        scene.shots.removeAll { $0.id == id }
        guard scene != document.scene else { return }
        document.perform(.scene(scene))
    }
}
