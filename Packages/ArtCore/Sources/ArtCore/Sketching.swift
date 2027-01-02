import Foundation

/// What a finger leaves behind in draw mode.
public enum Pen: String, CaseIterable, Sendable {
    case line
    /// An outline that fills up into a rounded solid.
    case puff
    case erase
}

/// A flat place to draw on, standing in the scene.
public struct Sheet: Equatable, Sendable {
    public var center: Vec3
    public var across: Vec3
    public var upward: Vec3
    /// Half its width and height.
    public var size: Float

    public var normal: Vec3 { across.cross(upward) }
}

/// What says how near or far a line is.
public enum LineFooting: Equatable, Sendable {
    /// Nothing under it, so it stays as far away as the pane.
    case air
    /// Goes on from a line that is there already.
    case line
    /// Stands on the ground.
    case ground
    /// Lies flat on the ground.
    case floor
    /// Lies on what it touches.
    case surface
}

/// A line a finger is in the middle of.
struct LiveLine {
    var pen: Pen
    var start: Vec2
    var finger: Vec2
    var path: StrokePath
    /// Where it has been, on screen and in the world.
    var trail: [Vec2] = []
    var places: [Drawing.Point] = []
    /// Started on a surface, and follows it.
    var followsSurface: Bool
    /// A place where it touches a surface: in the world, on screen, and how much the surface
    /// faces the viewer there, from 1 to 0 at the edge.
    struct Touch {
        var position: Vec3
        var at: Vec2
        var facing: Float
        var object: ObjectID
    }
    /// The places since it last came onto a surface. Empty while it is in the air.
    var touches: [Touch] = []
    var lastTouch: Touch?
    /// Coming down on a surface: from how high, and how far along it is.
    var drop: (height: Float, along: Float)?
    var anchor: Vec3
    var footing: LineFooting
    /// How high the ground is, when there is ground under it.
    var level: Float?
    /// What it began on, when that was a shape.
    var ground: ObjectID?
    /// What it stays on while nothing else says how far away it is, and the view that faces.
    var pane: Pane
    var view: OrbitCamera
    /// Shapes the pane goes through. A line goes over the part that sticks out in front.
    var cut: Set<ObjectID> = []
    /// For a line on the ground, the lowest place it has been, which is where it stands.
    var foot: Vec2
    /// Where in `places` it last came off a surface.
    var airStart: Int?
    /// The other thumb has pushed it nearer or farther, by this much since a place was added.
    var isSteered = false
    var pushed: Float = 0
    var radius: Float
    var needsMesh = true
    /// Since when the finger has been resting, and where.
    var rest: (since: Double, at: Vec2)?
    /// The finger rested at the end, so the line was pulled straight.
    var isStraight = false
    var needsStraightening = false

    // Erasing.
    var before: Scene
    var erased: [ObjectID: SculptMesh] = [:]
    /// Where the eraser has been since the screen was last drawn.
    var swipes: [(Vec2, Vec2)] = []

    /// The older part of the line with only the points its shape needs, so a long line stays
    /// quick to show. Covers that many of `places`.
    var settled: [Drawing.Point] = []
    var settledCount = 0
}

/// What has been drawn in a row from one place, all on the same pane: a head, then a body, then an
/// arm. It stands on the lowest of it, so it can still come nearer when more is added below.
struct Figure {
    enum Member: Equatable {
        /// A line in a sketch, by its place in the list.
        case line(ObjectID, Int)
        case puff(ObjectID)
    }
    var camera: OrbitCamera
    var pane: Pane
    var members: [Member]
    /// Where on screen it is.
    var trail: [Vec2]
    /// Nothing else may have happened since.
    var revision: Int

    func isTouched(by places: [Vec2], within reach: Float) -> Bool {
        places.contains { p in trail.contains { ($0 - p).length < reach } }
    }

    /// How much closer the viewer is to one pane than to another that faces the same way.
    static func share(_ camera: OrbitCamera, _ pane: Pane, of other: Pane) -> Float {
        func away(_ p: Pane) -> Float { (camera.position - p.through).dot(p.normal) }
        return away(other) > 0 ? away(pane) / away(other) : 1
    }
}

/// Everything drawn so far comes nearer, looking the same from where the viewer is.
struct Approach {
    var figure: Figure
    var share: Float
}

/// Filling an outline takes a moment, so it is done away from the screen.
public struct PuffPlan: Sendable {
    var outline: [Vec2]
    var origin: Vec3
    var across: Vec3
    var upward: Vec3
    var color: PointColor
    var mirrors: Bool
    /// The shape crosses the middle, so both halves are made alike.
    var isInTheMiddle: Bool
    /// What it belongs to, and what has to come nearer with it.
    var figure: Figure?
    var approach: Approach?

    /// The slow part. Nil when the outline holds nothing to fill.
    public func build() -> (mesh: SculptMesh, transform: Transform)? {
        guard var mesh = Puff.inflate(outline, fullness: 0.8) else { return nil }
        mesh.colors = Array(repeating: color, count: mesh.positions.count)
        let turn = Quat(columns: across, upward, across.cross(upward))
        let place = Transform(position: origin, rotation: turn)
        guard isInTheMiddle else { return (SculptMesh(mesh), place) }
        let side = Fuse.Source(mesh: mesh, matrix: place.matrix)
        let parts = [side, Fuse.Source(mesh: mesh, matrix: .mirrorX * place.matrix)]
        guard let cell = Fuse.cellSize(for: parts, triangleLimit: 200_000),
            let whole = Fuse.fuse(parts, cell: cell, blend: 4)
        else { return (SculptMesh(mesh), place) }
        let middle = Vec3(0, whole.bounds.center.y, whole.bounds.center.z)
        return (SculptMesh(whole.transformed(by: Transform(position: middle * -1).matrix)), Transform(position: middle))
    }
}

extension SculptSession {
    public var isDrawing: Bool { line != nil }

    /// A new sketch starts once one has this many triangles, so a line is quick to add.
    private static let sketchLimit = 120_000

    // MARK: Where a pen touches

    /// The nearest surface that can be drawn on.
    private func paper(under point: Vec2) -> SceneHit? {
        let ray = camera.ray(through: point, viewport)
        let object = sceneHit(ray, throughLines: true)
        guard let floor = floorHit(ray), floor.distance < object?.distance ?? .infinity else { return object }
        return floor
    }

    private func onSheet(_ point: Vec2, _ sheet: Sheet) -> Vec3? {
        let ray = camera.ray(through: point, viewport), n = sheet.normal, facing = ray.direction.dot(n)
        // Seen from its edge, a sheet can't be drawn on.
        guard abs(facing) > 0.05 else { return nil }
        let distance = (sheet.center - ray.origin).dot(n) / facing
        return distance > 0 ? ray.at(distance) : nil
    }

    /// The place in the world for a place on screen, for a line under way.
    private func place(_ point: Vec2, _ line: LiveLine) -> Vec3? {
        if let sheet { return onSheet(point, sheet) }
        if line.followsSurface, let touch = onSurface(point, line) { return landed(touch.position, at: point, line) }
        return line.footing == .floor ? onGround(point, line) : inTheAir(point, line)
    }

    /// Half sunk into the ground the line began on.
    private func onGround(_ point: Vec2, _ line: LiveLine) -> Vec3? {
        let ray = camera.ray(through: point, viewport)
        guard ray.direction.y < -1e-4 else { return nil }
        let distance = ((line.level ?? line.anchor.y) + line.radius * 0.35 - ray.origin.y) / ray.direction.y
        // Near the horizon it runs off to nowhere useful.
        return distance > 0 && distance < camera.distance * 3 ? ray.at(distance) : nil
    }

    /// What is drawn on the ground stands on its lowest point, wherever it was begun, unless it is
    /// flatter than a circle lying there would look. Then it lies. Seen from here both look the
    /// same, so this can still change while it is drawn.
    private func settleOnGround() {
        guard let l = line, let first = l.trail.first else { return }
        if l.footing == .line {
            // Goes on from something, and so far down that what it goes on from must be standing nearer.
            guard let level = l.level, let low = l.trail.last, low.y > l.foot.y, let p = l.pane.meet(camera.ray(through: low, viewport)),
                p.y < level, let place = onGround(low, l)
            else { return }
            line!.foot = low
            return stand(on: place)
        }
        guard l.footing == .ground || l.footing == .floor else { return }
        var lo = first, hi = first
        for p in l.trail { lo = Vec2(min(lo.x, p.x), min(lo.y, p.y)); hi = Vec2(max(hi.x, p.x), max(hi.y, p.y)) }
        let foot = l.trail.max { $0.y < $1.y }!
        let isFlat = l.pen == .line && (hi - lo).length > 24 && hi.y - lo.y < 1.1 * sin(camera.pitch) * (hi.x - lo.x)
            && onGround(Vec2(foot.x, lo.y), l) != nil
        guard isFlat != (l.footing == .floor) || !isFlat && foot.y > l.foot.y else { return }
        line!.footing = isFlat ? .floor : .ground
        line!.foot = foot
        stand(on: isFlat ? nil : onGround(foot, l))
    }

    /// Puts the line under way on a pane through a place on the ground. From here it looks the same.
    private func stand(on place: Vec3?) {
        if let place { setPane(through: place) }
        guard let l = line else { return }
        for i in l.trail.indices {
            if let p = self.place(l.trail[i], l) { line!.places[i].position = p }
        }
        line!.settled = []
        line!.settledCount = 0
    }

    /// Off the edge, or never on anything: on the pane, and over what sticks out of it. Otherwise a
    /// line would vanish inside things.
    private func inTheAir(_ point: Vec2, _ line: LiveLine) -> Vec3? {
        let ray = camera.ray(through: point, viewport)
        guard let p = line.pane.meet(ray) else { return nil }
        guard line.pen == .line, linesStick, !line.followsSurface, !line.isSteered, let hit = paper(under: point),
            hit.distance < (p - ray.origin).length, document.scene[hit.object] == nil || line.cut.contains(hit.object)
        else { return p }
        return hit.position + hit.normal * (line.radius * 0.35)
    }

    /// Puts the pane somewhere else, facing the viewer as it does.
    private func setPane(through p: Vec3) {
        guard line != nil else { return }
        let pane = Pane(through: p, facing: camera)
        line!.pane = pane
        line!.view = camera
        line!.cut = Set(document.scene.objects.filter { object in
            guard object.isVisible else { return false }
            let box = bounds { $0 == object.id }
            guard !box.isEmpty else { return false }
            let half = box.size * 0.5, n = pane.normal
            return abs((box.center - p).dot(n)) < abs(half.x * n.x) + abs(half.y * n.y) + abs(half.z * n.z)
        }.map(\.id))
    }

    // MARK: What a line starts from

    /// How near an old line has to be for a new one to go on at the same depth, in points.
    private static let neighborhood: Float = 60

    /// The place on any drawn line that is nearest on screen.
    private func drawnPlace(near point: Vec2, within reach: Float) -> Vec3? {
        var best: (away: Float, place: Vec3)?
        for object in document.scene.objects where object.isVisible {
            guard case .drawing(let drawing) = object.content else { continue }
            let places = document.scene.places(of: object.id)
            for line in drawing.lines {
                for matrix in line.isMirrored ? places + places.map({ $0 * .mirrorX }) : places {
                    var last: (at: Vec2, p: Vec3)?
                    for p in line.points {
                        let world = matrix.transformPoint(p.position)
                        guard let at = camera.project(world, viewport) else { last = nil; continue }
                        let from = last ?? (at, world), way = at - from.at, l = way.dot(way)
                        let t = l > 0 ? clamp((point - from.at).dot(way) / l, 0, 1) : 0
                        let away = (from.at + way * t - point).length
                        if away < best?.away ?? reach { best = (away, mix(from.p, world, t)) }
                        last = (at, world)
                    }
                }
            }
        }
        return best?.place
    }

    /// Whether a place has nothing right behind it.
    private func hovers(_ p: Vec3) -> Bool {
        guard let at = camera.project(p, viewport), let hit = paper(under: at) else { return true }
        return (p - hit.position).dot(camera.back) > 3 * penRadius * camera.worldPerPoint(at: p, viewport)
    }

    /// Decides what a new line goes by, and how far away that is.
    private func footing(at finger: Vec2) -> (is: LineFooting, at: Vec3, level: Float?, on: ObjectID?) {
        guard linesStick || pen == .erase else { return (.air, depthOfNext, nil, nil) }
        let hit = paper(under: finger)
        // Things come first. What is only there to stand in front of gives way to a drawing in the
        // air that is being continued.
        let isBackdrop = hit.map { document.scene[$0.object]?.isLocked ?? true } ?? true
        let isGround = document.scene.floor != nil && isBackdrop && (hit?.normal.y ?? 0) > 0.95
        if isBackdrop, let p = drawnPlace(near: finger, within: Self.neighborhood), hovers(p) {
            let point = camera.worldPerPoint(at: p, viewport)
            let isInFront = hit.map { (p - $0.position).dot(camera.back) > 0 } ?? true
            // Beside the foot of something drawn, the ground itself is the better guess.
            if isInFront, !isGround || p.y - hit!.position.y > 25 * point {
                return (.line, p, isGround ? hit!.position.y : document.scene.floor, nil)
            }
        }
        guard let hit else { return (.air, depthOfNext, nil, nil) }
        return isGround && !Pane(through: .zero, facing: camera).isLevel
            ? (.ground, hit.position, hit.position.y, nil) : (.surface, hit.position, nil, hit.object)
    }

    /// How near or far a line goes that starts in the air.
    var depthOfNext: Vec3 { drawDepth ?? (sceneBounds.isEmpty ? .zero : sceneBounds.center) }

    private func onSurface(_ point: Vec2, _ line: LiveLine) -> LiveLine.Touch? {
        guard let hit = paper(under: point) else { return nil }
        // Half sunk in, so it lies on the surface and doesn't float.
        let p = hit.position + hit.normal * (line.radius * 0.35)
        // What shows up far behind an edge is something else: a line doesn't dive down to it.
        if let last = line.lastTouch {
            let step = max(1.5, (point - last.at).length) * camera.worldPerPoint(at: last.position, viewport)
            let drop = (last.position - p).dot(camera.back)
            guard drop < step * 25 else { return nil }
            // Once it is in the air it stays there, like a rope, until it gets to something nearer, or
            // to something it is level with. There is always something farther behind.
            if line.airStart != nil, line.touches.isEmpty, drop > 0, hit.object != last.object, !line.cut.contains(hit.object) {
                return nil
            }
        }
        return .init(position: p, at: point, facing: hit.normal.dot(camera.back), object: hit.object)
    }

    /// How many points of screen a line takes to come down on a surface again.
    private static let landing: Float = 24

    /// A line that was in the air comes down over a short way, not straight down.
    private func landed(_ p: Vec3, at point: Vec2, _ line: LiveLine) -> Vec3 {
        guard let drop = line.drop, let from = line.trail.last else { return p }
        let left = 1 - (drop.along + (point - from).length) / Self.landing
        return left > 0 ? p + camera.back * (drop.height * left * left) : p
    }

    /// A line that goes over the edge of something has just followed it as it curves away. Seen
    /// from the side that is a kink, so the last stretch is eased to come off gently.
    private func easeOffTheEdge() {
        guard let l = line, l.touches.count > 3 else { return }
        let points = l.touches, count = points.count, offset = l.places.count - count
        var start = count - 1, earlier = count - 1, length: Float = 0, window: Float = 0
        // Back to where it begins to curve away. Flat ground seen from low down is steep as
        // well, but doesn't curve, and stays as it is.
        while start > 0, points[start].facing < 0.78, length < 60 {
            while earlier > 0, window < 10 {
                window += (points[earlier].at - points[earlier - 1].at).length
                earlier -= 1
            }
            guard points[earlier].facing > points[start].facing + 0.03 else { break }
            let step = (points[start].at - points[start - 1].at).length
            length += step
            window -= step
            start -= 1
        }
        guard start < count - 1, length > 0 else { return }
        func depth(_ i: Int) -> Float { -points[i].position.dot(camera.back) }
        let before = max(0, start - 1), gap = (points[start].at - points[before].at).length
        let slope = gap > 0 ? max(0, (depth(start) - depth(before)) / gap) : 0
        var along: Float = 0
        for i in (start + 1)..<count {
            along += (points[i].at - points[i - 1].at).length
            let eased = depth(start) + slope * (along - along * along / (2 * length)), now = points[i].position
            // Along its own line of sight, so that from here nothing moves.
            guard eased < depth(i), let at = camera.project(now, viewport) else { continue }
            line!.places[offset + i].position = camera.unproject(
                at, facingPlaneThrough: now + camera.back * (depth(i) - eased), viewport)
        }
        line!.settled = []
        line!.settledCount = 0
    }

    // MARK: Drawing

    func beginLine(_ finger: Vec2) {
        finishTouch()
        var (footing, anchor, level, ground) = footing(at: finger)
        if let sheet {
            guard let p = onSheet(finger, sheet) else { return }
            (footing, anchor, level, ground) = (.air, p, nil, nil)
        }
        let radius = penRadius * camera.worldPerPoint(at: anchor, viewport)
        line = LiveLine(
            pen: pen, start: finger, finger: finger,
            path: StrokePath(start: finger, spacing: max(1.5, penRadius * 0.4)),
            followsSurface: footing == .surface && pen == .line, anchor: anchor, footing: footing,
            level: level, ground: ground,
            pane: Pane(through: anchor, facing: camera), view: camera, foot: finger, radius: radius, before: document.scene)
        setPane(through: anchor)
        if pen == .erase { line!.swipes = [(finger, finger)] } else { extend(to: [finger]) }
    }

    func moveLine(_ finger: Vec2) {
        guard var l = line else { return }
        let last = l.finger
        l.finger = finger
        if let rest = l.rest, (finger - rest.at).length > 4 { l.rest = nil }
        if l.pen == .erase {
            l.swipes.append((last, finger))
            line = l
            return
        }
        if l.isStraight {
            l.needsStraightening = true
            line = l
            return
        }
        let steps = l.path.move(to: finger)
        line = l
        extend(to: steps)
    }

    private func extend(to points: [Vec2]) {
        for point in points {
            let p: Vec3?
            if sheet == nil, line!.followsSurface, let touch = onSurface(point, line!) {
                if line!.touches.isEmpty, let last = line!.places.last {
                    if let start = line!.airStart { reach(to: touch.position, from: start) }
                    line!.drop = (max(0, (last.position - touch.position).dot(camera.back)), 0)
                }
                p = landed(touch.position, at: point, line!)
                if let from = line!.trail.last { line!.drop?.along += (point - from).length }
                line!.touches.append(touch)
                line!.lastTouch = touch
            } else if sheet == nil {
                if !line!.touches.isEmpty {
                    easeOffTheEdge()
                    line!.airStart = line!.places.count - 1
                    setPane(through: line!.places.last!.position)
                }
                line!.touches = []
                if line!.view != camera {
                    // What is there already stays where it is.
                    setPane(through: line!.places.last?.position ?? line!.anchor)
                    if line!.footing != .surface { line!.footing = .air }
                }
                p = place(point, line!)
            } else {
                p = place(point, line!)
            }
            guard let p else { continue }
            line!.pushed = 0
            line!.trail.append(point)
            line!.places.append(.init(position: p, radius: line!.radius))
        }
        settleOnGround()
        line!.needsMesh = true
    }

    /// Slopes the part of a line that is in the air, so that it gets to something nearer bit by bit
    /// and not all at once. From here nothing moves.
    private func reach(to goal: Vec3, from start: Int, evenBack: Bool = false) {
        guard let l = line, let last = l.places.last else { return }
        let rise = (goal - last.position).dot(camera.back)
        guard evenBack || rise > 0 else { return }
        var along: [Float] = [0]
        for i in (start + 1)..<max(start + 1, l.places.count) { along.append(along.last! + (l.trail[i] - l.trail[i - 1]).length) }
        guard let length = along.last, length > 0 else { return }
        for i in start..<l.places.count {
            line!.places[i].position = camera.unproject(
                l.trail[i], facingPlaneThrough: l.places[i].position + camera.back * (rise * along[i - start] / length), viewport)
        }
        line!.settled = []
        line!.settledCount = 0
    }

    /// Pulls the line straight, from where it began to the finger. On a surface it still follows
    /// the surface.
    private func straighten() {
        guard let l = line else { return }
        let way = l.finger - l.start, count = max(2, Int(way.length / 4))
        line!.needsStraightening = false
        line!.trail = []
        line!.places = []
        line!.touches = []
        line!.lastTouch = nil
        line!.drop = nil
        line!.settled = []
        line!.settledCount = 0
        if l.isSteered {
            // From as far away as it began to as far away as it is now.
            for i in 0...count {
                let t = Float(i) / Float(count), at = l.start + way * t
                var pane = l.pane
                pane.through = mix(l.anchor, pane.through, t)
                guard let p = pane.meet(camera.ray(through: at, viewport)) else { continue }
                line!.trail.append(at)
                line!.places.append(.init(position: p, radius: l.radius))
            }
            line!.needsMesh = true
            return
        }
        extend(to: (0...count).map { l.start + way * (Float($0) / Float(count)) })
    }

    func endLine() {
        if line?.pen == .erase { erase() }
        guard var l = line else { return }
        if l.pen == .erase {
            line = nil
            guard !l.erased.isEmpty else { return }
            var scene = document.scene
            for (id, _) in l.erased where scene[id].map({ $0.content == .drawing(Drawing()) }) == true {
                scene[id] = nil
                document.preview(nil, of: id)
            }
            document.preview(scene)
            document.keepPreview(since: l.before, meshes: l.erased)
            keepActiveObject()
            return
        }
        if l.needsStraightening {
            straighten()
            l = line!
        }
        if !l.isStraight {
            let steps = l.path.finish()
            line = l
            extend(to: steps)
            l = line!
        }
        let (figure, approach) = joinFigure(&l)
        line = l
        // An end that touches another line meets it, and doesn't only seem to from here.
        if l.pen == .line, sheet == nil, linesStick, !l.isSteered, l.touches.isEmpty, l.places.count > 1,
            // Two of one figure are on the same pane already.
            l.footing != .ground && l.footing != .line || figure?.members.isEmpty ?? true,
            let goal = drawnPlace(near: l.finger, within: 14)
        {
            if l.footing == .air, !l.followsSurface {
                let rise = (goal - l.places.last!.position).dot(camera.back)
                for i in l.places.indices {
                    line!.places[i].position = camera.unproject(
                        l.trail[i], facingPlaneThrough: l.places[i].position + camera.back * rise, viewport)
                }
            } else {
                reach(to: goal, from: l.airStart ?? 0, evenBack: true)
            }
            l = line!
        }
        line = nil
        lineMesh = nil
        guard let first = l.places.first else { return }
        // Coming back to the beginning closes the line.
        let length = zip(l.trail, l.trail.dropFirst()).reduce(Float(0)) { $0 + ($1.1 - $1.0).length }
        let isLoop = !l.isStraight && length > 80 && (l.finger - l.start).length < max(16, penRadius * 2.5)
        if linesStick { drawDepth = l.places.last!.position }
        practiced.insert(.draw)
        if l.pen == .puff { return fill(l, figure, approach) }

        wantsNext = false
        var points = l.isStraight && !l.followsSurface ? [first, l.places.last!] : Drawing.tidy(l.places)
        if isLoop, points.count > 3 { points.removeLast() }
        let member = addLine(.init(points: points, color: penColor, isClosed: isLoop, isMirrored: mirrorsLines), approach)
        keep(figure, with: member, l)
    }

    /// Decides whether a stroke belongs with what was drawn just before, and which of them has to
    /// come nearer so that both are on one pane.
    private func joinFigure(_ l: inout LiveLine) -> (Figure?, Approach?) {
        guard sheet == nil, linesStick, !mirrorsLines, !l.isSteered, l.view == camera, l.pen != .erase else { return (nil, nil) }
        let old = figure.flatMap { $0.revision == document.revision && $0.camera == camera ? $0 : nil }
        guard l.footing == .ground || l.footing == .line else {
            // Something on it goes where it goes. Anything else has nothing to do with it.
            return (old, nil)
        }
        let isLoop = l.pen == .puff || (l.finger - l.start).length < 24
        let ends = isLoop ? l.trail : [l.trail.first, l.trail.last].compactMap(\.self)
        guard let old, old.isTouched(by: ends, within: 20 + penRadius) else {
            return (Figure(camera: camera, pane: l.pane, members: [], trail: [], revision: 0), nil)
        }
        var all = old
        let share = Figure.share(camera, l.pane, of: old.pane)
        if share < 0.999 {
            all.pane = l.pane
            return (all, Approach(figure: old, share: share))
        }
        let eye = camera.position
        for i in l.places.indices {
            l.places[i].position = eye + (l.places[i].position - eye) / share
            l.places[i].radius /= share
        }
        l.pane = old.pane
        return (all, nil)
    }

    private func keep(_ figure: Figure?, with member: Figure.Member, _ l: LiveLine) {
        guard var figure else { return self.figure = nil }
        let stands = l.footing == .ground || l.footing == .line
        if stands || l.ground.map({ figure.members.contains(.puff($0)) }) == true { figure.members.append(member) }
        if stands { figure.trail += l.trail }
        figure.revision = document.revision
        self.figure = figure
    }

    /// Brings a figure nearer. Returns the sketches whose lines changed.
    private func bring(_ approach: Approach?, in scene: inout Scene) -> Set<ObjectID> {
        guard let approach else { return [] }
        var changed = Set<ObjectID>()
        let eye = approach.figure.camera.position, k = approach.share
        for member in approach.figure.members {
            switch member {
            case .puff(let id):
                guard var t = scene[id]?.transform else { continue }
                t.position = eye + (t.position - eye) * k
                t.scale *= k
                scene[id]?.transform = t
            case .line(let id, let i):
                guard case .drawing(var drawing) = scene[id]?.content, drawing.lines.indices.contains(i) else { continue }
                let out = scene.worldMatrix(of: id), back = out.affineInverse
                for n in drawing.lines[i].points.indices {
                    let p = out.transformPoint(drawing.lines[i].points[n].position)
                    drawing.lines[i].points[n].position = back.transformPoint(eye + (p - eye) * k)
                    drawing.lines[i].points[n].radius *= k
                }
                scene[id]?.content = .drawing(drawing)
                changed.insert(id)
            }
        }
        return changed
    }

    func cancelLine() {
        guard let l = line else { return }
        line = nil
        lineMesh = nil
        for (id, mesh) in l.erased { document.preview(mesh, of: id) }
        if !l.erased.isEmpty { document.preview(l.before) }
    }

    /// A tap leaves a dot, which is how eyes are made.
    func dot(at point: Vec2) {
        guard pen != .puff else { return }
        beginLine(point)
        endLine()
    }

    @discardableResult
    func addLine(_ new: Drawing.Line, _ approach: Approach? = nil) -> Figure.Member {
        var scene = document.scene
        let moved = bring(approach, in: &scene)
        // Goes into the sketch in hand, or the last one, unless it has grown too big.
        func sketch(_ object: SceneObject?) -> SceneObject? {
            guard let object, case .drawing = object.content, object.isVisible, !object.isLocked,
                document.meshes[object.id]?.triangleCount ?? 0 < Self.sketchLimit
            else { return nil }
            return object
        }
        var object = sketch(scene[activeID]) ?? scene.objects.reversed().lazy.compactMap(sketch).first
            ?? SceneObject(name: scene.freeName("Sketch"), mirrors: false, content: .drawing(Drawing()))
        guard case .drawing(var drawing) = object.content else { return .puff(object.id) }
        // The sketch may have been moved since it was begun.
        let inside = scene.worldMatrix(of: object.id).affineInverse
        let scale = scene[object.id] == nil ? 1 : inside.transformVector(Vec3(1, 1, 1).normalized()).length
        var line = new
        if line.isMirrored, scene[object.id] != nil, scene.worldMatrix(of: object.id) != .identity {
            // The other side is the world's, not the sketch's, so both lines are written down.
            line.isMirrored = false
            var twin = line
            twin.points = line.points.map { .init(position: inside.transformPoint($0.position.mirroredX), radius: $0.radius * scale) }
            drawing.lines.append(twin)
        }
        if scene[object.id] != nil {
            line.points = line.points.map { .init(position: inside.transformPoint($0.position), radius: $0.radius * scale) }
        }
        drawing.lines.append(line)
        object.content = .drawing(drawing)
        scene[object.id] = object
        document.perform(.group(meshes(of: moved.union([object.id]), in: scene) + [.scene(scene)]))
        activeID = object.id
        isOnTwin = false
        lastMark = LastMark(what: .line(new), center: new.center, revision: document.revision, approach: approach)
        return .line(object.id, drawing.lines.count - 1)
    }

    private func meshes(of sketches: Set<ObjectID>, in scene: Scene) -> [ArtDocument.Change] {
        sketches.compactMap { id in
            guard case .drawing(let drawing) = scene[id]?.content else { return nil }
            return .mesh(id, SculptMesh(drawing.makeMesh()))
        }
    }

    // MARK: Filling an outline

    private func fill(_ l: LiveLine, _ figure: Figure?, _ approach: Approach?) {
        var figure = figure
        figure?.trail += l.trail
        let across = sheet?.across ?? l.pane.across, upward = sheet?.upward ?? l.pane.upward
        let world = l.places.map(\.position)
        let middle = world.reduce(Vec3.zero, +) / Float(world.count)
        let outline = world.map { Vec2(($0 - middle).dot(across), ($0 - middle).dot(upward)) }
        let lo = world.map(\.x).min()!, hi = world.map(\.x).max()!
        puffs.append(PuffPlan(
            outline: outline, origin: middle, across: across, upward: upward, color: penColor, mirrors: mirrorsLines,
            isInTheMiddle: mirrorsLines && lo < 0 && hi > 0 && abs(lo + hi) < (hi - lo) * 0.5,
            figure: figure, approach: approach))
    }

    /// Hands over an outline to be filled, once.
    public func takePuff() -> PuffPlan? { puffs.isEmpty ? nil : puffs.removeFirst() }

    public func finishPuff(_ plan: PuffPlan, with built: (mesh: SculptMesh, transform: Transform)) {
        finishTouch()
        var object = SceneObject(
            name: document.scene.freeName("Puff"), transform: built.transform, mirrors: plan.mirrors, content: .mesh)
        if !plan.isInTheMiddle, abs(object.transform.position.x) <= Scene.middle { object.transform.position.x = Scene.middle * 2 }
        var scene = document.scene
        // Unless something else has happened while it was filling up.
        let moved = plan.approach?.figure.revision == document.revision ? bring(plan.approach, in: &scene) : []
        scene.objects.append(object)
        document.perform(.group(meshes(of: moved, in: scene) + [.mesh(object.id, built.mesh), .scene(scene)]))
        figure = plan.figure
        figure?.members.append(.puff(object.id))
        figure?.revision = document.revision
        activeID = object.id
        isOnTwin = false
        wantsNext = false
        lastMark = LastMark(what: .puff(object.id), center: object.transform.position, revision: document.revision)
    }

    // MARK: Erasing

    /// Half the width of what gets erased on screen.
    private var eraserRadius: Float { max(12, penRadius * 2.2) }

    private func erase() {
        guard let swipes = line?.swipes, !swipes.isEmpty else { return }
        line!.swipes = []
        let camera = camera, viewport = viewport, reach = eraserRadius
        for object in document.scene.objects where object.isVisible && !object.isLocked {
            guard case .drawing(let drawing) = object.content else { continue }
            let places = document.scene.places(of: object.id)
            func isCovered(_ p: Vec3) -> Bool {
                places.contains { matrix in
                    guard let at = camera.project(matrix.transformPoint(p), viewport) else { return false }
                    return swipes.contains { a, b in
                        let ab = b - a, l = ab.dot(ab)
                        let t = l > 0 ? clamp((at - a).dot(ab) / l, 0, 1) : 0
                        return (a + ab * t - at).length < reach
                    }
                }
            }
            let left = drawing.erased(where: isCovered)
            guard left != drawing else { continue }
            if line!.erased[object.id] == nil { line!.erased[object.id] = document.meshes[object.id] }
            var scene = document.scene
            scene[object.id]?.content = .drawing(left)
            document.preview(scene)
            document.preview(SculptMesh(left.makeMesh()), of: object.id)
        }
    }

    // MARK: Every frame

    /// How long a finger rests at the end of a line to pull it straight.
    private static let restTime = 0.5

    func workOnLine(time: Double) {
        guard let l = line else { return }
        if l.pen == .erase { return erase() }
        if l.needsStraightening { straighten() }
        if l.pen == .line, !l.isStraight, (l.finger - l.start).length > 40 {
            if let rest = l.rest {
                if time - rest.since > Self.restTime {
                    line!.isStraight = true
                    snapCount += 1
                    straighten()
                }
            } else {
                line!.rest = (time, l.finger)
            }
        }
        guard line!.needsMesh else { return }
        line!.needsMesh = false
        let places = line!.places, loose = 200
        if places.count - line!.settledCount > 2 * loose {
            let end = places.count - loose
            line!.settled += Drawing.thinned(Array(places[line!.settledCount..<end]))
            line!.settledCount = end
        }
        var points = line!.settled + places[line!.settledCount...]
        // The steadied line trails behind. Show it reaching the finger all the same.
        if !line!.isStraight, let tip = place(line!.finger, line!) { points.append(.init(position: tip, radius: line!.radius)) }
        var shown = Drawing.Line(points: points, color: penColor, isMirrored: mirrorsLines)
        if l.pen == .puff {
            for i in shown.points.indices { shown.points[i].radius = 2.5 * camera.worldPerPoint(at: l.anchor, viewport) }
        }
        lineMesh = SculptMesh(Drawing(lines: [shown]).makeMesh())
    }

    // MARK: The sheet

    /// Puts a flat sheet up, facing the viewer, and turns to look straight at it. Putting it
    /// away leaves the view where it is.
    public func showSheet(_ isOn: Bool) {
        finishTouch()
        guard isOn, sheet == nil else {
            if !isOn { sheet = nil }
            return
        }
        // Nearly from the front means from the front, so both sides of a face come out alike.
        func settle(_ v: Float) -> Float {
            let quarter: Float = .pi / 2, near = (v / quarter).rounded() * quarter
            return abs(v - near) < 0.62 ? near : v
        }
        var view = camera
        view.yaw = settle(camera.yaw)
        view.pitch = abs(camera.pitch) < 0.62 ? 0 : settle(camera.pitch)
        let box = sceneBounds
        let center = drawDepth ?? (box.isEmpty ? .zero : box.center)
        sheet = Sheet(
            center: center, across: view.right, upward: view.up,
            size: max(box.isEmpty ? 0 : box.radius * 1.4, camera.worldPerPoint(at: center, viewport) * 200))
        fly(to: view)
    }

    // MARK: Turning lines into clay

    /// The sketch to turn into clay: the one in hand, or else the last one that can be seen.
    private var sketchForClay: SceneObject? {
        ([activeObject].compactMap(\.self) + document.scene.objects.reversed()).first {
            if case .drawing = $0.content { $0.isVisible && !$0.isLocked } else { false }
        }
    }

    /// A plan to turn the sketch in hand into one skin. Nil when there is no sketch.
    public func planClay() -> JoinPlan? {
        finishTouch()
        guard let object = sketchForClay, let mesh = document.meshes[object.id] else { return nil }
        return JoinPlan(
            objects: [object.id], parts: [(mesh.snapshot(), document.scene.places(of: object.id))],
            revision: document.revision)
    }

    public var hasSketch: Bool { sketchForClay != nil }
}
