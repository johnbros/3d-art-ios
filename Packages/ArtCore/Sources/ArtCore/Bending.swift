import Foundation

/// An arch in the making: everything the finger's height is turned into points with.
struct LiveBend {
    /// The arch at the height wanted now.
    var arch: Arch
    /// The mesh as it was, and the arch it had, for undo and for the way back to flat.
    var old: SculptMesh
    var oldArch: Arch?
    var before: Scene
    /// Walls that reach up to it, and their meshes as they were.
    var walls: [(id: ObjectID, mesh: SculptMesh)]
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

    public var canBend: Bool { mode == .shapes && isPicked && !isKeptStill && mesh != nil && activeObject?.light == nil && !archWays.isEmpty }

    /// The size of the active object in the world, as it was before it was bowed.
    private var flatBox: Bounds {
        guard let object = activeObject, let bounds = mesh?.bounds else { return .empty }
        if let arch = object.arch?.stretched(to: object.transform.scale) { return Bounds(min: arch.low, max: arch.high) }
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
        case .low: arch.halfCircle * 0.35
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
        if let arch = object.arch { 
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
            arch: arch, old: mesh, oldArch: activeObject?.arch, before: document.scene,
            walls: document.scene.objects.compactMap { object in
                object.meets == activeID ? document.meshes[object.id].map { (object.id, $0) } : nil
            })
    }

    /// Shows the arch at its height now.
    func show(_ bend: inout LiveBend) {
        guard bend.shown != bend.arch.height, let id = move?.object ?? Optional(activeID) else { return }
        bend.shown = bend.arch.height
        let old = bend.oldArch, new = bend.arch, from = old?.curve, to = new.curve
        let mesh = SculptMesh(copying: bend.old) { p in
            let flat = old.map { $0.flatten(p, from!) } ?? p
            return new.bow(flat, to)
        }
        document.preview(mesh, of: id)
        var scene = document.scene
        scene[id]?.arch = new.height == 0 ? nil : new
        // Bones go along, and a drawing that was bowed is clay.
        if let bones = scene[id]?.skeleton?.bones.indices {
            func moved(_ p: Vec3) -> Vec3 { new.bow(old.map { $0.flatten(p, from!) } ?? p, to) }
            for i in bones {
                scene[id]!.skeleton!.bones[i].head = moved(bend.before[id]!.skeleton!.bones[i].head)
                scene[id]!.skeleton!.bones[i].tail = moved(bend.before[id]!.skeleton!.bones[i].tail)
            }
        }
        if case .drawing = scene[id]?.content { scene[id]!.content = .mesh }
        document.preview(scene)
        for wall in bend.walls {
            document.preview(raised(wall.mesh, wall.id, from: bend.oldArch ?? flat(new), to: new, under: id, in: bend.before), of: wall.id)
        }
    }

    private func flat(_ arch: Arch) -> Arch {
        var a = arch
        a.height = 0
        return a
    }

    func finishBend(_ bend: LiveBend) {
        guard document.scene != bend.before || document.meshes[activeID] !== bend.old else { return }
        // Put back as it was, nothing happened.
        if bend.arch.height == (bend.oldArch?.stretched(to: bend.arch.scale).height ?? 0), bend.oldArch?.span ?? bend.arch.span == bend.arch.span {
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

    /// Something bowed downward still stands on what it stood on.
    func stand(_ id: ObjectID, on low: Float?, before: Scene) {
        guard let low, let start = before[id]?.transform else { return }
        var scene = document.scene
        scene[id]!.transform = start
        scene[id]!.transform.position.y += max(0, low - bottom(id, start))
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

    /// Walls: upright, much longer than they are thick, and standing near the ground.
    private var walls: [(id: ObjectID, box: Bounds)] {
        let floor = document.scene.floor ?? sceneBounds.min.y
        return document.scene.objects.compactMap { object in
            guard object.isVisible, object.light == nil, object.arch == nil, document.meshes[object.id] != nil else { return nil }
            let box = extent(object.id, object.transform), size = box.size
            guard min(size.x, size.z) < 0.35 * min(max(size.x, size.z), size.y), box.min.y < floor + 0.5 * size.y else { return nil }
            return (object.id, box)
        }
    }

    /// Lays a ceiling on the walls, level with their outsides. False when there are none.
    public func addCeiling(_ mesh: SculptMesh) -> Bool {
        finishTouch()
        joining = nil
        guard document.scene.floor != nil, let top = walls.map(\.box.max.y).max() else { return false }
        var box = Bounds.empty
        // A low wall beside the room doesn't hold up its roof.
        for wall in walls where wall.box.max.y > top - 0.25 { box.add(wall.box) }
        let size = mesh.bounds.size
        var object = SceneObject(name: document.scene.freeName("Ceiling"), mirrors: false, content: .mesh)
        object.transform.scale = Vec3(box.size.x / size.x, 1, box.size.z / size.z)
        object.transform.position = Vec3(box.center.x, top, box.center.z) - Vec3(mesh.bounds.center.x, mesh.bounds.min.y, mesh.bounds.center.z) * object.transform.scale
        var scene = document.scene
        scene.objects.append(object)
        document.perform(.group([.mesh(object.id, mesh), .scene(scene)]))
        mode = .shapes
        activeID = object.id
        isOnTwin = false
        isPicked = true
        tool = .bend
        frameAll(animated: true)
        return true
    }

    /// Walls under the open ends of the active arch that stop at the level its ends are at, and so
    /// leave a gap.
    public var gaps: [ObjectID] {
        guard document.scene.floor != nil, let object = activeObject, let arch = object.arch, arch.height != 0, arch.isBoard else { return [] }
        let up = worldAxis(arch.rise) * (arch.height < 0 ? -1 : 1), along = worldAxis(arch.span)
        guard up.y > 0.999 else { return [] }
        let box = extent(activeID, object.transform)
        return walls.filter { wall in
            guard wall.id != activeID, document.scene[wall.id]?.meets != activeID else { return false }
            let size = wall.box.size, isAcross = (size.x > size.z) == (abs(along.x) > abs(along.z))
            return isAcross && abs(wall.box.max.y - box.min.y) < 0.05
                && wall.box.min.x < box.max.x && wall.box.max.x > box.min.x && wall.box.min.z < box.max.z && wall.box.max.z > box.min.z
        }.map(\.id)
    }

    /// Makes those walls reach up to the arch. They go on doing that when the arch changes.
    public func fillGaps() {
        finishTouch()
        let found = gaps
        guard !found.isEmpty, let object = activeObject, let arch = object.arch else { return }
        var scene = document.scene, changes: [ArtDocument.Change] = []
        for id in found {
            guard let mesh = document.meshes[id] else { continue }
            changes.append(.mesh(id, raised(mesh, id, from: flat(arch), to: arch, under: object.id, in: scene)))
            scene[id]!.meets = object.id
        }
        document.perform(.group(changes + [.scene(scene)]))
    }

    /// A wall whose top follows one arch, made to follow another. Its foot stays where it is.
    private func raised(_ mesh: SculptMesh, _ id: ObjectID, from: Arch, to: Arch, under arch: ObjectID, in scene: Scene) -> SculptMesh {
        // From the wall's points to the space the arch is round in, and back.
        func stretch(_ s: Vec3) -> Mat4 { Mat4(Vec4(s.x, 0, 0, 0), Vec4(0, s.y, 0, 0), Vec4(0, 0, s.z, 0), Vec4(0, 0, 0, 1)) }
        let there = stretch(to.scale) * scene.worldMatrix(of: arch).affineInverse * scene.worldMatrix(of: id), back = there.affineInverse
        let old = from.stretched(to: to.scale), before = old.curve, after = to.curve
        let span = to.span, rise = to.rise, middle = (to.low[span] + to.high[span]) / 2
        let sign: Float = to.height < 0 || to.height == 0 && old.height < 0 ? -1 : 1, level = sign < 0 ? to.high[rise] : to.low[rise]
        let foot = mesh.positions.reduce(Float.infinity) { min($0, (there.transformPoint($1)[rise] - level) * sign) }
        // Into the thickness of the arch, where its steps can't be seen.
        let depth = after.thick / 2, wasFlat = old.height == 0
        return SculptMesh(copying: mesh) { p in
            var q = there.transformPoint(p)
            let x = Double(q[span] - middle), y = Double((q[rise] - level) * sign), low = Double(foot)
            let top = before.height == 0 ? 0 : before.height(over: x, at: depth), share = (y - low) / max(top - low, 1e-9)
            if wasFlat {
                // Spread the way the arch is, so that its steep ends are as smooth as its middle.
                let edge = after.bow(SIMD2(min(max(x, -after.half), after.half), depth))
                q[span] = middle + Float(x + (edge.x - x) * min(1, max(0, share)))
                q[rise] = level + sign * Float(low + share * (edge.y - low))
            } else {
                q[rise] = level + sign * Float(low + share * ((after.height == 0 ? 0 : after.height(over: x, at: depth)) - low))
            }
            return back.transformPoint(q)
        }
    }
}
