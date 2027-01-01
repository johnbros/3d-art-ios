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
    /// Went over the edge of what it was on, and hasn't come back.
    var isOffTheEdge = false
    var anchor: Vec3
    var radius: Float
    var needsMesh = true
    /// Since when the finger has been resting, and where.
    var rest: (since: Double, at: Vec2)?
    /// The finger rested at the end, so the line was pulled straight.
    var isStraight = false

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
        if line.followsSurface, let p = onSurface(point, line) { return p }
        // Off the edge, or never on anything: as far away as the line already is.
        return camera.unproject(point, facingPlaneThrough: line.places.last?.position ?? line.anchor, viewport)
    }

    private func onSurface(_ point: Vec2, _ line: LiveLine) -> Vec3? {
        guard let hit = paper(under: point) else { return nil }
        // Half sunk in, so it lies on the surface and doesn't float.
        let p = hit.position + hit.normal * (line.radius * 0.35)
        // What shows up far behind an edge is something else: a line doesn't dive down to it.
        if let last = line.places.last?.position, let from = line.trail.last {
            let step = max(1.5, (point - from).length) * camera.worldPerPoint(at: last, viewport)
            guard (last - p).dot(camera.back) < step * 25 else { return nil }
        }
        return p
    }

    /// A line that goes over the edge of something has just followed it steeply away. Seen from
    /// the side that is a kink, so the last stretch is eased to come off the surface gently.
    private func easeOffTheEdge() {
        guard let l = line, l.trail.count > 3 else { return }
        let scale = camera.worldPerPoint(at: l.places.last!.position, viewport)
        let depths = l.places.map { -$0.position.dot(camera.back) }
        let steps = zip(l.trail, l.trail.dropFirst()).map { max(1e-4, ($1 - $0).length * scale) }
        func slope(_ i: Int) -> Float { (depths[i] - depths[i - 1]) / steps[i - 1] }
        var start = l.places.count - 1
        while start > 1, slope(start) > 0.6 { start -= 1 }
        let length = steps[start...].reduce(0, +)
        guard length > 0 else { return }
        let first = max(0, slope(start))
        var along: Float = 0
        for i in (start + 1)..<l.places.count {
            along += steps[i - 1]
            let eased = depths[start] + first * (along - along * along / (2 * length))
            guard eased < depths[i] else { continue }
            let level = l.places[i].position + camera.back * (depths[i] - eased)
            line!.places[i].position = camera.unproject(l.trail[i], facingPlaneThrough: level, viewport)
        }
        line!.settled = []
        line!.settledCount = 0
    }

    // MARK: Drawing

    func beginLine(_ finger: Vec2) {
        finishTouch()
        var anchor = drawDepth ?? (sceneBounds.isEmpty ? Vec3.zero : sceneBounds.center)
        var followsSurface = false
        if let sheet {
            guard let p = onSheet(finger, sheet) else { return }
            anchor = p
        } else if let hit = paper(under: finger) {
            anchor = hit.position
            followsSurface = pen == .line
        }
        let radius = penRadius * camera.worldPerPoint(at: anchor, viewport)
        line = LiveLine(
            pen: pen, start: finger, finger: finger,
            path: StrokePath(start: finger, spacing: max(1.5, penRadius * 0.4)),
            followsSurface: followsSurface, anchor: anchor, radius: radius, before: document.scene)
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
            line = l
            return straighten()
        }
        let steps = l.path.move(to: finger)
        line = l
        extend(to: steps)
    }

    private func extend(to points: [Vec2]) {
        for point in points {
            if line!.followsSurface, sheet == nil, !line!.places.isEmpty {
                let isOff = onSurface(point, line!) == nil
                if isOff, !line!.isOffTheEdge { easeOffTheEdge() }
                line!.isOffTheEdge = isOff
            }
            guard let p = place(point, line!) else { continue }
            line!.trail.append(point)
            line!.places.append(.init(position: p, radius: line!.radius))
        }
        line!.needsMesh = true
    }

    /// Pulls the line straight, from where it began to the finger. On a surface it still follows
    /// the surface.
    private func straighten() {
        guard let l = line else { return }
        let way = l.finger - l.start, count = max(2, Int(way.length / 4))
        line!.trail = []
        line!.places = []
        line!.isOffTheEdge = false
        line!.settled = []
        line!.settledCount = 0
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
        if !l.isStraight {
            let steps = l.path.finish()
            line = l
            extend(to: steps)
            l = line!
        }
        line = nil
        lineMesh = nil
        guard let first = l.places.first else { return }
        // Coming back to the beginning closes the line.
        let length = zip(l.trail, l.trail.dropFirst()).reduce(Float(0)) { $0 + ($1.1 - $1.0).length }
        let isLoop = !l.isStraight && length > 80 && (l.finger - l.start).length < max(16, penRadius * 2.5)
        drawDepth = l.places.reduce(Vec3.zero) { $0 + $1.position } / Float(l.places.count)
        practiced.insert(.draw)
        if l.pen == .puff { return fill(l) }

        var points = l.isStraight && !l.followsSurface ? [first, l.places.last!] : Drawing.tidy(l.places)
        if isLoop, points.count > 3 { points.removeLast() }
        addLine(.init(points: points, color: penColor, isClosed: isLoop, isMirrored: mirrorsLines))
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

    private func addLine(_ new: Drawing.Line) {
        var scene = document.scene
        // Goes into the sketch in hand, or the last one, unless it has grown too big.
        func sketch(_ object: SceneObject?) -> SceneObject? {
            guard let object, case .drawing = object.content, object.isVisible, !object.isLocked,
                document.meshes[object.id]?.triangleCount ?? 0 < Self.sketchLimit
            else { return nil }
            return object
        }
        var object = sketch(activeObject) ?? scene.objects.reversed().lazy.compactMap(sketch).first
            ?? SceneObject(name: scene.freeName("Sketch"), mirrors: false, content: .drawing(Drawing()))
        guard case .drawing(var drawing) = object.content else { return }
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
        document.perform(.group([.mesh(object.id, SculptMesh(drawing.makeMesh())), .scene(scene)]))
        activeID = object.id
        isOnTwin = false
    }

    // MARK: Filling an outline

    private func fill(_ l: LiveLine) {
        let across = sheet?.across ?? camera.right, upward = sheet?.upward ?? camera.up
        let world = l.places.map(\.position)
        let middle = world.reduce(Vec3.zero, +) / Float(world.count)
        let outline = world.map { Vec2(($0 - middle).dot(across), ($0 - middle).dot(upward)) }
        let lo = world.map(\.x).min()!, hi = world.map(\.x).max()!
        puffs.append(PuffPlan(
            outline: outline, origin: middle, across: across, upward: upward, color: penColor, mirrors: mirrorsLines,
            isInTheMiddle: mirrorsLines && lo < 0 && hi > 0 && abs(lo + hi) < (hi - lo) * 0.5))
    }

    /// Hands over an outline to be filled, once.
    public func takePuff() -> PuffPlan? { puffs.isEmpty ? nil : puffs.removeFirst() }

    public func finishPuff(_ plan: PuffPlan, with built: (mesh: SculptMesh, transform: Transform)) {
        finishTouch()
        var object = SceneObject(
            name: document.scene.freeName("Puff"), transform: built.transform, mirrors: plan.mirrors, content: .mesh)
        if !plan.isInTheMiddle, abs(object.transform.position.x) <= Scene.middle { object.transform.position.x = Scene.middle * 2 }
        var scene = document.scene
        scene.objects.append(object)
        document.perform(.group([.mesh(object.id, built.mesh), .scene(scene)]))
        activeID = object.id
        isOnTwin = false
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
