// Fingers aren't precise. So whatever was just pulled or drawn gets a grip beside it, which moves
// it in any direction, slower than the finger and without the finger covering it. It is all the
// same step for undo.

/// The handle beside what was pulled or drawn last, on screen.
public struct Grip: Equatable, Sendable {
    /// What it moves.
    public var spot: Vec2
    /// Where it is taken hold of.
    public var at: Vec2
}

/// A finger on the grip.
struct Nudge {
    var finger: Vec2
    /// What the finger has asked for since it was last looked at, and since `mark` was looked at.
    var waiting = Vec2.zero
    var moved = Vec2.zero
    /// What was held before, to go back to.
    var hold: Hold?
    var mark: MarkInPlace?
}

/// What was drawn last, as it was when it was taken hold of, and what it rests on.
struct MarkInPlace {
    var what: LastMark.What
    var camera: OrbitCamera
    /// The place the grip stands for.
    var middle: Vec3
    /// Where it stands on the floor, if it does.
    var foot: Vec3?
    /// Which places of a line lie on a shape, so that they go on lying on it.
    var lies: [Bool] = []
    /// Where a puff was.
    var position = Vec3.zero
}

extension SculptSession {
    /// How far things go for each point the finger does.
    static let nudgeShare: Float = 0.4
    /// From what is moved to the grip, so that the finger covers neither it nor the clay around it.
    static let gripArm: Float = 62
    /// How far from its middle the grip can be taken, in points. Lines are often drawn close to each
    /// other, so it takes less room there.
    private var gripReach: Float { mode == .draw ? 25 : 30 }
    /// The directions it may stand in, the best first: below, where the finger comes from.
    private static let gripWays: [Vec2] = [
        Vec2(0.7, 0.7), Vec2(0, 1), Vec2(-0.7, 0.7), Vec2(1, 0), Vec2(-1, 0), Vec2(0.7, -0.7), Vec2(-0.7, -0.7), Vec2(0, -1),
    ]

    public var isNudging: Bool { nudge != nil }

    func isOnGrip(_ p: Vec2) -> Bool { grip.map { ($0.at - p).length < gripReach } ?? false }

    /// What the grip moves. Nil when there is nothing.
    private var nudgePlace: Vec3? {
        switch mode {
        case .sculpt: lastPulled
        case .draw where !steersNext && (line == nil || nudge != nil): steeredPlace
        default: nil
        }
    }

    /// Puts the grip where there is room for it. It stays on the same side while that works, so it
    /// doesn't jump about.
    func settleGrip() {
        guard let place = nudgePlace, let spot = camera.project(place, viewport), viewport.size.x > 0 else {
            grip = nil
            gripWay = nil
            return
        }
        if nudge != nil, let old = grip {
            grip = Grip(spot: spot, at: spot + old.at - old.spot)
            return
        }
        // Clear of the edges, and of the depth bar above the tools.
        let lo = Vec2(26, viewport.topInset + 20), hi = Vec2(viewport.size.x - 26, viewport.size.y - viewport.bottomInset - 72)
        guard spot.x > 0, spot.x < viewport.size.x, spot.y > lo.y - 60, spot.y < hi.y + 90, lo.x < hi.x, lo.y < hi.y else {
            grip = nil
            return
        }
        let drawn = markOnScreen
        func room(_ way: Int) -> Float {
            let at = spot + Self.gripWays[way] * Self.gripArm
            guard at.x >= lo.x, at.x <= hi.x, at.y >= lo.y, at.y <= hi.y else { return -1 }
            return drawn.map { ($0 - at).length }.min() ?? .infinity
        }
        if gripWay.map({ room($0) < 30 }) ?? true {
            let rooms = Self.gripWays.indices.map(room)
            gripWay = rooms.firstIndex { $0 >= 38 } ?? rooms.indices.max { rooms[$0] < rooms[$1] }
        }
        let at = spot + Self.gripWays[gripWay!] * Self.gripArm
        grip = Grip(spot: spot, at: Vec2(clamp(at.x, lo.x, hi.x), clamp(at.y, lo.y, hi.y)))
    }

    /// Where the last line runs on screen, which the grip keeps clear of.
    private var markOnScreen: [Vec2] {
        guard mode == .draw, case .line(let line) = markSteering?.what ?? lastMark?.what else { return [] }
        let each = max(1, line.points.count / 40)
        return stride(from: 0, to: line.points.count, by: each).compactMap { camera.project(line.points[$0].position, viewport) }
    }

    // MARK: Dragging it

    func beginNudge(_ finger: Vec2) {
        finishTouch()
        nudge = Nudge(finger: finger)
    }

    func moveNudge(_ finger: Vec2) {
        guard let n = nudge else { return }
        nudge!.waiting += (finger - n.finger) * Self.nudgeShare
        nudge!.finger = finger
    }

    /// Once for each picture, since finding what a line lies on takes a moment.
    func workOnNudge() {
        guard let way = nudge?.waiting, way != .zero else { return }
        nudge!.waiting = .zero
        if mode == .sculpt {
            nudgePull(by: way)
        } else if mode == .draw {
            nudgeMark(by: way)
        }
    }

    func endNudge() {
        guard nudge != nil else { return }
        workOnNudge()
        nudge = nil
        if mode == .sculpt { finishStroke() } else { endSteeringMark() }
    }

    /// The finger turned out to be the first of two.
    func cancelNudge() {
        guard let n = nudge else { return }
        nudge = nil
        if let hold = n.hold { putBack(hold) }
        if markSteering != nil, let mark = n.mark {
            switch mark.what {
            case .line: markSteering!.what = mark.what
            case .puff(let id): movePuff(id, to: mark.position)
            }
        }
        if mode == .sculpt { finishStroke() } else { endSteeringMark() }
    }

    /// Moves what was drawn last on screen. What lies on a shape goes on lying on it, what stands on
    /// the floor goes on standing there, and the rest stays as far away as it is.
    private func nudgeMark(by way: Vec2) {
        if markSteering == nil {
            guard !steersNext else { return }
            beginSteeringMark()
            nudge!.mark = nil
        }
        guard let what = markSteering?.what else { return }
        if nudge!.mark == nil || nudge!.mark!.camera != camera {
            nudge!.mark = markInPlace(what)
            nudge!.moved = .zero
        }
        nudge!.moved += way
        guard let mark = nudge!.mark, let shift = shift(of: mark, by: nudge!.moved) else { return }
        switch mark.what {
        case .line(let line):
            let moved = laid(line, shift, mark.lies)
            markSteering!.what = .line(moved)
            lineMesh = SculptMesh(Drawing(lines: [moved]).makeMesh())
        case .puff(let id):
            movePuff(id, to: mark.position + shift)
        }
    }

    func movePuff(_ id: ObjectID, to place: Vec3) {
        guard var object = document.scene[id] else { return }
        let old = object.transform.position
        object.transform.position = place
        if object.mirrors {
            // One that is alike on both sides stays in the middle, and one of two on its own side.
            if !document.scene.isPair(id) {
                object.transform.position.x = old.x
            } else if (place.x < 0) != (old.x < 0) || abs(place.x) <= Scene.middle {
                object.transform.position.x = old.x < 0 ? -2 * Scene.middle : 2 * Scene.middle
            }
        }
        var scene = document.scene
        scene[id] = object
        document.preview(scene)
    }

    /// Makes what is shown the outcome of the last step, and not one more step.
    ///
    /// - Parameter before: the scene as that step left it.
    func redoLastStep(from before: Scene) {
        let after = document.scene, meshes = document.meshes
        document.preview(before)
        document.undo()
        let changed = meshes.filter { document.meshes[$0.key] !== $0.value }.map { ArtDocument.Change.mesh($0.key, $0.value) }
        document.perform(.group(changed + [.scene(after)]))
    }

    private func markInPlace(_ what: LastMark.What) -> MarkInPlace? {
        guard let middle = steeredPlace else { return nil }
        var mark = MarkInPlace(what: what, camera: camera, middle: middle)
        if case .puff(let id) = what { mark.position = document.scene[id]?.transform.position ?? middle }
        guard sheet == nil, !(markSteering?.isLoose ?? false), linesStick else { return mark }
        let floor = document.scene.floor
        switch what {
        case .line(let line):
            mark.lies = line.points.map { p in
                guard let at = camera.project(p.position, viewport), let hit = paper(under: at), document.scene[hit.object] != nil else { return false }
                return (hit.position + hit.normal * (p.radius * 0.35) - p.position).length < p.radius * 1.2
            }
            if !mark.lies.contains(true), let floor, let low = line.points.min(by: { $0.position.y < $1.position.y }),
                abs(low.position.y - floor) < low.radius * 1.2
            {
                mark.foot = low.position
            }
        case .puff(let id):
            let box = bounds { $0 == id }
            if let floor, abs(box.min.y - floor) < box.size.y * 0.06 { mark.foot = Vec3(box.center.x, box.min.y, box.center.z) }
        }
        return mark
    }

    /// How far something goes in the world when it goes this far on screen.
    private func shift(of mark: MarkInPlace, by way: Vec2) -> Vec3? {
        if let foot = mark.foot, let at = camera.project(foot, viewport) {
            let ray = camera.ray(through: at + way, viewport)
            guard ray.direction.y < -1e-4 else { return nil }
            let distance = (foot.y - ray.origin.y) / ray.direction.y
            // Near the horizon a small step goes a very long way.
            guard distance > 0, distance < camera.distance * 3 else { return nil }
            return ray.at(distance) - foot
        }
        guard let at = camera.project(mark.middle, viewport) else { return nil }
        let ray = camera.ray(through: at + way, viewport)
        if let sheet {
            let facing = ray.direction.dot(sheet.normal)
            guard abs(facing) > 0.05 else { return nil }
            return ray.at((mark.middle - ray.origin).dot(sheet.normal) / facing) - mark.middle
        }
        return Pane(through: mark.middle, facing: camera).meet(ray).map { $0 - mark.middle }
    }

    /// A line moved to another place, where what lay on a shape is laid on it again.
    private func laid(_ line: Drawing.Line, _ shift: Vec3, _ lies: [Bool]) -> Drawing.Line {
        var new = line
        for i in new.points.indices { new.points[i].position += shift }
        guard lies.contains(true) else { return new }
        // How much nearer each place has to come to lie on what is under it now.
        var rises: [Float?] = new.points.indices.map { i in
            let p = new.points[i]
            guard lies[i], let at = camera.project(p.position, viewport), let hit = paper(under: at), document.scene[hit.object] != nil else { return nil }
            let rise = (hit.position + hit.normal * (p.radius * 0.35) - p.position).dot(camera.back)
            // What shows up far behind an edge is something else.
            return rise > -60 * camera.worldPerPoint(at: p.position, viewport) ? rise : nil
        }
        // The rest, such as a whisker sticking out, goes along with the nearest place that does.
        var last: Float?, since = Int.max / 2
        var before: [(rise: Float, away: Int)?] = []
        for r in rises {
            if let r { last = r; since = 0 } else { since += 1 }
            before.append(last.map { ($0, since) })
        }
        last = nil
        since = Int.max / 2
        for i in rises.indices.reversed() {
            if let r = rises[i] { last = r; since = 0; continue }
            since += 1
            rises[i] = if let b = before[i], last == nil || b.away <= since { b.rise } else { last }
        }
        for i in new.points.indices {
            guard let rise = rises[i], let at = camera.project(new.points[i].position, viewport) else { continue }
            new.points[i].position = camera.unproject(at, facingPlaneThrough: new.points[i].position + camera.back * rise, viewport)
        }
        return new
    }
}
