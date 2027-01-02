#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// What glows lights up what is around it, like a lamp that looks like something.

/// A glowing part of a shape, as a light.
public struct Glow: Equatable, Sendable {
    /// Its middle, in the shape's own space.
    public var center: Vec3
    /// Half its size.
    public var radius: Float
    /// Linear.
    public var color: Vec3
}

extension SculptMesh {
    /// Every glowing part. Parts that hang together count as one.
    func findGlows() -> [Glow] {
        guard surfaces.contains(where: { $0.glow > 127 }) else { return [] }
        var seen = [Bool](repeating: false, count: pointCount), found: [Glow] = []
        for start in 0..<pointCount where !seen[start] && surfaces[start].glow > 127 {
            seen[start] = true
            var edge = [UInt32(start)], box = Bounds.empty, sum = Vec3.zero, count: Float = 0
            while let v = edge.popLast() {
                let c = colors[Int(v)]
                box.add(positions[Int(v)])
                sum += USDWriter.linear(c)
                count += 1
                for u in neighbors[Int(v)] where !seen[Int(u)] && surfaces[Int(u)].glow > 127 {
                    seen[Int(u)] = true
                    edge.append(u)
                }
            }
            found.append(Glow(center: box.center, radius: box.radius / Float(3).squareRoot(), color: sum / count))
        }
        return found
    }
}

/// A light as it is drawn.
public struct Shine: Equatable, Sendable {
    public var place: Vec3
    /// As bright as at a distance of 1.
    public var color: Vec3
    /// How big what shines is, which decides how soft its shadows are.
    public var size: Float
    /// How far the light can be seen in the air around it. 0 for a lamp, which isn't there to be seen.
    public var halo: Float = 0
}

extension SculptSession {
    /// How many lights there can be at once, lamps included.
    public static let shineLimit = 16

    private func glows(of id: ObjectID) -> [Glow] {
        guard let mesh = document.meshes[id] else { return [] }
        if let known = glowing[id], known.instance == mesh.instance, known.revision == mesh.revision { return known.glows }
        // Only once a brush is lifted, since this looks at every point.
        if isStroking, let known = glowing[id], known.instance == mesh.instance { return known.glows }
        let found = mesh.findGlows()
        glowing[id] = (mesh.instance, mesh.revision, found)
        return found
    }

    /// Every lamp, and everything that glows. Lamps come first, then the brightest.
    public var shines: [Shine] {
        var lamps: [Shine] = [], rest: [Shine] = []
        glowing = glowing.filter { document.meshes[$0.key] != nil }
        for object in document.scene.objects where object.isVisible {
            if let light = object.light {
                let m = document.scene.worldMatrix(of: object.id)
                lamps.append(Shine(place: Vec3(m.c3.x, m.c3.y, m.c3.z), color: light.color * light.intensity, size: light.size))
                continue
            }
            let glows = glows(of: object.id)
            guard !glows.isEmpty else { continue }
            for m in document.scene.places(of: object.id) {
                let scale = m.transformVector(Vec3(1, 1, 1).normalized()).length
                for glow in glows {
                    // A flame lights a table, and a moon a whole landscape.
                    let size = glow.radius * scale, reach = size * 10
                    let most = max(glow.color.x, glow.color.y, glow.color.z, 0.05)
                    rest.append(Shine(place: m.transformPoint(glow.center), color: glow.color / most * (reach * reach), size: size * 0.5, halo: size * 5))
                }
            }
        }
        func strength(_ s: Shine) -> Float { s.color.x + s.color.y + s.color.z }
        return Array((lamps + rest.sorted { strength($0) > strength($1) }).prefix(Self.shineLimit))
    }
}

/// Light thrown back by a spot that is lit, which is what makes a red carpet warm the wall beside it.
public struct Bounce: Equatable, Sendable {
    public var place: Vec3
    /// The way the surface faces. Most of the light goes there.
    public var way: Vec3
    /// As bright as at a distance of 1.
    public var color: Vec3
}

extension SculptSession {
    /// What the ground is like where nothing stands.
    public static let groundColor = Vec3(0.34, 0.33, 0.32)

    /// Follows light from the sun, the sky and everything that shines to where it lands, and makes a
    /// small light of each of those spots. All of them together stand for the light that bounces.
    public func bounces(_ count: Int) -> [Bounce] {
        let box = sceneBounds, look = look, colors = look.colors, shines = shines
        guard count > 0, !box.isEmpty else { return [] }
        let radius = max(box.radius, 0.01), middle = box.center, disc = Float.pi * radius * radius
        func bright(_ c: Vec3) -> Float { max(0, c.dot(Vec3(0.3, 0.6, 0.1))) }
        // How much light each gives in all.
        let sky = (colors.above + colors.horizon) * 0.5
        var powers = [bright(colors.sun) * disc, bright(sky) * 2 * disc * 0.5]
        powers += shines.map { bright($0.color) * 4 * .pi }
        let all = powers.reduce(0, +)
        guard all > 1e-6 else { return [] }

        var found: [Bounce] = []
        for i in 0..<count {
            let a = Self.spread(i, 2), b = Self.spread(i, 3), c = Self.spread(i, 5), d = Self.spread(i, 7)
            // The brighter a light, the more of these it gets.
            var pick = (Float(i) + 0.5) / Float(count) * all, which = 0
            while which < powers.count - 1, pick > powers[which] { pick -= powers[which]; which += 1 }
            let share = powers[which] / all
            guard share > 0 else { continue }
            let ray: Ray, light: Vec3
            if which >= 2 {
                let shine = shines[which - 2], z = a * 2 - 1, turn = b * 2 * .pi, flat = (1 - z * z).squareRoot()
                let way = Vec3(cos(turn) * flat, z, sin(turn) * flat)
                // From just outside of what shines, or it would only light itself.
                ray = Ray(origin: shine.place + way * (shine.size * 3.2), direction: way)
                light = shine.color * (4 * .pi)
            } else {
                var from = look.toSun
                if which == 1 {
                    let turn = d * 2 * .pi, flat = (1 - c * c).squareRoot()
                    from = Vec3(cos(turn) * flat, c, sin(turn) * flat)
                }
                let across = (abs(from.y) > 0.99 ? Vec3(1, 0, 0) : Vec3(0, 1, 0).cross(from)).normalized(), upward = from.cross(across)
                let out = a.squareRoot() * radius, turn = b * 2 * .pi
                ray = Ray(origin: middle + from * (radius * 2.5) + across * (cos(turn) * out) + upward * (sin(turn) * out), direction: from * -1)
                let of = which == 0 ? colors.sun : (colors.horizon + (colors.above - colors.horizon) * max(0, c).squareRoot()) * 2
                light = of * disc
            }
            guard let hit = supportHit(ray, skipping: Self.nobody) else { continue }
            var albedo = Self.groundColor
            if let object = document.scene[hit.object], object.light == nil, let paint = document.meshes[hit.object]?.paint(at: hit.local.position) {
                if paint.finish == .glow || paint.finish == .glass { continue }
                albedo = USDWriter.linear(paint.color) * (paint.pattern == .plain ? 1 : 0.8)
            }
            let n = hit.normal.dot(ray.direction) > 0 ? hit.normal * -1 : hit.normal
            found.append(Bounce(
                place: hit.position + n * (radius * 0.004), way: n, color: albedo * light * (1 / (.pi * Float(count) * share))))
        }
        return found
    }

    private static let nobody = ObjectID()

    /// The digits of a number in some base, turned around behind the point. Evenly spread numbers that
    /// never line up with one another.
    public static func spread(_ i: Int, _ base: Int) -> Float {
        var n = i + 1, share: Float = 1, sum: Float = 0
        while n > 0 {
            share /= Float(base)
            sum += Float(n % base) * share
            n /= base
        }
        return sum
    }
}
