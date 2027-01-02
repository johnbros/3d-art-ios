/// Builds art from the same shapes, colors, rows and rings that fingers build it from, for the
/// examples. What can't be made by hand in the app can't be made here either.
final class Bench {
    private(set) var scene = Scene(floor: 0)
    private(set) var meshes: [ObjectID: SculptMesh] = [:]
    var camera = OrbitCamera.overAPlace

    var document: ArtDocument { ArtDocument(scene: scene, meshes: meshes) }

    /// Adds a shape this big, standing on a place.
    ///
    /// - Parameters:
    ///   - size: how wide, high and deep it is before it is turned.
    ///   - detail: small things need fewer points.
    @discardableResult
    func add(
        _ shape: StartingShape, _ name: String? = nil, _ size: Vec3, at foot: Vec3, _ color: PointColor, _ finish: Finish = .clay,
        turn: Quat = .identity, detail: Int = 14, of pattern: Pattern = .plain, grain: Float = 0.3
    ) -> ObjectID {
        var mesh = shape.makeMesh(detail: detail)
        let bounds = mesh.bounds
        mesh.colors = Array(repeating: color, count: mesh.positions.count)
        var t = Transform(rotation: turn, scale: size / bounds.size), surface = finish.surface
        // Sizes here are in the world's measure, whatever the shape was stretched to.
        surface.pattern = pattern.along(size)
        surface.grain = pattern == .plain ? 0 : Pattern.grain(grain / t.matrix.stretch)
        mesh.surfaces = Array(repeating: surface, count: mesh.positions.count)
        let lowest = mesh.positions.lazy.map { t.matrix.transformPoint($0).y }.min() ?? 0
        t.position = Vec3(foot.x, foot.y - lowest, foot.z)
        let object = SceneObject(name: scene.freeName(name ?? shape.rawValue.capitalized), transform: t, mirrors: false, content: .mesh)
        scene.objects.append(object)
        meshes[object.id] = SculptMesh(mesh)
        return object.id
    }

    /// Everything there is, as one box, or only some of it.
    func box(_ ids: ObjectID...) -> Bounds {
        var box = Bounds.empty
        for id in ids.isEmpty ? scene.objects.map(\.id) : ids {
            guard let b = meshes[id]?.bounds else { continue }
            for m in scene.places(of: id) { box.add(b.transformed(by: m)) }
        }
        return box
    }

    /// The middle of the top of something.
    func top(_ id: ObjectID) -> Vec3 {
        let b = box(id)
        return Vec3(b.center.x, b.max.y, b.center.z)
    }

    /// All the way around an upright line through a place.
    @discardableResult
    func ring(_ id: ObjectID, _ count: Int, around center: Vec3 = .zero, uneven: Bool = false, dice: UInt32 = 1) -> ObjectID {
        let p = scene[id]!.transform.position
        return put(id, Repeats(count: count, way: .ring(toCenter: Vec3(center.x - p.x, 0, center.z - p.z)), foot: foot(id)), uneven, dice)
    }

    @discardableResult
    func row(_ id: ObjectID, _ count: Int, step: Vec3, uneven: Bool = false, dice: UInt32 = 1) -> ObjectID {
        put(id, Repeats(count: count, way: .row(step: step), foot: foot(id)), uneven, dice)
    }

    private func put(_ id: ObjectID, _ repeats: Repeats, _ uneven: Bool, _ dice: UInt32) -> ObjectID {
        var repeats = repeats
        repeats.isUneven = uneven
        repeats.dice = dice
        scene[id]!.repeats = repeats
        return id
    }

    private func foot(_ id: ObjectID) -> Vec3 {
        let b = meshes[id]!.bounds
        return Vec3(b.center.x, b.min.y, b.center.z)
    }

    /// The same on the other side.
    @discardableResult
    func mirror(_ id: ObjectID) -> ObjectID {
        scene[id]!.mirrors = true
        return id
    }

    /// Makes one thing of several, which can be taken apart again.
    @discardableResult
    func together(_ name: String, _ ids: [ObjectID]) -> ObjectID {
        let plan = SculptSession.TogetherPlan(
            objects: ids, parts: ids.map { (scene[$0]!.name, scene[$0]!.parts, meshes[$0]!.snapshot(), scene.places(of: $0)) },
            isAlike: false, revision: 0)
        let built = plan.build()
        var object = SceneObject(name: scene.freeName(name), transform: Transform(position: built.middle), mirrors: false, content: .mesh)
        object.parts = built.parts
        scene.objects.removeAll { ids.contains($0.id) }
        for id in ids { meshes[id] = nil }
        scene.objects.append(object)
        meshes[object.id] = built.mesh
        return object.id
    }

    /// Everything put in since a moment, as one thing.
    @discardableResult
    func together(_ name: String, _ body: () -> Void) -> ObjectID {
        let before = Set(scene.objects.map(\.id))
        body()
        return together(name, scene.objects.map(\.id).filter { !before.contains($0) })
    }

    func move(_ id: ObjectID, by step: Vec3) { scene[id]!.transform.position += step }

    /// Brings in everything from another bench, as one thing this high, the way a piece from My art is.
    @discardableResult
    func bring(_ other: Bench, _ name: String, height: Float? = nil, at foot: Vec3, turn: Float = 0) -> ObjectID {
        let before = scene.objects.map(\.id)
        for object in other.scene.objects {
            scene.objects.append(object)
            meshes[object.id] = other.meshes[object.id]
        }
        let id = together(name, scene.objects.map(\.id).filter { !before.contains($0) })
        let b = meshes[id]!.bounds, scale = height.map { $0 / b.size.y } ?? 1
        scene[id]!.transform = Transform(position: foot, rotation: Quat(angle: turn, axis: Vec3(0, 1, 0)), scale: Vec3(repeating: scale))
        return id
    }

    func light(_ sky: Sky, yaw: Float? = nil, pitch: Float? = nil, brightness: Float = 1) {
        scene.look = Look(sky: sky, sunYaw: yaw, sunPitch: pitch, brightness: brightness)
    }
}

/// The colors on offer in the app, by name.
enum Hue {
    static let white = PointColor(236, 233, 226, 255), gray = PointColor(142, 145, 150, 255), darkGray = PointColor(74, 77, 84, 255)
    static let black = PointColor(32, 33, 37, 255), cream = PointColor(240, 219, 180, 255), sand = PointColor(212, 172, 120, 255)
    static let brown = PointColor(142, 94, 62, 255), darkBrown = PointColor(84, 54, 40, 255), red = PointColor(198, 54, 46, 255)
    static let orange = PointColor(232, 124, 44, 255), gold = PointColor(236, 182, 56, 255), yellow = PointColor(244, 220, 96, 255)
    static let green = PointColor(72, 146, 82, 255), darkGreen = PointColor(38, 84, 62, 255), teal = PointColor(52, 150, 150, 255)
    static let sky = PointColor(124, 188, 226, 255), blue = PointColor(54, 104, 190, 255), navy = PointColor(38, 52, 100, 255)
    static let purple = PointColor(116, 76, 168, 255), plum = PointColor(122, 42, 84, 255), lime = PointColor(158, 196, 76, 255)
    static let clay = PointColor(196, 176, 160, 255)
}
