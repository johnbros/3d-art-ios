import Foundation

// Turning a whole picture into brush strokes: wide ones first, then finer ones wherever those
// missed something. They follow the forms, as a painter's do, and keep to the thing they are on.

extension PaintOver {
    /// Everything needed to do that away from the screen.
    public struct BrushworkPlan: Sendable {
        let picture: FlatPicture
        let map: PictureMap?
        let across: Int
        let down: Int
    }

    public func planBrushwork() -> BrushworkPlan {
        BrushworkPlan(picture: state.picture, map: state.map, across: across, down: down)
    }

    /// Puts the strokes right over the picture, under everything painted by hand. Strokes that were
    /// there before make way.
    public func finishBrushwork(_ strokes: Brushwork) {
        guard strokes.tiles.count == across * down else { return }
        change { state in
            if let i = state.layers.firstIndex(where: \.isBrushwork) {
                state.layers[i].tiles = strokes.tiles
                state.layers[i].isVisible = true
            } else {
                state.layers.insert(
                    PaintLayer(id: UUID(), name: "Brush strokes", opacity: 1, isVisible: true, isBrushwork: true, tiles: strokes.tiles),
                    at: 0)
            }
        }
    }

    public var hasBrushwork: Bool { layers.contains(where: \.isBrushwork) }

    public struct Brushwork: Sendable { let tiles: [PaintTile?] }
}

extension PaintOver.BrushworkPlan {
    private typealias Wet = SIMD4<Float>

    private struct Swipe {
        var center: Vec2
        var way: Vec2
        var long: Float
        var wide: Float
        var bow: Float
        var part: UInt8
        var seed: Float
        var colors: (Wet, Wet, Wet)
    }

    /// Takes a second or so.
    public func build() -> PaintOver.Brushwork {
        let width = picture.width, height = picture.height, count = width * height
        let canvas = UnsafeMutablePointer<Wet>.allocate(capacity: count)
        defer { canvas.deallocate() }
        let source = Shared(picture.dots), out = Shared(canvas)
        parallelRanges(height, grain: 32) { rows in
            for i in rows.lowerBound * width..<rows.upperBound * width { (out.value + i).initialize(to: Wet(source.value[i]) / 255) }
        }
        // The widest strokes are about a thirtieth of the picture.
        let scale = Float(max(width, height)) / 2400
        var dice = Dice(41)
        for (level, wide) in [Float(44), 20, 9].enumerated() {
            let r = max(wide * scale, 1.5), goal = Guide(picture, radius: r)
            var swipes: [Swipe] = []
            let step = r * 0.95
            var y = step / 2
            while y < Float(height) {
                var x = step / 2
                while x < Float(width) {
                    let p = Vec2(x + (dice.next() - 0.5) * step, y + (dice.next() - 0.5) * step)
                    x += step
                    let (chance, lean, seed, bow) = (dice.next(), dice.next(), dice.next(), dice.next())
                    let px = clamp(Int(p.x), 0, width - 1), py = clamp(Int(p.y), 0, height - 1)
                    let detail = goal.detail(p)
                    // Fine ones only where there is something fine to show.
                    if level > 0, detail < (level == 1 ? 0.012 : 0.022), chance > (level == 1 ? 0.16 : 0.03) { continue }
                    // Along the edge of light and dark, and where there is none, aslant.
                    let slope = goal.slope(p), steep = slope.length
                    var way = Vec2(-slope.y, slope.x) * (1 / max(steep, 1e-6))
                    let loose = Vec2(cos(-0.9 + lean * 0.9), sin(-0.9 + lean * 0.9))
                    let sure = smoothstep(0.004, 0.03, steep)
                    if way.dot(loose) < 0 { way = way * -1 }
                    way = way * sure + loose * (1 - sure)
                    way = way * (1 / max(way.length, 1e-6))
                    let long = r * (2.2 + 2.2 * seed) * (1 - 0.35 * sure * Float(level) / 2)
                    let part = map?.parts[py * width + px] ?? 0
                    // Never a color from beyond the edge of the thing it is on.
                    func color(_ share: Float) -> Wet { average(at: p + way * (long * share), on: part, reach: r * 0.5, else: picture.dots[py * width + px]) }
                    swipes.append(Swipe(
                        center: p, way: way, long: long, wide: r, bow: (bow - 0.5) * 0.25, part: part, seed: seed * 200,
                        colors: (color(-0.6), color(0), color(0.6))))
                }
                y += step
            }
            // Not row by row, or every one would overlap the last in the same way.
            for i in stride(from: swipes.count - 1, to: 0, by: -1) { swipes.swapAt(i, Int(dice.next() * Float(i + 1))) }
            lay(swipes, on: canvas)
        }
        return PaintOver.Brushwork(tiles: tiles(canvas))
    }

    private func average(at p: Vec2, on part: UInt8, reach: Float, else fallback: Dot) -> Wet {
        var sum = Wet.zero, n: Float = 0
        for dy in -2...2 {
            for dx in -2...2 {
                let x = Int(p.x + Float(dx) * reach / 2), y = Int(p.y + Float(dy) * reach / 2)
                guard x >= 0, y >= 0, x < picture.width, y < picture.height else { continue }
                if let map, map.parts[y * picture.width + x] != part { continue }
                sum += Wet(picture.dots[y * picture.width + x])
                n += 1
            }
        }
        return (n > 0 ? sum / n : Wet(fallback)) / 255
    }

    /// Each core paints its own strip of the picture, all strokes in the same order.
    private func lay(_ swipes: [Swipe], on canvas: UnsafeMutablePointer<Wet>) {
        let width = picture.width, height = picture.height, out = Shared(canvas), noise = NoiseField.shared, map = map
        let strip = 48, strips = (height + strip - 1) / strip
        // Which strokes reach into which strip, so that nobody has to go through all of them.
        var lists = [[Int32]](repeating: [], count: strips)
        for (i, s) in swipes.enumerated() {
            let reach = abs(s.way.y) * s.long * 1.2 + s.wide * 1.3 + 1
            let a = Int(max(0, s.center.y - reach)) / strip, b = min(strips - 1, Int(max(0, s.center.y + reach)) / strip)
            if a <= b { for k in a...b { lists[k].append(Int32(i)) } }
        }
        let work = lists
        parallelRanges(strips, grain: 1) { part in
            func run(_ parts: UnsafeBufferPointer<UInt8>?) {
                for k in part {
                    let rows = k * strip..<min(height, (k + 1) * strip)
                    for i in work[k] { swipe(swipes[Int(i)], rows, width, parts, noise, out.value) }
                }
            }
            if let map { map.parts.withUnsafeBufferPointer { run($0) } } else { run(nil) }
        }
    }

    private func swipe(
        _ s: Swipe, _ rows: Range<Int>, _ width: Int, _ parts: UnsafeBufferPointer<UInt8>?, _ noise: NoiseField,
        _ out: UnsafeMutablePointer<Wet>
    ) {
        let hx = abs(s.way.x) * s.long * 1.1 + s.wide * 1.25 + 1, hy = abs(s.way.y) * s.long * 1.1 + s.wide * 1.25 + 1
        let x0 = max(0, Int(s.center.x - hx)), x1 = min(width, Int(s.center.x + hx) + 2)
        let y0 = max(rows.lowerBound, Int(s.center.y - hy)), y1 = min(rows.upperBound, Int(s.center.y + hy) + 2)
        guard x0 < x1, y0 < y1 else { return }
        let fine = clamp(s.wide * 0.3, 3, 9), edge = max(1.2 / s.wide, 0.05)
        for y in y0..<y1 {
            let dy = Float(y) + 0.5 - s.center.y
            for x in x0..<x1 {
                let dx = Float(x) + 0.5 - s.center.x
                let a = (dx * s.way.x + dy * s.way.y) / s.long
                let b = (dy * s.way.x - dx * s.way.y) / s.wide + s.bow * a * a * 2
                guard abs(a) < 1.1, abs(b) < 1 else { continue }
                if let parts, parts[y * width + x] != s.part { continue }
                let hair = noise.at(b * fine + s.seed, 5)
                let ahead = 1 - abs(a + (hair - 0.5) * 0.3), side = 1 - abs(b)
                guard ahead > 0, side > 0 else { continue }
                // It runs dry toward its end.
                let cover = min(1, side / edge) * min(1, ahead * s.long / s.wide / edge)
                    * smoothstep(0, 0.35, hair + 0.55 - a * 0.35)
                guard cover > 0.01 else { continue }
                let ridge = noise.at(b * fine + s.seed + 0.35, 5) - hair
                var c = a < 0 ? s.colors.1 + (s.colors.0 - s.colors.1) * min(1, -a) : s.colors.1 + (s.colors.2 - s.colors.1) * min(1, a)
                c *= 1 + ridge * 0.13 + (noise.at(s.seed, 9) - 0.5) * 0.11
                c.w = 1
                out[y * width + x] += (c - out[y * width + x]) * cover
            }
        }
    }

    private func tiles(_ canvas: UnsafeMutablePointer<Wet>) -> [PaintTile?] {
        let side = PaintTile.side, width = picture.width, height = picture.height
        let tiles = (0..<across * down).map { _ in PaintTile() }, from = Shared(canvas), across = across
        let source = Shared(picture.dots), map = map
        parallelRanges(tiles.count, grain: 4) { work in
            for i in work {
                let x0 = i % across * side, y0 = i / across * side
                for y in y0..<min(height, y0 + side) {
                    for x in x0..<min(width, x0 + side) {
                        var c = from.value[y * width + x]
                        if let map, x > 0, y > 0, x < width - 1, y < height - 1 {
                            // Where two things meet, the picture has a smoother edge than strokes that stop there.
                            let at = y * width + x, part = map.parts[at]
                            if map.parts[at - 1] != part || map.parts[at + 1] != part || map.parts[at - width] != part || map.parts[at + width] != part {
                                c += (Wet(source.value[at]) / 255 - c) * 0.65
                            }
                        }
                        c = (c * 255 + 0.5).clamped(lowerBound: .zero, upperBound: Wet(repeating: 255))
                        c.w = 255
                        tiles[i].dots[(y - y0) * side + x - x0] = Dot(c)
                    }
                }
            }
        }
        return tiles
    }
}

/// A small, soft copy of a picture that says which color, slope and amount of detail is where.
private struct Guide {
    typealias Wet = SIMD4<Float>
    let cell: Float
    let width: Int
    let height: Int
    private var colors: [Wet]
    private var details: [Float]

    init(_ picture: FlatPicture, radius: Float) {
        let size = max(1, Int(radius * 0.5))
        let w = (picture.width + size - 1) / size, h = (picture.height + size - 1) / size
        cell = Float(size)
        width = w
        height = h
        var colors = [Wet](repeating: .zero, count: w * h), details = [Float](repeating: 0, count: w * h)
        colors.withUnsafeMutableBufferPointer { c in
            details.withUnsafeMutableBufferPointer { d in
                let out = Shared((c, d)), dots = Shared(picture.dots), pw = picture.width, ph = picture.height
                parallelRanges(h, grain: 8) { rows in
                    let (c, d) = out.value
                    for y in rows {
                        for x in 0..<w {
                            var sum = Wet.zero, squares: Float = 0, n: Float = 0
                            for v in y * size..<min(ph, (y + 1) * size) {
                                for u in x * size..<min(pw, (x + 1) * size) {
                                    let dot = Wet(dots.value[v * pw + u]) / 255
                                    let bright = Guide.bright(dot)
                                    sum += dot
                                    squares += bright * bright
                                    n += 1
                                }
                            }
                            c[y * w + x] = sum / n
                            let mean = Guide.bright(sum / n)
                            d[y * w + x] = max(0, squares / n - mean * mean).squareRoot()
                        }
                    }
                }
            }
        }
        self.colors = colors
        self.details = details
    }

    static func bright(_ c: Wet) -> Float { c.x * 0.3 + c.y * 0.55 + c.z * 0.15 }

    private func index(_ x: Int, _ y: Int) -> Int { clamp(y, 0, height - 1) * width + clamp(x, 0, width - 1) }

    func slope(_ p: Vec2) -> Vec2 {
        let x = Int(p.x / cell), y = Int(p.y / cell)
        func b(_ dx: Int, _ dy: Int) -> Float { Self.bright(colors[index(x + dx, y + dy)]) }
        return Vec2(
            b(1, 0) * 2 + b(1, -1) + b(1, 1) - b(-1, 0) * 2 - b(-1, -1) - b(-1, 1),
            b(0, 1) * 2 + b(-1, 1) + b(1, 1) - b(0, -1) * 2 - b(-1, -1) - b(1, -1)) / 8
    }

    func detail(_ p: Vec2) -> Float {
        let x = Int(p.x / cell), y = Int(p.y / cell)
        return max(details[index(x, y)], slope(p).length)
    }
}
