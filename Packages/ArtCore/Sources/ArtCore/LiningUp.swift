import Foundation

/// How a shape in hand sits with another one, once it has clicked into line with it.
public struct Lineup: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Resting on it, hanging right under it, or side by side.
        case onTop, under, touching
        /// One side, or the top or bottom, is exactly where the other's is.
        case level
        case middle
        case floor
    }
    public var kind: Kind
    /// Empty for the floor.
    public var name: String
}

/// Another shape that one in hand can line up with.
struct Neighbor {
    var name: String
    var box: Bounds
    var isLocked = false
}

extension SculptSession {
    /// How near counts as meant, in points on screen.
    private static let lineSlack: Float = 6

    /// Outlines of what the shape in hand has clicked into line with, on screen.
    public var guides: [[Vec2]] {
        guard let move else { return [] }
        return move.lines.compactMap { rectangle in
            let corners = rectangle.compactMap { camera.project($0, viewport) }
            return corners.count == 4 ? corners : nil
        }
    }

    /// How high on screen the floor is, while it is seen exactly from the side and so can't be seen.
    public var groundLine: Float? {
        guard camera.isFlat, abs(camera.pitch) < 1e-3, let floor = document.scene.floor else { return nil }
        return camera.project(Vec3(camera.target.x, floor, camera.target.z), viewport)?.y
    }

    /// Everything that shows apart from the one in hand.
    func neighbors(of id: ObjectID) -> [Neighbor] {
        document.scene.objects.flatMap { object -> [Neighbor] in
            guard object.id != id, object.isVisible, object.light == nil, document.meshes[object.id] != nil else { return [] }
            let all = (0..<(object.repeats?.count ?? 1)).map { copy in
                Neighbor(name: object.name, box: extent(object.id, object.repeats?.transform(copy, of: object.transform) ?? object.transform),
                    isLocked: object.isLocked)
            }
            return all + (document.scene.isPair(object.id) ? all.map { Neighbor(name: $0.name, box: $0.box.mirroredX, isLocked: $0.isLocked) } : [])
        }
    }

    /// The box around a shape as it stands. Exact, where the one around its turned bounds can
    /// be too big.
    func extent(_ id: ObjectID, _ t: Transform) -> Bounds {
        guard let bounds = document.meshes[id]?.bounds else { return .empty }
        let middle = document.scene[id]?.parent == nil || document.scene[id]?.repeats != nil ? t.matrix.transformPoint(bounds.center)
            : document.scene.worldMatrix(of: id).transformPoint(bounds.center)
        let q = t.rotation
        // Nothing to measure when it is turned by quarters.
        let isSquare = (0..<3).allSatisfy { axis in
            let way = q.rotate(Self.axis(axis))
            return max(abs(way.x), abs(way.y), abs(way.z)) > 0.99999
        }
        if isSquare {
            let half = q.rotate(bounds.size * t.scale * 0.5)
            let size = Vec3(abs(half.x), abs(half.y), abs(half.z))
            return Bounds(min: middle - size, max: middle + size)
        }
        func far(_ way: Vec3) -> Float { reach(id, t, along: way) }
        return Bounds(
            min: middle - Vec3(far(Vec3(-1, 0, 0)), far(Vec3(0, -1, 0)), far(Vec3(0, 0, -1))),
            max: middle + Vec3(far(Vec3(1, 0, 0)), far(Vec3(0, 1, 0)), far(Vec3(0, 0, 1))))
    }

    /// The flat plane a drag stays in, for something that isn't resting on what is behind the
    /// finger. Without one, a ceiling would jump to the floor far below it, and a finger can't say
    /// how near or far it means. So one direction never changes: the depth, or, looking down, the
    /// height.
    func planeForDragging(_ m: LiveMove) -> Vec3? {
        guard let floor = m.before.floor else { return nil }
        let back = camera.back
        let plane = abs(back.y) > 0.75 ? Vec3(0, 1, 0) : abs(back.x) > abs(back.z) ? Vec3(1, 0, 0) : Vec3(0, 0, 1)
        if !sticks || mode == .animate || activeObject?.light != nil { return plane }
        // From above it is plain to see what it would stand on, and straight from one side it isn't.
        if m.footing != nil, !camera.isFlat || plane.y == 1 { return nil }
        if camera.isFlat { return plane }
        // Hung on a wall, it is carried along the wall.
        let foot = Vec3(m.pivot.x, max(m.box.min.y, floor), m.pivot.z)
        guard let at = camera.project(foot, viewport), let hit = supportHit(camera.ray(through: at, viewport), skipping: m.object)
        else { return plane }
        let near = Vec3(repeating: 0.03)
        let isCarried = Bounds(min: m.box.min - near, max: m.box.max + near).distanceSquared(to: hit.position) == 0
        return isCarried ? nil : plane
    }

    /// Where a finger points on a plane through a place.
    func place(under finger: Vec2, on plane: Vec3, through middle: Vec3) -> Vec3? {
        let ray = camera.ray(through: finger, viewport), along = ray.direction.dot(plane)
        guard abs(along) > 0.05 else { return nil }
        let distance = (middle - ray.origin).dot(plane) / along
        return distance > 0 ? ray.at(distance) : nil
    }

    /// Changes a move a little where that brings the shape exactly into line with another one:
    /// on top of it, against it, or level with it.
    ///
    /// - Parameter axes: the directions that may change.
    func linedUp(_ offset: Vec3, along axes: [Int], _ m: inout LiveMove) -> Vec3 {
        guard sticks, m.before.floor != nil, !m.isTwin, mode == .shapes else { return offset }
        let point = camera.worldPerPoint(at: m.pivot, viewport), slack = Self.lineSlack * point
        var offset = offset, found: [Int: (lineup: Lineup, at: Float, box: Bounds)] = [:]
        // Height last, when it is clear what is underneath.
        for axis in axes.sorted(by: { ($0 == 1 ? 3 : $0) < ($1 == 1 ? 3 : $1) }) {
            let box = Bounds(min: m.box.min + offset, max: m.box.max + offset)
            var best: (cost: Float, step: Float)?
            func consider(_ kind: Lineup.Kind, _ mine: Float, _ theirs: Float, _ other: Neighbor, cost: Float) {
                let step = theirs - mine
                // Under the floor is no place to be.
                if axis == 1, let floor = m.before.floor, box.min.y + step < floor - 1e-3 { return }
                guard abs(step) < slack, abs(step) + cost * point < best?.cost ?? .infinity else { return }
                best = (abs(step) + cost * point, step)
                found[axis] = (Lineup(kind: kind, name: other.name), theirs, other.box)
            }
            for other in m.neighbors {
                // Side by side or one over the other, rather than merely passing at a distance.
                let isFacing = (0..<3).allSatisfy {
                    $0 == axis || box.min[$0] < other.box.max[$0] - 1e-3 && box.max[$0] > other.box.min[$0] + 1e-3
                }
                if isFacing {
                    consider(axis == 1 ? .onTop : .touching, box.min[axis], other.box.max[axis], other, cost: 0)
                    consider(axis == 1 ? .under : .touching, box.max[axis], other.box.min[axis], other, cost: 0)
                }
                // Far apart nobody would mean it, and in a full room there is always something.
                let gap = pointwiseMax(pointwiseMax(box.min - other.box.max, other.box.min - box.max), .zero).length
                guard gap < 0.7 * max(box.radius, other.box.radius) else { continue }
                consider(.level, box.min[axis], other.box.min[axis], other, cost: 1)
                consider(.level, box.max[axis], other.box.max[axis], other, cost: 1)
                // As high as the top of a wall, before it reaches that far.
                if axis == 1, !isFacing { consider(.level, box.min.y, other.box.max.y, other, cost: 1) }
                if axis != 1 { consider(.middle, box.center[axis], other.box.center[axis], other, cost: 2) }
            }
            if axis == 1, let floor = m.before.floor {
                consider(.floor, box.min.y, floor, Neighbor(name: "", box: Bounds(min: box.min, max: box.max)), cost: 0.5)
            }
            if let best { offset[axis] += best.step }
            note("line\(axis)", found[axis].map { "\($0.lineup.kind)\($0.at)" }, &m)
        }
        let box = Bounds(min: m.box.min + offset, max: m.box.max + offset)
        m.lines = found.filter { $0.value.lineup.kind != .floor }.map { Self.rectangle(around: box, $1.box, axis: $0, at: $1.at) }
        // What it rests on says more than what it is level with.
        measure = (found[1] ?? found[0] ?? found[2]).map { .lined($0.lineup) }
        return offset
    }

    /// The part of a plane that covers two boxes.
    static func rectangle(around a: Bounds, _ b: Bounds, axis: Int, at value: Float) -> [Vec3] {
        var both = a
        both.add(b)
        let u = (axis + 1) % 3, v = (axis + 2) % 3
        return [(both.min[u], both.min[v]), (both.max[u], both.min[v]), (both.max[u], both.max[v]), (both.min[u], both.max[v])].map {
            var p = Vec3.zero
            p[axis] = value; p[u] = $0.0; p[v] = $0.1
            return p
        }
    }

    /// Changes how much a shape is stretched a little where that brings the side being pulled
    /// level with another shape.
    func linedUp(stretch share: Float, _ m: inout LiveMove) -> Float {
        m.lines = []
        guard sticks, m.before.floor != nil, !m.isTwin, mode == .shapes, let axis = (0..<3).first(where: { abs(m.direction[$0]) > 0.9999 })
        else { return share }
        let up = m.direction[axis] > 0
        let from = !m.isOneSided ? m.box.center[axis] : up ? m.box.min[axis] : m.box.max[axis]
        let length = (up ? m.box.max[axis] : m.box.min[axis]) - from
        guard abs(length) > 1e-6 else { return share }
        let end = from + length * share, slack = Self.lineSlack * camera.worldPerPoint(at: m.pivot, viewport)
        var best: (step: Float, at: Float, other: Neighbor, kind: Lineup.Kind)?
        for other in m.neighbors {
            for (at, kind) in [(other.box.min[axis], Lineup.Kind.level), (other.box.max[axis], .level)] {
                let step = abs(at - end)
                if step < slack, step < best?.step ?? .infinity, (at - from) / length > 0.05 { best = (step, at, other, kind) }
            }
        }
        note("line\(axis)", best.map { "\($0.at)" }, &m)
        guard let best else { return share }
        m.lines = [Self.rectangle(around: m.box, best.other.box, axis: axis, at: best.at)]
        measure = .lined(Lineup(kind: .level, name: best.other.name))
        return (best.at - from) / length
    }
}
