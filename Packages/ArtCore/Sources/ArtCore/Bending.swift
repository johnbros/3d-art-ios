import Foundation

/// An arch in the making: everything the finger's height is turned into points with.
struct LiveBend {
    /// The arch at the height wanted now.
    var arch: Arch
    /// The mesh as it was, and the arch it had, for undo and for the way back to flat.
    var old: SculptMesh
    var oldArch: Arch?
    var before: Scene
    /// The same with enough points from end to end to make a round arch of.
    var fine: SculptMesh
    /// Walls that reach up to it, and their meshes as they were and as they are when level.
    var walls: [(id: ObjectID, mesh: SculptMesh, level: SculptMesh)]
    /// What was last shown.
    var shown: Float?
}

/// Arches there is one tap for.
public enum ReadyArch: String, CaseIterable, Sendable { case flat, low, round }

extension SculptSession {
    /// One way to bow a shape: between which two ends, and toward what.
    struct ArchWay: Equatable {
        var span, rise: Int
        /// The axis that tells it from the other way.
        var telling: Int
    }

    /// Whether a finger is bowing a shape right now.
    public var isBending: Bool { bending != nil }

    public var canBend: Bool { mode == .shapes && isPicked && !isKeptStill && mesh != nil && activeObject?.light == nil && !archWays.isEmpty }

    /// The arch the active object has. A flat one still says where its ends and sides were, which
    /// is worth keeping until the shape has become quite another.
    private var knownArch: Arch? {
        guard let object = activeObject, let arch = object.arch else { return nil }
        guard arch.height == 0, let size = mesh?.bounds.size else { return arch }
        return abs(size[arch.span] * arch.scale[arch.span] - arch.size[arch.span]) < 0.1 * arch.size[arch.span] ? arch : nil
    }

    /// The size of the active object in the world, as it was before it was bowed.
    private var flatBox: Bounds {
        guard let object = activeObject, let bounds = mesh?.bounds else { return .empty }
        if let arch = knownArch?.stretched(to: object.transform.scale) { return Bounds(min: arch.low, max: arch.high) }
        let s = object.transform.scale
        return Bounds(min: bounds.min * s, max: bounds.max * s)
    }

    /// Something flat bows out of its plane, and something long bows sideways. Either way that
    /// leaves two ways to go.
    private var archWays: [ArchWay] {
        guard let object = activeObject else { return [] }
        let size = flatBox.size, order = (0..<3).sorted { size[$0] < size[$1] }
        let ups = (0..<3).map { abs(object.transform.rotation.rotate(Self.axis($0)).y) }
        var ways: [ArchWay]
        if size[order[0]] < 0.5 * size[order[1]] {
            ways = [1, 2].map { ArchWay(span: order[$0], rise: order[0], telling: order[$0]) }
        } else if size[order[2]] > 1.6 * size[order[1]] {
            ways = [0, 1].map { ArchWay(span: order[2], rise: order[$0], telling: order[$0]) }
        } else {
            let up = (0..<3).max { ups[$0] < ups[$1] }!
            ways = (0..<3).filter { $0 != up }.map { ArchWay(span: $0, rise: up, telling: $0) }
        }
        // What is alike on both sides of the middle stays that way.
        ways.removeAll { growsBothWays(along: worldAxis($0.rise)) }
        // The way that shows from here goes first, but on a wall the one from side to side.
        func shows(_ way: ArchWay) -> Float {
            let axis = worldAxis(way.telling)
            return abs(axis.dot(camera.right)) + (abs(axis.y) > 0.7 ? (way.telling == way.rise ? 0.9 : 0.1) : 0)
        }
        return ways.sorted { shows($0) > shows($1) }
    }

    private func worldAxis(_ i: Int) -> Vec3 { activeMatrix.transformVector(Self.axis(i)).normalized() }

    /// The way the active object is bowed, or would be.
    private var archWay: ArchWay? {
        let ways = archWays
        if let arch = activeObject?.arch, arch.height != 0 {
            return ways.first { $0.span == arch.span && $0.rise == arch.rise } ?? ArchWay(span: arch.span, rise: arch.rise, telling: arch.span)
        }
        if let chosen = chosenWay, chosen.object == activeID, let way = ways.first(where: { $0 == chosen.way }) { return way }
        return ways.first
    }

    /// The direction of the way an arch goes now, in words that hold from any side.
    public enum ArchDirection: Sendable { case sideways, frontToBack, upAndDown }

    public var archDirection: ArchDirection? {
        guard let way = archWay else { return nil }
        let axis = worldAxis(way.telling)
        return abs(axis.y) > 0.7 ? .upAndDown : abs(axis.x) >= abs(axis.z) ? .sideways : .frontToBack
    }

    public var canTurnArch: Bool { archWays.count > 1 }

    /// The arch the active object has, if it is one of the ready ones.
    public var readyArch: ReadyArch? {
        guard let arch = activeObject?.arch?.stretched(to: activeObject!.transform.scale), arch.height != 0 else { return .flat }
        return [ReadyArch.low, .round].first { abs(Self.height(of: $0, arch) - abs(arch.height)) < 0.01 * arch.halfCircle }
    }

    private static func height(of ready: ReadyArch, _ arch: Arch) -> Float {
        switch ready {
        case .flat: 0
        case .low: 0.35 * min(arch.halfCircle, arch.limit)
        case .round: min(arch.halfCircle, arch.limit)
        }
    }

    /// The direction to pull for a higher arch: up, or toward the viewer, or out to the right.
    private var bendDirection: (way: Vec3, sign: Float)? {
        guard let way = archWay else { return nil }
        let axis = worldAxis(way.rise)
        let side = abs(axis.y) > 0.5 ? axis.y : abs(axis.dot(camera.back)) > 0.5 ? axis.dot(camera.back) : axis.dot(camera.right)
        return side < 0 ? (axis * -1, -1) : (axis, 1)
    }

    /// The handle that bows the shape, and half of how far the shape reaches that way.
    var bendHandle: (axis: Int, direction: Vec3, half: Float)? {
        guard let pull = bendDirection, let mesh, let way = archWay else { return nil }
        let m = activeMatrix, column = [m.c0, m.c1, m.c2][way.rise]
        let axis = (0..<3).max { abs(pull.way[$0]) < abs(pull.way[$1]) }!
        return (axis, pull.way, mesh.bounds.size[way.rise] / 2 * Vec3(column.x, column.y, column.z).length)
    }

    // MARK: Changing

    /// The active shape's arch with its points as they stretch now, flat if it has none.
    private func archNow(_ way: ArchWay) -> Arch? {
        guard let object = activeObject else { return nil }
        if let arch = knownArch {
            var now = arch.stretched(to: object.transform.scale)
            if now.span != way.span || now.rise != way.rise {
                (now.span, now.rise, now.height) = (way.span, way.rise, 0)
            }
            return now
        }
        return Arch(span: way.span, rise: way.rise, height: 0, scale: object.transform.scale, box: flatBox)
    }

    func beginBend() -> LiveBend? {
        guard let way = archWay, let arch = archNow(way), let mesh else { return nil }
        return LiveBend(
            arch: arch, old: mesh, oldArch: activeObject?.arch, before: document.scene, fine: Self.fine(mesh, arch),
            walls: document.scene.objects.compactMap { object in
                guard object.meets == activeID, let mesh = document.meshes[object.id], let level = document.level(object.id) else { return nil }
                return (object.id, mesh, level)
            })
    }

    /// A line drawn straight has points at its two ends and none in between, where it is to bow.
    private static func fine(_ mesh: SculptMesh, _ arch: Arch) -> SculptMesh {
        let span = arch.span, step = arch.size[span] / arch.scale[span] / 26
        func isLong(_ mesh: SculptMesh, _ t: Int) -> Bool {
            let (a, b, c) = mesh.corners(t)
            let x = mesh.positions[Int(a)][span], y = mesh.positions[Int(b)][span], z = mesh.positions[Int(c)][span]
            return max(x, y, z) - min(x, y, z) > step
        }
        guard step > 0, (0..<mesh.triangleCount).contains(where: { isLong(mesh, $0) }) else { return mesh }
        let fine = SculptMesh(copying: mesh)
        var patch = fine.startPatch()
        fine.refine(edge: step / 1.4, limit: mesh.triangleCount + 200_000, into: &patch) { isLong(fine, $0) }
        return fine
    }

    /// Shows the arch at its height now.
    func show(_ bend: inout LiveBend) {
        guard bend.shown != bend.arch.height, let id = move?.object ?? Optional(activeID) else { return }
        bend.shown = bend.arch.height
        let old = bend.oldArch, new = bend.arch, from = old?.curve, to = new.curve
        let mesh = SculptMesh(copying: bend.fine) { p in
            let flat = old.map { $0.flatten(p, from!) } ?? p
            return new.bow(flat, to)
        }
        document.preview(mesh, of: id)
        var scene = document.scene
        scene[id]?.arch = new
        // From where it began. `stand` may put it on what it stands on again.
        if let start = bend.before[id]?.transform { scene[id]?.transform = start }
        // Bones go along, and a drawing that was bowed is clay.
        if let bones = scene[id]?.skeleton?.bones.indices {
            func moved(_ p: Vec3) -> Vec3 { new.bow(old.map { $0.flatten(p, from!) } ?? p, to) }
            for i in bones {
                scene[id]!.skeleton!.bones[i].head = moved(bend.before[id]!.skeleton!.bones[i].head)
                scene[id]!.skeleton!.bones[i].tail = moved(bend.before[id]!.skeleton!.bones[i].tail)
            }
        }
        if case .drawing = scene[id]?.content { scene[id]!.content = .mesh }
        for wall in bend.walls {
            switch scene.filling(of: wall.id, wall.level.bounds, under: id) {
            case .elsewhere: break
            case .level:
                document.preview(wall.level, of: wall.id)
                scene[wall.id]!.filling = nil
            case .under(let filling):
                document.preview(filling.raise(wall.level), of: wall.id)
                scene[wall.id]!.filling = filling
            }
        }
        document.preview(scene)
    }

    func finishBend(_ bend: LiveBend) {
        guard document.scene != bend.before || document.meshes[activeID] !== bend.old else { return }
        // Put back as it was, nothing happened.
        let was = bend.oldArch?.stretched(to: bend.arch.scale)
        if bend.arch.height == was?.height ?? 0, bend.arch.height == 0 || was?.span == bend.arch.span && was?.rise == bend.arch.rise {
            return cancelBend(bend)
        }
        var old = [activeID: bend.old]
        for wall in bend.walls { old[wall.id] = wall.mesh }
        document.keepPreview(since: bend.before, meshes: old)
    }

    func cancelBend(_ bend: LiveBend) {
        document.preview(bend.old, of: activeID)
        for wall in bend.walls { document.preview(wall.mesh, of: wall.id) }
        document.preview(bend.before)
    }

    private func bend(_ change: (inout Arch) -> Void) {
        finishTouch()
        guard canBend, var live = beginBend() else { return }
        let low = isStanding ? bottom(activeID, activeObject!.transform) : nil
        change(&live.arch)
        show(&live)
        stand(activeID, on: low, before: live.before)
        finishBend(live)
    }

    /// Something bowed downward still stands on what it stood on, and comes down with it again.
    func stand(_ id: ObjectID, on low: Float?, before: Scene) {
        guard let low, let start = before[id]?.transform else { return }
        var scene = document.scene
        scene[id]!.transform = start
        scene[id]!.transform.position.y += low - bottom(id, start)
        document.preview(scene)
    }

    /// Bows the active shape into one of the arches there is a button for.
    public func bend(to ready: ReadyArch) {
        let sign: Float = bendDirection?.sign ?? 1
        bend { arch in
            let way: Float = arch.height == 0 ? sign : arch.height < 0 ? -1 : 1
            arch.height = Self.height(of: ready, arch) * way
        }
    }

    /// Makes an arch run the other way: from front to back instead of from side to side.
    public func turnArch() {
        finishTouch()
        guard canBend, let now = archWay, let other = archWays.first(where: { $0 != now }) else { return }
        chosenWay = (activeID, other)
        guard let arch = activeObject?.arch?.stretched(to: activeObject!.transform.scale), arch.height != 0 else { return }
        let share = arch.height / arch.halfCircle
        bend { arch in
            (arch.span, arch.rise) = (other.span, other.rise)
            arch.height = clamp(share * arch.halfCircle, -arch.limit, arch.limit)
        }
    }

    // MARK: Ceilings

    /// A wall, in the directions of the room it is in.
    private struct Wall { var id: ObjectID, box: Bounds }

    /// Walls: upright, much longer than they are thick, and standing near the ground. Of those
    /// that are turned, as many as go together, and how far round they are.
    private var walls: (turned: Float, all: [Wall]) {
        let objects = document.scene.objects.filter {
            $0.isVisible && $0.light == nil && document.meshes[$0.id] != nil && ($0.arch?.height ?? 0) == 0
        }
        let floor = document.scene.floor ?? sceneBounds.min.y
        func found(_ angle: Float) -> [Wall] {
            let back = Quat(angle: -angle, axis: Vec3(0, 1, 0))
            return objects.flatMap { object -> [Wall] in
                var t = object.transform
                if angle != 0 {
                    guard object.parent == nil, !document.scene.isPair(object.id) else { return [] }
                    t.position = back.rotate(t.position)
                    t.rotation = (back * t.rotation).normalized
                }
                var box = extent(object.id, t)
                // Up to where it was before it was made to reach an arch.
                if let filling = object.filling {
                    box.max.y = document.scene.worldMatrix(of: object.id).transformPoint(filling.toArch.affineInverse.transformPoint(.zero)).y
                }
                let size = box.size
                guard min(size.x, size.z) < 0.35 * min(max(size.x, size.z), size.y), box.min.y < floor + 0.5 * size.y else { return [] }
                return [Wall(id: object.id, box: box)]
                    + (document.scene.isPair(object.id) ? [Wall(id: object.id, box: box.mirroredX)] : [])
            }
        }
        var best: (turned: Float, all: [Wall]) = (0, found(0)), tried: [Float] = [0]
        for object in objects where object.parent == nil {
            // Its side that lies flattest says which way it faces.
            let way = (0..<3).map { object.transform.rotation.rotate(Self.axis($0)) }.min { abs($0.y) < abs($1.y) }!
            var angle = atan2(-way.z, way.x).truncatingRemainder(dividingBy: .pi / 2)
            if angle < 0 { angle += .pi / 2 }
            guard tried.count < 8, !tried.contains(where: { abs($0 - angle) < 0.02 || abs($0 - angle) > .pi / 2 - 0.02 }) else { continue }
            tried.append(angle)
            let all = found(angle)
            // Turned only a little, all of them may pass for walls from both directions. They look
            // thinnest from the right one.
            func thick(_ walls: [Wall]) -> Float { walls.reduce(0) { $0 + min($1.box.size.x, $1.box.size.z) } }
            if all.count > best.all.count || all.count == best.all.count && thick(all) < 0.98 * thick(best.all) { best = (angle, all) }
        }
        return best
    }

    /// Lays a ceiling on the walls, level with their outsides, or picks the one that is there.
    /// False when there are no walls.
    public func addCeiling(_ mesh: SculptMesh) -> Bool {
        finishTouch()
        joining = nil
        let (turned, all) = walls
        guard document.scene.floor != nil, let top = all.map(\.box.max.y).max() else { return false }
        var box = Bounds.empty
        // A low wall beside the room doesn't hold up its roof.
        let under = all.filter { $0.box.max.y > top - 0.25 }
        for wall in under { box.add(wall.box) }
        let turn = Quat(angle: turned, axis: Vec3(0, 1, 0))
        // One wall alone gets a roof on the side it is looked at from.
        let toward = turn.inverse.rotate(camera.back), long = max(box.size.x, box.size.z) * 0.75
        if box.size.z < 0.35 * box.size.x {
            if toward.z >= 0 { box.max.z = box.min.z + long } else { box.min.z = box.max.z - long }
        } else if box.size.x < 0.35 * box.size.z {
            if toward.x >= 0 { box.max.x = box.min.x + long } else { box.min.x = box.max.x - long }
        }
        func take(_ id: ObjectID) -> Bool {
            mode = .shapes
            activeID = id
            isOnTwin = false
            isPicked = true
            tool = .bend
            frameAll(animated: true)
            return true
        }
        let isThere = document.scene.objects.first { object in
            guard object.isVisible, object.light == nil, turned == 0 || object.parent == nil, document.meshes[object.id] != nil,
                !all.contains(where: { $0.id == object.id })
            else { return false }
            var t = object.transform
            t.position = turn.inverse.rotate(t.position)
            t.rotation = (turn.inverse * t.rotation).normalized
            let now = extent(object.id, turned == 0 ? object.transform : t)
            return [now.min.y - top, now.min.x - box.min.x, now.max.x - box.max.x, now.min.z - box.min.z, now.max.z - box.max.z].allSatisfy { abs($0) < 0.05 }
        }
        if let isThere { return take(isThere.id) }

        let size = mesh.bounds.size
        var object = SceneObject(name: document.scene.freeName("Ceiling"), mirrors: false, content: .mesh)
        object.transform.rotation = turn
        object.transform.scale = Vec3(box.size.x / size.x, 1, box.size.z / size.z)
        let corner = Vec3(mesh.bounds.center.x, mesh.bounds.min.y, mesh.bounds.center.z) * object.transform.scale
        object.transform.position = turn.rotate(Vec3(box.center.x, top, box.center.z) - corner)
        let scale = object.transform.scale
        object.arch = Arch(
            span: 0, rise: 1, height: 0, scale: scale, box: Bounds(min: mesh.bounds.min * scale, max: mesh.bounds.max * scale))
        var scene = document.scene
        scene.objects.append(object)
        let walls = document.lower(under.map(\.id), in: &scene)
        document.perform(.group([.mesh(object.id, mesh)] + walls.map { .mesh($0.key, $0.value) } + [.scene(scene)]))
        return take(object.id)
    }

    /// Walls under the open ends of the active arch that stop at the level its ends are at, and so
    /// leave a gap.
    public var gaps: [ObjectID] {
        guard document.scene.floor != nil, let arch = activeObject?.arch, arch.height != 0 else { return [] }
        return document.scene.objects.filter { wall in
            guard wall.id != activeID, wall.isVisible, wall.light == nil, wall.filling == nil, let bounds = document.meshes[wall.id]?.bounds,
                case .under = document.scene.filling(of: wall.id, bounds, under: activeID)
            else { return false }
            return true
        }.map(\.id)
    }

    /// Makes those walls reach up to the arch. They go on doing that when the arch changes.
    public func fillGaps() {
        finishTouch()
        let found = gaps
        guard !found.isEmpty else { return }
        var scene = document.scene, changes: [ArtDocument.Change] = []
        for id in found {
            guard let mesh = document.meshes[id], case .under(let filling) = scene.filling(of: id, mesh.bounds, under: activeID) else { continue }
            changes.append(.mesh(id, filling.raise(mesh)))
            (scene[id]!.meets, scene[id]!.filling) = (activeID, filling)
        }
        document.perform(.group(changes + [.scene(scene)]))
    }
}
