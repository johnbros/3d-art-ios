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
                    let size = glow.radius * scale, reach = size * 8
                    let most = max(glow.color.x, glow.color.y, glow.color.z, 0.05)
                    rest.append(Shine(place: m.transformPoint(glow.center), color: glow.color / most * (reach * reach), size: size * 0.5, halo: size * 5))
                }
            }
        }
        func strength(_ s: Shine) -> Float { s.color.x + s.color.y + s.color.z }
        return Array((lamps + rest.sorted { strength($0) > strength($1) }).prefix(Self.shineLimit))
    }
}
