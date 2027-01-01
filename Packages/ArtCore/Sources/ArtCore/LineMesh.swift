import Foundation

extension Drawing {
    /// Every line as a solid tube with rounded ends.
    public func makeMesh() -> Mesh {
        .gathered(lines.flatMap { line -> [Mesh] in
            guard let tube = line.makeTube() else { return [] }
            return line.isMirrored ? [tube, tube.transformed(by: .mirrorX)] : [tube]
        })
    }
}

extension Drawing.Line {
    /// Sides of a tube. Enough to look round at the size a line is seen.
    static let sides = 10

    /// Nil when there is nothing to draw.
    func makeTube() -> Mesh? {
        // Places on top of each other have no direction between them.
        var path: [Drawing.Point] = []
        for p in points where path.last.map({ ($0.position - p.position).length > p.radius * 0.02 }) ?? true {
            path.append(p)
        }
        guard let first = path.first, first.radius > 0 else { return nil }
        if path.count == 1 { return dot(first) }
        let isLoop = isClosed && path.count > 2
        let n = path.count, sides = Self.sides

        func direction(_ i: Int) -> Vec3 {
            let before = isLoop ? path[(i + n - 1) % n] : path[max(i - 1, 0)]
            let after = isLoop ? path[(i + 1) % n] : path[min(i + 1, n - 1)]
            return (after.position - before.position).normalized()
        }
        // One sideways direction, carried along the line with as little turning as possible,
        // so the tube never twists.
        var way = direction(0)
        var across = way.cross(abs(way.y) < 0.9 ? Vec3(0, 1, 0) : Vec3(1, 0, 0)).normalized()
        var frames: [(way: Vec3, across: Vec3)] = []
        for i in 0..<n {
            let next = direction(i)
            across = Quat(from: way, to: next).rotate(across)
            across = (across - next * across.dot(next)).normalized()
            way = next
            frames.append((way, across))
        }
        // A loop has to meet itself. What is left over is spread along its length.
        var slip: Float = 0
        if isLoop {
            let back = Quat(from: way, to: frames[0].way).rotate(across), start = frames[0].across
            slip = atan2(back.cross(start).dot(frames[0].way), back.dot(start))
        }

        var positions: [Vec3] = [], corners: [UInt32] = [], offsets: [UInt32] = [0]
        func ring(_ center: Vec3, _ radius: Float, _ frame: (way: Vec3, across: Vec3), turn: Float = 0) {
            let up = frame.way.cross(frame.across)
            for s in 0..<sides {
                let a = Float(s) / Float(sides) * 2 * .pi + turn
                positions.append(center + (frame.across * cos(a) + up * sin(a)) * radius)
            }
        }
        func face(_ c: [UInt32]) { corners += c; offsets.append(UInt32(corners.count)) }

        let capRings = 3
        if !isLoop {
            positions.append(path[0].position - frames[0].way * path[0].radius)
            for k in 1..<capRings {
                let a = Float(k) / Float(capRings) * .pi / 2
                ring(path[0].position - frames[0].way * (cos(a) * path[0].radius), sin(a) * path[0].radius, frames[0])
            }
        }
        for i in 0..<n { ring(path[i].position, path[i].radius, frames[i], turn: slip * Float(i) / Float(n)) }
        if !isLoop {
            let last = path[n - 1], frame = frames[n - 1]
            for k in (1..<capRings).reversed() {
                let a = Float(k) / Float(capRings) * .pi / 2
                ring(last.position + frame.way * (cos(a) * last.radius), sin(a) * last.radius, frame)
            }
            positions.append(last.position + frame.way * last.radius)
        }

        let start: UInt32 = isLoop ? 0 : 1, count = UInt32(sides)
        let rings = (positions.count - (isLoop ? 0 : 2)) / sides
        for r in 0..<(isLoop ? rings : rings - 1) {
            let a = start + UInt32(r) * count, b = start + UInt32((r + 1) % rings) * count
            for s in 0..<count {
                let t = (s + 1) % count
                face([a + s, a + t, b + t, b + s])
            }
        }
        if !isLoop {
            let tip = UInt32(positions.count - 1), last = tip - count
            for s in 0..<count {
                let t = (s + 1) % count
                face([0, start + t, start + s])
                face([tip, last + s, last + t])
            }
        }
        return Mesh(
            positions: positions, faceOffsets: offsets, corners: corners,
            colors: Array(repeating: color, count: positions.count))
    }

    private func dot(_ p: Drawing.Point) -> Mesh {
        var mesh = StartingShape.ball.makeMesh(detail: 4)
        mesh.positions = mesh.positions.map { p.position + $0 * p.radius }
        mesh.colors = Array(repeating: color, count: mesh.positions.count)
        return mesh
    }
}

extension Drawing {
    /// Calms a hand-drawn trail and keeps only the points its shape needs.
    static func tidy(_ trail: [Point]) -> [Point] {
        guard trail.count > 2 else { return trail }
        var p = trail
        for _ in 0..<2 {
            var q = p
            for i in 1..<p.count - 1 {
                q[i].position = p[i].position * 0.5 + (p[i - 1].position + p[i + 1].position) * 0.25
            }
            p = q
        }
        return thinned(p)
    }

    /// Keeps only the points the shape of a line needs.
    static func thinned(_ p: [Point]) -> [Point] {
        guard p.count > 2 else { return p }
        // A point stays if leaving it out would move the line by a noticeable share of its
        // width, or if the one before is far away.
        var keep = [Bool](repeating: false, count: p.count)
        keep[0] = true; keep[p.count - 1] = true
        var spans = [(0, p.count - 1)]
        while let (a, b) = spans.popLast() {
            guard b - a > 1 else { continue }
            let ab = p[b].position - p[a].position, l = ab.lengthSquared
            var worst: Float = 0, at = a
            for i in a + 1..<b {
                let ap = p[i].position - p[a].position
                let t = l > 0 ? clamp(ap.dot(ab) / l, 0, 1) : 0
                let d = (ap - ab * t).length
                if d > worst { worst = d; at = i }
            }
            if worst > p[a].radius * 0.06 { keep[at] = true; spans += [(a, at), (at, b)] }
        }
        return p.indices.filter { keep[$0] }.map { p[$0] }
    }

    /// Cuts away the parts of every line that `isErased` covers. A line cut in the middle
    /// becomes two.
    public func erased(where isErased: (Vec3) -> Bool) -> Drawing {
        var out: [Line] = []
        for line in lines {
            // Points can be far apart on a straight stretch. Look between them, too.
            var dense: [Point] = []
            let all = line.isClosed ? line.points + line.points.prefix(1) : line.points
            for (a, b) in zip(all, all.dropFirst()) {
                let steps = max(1, Int(((b.position - a.position).length / max(a.radius, 1e-6)).rounded(.up)))
                for k in 0..<min(steps, 200) {
                    let t = Float(k) / Float(min(steps, 200))
                    dense.append(Point(position: mix(a.position, b.position, t), radius: mix(a.radius, b.radius, t)))
                }
            }
            if let last = all.last { dense.append(last) }
            let gone = dense.map { p in isErased(p.position) || (line.isMirrored && isErased(p.position.mirroredX)) }
            guard gone.contains(true) else {
                out.append(line)
                continue
            }
            var part: [Point] = []
            func finish() {
                if part.count > 1 {
                    var piece = line
                    piece.points = Self.tidyEnds(part)
                    piece.isClosed = false
                    out.append(piece)
                }
                part = []
            }
            for (i, p) in dense.enumerated() { if gone[i] { finish() } else { part.append(p) } }
            finish()
        }
        return Drawing(lines: out)
    }

    /// Drops points a straight line doesn't need, without smoothing what was already smooth.
    private static func tidyEnds(_ p: [Point]) -> [Point] {
        guard p.count > 2 else { return p }
        var out = [p[0]]
        for i in 1..<p.count - 1 {
            let a = (p[i].position - out.last!.position).normalized(), b = (p[i + 1].position - p[i].position).normalized()
            if a.dot(b) < 0.9995 { out.append(p[i]) }
        }
        return out + [p[p.count - 1]]
    }
}

/// Turns an outline into a rounded solid, the way a balloon fills a shape.
public enum Puff {
    /// - Parameters:
    ///   - outline: corners of a closed shape on a flat sheet, in order.
    ///   - fullness: 1 makes a circle into a ball. Less is flatter.
    /// - Returns: a mesh lying on the sheet, half on each side of it, with the sheet's x and y
    ///   as its own. Nil when the outline holds no area worth filling.
    public static func inflate(_ outline: [Vec2], fullness: Float = 1, detail: Int = 72) -> Mesh? {
        guard outline.count > 2 else { return nil }
        var lo = outline[0], hi = outline[0]
        for p in outline { lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p) }
        let size = max(hi.x - lo.x, hi.y - lo.y)
        guard size > 0, area(of: outline) > size * size * 0.004 else { return nil }
        let cell = size / Float(detail)
        let pad = 3
        let w = Int(((hi.x - lo.x) / cell).rounded(.up)) + 2 * pad + 1
        let h = Int(((hi.y - lo.y) / cell).rounded(.up)) + 2 * pad + 1
        func place(_ x: Int, _ y: Int) -> Vec2 { lo + Vec2(Float(x - pad), Float(y - pad)) * cell }

        // How far each spot is from the outline, and on which side.
        var side = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let p = place(x, y)
                var nearest = Float.infinity, turns = 0
                for i in outline.indices {
                    let a = outline[i], b = outline[(i + 1) % outline.count]
                    let ab = b - a, l = ab.dot(ab)
                    let t = l > 0 ? clamp((p - a).dot(ab) / l, 0, 1) : 0
                    nearest = min(nearest, (a + ab * t - p).length)
                    if (a.y <= p.y) != (b.y <= p.y) {
                        let x = a.x + (p.y - a.y) / (b.y - a.y) * ab.x
                        if x > p.x { turns += b.y > a.y ? 1 : -1 }
                    }
                }
                side[y * w + x] = turns != 0 ? nearest : -nearest
            }
        }
        // A stretched skin under even pressure: each spot sits a fixed amount above the
        // average of its neighbors, and the edge is held down.
        var skin = side.map { max(0, $0) * size * 0.25 }
        let push = cell * cell
        // How far below zero a spot past the outline would be, for each unit at the spot inside.
        func beyond(_ inside: Int, _ outside: Int) -> Float {
            let share = clamp(side[inside] / (side[inside] - side[outside]), 0.1, 1)
            return (1 - share) / share
        }
        let relax = 2 / (1 + sin(.pi / Float(max(w, h))))
        for _ in 0..<(max(w, h) * 3) {
            for y in 1..<h - 1 {
                for x in 1..<w - 1 {
                    let i = y * w + x
                    guard side[i] > 0 else { continue }
                    var sum: Float = 0, pull: Float = 4
                    for j in [i - 1, i + 1, i - w, i + w] {
                        // The outline crosses somewhere between two spots, not at one of
                        // them. Taking that into account is what keeps the edge from stepping.
                        if side[j] > 0 { sum += skin[j] } else { pull += beyond(i, j) }
                    }
                    skin[i] += ((sum + 4 * push) / pull - skin[i]) * relax
                }
            }
        }
        // Inside, the surface is where height squared equals the skin. Near the edge the
        // outline itself decides, which keeps it crisp.
        //
        // The square is what gets blended between spots. It falls evenly to the edge, where
        // the height itself drops off a cliff and would leave ripples.
        var square = skin.map { $0 * fullness * fullness }
        for y in 0..<h {
            for x in 0..<w where side[y * w + x] <= 0 {
                let i = y * w + x
                var sum: Float = 0, n: Float = 0
                for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] where (0..<w).contains(x + dx) && (0..<h).contains(y + dy) {
                    let j = (y + dy) * w + x + dx
                    if side[j] > 0 { sum += square[j] * beyond(j, i); n += 1 }
                }
                // Further out, anything that keeps falling will do.
                square[i] = n > 0 ? -sum / n : side[i] * cell * 4
            }
        }
        let top = (square.max() ?? 0).squareRoot() + cell * 2
        let table = (square, w, h, lo, cell)
        let box = Bounds(min: Vec3(lo.x, lo.y, -top), max: Vec3(hi.x, hi.y, top))
        var mesh = Fuse.surface(in: box, cell: cell) { p in
            let (square, w, h, lo, cell) = table
            let fx = (p.x - lo.x) / cell + Float(pad), fy = (p.y - lo.y) / cell + Float(pad)
            // Three spots each way, weighted so the slope never jumps from one to the next. Plain
            // blending between two would leave a faint crease at every spot.
            let x = clamp(Int(fx.rounded()), 1, w - 2), y = clamp(Int(fy.rounded()), 1, h - 2)
            func weights(_ t: Float) -> Vec3 {
                Vec3(0.5 * (0.5 - t) * (0.5 - t), 0.75 - t * t, 0.5 * (0.5 + t) * (0.5 + t))
            }
            let u = weights(clamp(fx - Float(x), -0.5, 0.5)), v = weights(clamp(fy - Float(y), -0.5, 0.5))
            func row(_ y: Int) -> Float {
                u.x * square[y * w + x - 1] + u.y * square[y * w + x] + u.z * square[y * w + x + 1]
            }
            let high = v.x * row(y - 1) + v.y * row(y) + v.z * row(y + 1)
            return (high - p.z * p.z) / (2 * max(max(high, 0).squareRoot(), abs(p.z), cell * 0.5))
        }
        mesh?.calm(passes: 16)
        return mesh
    }

    static func area(of p: [Vec2]) -> Float {
        abs(p.indices.reduce(Float(0)) { sum, i in
            let a = p[i], b = p[(i + 1) % p.count]
            return sum + a.x * b.y - b.x * a.y
        }) / 2
    }
}

extension Mesh {
    /// Smooths small unevenness without shrinking: each pass in is followed by one back out.
    mutating func calm(passes: Int) {
        let table = EdgeTable(self)
        for pass in 0..<passes * 2 {
            var sum = [Vec3](repeating: .zero, count: positions.count)
            var tally = [Float](repeating: 0, count: positions.count)
            for e in table.ends {
                sum[Int(e.x)] += positions[Int(e.y)]; tally[Int(e.x)] += 1
                sum[Int(e.y)] += positions[Int(e.x)]; tally[Int(e.y)] += 1
            }
            let step: Float = pass % 2 == 0 ? 0.5 : -0.53
            for v in positions.indices where tally[v] > 0 {
                positions[v] += (sum[v] / tally[v] - positions[v]) * step
            }
        }
    }
}
