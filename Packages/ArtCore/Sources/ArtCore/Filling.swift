import Foundation

/// How a wall was made to reach up to an arch.
///
/// It says all there is to know about it, whatever has happened to the arch since, so the wall can
/// always be brought back to how it was, to follow another arch from there.
struct Filling: Equatable, Codable, Sendable {
    /// From the wall's points to where the arch is round: x from one end of the arch to the other,
    /// with nothing in the middle, and y up from the level of its ends.
    private var x, y, z, origin: Vec3
    private var half, thick, height: Float
    /// Where the wall begins, below the ends of the arch.
    private var foot: Float

    init(_ m: Mat4, half: Float, thick: Float, height: Float, foot: Float) {
        func short(_ v: Vec4) -> Vec3 { Vec3(v.x, v.y, v.z) }
        (x, y, z, origin) = (short(m.c0), short(m.c1), short(m.c2), short(m.c3))
        (self.half, self.thick, self.height, self.foot) = (half, thick, height, foot)
    }

    var toArch: Mat4 { Mat4(Vec4(x, 0), Vec4(y, 0), Vec4(z, 0), Vec4(origin, 1)) }

    /// The same once the wall's points have been moved by the inverse of this.
    func moved(by m: Mat4) -> Filling { Filling(toArch * m, half: half, thick: thick, height: height, foot: foot) }

    func isAlmost(_ other: Filling) -> Bool {
        func isNear(_ a: Vec3, _ b: Vec3) -> Bool { a.distanceSquared(b) < 1e-10 }
        return isNear(x, other.x) && isNear(y, other.y) && isNear(z, other.z) && isNear(origin, other.origin)
            && isNear(Vec3(half, thick, height), Vec3(other.half, other.thick, other.height)) && abs(foot - other.foot) < 1e-5
    }

    /// The wall with its top under the arch.
    func raise(_ mesh: SculptMesh) -> SculptMesh { change(mesh) { $0.raise($1) } }

    /// The way back.
    func lower(_ mesh: SculptMesh) -> SculptMesh { change(mesh) { $0.lower($1) } }

    private func change(_ mesh: SculptMesh, _ body: @Sendable (Rise, SIMD2<Double>) -> SIMD2<Double>) -> SculptMesh {
        let there = toArch, back = there.affineInverse, rise = Rise(half: Double(half), thick: Double(thick), height: Double(height), foot: Double(foot))
        return SculptMesh(copying: mesh) { p in
            var q = there.transformPoint(p)
            let to = body(rise, SIMD2(Double(q.x), Double(q.y)))
            (q.x, q.y) = (Float(to.x), Float(to.y))
            return back.transformPoint(q)
        }
    }

    /// What is low stays nearly as it was, a door for instance, and the top takes up the most.
    private struct Rise {
        let half, foot, depth, turn: Double
        let curve: Curve

        init(half: Double, thick: Double, height: Double, foot: Double) {
            self.half = half; self.foot = foot
            curve = Curve(half: half, thick: thick, height: height, isBoard: true)
            // Into the thickness of the arch, where the steps between points can't be seen.
            depth = thick / 2
            let edge = curve.bow(SIMD2(half, depth))
            turn = min(1.5, max(0.02, 2 * atan2(height + depth - edge.y, edge.x)))
        }

        private func top(_ x: Double) -> Double { curve.height(over: x, at: depth) }

        /// Points move out a little, so that there are as many of them where the arch is steep.
        private func spread(_ x: Double) -> Double { abs(x) >= half ? x : half * sin(turn * x / half) / sin(turn) }

        func raise(_ p: SIMD2<Double>) -> SIMD2<Double> {
            let share = (p.y - foot) / -foot, pull = min(max(share, 0), 1), much = pull * pull
            let x = p.x + (spread(p.x) - p.x) * much
            return SIMD2(x, p.y + much * top(x))
        }

        func lower(_ p: SIMD2<Double>) -> SIMD2<Double> {
            let high = top(p.x), up = p.y - foot, long = -foot
            let share = up <= 0 ? up / long : up >= long + high ? (up - high) / long
                : 2 * up / (long + (long * long + 4 * high * up).squareRoot())
            let pull = min(max(share, 0), 1), much = pull * pull
            var x = p.x
            if abs(x) < half, much > 0 {
                var lo = 0.0, hi = half
                for _ in 0..<48 {
                    let middle = (lo + hi) / 2
                    if middle + (spread(middle) - middle) * much < abs(x) { lo = middle } else { hi = middle }
                }
                x = x < 0 ? -(lo + hi) / 2 : (lo + hi) / 2
            }
            return SIMD2(x, foot + share * long)
        }
    }
}

/// How a wall stands to an arch.
enum Filled: Equatable {
    /// Not under it, or the arch isn't one that can be filled.
    case elsewhere
    /// Under it, and there is nothing to fill.
    case level
    case under(Filling)
}

extension Scene {
    /// How a wall with its top still level stands to an arch.
    ///
    /// - Parameter bounds: the box around the wall's points.
    func filling(of wall: ObjectID, _ bounds: Bounds, under ceiling: ObjectID) -> Filled {
        guard let arch = self[ceiling]?.arch, arch.isBoard, self[ceiling]!.isVisible, !bounds.isEmpty else { return .elsewhere }
        let world = worldMatrix(of: ceiling)
        var up = [Vec3(1, 0, 0), Vec3(0, 1, 0), Vec3(0, 0, 1)][arch.rise]
        up = world.transformVector(up).normalized()
        guard abs(up.y) > 0.999 else { return .elsewhere }
        let isUp = up.y > 0
        let telling = 3 - arch.span - arch.rise
        /// Takes the arch's own points to the directions that count.
        func row(_ i: Int, _ sign: Float, _ from: Float) -> Vec4 {
            var r = Vec4(0, 0, 0, -sign * from)
            if i == 0 { r.x = sign } else if i == 1 { r.y = sign } else { r.z = sign }
            return r
        }
        let rows = [
            row(arch.span, 1, (arch.low[arch.span] + arch.high[arch.span]) / 2),
            row(arch.rise, isUp ? 1 : -1, isUp ? arch.low[arch.rise] : arch.high[arch.rise]),
            row(telling, 1, (arch.low[telling] + arch.high[telling]) / 2),
        ]
        let square = Mat4(
            Vec4(rows[0].x, rows[1].x, rows[2].x, 0), Vec4(rows[0].y, rows[1].y, rows[2].y, 0),
            Vec4(rows[0].z, rows[1].z, rows[2].z, 0), Vec4(rows[0].w, rows[1].w, rows[2].w, 1))
        let s = arch.scale
        let stretch = Mat4(Vec4(s.x, 0, 0, 0), Vec4(0, s.y, 0, 0), Vec4(0, 0, s.z, 0), Vec4(0, 0, 0, 1))
        let there = square * stretch * world.affineInverse * worldMatrix(of: wall)
        let box = bounds.transformed(by: there), half = arch.size[arch.span] / 2, deep = arch.size[telling] / 2
        // One that was raised before says itself how high it was, whatever was sculpted on it since.
        let top = self[wall]?.filling.map { there.transformPoint($0.toArch.affineInverse.transformPoint(.zero)).y } ?? box.max.y
        guard abs(top) < 0.05, box.min.y < 0,
            box.min.x < half * 0.98, box.max.x > -half * 0.98, box.min.z < deep, box.max.z > -deep
        else { return .elsewhere }
        // One that hangs down into the room leaves no gap, and neither does one that comes down on
        // this wall with an end.
        guard arch.height != 0, (up.y > 0) == (arch.height > 0), box.size.z < 0.35 * min(box.size.x, box.size.y) else { return .level }
        return .under(Filling(there, half: half, thick: arch.size[arch.rise], height: abs(arch.height), foot: box.min.y))
    }
}

extension ArtDocument {
    /// The wall as it is without any arch over it.
    func level(_ wall: ObjectID) -> SculptMesh? {
        guard let mesh = meshes[wall] else { return nil }
        return scene[wall]?.filling?.lower(mesh) ?? mesh
    }

    /// Makes walls level again in a scene, and no longer follow anything.
    ///
    /// - Returns: the new meshes of those that weren't level.
    func lower(_ walls: [ObjectID], in scene: inout Scene) -> [ObjectID: SculptMesh] {
        var new: [ObjectID: SculptMesh] = [:]
        for id in walls {
            if scene[id]?.filling != nil { new[id] = level(id) }
            scene[id]?.meets = nil
            scene[id]?.filling = nil
        }
        return new
    }

    /// Shows the walls that follow an arch, or a wall that follows one, as they belong now that
    /// one of them has another place or size. What has gone elsewhere stays as it is.
    ///
    /// - Returns: the meshes as they were.
    func followArches(around id: ObjectID) -> [ObjectID: SculptMesh] {
        var old: [ObjectID: SculptMesh] = [:], scene = scene
        for wall in scene.objects where wall.meets == id || wall.id == id {
            guard let arch = wall.meets, let mesh = meshes[wall.id], let level = level(wall.id) else { continue }
            let new: Filling?
            switch scene.filling(of: wall.id, level.bounds, under: arch) {
            case .elsewhere: continue
            case .level: new = nil
            case .under(let filling): new = filling
            }
            if new == nil, wall.filling == nil { continue }
            if let new, let now = wall.filling, new.isAlmost(now) { continue }
            old[wall.id] = mesh
            preview(new?.raise(level) ?? level, of: wall.id)
            scene[wall.id]!.filling = new
        }
        if !old.isEmpty { preview(scene) }
        return old
    }
}
