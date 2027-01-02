import Foundation

/// How a surface takes the light.
public enum Finish: String, CaseIterable, Codable, Sendable {
    case clay, satin, shiny, metal, glass
    /// Shines by itself, and lights what is around it in a scene.
    case glow

    public var surface: PointSurface {
        switch self {
        case .clay: PointSurface.clay
        case .satin: PointSurface(roughness: 90)
        case .shiny: PointSurface(roughness: 25)
        case .metal: PointSurface(roughness: 70, metallic: 255)
        case .glass: PointSurface(roughness: 15, clearness: 200)
        case .glow: PointSurface(glow: 255)
        }
    }

    /// The one a surface is most like.
    public init(_ s: PointSurface) {
        if s.glow > 127 { self = .glow
        } else if s.clearness > 100 { self = .glass
        } else if s.metallic > 127 { self = .metal
        } else if s.roughness > 120 { self = .clay
        } else if s.roughness > 57 { self = .satin
        } else { self = .shiny }
    }
}

public struct Paint: Equatable, Sendable {
    public var color: PointColor
    public var finish: Finish
    /// What it is made of, and how big the pieces of that are.
    public var pattern: Pattern
    public var grain: UInt8

    public init(color: PointColor, finish: Finish = .clay, pattern: Pattern = .plain, grain: UInt8 = Pattern.usualGrain) {
        self.color = color; self.finish = finish; self.pattern = pattern; self.grain = grain
    }
}

extension Paint {
    /// Changes what it is made of. The finish and the color come along, unless they were chosen.
    public mutating func take(_ new: Pattern) {
        if finish == pattern.usualFinish { finish = new.usualFinish }
        if color == pattern.usualColor ?? Mesh.clayColor { color = new.usualColor ?? Mesh.clayColor }
        pattern = new
    }
}

/// What a finger does in paint mode.
public enum PaintTool: String, CaseIterable, Sendable {
    case brush, soften, fill, pick
}

extension PointColor {
    /// Part of the way to another color, and always at least one step nearer, so that many
    /// light touches get there.
    func moved(toward goal: PointColor, by share: Float) -> PointColor {
        var out = self
        for i in 0..<4 { out[i] = self[i].moved(toward: goal[i], by: share) }
        return out
    }
}

extension UInt8 {
    func moved(toward goal: UInt8, by share: Float) -> UInt8 {
        guard self != goal, share > 0 else { return self }
        if share >= 1 { return goal }
        let step = Int(((Float(goal) - Float(self)) * share).rounded())
        return UInt8(clamping: Int(self) + (step == 0 ? (goal > self ? 1 : -1) : step))
    }
}

extension SculptStroke {
    /// Lays color and finish on the points under the brush.
    func lay(_ paint: Paint) {
        // Light strokes build up slowly. At full strength one pass covers.
        let s = brush.strength * brush.strength * brush.strength
        let goal = paint.finish.surface, pattern = paint.pattern.along(mesh.bounds.size)
        mesh.colors.withUnsafeMutableBufferPointer { colors in
            mesh.surfaces.withUnsafeMutableBufferPointer { surfaces in
                for (i, v) in points.enumerated() {
                    // Even across most of the brush, with a soft rim.
                    let w = smoothstep(0, 0.35, max(weights[i].x, weights[i].y)) * s
                    guard w > 0.004 else { continue }
                    let v = Int(v)
                    colors[v] = colors[v].moved(toward: paint.color, by: w)
                    surfaces[v].roughness = surfaces[v].roughness.moved(toward: goal.roughness, by: w)
                    surfaces[v].metallic = surfaces[v].metallic.moved(toward: goal.metallic, by: w)
                    surfaces[v].clearness = surfaces[v].clearness.moved(toward: goal.clearness, by: w)
                    surfaces[v].glow = surfaces[v].glow.moved(toward: goal.glow, by: w)
                    if w > 0.3 { (surfaces[v].pattern, surfaces[v].grain) = (pattern, paint.grain) }
                }
            }
        }
    }

    /// Mixes each point's color with the ones around it.
    func soften() {
        var new: [(PointColor, PointSurface)] = []
        new.reserveCapacity(points.count)
        for (i, v) in points.enumerated() {
            let around = mesh.neighbors[Int(v)]
            var sum = Vec4.zero, rough: Float = 0, metal: Float = 0, clear: Float = 0, glow: Float = 0, wear: Float = 0
            for u in around {
                let c = mesh.colors[Int(u)], s = mesh.surfaces[Int(u)]
                sum += Vec4(Float(c.x), Float(c.y), Float(c.z), Float(c.w))
                rough += Float(s.roughness); metal += Float(s.metallic); clear += Float(s.clearness)
                glow += Float(s.glow); wear += Float(s.wear)
            }
            var c = mesh.colors[Int(v)], s = mesh.surfaces[Int(v)]
            if !around.isEmpty {
                let n = 1 / Float(around.count), w = max(weights[i].x, weights[i].y) * brush.strength
                sum *= n
                func toward(_ from: UInt8, _ to: Float) -> UInt8 {
                    UInt8(clamping: Int((Float(from) + (to - Float(from)) * w).rounded()))
                }
                c = PointColor(toward(c.x, sum.x), toward(c.y, sum.y), toward(c.z, sum.z), toward(c.w, sum.w))
                s.roughness = toward(s.roughness, rough * n)
                s.metallic = toward(s.metallic, metal * n)
                s.clearness = toward(s.clearness, clear * n)
                s.glow = toward(s.glow, glow * n)
                s.wear = toward(s.wear, wear * n)
            }
            new.append((c, s))
        }
        mesh.colors.withUnsafeMutableBufferPointer { colors in
            mesh.surfaces.withUnsafeMutableBufferPointer { surfaces in
                for (i, v) in points.enumerated() { (colors[Int(v)], surfaces[Int(v)]) = new[i] }
            }
        }
    }
}

extension Mesh {
    /// Takes the jagged look off lines where two colors meet, by blending across a point or two.
    mutating func easeColors(passes: Int = 2) {
        let edges = EdgeTable(self)
        for _ in 0..<passes {
            var sum = colors.map { SIMD4<Int32>(truncatingIfNeeded: $0) }
            var count = [Int32](repeating: 1, count: colors.count)
            for e in edges.ends {
                let a = Int(e.x), b = Int(e.y)
                guard colors[a] != colors[b] else { continue }
                // A point among its own color takes only a little from across the line.
                sum[a] &+= SIMD4(truncatingIfNeeded: colors[b]); count[a] += 1
                sum[b] &+= SIMD4(truncatingIfNeeded: colors[a]); count[b] += 1
            }
            for v in colors.indices where count[v] > 1 {
                let n = count[v]
                colors[v] = PointColor(truncatingIfNeeded: (sum[v] &+ SIMD4(repeating: n / 2)) / SIMD4(repeating: n))
            }
        }
    }
}

extension SculptMesh {
    private func box(_ points: Set<UInt32>) -> Bounds {
        var b = Bounds.empty
        for v in points { b.add(positions[Int(v)]) }
        return b
    }

    func filling(with paint: Paint) -> SculptDelta {
        filling(color: paint.color, finish: paint.finish, pattern: paint.pattern, grain: paint.grain)
    }

    /// What it takes to cover the whole mesh, except where it is protected. What isn't given
    /// stays as it is.
    ///
    /// - Parameter only: some of the points, or nil for all.
    func filling(
        color: PointColor?, finish: Finish?, pattern: Pattern? = nil, grain: UInt8? = nil, only: Set<UInt32>? = nil
    ) -> SculptDelta {
        let goal = finish?.surface, size = only.map(box).map(\.size) ?? bounds.size
        let along = pattern?.along(size)
        return SculptDelta(pieces: chunks.indices.map { c in
            var piece = SculptDelta.Piece(chunk: c)
            func isIn(_ v: Int) -> Bool { only?.contains(UInt32(v)) ?? true }
            piece.colors = chunks[c].points.map { v in
                guard isIn(v) else { return colors[v] }
                return color.map { colors[v].moved(toward: $0, by: 1 - Float(surfaces[v].mask) / 255) } ?? colors[v]
            }
            piece.surfaces = chunks[c].points.map { v in
                var s = surfaces[v]
                guard isIn(v) else { return s }
                let w = 1 - Float(s.mask) / 255
                if w > 0.5 {
                    if let along { s.pattern = along }
                    if let grain, s.pattern != 0 { s.grain = grain }
                }
                guard let goal else { return s }
                s.roughness = s.roughness.moved(toward: goal.roughness, by: w)
                s.metallic = s.metallic.moved(toward: goal.metallic, by: w)
                s.clearness = s.clearness.moved(toward: goal.clearness, by: w)
                s.glow = s.glow.moved(toward: goal.glow, by: w)
                return s
            }
            return piece
        })
    }

    /// The color and finish at the point nearest to a place on the surface.
    func paint(at place: Vec3) -> Paint? {
        var best: (Float, Int)?
        for c in chunks(near: place, radius: bounds.radius) {
            for v in chunks[c].points {
                let d = positions[v].distanceSquared(place)
                if d < best?.0 ?? .infinity { best = (d, v) }
            }
        }
        return best.map { best in
            let s = surfaces[best.1]
            return Paint(color: colors[best.1], finish: Finish(s), pattern: Pattern(s), grain: s.pattern == 0 ? Pattern.usualGrain : s.grain)
        }
    }
}

extension SculptSession {
    /// Covers the whole shape under the finger.
    func fill(at point: Vec2) {
        guard let hit = sceneHit(point) else { return }
        activeID = hit.object
        isOnTwin = hit.isTwin
        activeCopy = hit.copy
        // What is put together is colored part by part.
        let part = activeObject?.parts == nil ? nil : document.meshes[hit.object]?.shell(at: hit.local.position)
        paintActive(color: paint.color, finish: paint.finish, pattern: paint.pattern, grain: paint.grain, only: part)
        practiced.insert(.paint)
    }

    /// Takes the color and finish under the finger.
    func pickPaint(at point: Vec2) {
        if paintBefore == nil { paintBefore = paint }
        guard let hit = sceneHit(point), let found = document.meshes[hit.object]?.paint(at: hit.local.position)
        else { return }
        paint = found
    }

    /// Gives all of the active object a color and finish, except for what is protected.
    public func paintActive(_ paint: Paint) {
        paintActive(color: paint.color, finish: paint.finish, pattern: paint.pattern, grain: paint.grain)
    }

    /// The same with only a color, which keeps what is shiny shiny, or only a finish, which
    /// keeps every color.
    ///
    /// - Parameter isTrial: one of many while someone is still choosing. Each takes the place of
    ///   the one before it, so together they are one step to undo.
    public func paintActive(
        color: PointColor?, finish newFinish: Finish? = nil, pattern newPattern: Pattern? = nil, grain: UInt8? = nil,
        only: Set<UInt32>? = nil, isTrial: Bool = false
    ) {
        finishTouch()
        if isTrial, let last = trial, last.object == activeID, last.revision == document.revision { document.undo() }
        trial = nil
        let steps = document.stepCount
        defer { if isTrial, document.stepCount > steps { trial = (activeID, document.revision) } }
        guard let mesh, activeObject?.light == nil else { return }
        if case .drawing(var drawing)? = activeObject?.content, newFinish ?? .clay == .clay, finish == .clay, newPattern ?? .plain == .plain {
            guard let color, drawing.lines.contains(where: { $0.color != color }) else { return }
            for i in drawing.lines.indices { drawing.lines[i].color = color }
            var scene = document.scene
            scene[activeID]?.content = .drawing(drawing)
            document.perform(.group([.mesh(activeID, SculptMesh(drawing.makeMesh())), .scene(scene)]))
            return
        }
        let delta = mesh.filling(color: color, finish: newFinish, pattern: newPattern, grain: grain, only: only)
        guard zip(mesh.chunks, delta.pieces).contains(where: { chunk, piece in
            !mesh.colors[chunk.points].elementsEqual(piece.colors!)
                || !mesh.surfaces[chunk.points].elementsEqual(piece.surfaces!)
        }) else { return }
        // A line can't remember a finish, so a shiny sketch has to be clay.
        if case .drawing? = activeObject?.content {
            var scene = document.scene
            scene[activeID]?.content = .mesh
            document.prepare(.scene(scene))
        }
        document.perform(.sculpt(activeID, delta))
    }

    /// Makes all of the active object of something: its surface, and the finish and color that go with
    /// it where nobody has chosen others.
    public func makeActive(of pattern: Pattern) {
        var paint = Paint(color: color, finish: finish, pattern: self.pattern, grain: grain)
        paint.take(pattern)
        paintActive(paint)
    }

    /// The finish most of the active object has.
    public var finish: Finish { Finish(mesh?.surfaces.first ?? .clay) }
    public var pattern: Pattern { Pattern(mesh?.surfaces.first ?? .clay) }
    public var grain: UInt8 { mesh?.surfaces.first.flatMap { $0.pattern == 0 ? nil : $0.grain } ?? Pattern.usualGrain }
}
