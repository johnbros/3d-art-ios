import Foundation

/// One stroke on a painting, from touching down to lifting off.
///
/// The stroke is gathered on a sheet of its own and laid over the layer as it was before, every
/// time something is added to it. So going over the same spot within a stroke doesn't pile up
/// rounding errors, and how strong it is can be set for the stroke as a whole.
final class PaintOverStroke {
    typealias Wet = SIMD4<Float>

    private unowned let painting: PaintOver
    private let brush: PaintOverBrush
    private let settings: PaintOverSettings
    /// In dots of the picture.
    private let radius: Float
    private let layer: Int
    private let width: Int
    private let height: Int
    private let across: Int

    /// The paint of this stroke, multiplied by its cover. Untouched parts never take up memory.
    private let sheet: UnsafeMutablePointer<Wet>
    /// What lies under it, for brushes that take their color from there. Filled square by square.
    private let below: UnsafeMutablePointer<Wet>?
    private var hasBelow: [Bool]
    /// How much of each dot is part of the thing it started on.
    private var inside: [Int: [UInt8]] = [:]
    private let insidePart: UInt8?

    /// The layer as it was, for each square touched.
    private var before: [Int: PaintTile?] = [:]
    /// Touched since the squares were last put together.
    private var changed: [Int: (x: Range<Int>, y: Range<Int>)] = [:]

    private var dice: Dice
    private let seed: Float
    private let noise = NoiseField.shared

    // The way of the finger.
    private var finger: Vec2
    private var tip: Vec2
    private var middle: Vec2
    private var last: Vec2
    private var untilNext: Float = 0
    private var way: Vec2?
    /// How far it has gone, in radii.
    private var along: Float = 0
    private var pressCount = 0
    /// The colors on the hairs of the brush.
    private var hairs: [Wet] = []
    /// How far away the place is where the finger came down, for mist.
    private let startDistance: Float
    private let color: Wet

    init(
        on painting: PaintOver, brush: PaintOverBrush, settings: PaintOverSettings, at place: Vec2, radius: Float,
        staysInside: Bool
    ) {
        self.painting = painting
        self.brush = brush
        self.settings = settings
        self.radius = max(radius, 0.75)
        layer = painting.currentIndex
        width = painting.width
        height = painting.height
        across = painting.across
        func sheet() -> UnsafeMutablePointer<Wet> {
            // The system hands out empty memory only as it is touched, so a whole picture's worth
            // costs next to nothing until it is painted on.
            calloc(painting.width * painting.height, MemoryLayout<Wet>.stride)!
                .bindMemory(to: Wet.self, capacity: painting.width * painting.height)
        }
        self.sheet = sheet()
        below = brush.looksBelow ? sheet() : nil
        hasBelow = Array(repeating: false, count: painting.across * painting.down)
        dice = Dice(painting.strokeCount)
        seed = Float(painting.strokeCount % 97) * 11.37
        finger = place
        tip = place
        middle = place
        last = place
        let x = clamp(Int(place.x), 0, painting.width - 1), y = clamp(Int(place.y), 0, painting.height - 1)
        let at = y * painting.width + x
        if let map = painting.map {
            insidePart = staysInside && brush.staysInside ? map.parts[at] : nil
            startDistance = Float(map.distances[at])
        } else {
            insidePart = nil
            startDistance = 0
        }
        color = Wet(Float(settings.color.x), Float(settings.color.y), Float(settings.color.z), 255) / 255
    }

    deinit {
        free(sheet)
        free(below)
    }

    // MARK: The way of the finger

    func move(to place: Vec2) {
        finger = place
        // A little behind the finger, which takes out its shaking.
        curve(to: tip + (place - tip) * 0.6)
    }

    private func curve(to new: Vec2) {
        let corner = tip, from = middle
        guard (new - corner).length > 0.01 else { return }
        tip = new
        middle = (corner + new) / 2
        // A curve that only comes near the corners, so a quick circle isn't a polygon.
        let length = (corner - from).length + (middle - corner).length
        let steps = max(1, Int(length / max(radius * 0.05, 1)))
        for i in 1...steps {
            let t = Float(i) / Float(steps), s = 1 - t
            go(to: from * (s * s) + corner * (2 * s * t) + middle * (t * t))
        }
    }

    private func go(to place: Vec2) {
        let step = place - last, length = step.length
        guard length > 0 else { return }
        let gap = max(brush.spacing * radius, 0.5)
        var at = untilNext
        while at <= length {
            press(at: last + step * (at / length), toward: step / length)
            at += gap
        }
        untilNext = at - length
        last = place
    }

    /// The finger lifted.
    func finish() {
        curve(to: finger)
        go(to: finger)
        if pressCount == 0 { press(at: finger, toward: Vec2(1, 0), isTap: true) }
        blend()
        // Squares that came to nothing don't have to be kept.
        for i in before.keys {
            if let tile = painting.state.layers[layer].tiles[i], tile.isEmpty { painting.setTile(nil, i, in: layer) }
        }
    }

    func cancel() {
        for (i, tile) in before {
            painting.setTile(tile, i, in: layer)
            painting.mark(i / across..<i / across + 1, i % across..<i % across + 1)
        }
        before = [:]
        changed = [:]
    }

    var hasPaint: Bool { !before.isEmpty }

    // MARK: Presses

    private func press(at place: Vec2, toward new: Vec2, isTap: Bool = false) {
        // Until it is clear which way it goes, hairs would fan out.
        var turned = new
        if let way {
            turned = way + (new - way) * 0.25
            let l = turned.length
            turned = l > 0.05 ? turned / l : new
        }
        way = turned
        along += brush.spacing
        pressCount += 1
        switch brush {
        case .paint: hairy(at: place, turned, isTap: isTap)
        case .brushwork:
            takeColors(at: place, turned)
            hairy(at: place, turned, isTap: isTap)
        case .rough: grainy(at: place)
        case .soft, .erase, .shadow, .light: airy(at: place)
        case .mist: misty(at: place)
        case .leaves: for _ in 0..<(isTap ? 40 : 11) { leaf(near: place) }
        case .sparks: for _ in 0..<(isTap ? 7 : 2) { spark(near: place) }
        case .smudge: smudge(at: place, step: new * max(brush.spacing * radius, 0.5))
        }
    }

    /// Runs over the dots within reach of a place, a row at a time, on several cores when there
    /// are many.
    @inline(__always)
    private func rows(
        around c: Vec2, reach: Float, _ body: @Sendable (_ y: Int, _ x: Range<Int>, _ out: UnsafeMutablePointer<Wet>) -> Void
    ) {
        let x0 = max(0, Int((c.x - reach).rounded(.down))), x1 = min(width, Int((c.x + reach).rounded(.up)) + 1)
        let y0 = max(0, Int((c.y - reach).rounded(.down))), y1 = min(height, Int((c.y + reach).rounded(.up)) + 1)
        guard x0 < x1, y0 < y1 else { return }
        touch(x0..<x1, y0..<y1)
        let out = Shared(sheet), w = width
        parallelRanges(y1 - y0, grain: max(16, 24_000 / (x1 - x0))) { part in
            for y in part { body(y + y0, x0..<x1, out.value + (y + y0) * w) }
        }
    }

    private func touch(_ x: Range<Int>, _ y: Range<Int>) {
        let side = PaintTile.side
        for ty in y.lowerBound / side...(y.upperBound - 1) / side {
            for tx in x.lowerBound / side...(x.upperBound - 1) / side {
                let i = ty * across + tx
                let xs = max(x.lowerBound, tx * side)..<min(x.upperBound, (tx + 1) * side)
                let ys = max(y.lowerBound, ty * side)..<min(y.upperBound, (ty + 1) * side)
                if let old = changed[i] {
                    changed[i] = (
                        min(old.x.lowerBound, xs.lowerBound)..<max(old.x.upperBound, xs.upperBound),
                        min(old.y.lowerBound, ys.lowerBound)..<max(old.y.upperBound, ys.upperBound))
                } else {
                    changed[i] = (xs, ys)
                }
                if below != nil, !hasBelow[i] { fillBelow(i) }
            }
        }
    }

    /// The picture as it was before this stroke, up to the layer in hand.
    private func fillBelow(_ i: Int) {
        guard let below else { return }
        hasBelow[i] = true
        let side = PaintTile.side, x = i % across * side, y = i / across * side
        let w = min(side, width - x), h = min(side, height - y)
        // A square this stroke has already painted on would show it too.
        let live = painting.state.layers[layer].tiles[i], old = before[i]
        if let old { painting.setTile(old, i, in: layer) }
        withUnsafeTemporaryAllocation(of: Dot.self, capacity: side * side) { dots in
            painting.compose(
                x: x, y: y, width: w, height: h, into: dots.baseAddress!, rowLength: side, upTo: painting.state.current)
            for row in 0..<h {
                let to = below + (y + row) * width + x
                for k in 0..<w { to[k] = Wet(dots[row * side + k]) / 255 }
            }
        }
        if old != nil { painting.setTile(live, i, in: layer) }
    }

    // MARK: Kinds of paint

    private static let hairCount = 24

    /// Takes up colors across the width of the brush, a little at a time.
    private func takeColors(at c: Vec2, _ way: Vec2) {
        guard let below else { return }
        touch(
            clamp(Int(c.x - radius), 0, width - 1)..<clamp(Int(c.x + radius), 0, width - 1) + 1,
            clamp(Int(c.y - radius), 0, height - 1)..<clamp(Int(c.y + radius), 0, height - 1) + 1)
        let isNew = hairs.isEmpty
        if isNew { hairs = Array(repeating: .zero, count: Self.hairCount) }
        for k in 0..<Self.hairCount {
            let side = (Float(k) + 0.5) / Float(Self.hairCount) * 2 - 1
            let p = c + Vec2(-way.y, way.x) * (side * radius * 0.95)
            let x = clamp(Int(p.x), 0, width - 1), y = clamp(Int(p.y), 0, height - 1)
            // A hair that is off the thing takes nothing from beyond its edge.
            if !isNew, let insidePart, let map = painting.map, map.parts[y * width + x] != insidePart { continue }
            let found = below[y * width + x]
            // Some hairs hold on to their color for longer, which leaves streaks.
            let keep: Float = isNew ? 0 : 0.86 + 0.11 * noise.at(Float(k) * 1.7 + seed, 3.3)
            hairs[k] = found + (hairs[k] - found) * keep
        }
    }

    /// A flat brush with hairs that run dry one after the other.
    private func hairy(at c: Vec2, _ way: Vec2, isTap: Bool) {
        let r = radius, noise = noise, seed = seed, u = along, inverse = 1 / r
        let isOwn = brush == .brushwork, hairs = hairs, color = color, count = Float(Self.hairCount)
        // Goes dry over a long way, and never quite.
        let dry = isOwn ? 0.10 + 0.10 * min(1, u / 30) : 0.04 + 0.30 * min(1, u / 26)
        // Hairs are about as wide as in life: a large brush has more of them.
        let fine = clamp(r * 0.28, 5, 26)
        let edge = max(inverse * 1.2, 0.03)
        rows(around: c, reach: r * 1.12) { y, xs, out in
            let dy = (Float(y) + 0.5 - c.y) * inverse
            for x in xs {
                let dx = (Float(x) + 0.5 - c.x) * inverse
                let a = dx * way.x + dy * way.y, b = dy * way.x - dx * way.y
                let wobble = (noise.at(u * 1.3 + seed, b > 0 ? 11 : 47) - 0.5) * 0.16
                let side = 1 - wobble - abs(b)
                guard side > 0 else { continue }
                let hair = noise.at(b * fine + seed * 3, 5), patch = noise.at(b * 3.1 + seed, u * 0.45)
                // Each hair touches down and lifts at its own moment.
                let lag = (hair - 0.5) * 0.7
                let long: Float = isTap ? 0.75 : 0.22
                let ahead = long - abs(a + lag * 0.6)
                guard ahead > 0 else { continue }
                let paint = hair * 0.55 + patch * 0.45 + min(side * 1.6, 0.25)
                let cover = smoothstep(dry, dry + 0.30, paint) * min(1, side / edge) * min(1, ahead / edge)
                guard cover > out[x].w else { continue }
                // Light catches one side of each ridge of paint.
                let ridge = noise.at(b * fine + seed * 3 + 0.35, 5) - hair
                let shade = 1 + ridge * 0.22 + (patch - 0.5) * 0.10
                var base = color
                if isOwn {
                    let k = clamp((b + 1) / 2 * count - 0.5, 0, count - 1.001), i = Int(k), t = k - Float(i)
                    base = hairs[i] + (hairs[i + 1] - hairs[i]) * t
                }
                var c = base * shade
                // Warmer in the light and cooler in the dark, as in life.
                c.x += (patch - 0.5) * 0.03
                c.z -= (patch - 0.5) * 0.04
                c = c.clamped(lowerBound: .zero, upperBound: .one) * cover
                c.w = cover
                out[x] = c
            }
        }
    }

    /// Catches only on the bumps of a rough ground, which stays where it is.
    private func grainy(at c: Vec2) {
        guard let below else { return }
        let r = radius, noise = noise, color = color, seed = seed, inverse = 1 / r
        // The ground is as rough for a small brush as it can be seen.
        let size = clamp(r * 0.045, 0.9, 5), light = Shared(below), w = width
        rows(around: c, reach: r * 1.15) { y, xs, out in
            let fy = Float(y) + 0.5, dy = (fy - c.y) * inverse, under = light.value + y * w
            for x in xs {
                let fx = Float(x) + 0.5, dx = (fx - c.x) * inverse, d = (dx * dx + dy * dy).squareRoot()
                guard d < 1.15 else { continue }
                let gx = fx / size, gy = fy / size
                let grain = noise.at(gx, gy) * 0.34 + noise.at(gx * 0.41 + 9, gy * 0.41 + 71) * 0.3
                    + noise.at(gx * 0.13 + 50, gy * 0.13 + 7) * 0.24 + noise.at(gx * 2.3, gy * 2.3) * 0.12
                let reach = (1.1 - d) * 1.15
                let cover = smoothstep(grain - 0.02, grain + 0.14, min(reach, 0.64))
                guard cover > out[x].w else { continue }
                let shade = 0.84 + 0.32 * noise.at(gx * 0.6 + seed, gy * 0.6) + (noise.at(gx * 0.05, gy * 0.05 + seed) - 0.5) * 0.3
                var p = (color * (shade * Self.lit(under[x], 0.65))).clamped(lowerBound: .zero, upperBound: .one) * cover
                p.w = cover
                out[x] = p
            }
        }
    }

    /// How bright something would be where it lies, going by the picture there. Dirt and leaves in the
    /// shade have to be dark, or they look pasted on.
    @inline(__always)
    private static func lit(_ under: Wet, _ share: Float) -> Float {
        let bright = under.x * 0.3 + under.y * 0.55 + under.z * 0.15
        return 1 + (clamp(bright * 2, 0.22, 1.5) - 1) * share
    }

    /// Builds up with no edge to see.
    private func airy(at c: Vec2) {
        let r = radius, inverse = 1 / r, color = color, brush = brush
        let flow: Float = brush == .erase ? 0.5 : brush == .light ? 0.075 : 0.11
        rows(around: c, reach: r) { y, xs, out in
            let dy = (Float(y) + 0.5 - c.y) * inverse
            for x in xs {
                let dx = (Float(x) + 0.5 - c.x) * inverse, d2 = dx * dx + dy * dy
                guard d2 < 1 else { continue }
                let f = 1 - d2
                switch brush {
                case .erase:
                    // Firm, so it takes things away and doesn't just make them fainter.
                    let w = min(1, f * 2.2) * flow
                    out[x] = out[x] * (1 - w) + Wet(0, 0, 0, w)
                case .light:
                    // Hot in the middle, with a wide glow around it. It covers nothing.
                    let w = (f * f * 0.45 + f * f * f * f * f * 0.9) * flow
                    var p = out[x] + color * w
                    p.w = 0
                    out[x] = pointwiseMin(p, Wet(repeating: 2))
                case .shadow:
                    let w = f * f * flow
                    out[x] = out[x] * (1 - w) + color * (w * 0.5) + Wet(0, 0, 0, w * 0.5)
                default:
                    let w = f * f * flow
                    out[x] = out[x] * (1 - w) + color * w
                }
            }
        }
    }

    /// Clouds that thin out over whatever is nearer than the place the finger came down on.
    private func misty(at c: Vec2) {
        let r = radius, inverse = 1 / r, color = color, noise = noise, seed = seed, start = startDistance
        let map = painting.map, w = width
        rows(around: c, reach: r) { y, xs, out in
            let fy = Float(y) + 0.5, dy = (fy - c.y) * inverse
            func lay(_ distances: UnsafeBufferPointer<UInt16>?) {
                for x in xs {
                    let fx = Float(x) + 0.5, dx = (fx - c.x) * inverse, d2 = dx * dx + dy * dy
                    guard d2 < 1 else { continue }
                    var behind: Float = 1
                    if let distances {
                        let d = Float(distances[y * w + x])
                        // Nearer by a tenth of the whole depth of the scene is clear of it.
                        behind = smoothstep(start - 6000, start - 900, d)
                    }
                    guard behind > 0 else { continue }
                    let size = 1 / (r * 0.75)
                    let cloud = smoothstep(0.30, 0.74, noise.cloud(fx * size * 0.7 + seed, fy * size * 1.5))
                    let f = 1 - d2, k = f * f * (0.25 + 0.75 * cloud) * behind * 0.10
                    out[x] = out[x] * (1 - k) + color * k
                }
            }
            if let map { map.distances.withUnsafeBufferPointer { lay($0) } } else { lay(nil) }
        }
    }

    /// Small bunches, dark ones first and light ones on top, which is all it takes to look thick.
    private func leaf(near c: Vec2) {
        let round = dice.next() * 2 * .pi, off = pow(dice.next(), 0.6) * radius
        let p = c + Vec2(cos(round), sin(round)) * off
        let x = clamp(Int(p.x), 0, width - 1), y = clamp(Int(p.y), 0, height - 1)
        touch(x..<x + 1, y..<y + 1)
        // Against the sky they are seen from their dark side.
        let isSky = painting.map.map { $0.parts[y * width + x] == 0 } ?? false
        let place = isSky ? 0.42 : Self.lit(below![y * width + x], 0.8)
        // Lower ones are in the shade of the ones above.
        let light = clamp(0.34 + dice.next() * 0.8 - (p.y - c.y) / radius * 0.28, 0.2, 1.25) * place
        let size = max(radius * dice.roll(0.07...0.17), 1.4)
        let hang = dice.next() < 0.5 ? dice.roll(0.3...1.3) : Float.pi - dice.roll(0.3...1.3)
        let way = Vec2(cos(hang), sin(hang)), warm = (dice.next() - 0.35) * 0.12 * light
        let tone = (color * light + Wet(warm, warm * 0.5, 0, 0)).clamped(lowerBound: .zero, upperBound: .one)
        let sheen = pointwiseMin(tone * 1.2, .one), inverse = 1 / size
        rows(around: p, reach: size) { y, xs, out in
            let dy = (Float(y) + 0.5 - p.y) * inverse
            for x in xs {
                let dx = (Float(x) + 0.5 - p.x) * inverse
                let a = dx * way.x + dy * way.y, b = dy * way.x - dx * way.y
                guard abs(a) < 1 else { continue }
                // Widest before the middle, and pointed.
                let half = 0.44 * (1 - a * a) * (1 - 0.35 * a)
                let cover = clamp((half - abs(b)) * size + 0.5, 0, 1)
                guard cover > 0 else { continue }
                var ink = b > 0 ? tone : sheen
                ink.w = 1
                out[x] = out[x] * (1 - cover) + ink * cover
            }
        }
    }

    /// Points of light with a glow, a few of them long as if they flew.
    private func spark(near c: Vec2) {
        let round = dice.next() * 2 * .pi, off = dice.next().squareRoot() * radius
        let p = c + Vec2(cos(round), sin(round)) * off
        let share = dice.next(), size = max(radius * (0.018 + 0.055 * share * share * share), 0.9)
        let long: Float = dice.next() < 0.35 ? dice.roll(1.6...3.2) : 1
        let turn = -Float.pi / 2 + dice.roll(-0.7...0.7), way = Vec2(cos(turn), sin(turn)), power = dice.roll(0.45...1.1)
        let reach = size * 5 * long, color = color
        rows(around: p, reach: reach) { y, xs, out in
            let dy = Float(y) + 0.5 - p.y
            for x in xs {
                let dx = Float(x) + 0.5 - p.x
                let a = (dx * way.x + dy * way.y) / (size * long), b = (dy * way.x - dx * way.y) / size
                let d2 = a * a + b * b
                guard d2 < 25 else { continue }
                let fade = 1 - d2 / 25, glow = exp(-d2 * 1.1) * 1.3 + 0.10 * fade * fade / (1 + d2)
                var q = out[x] + (color + Wet(repeating: 0.5) * exp(-d2 * 2.5)) * (glow * power)
                q.w = 0
                out[x] = pointwiseMin(q, Wet(repeating: 2))
            }
        }
    }

    /// Every dot takes some of the color of the dot behind it.
    private func smudge(at c: Vec2, step: Vec2) {
        guard let below else { return }
        let r = radius, inverse = 1 / r, strength = 0.55 + 0.42 * settings.strength, w = width, h = height
        let reach = r + step.length + 2
        let x0 = max(0, Int(c.x - reach)), x1 = min(w, Int(c.x + reach) + 2)
        let y0 = max(0, Int(c.y - reach)), y1 = min(h, Int(c.y + reach) + 2)
        guard x1 - x0 > 2, y1 - y0 > 2 else { return }
        touch(x0..<x1, y0..<y1)
        let n = x1 - x0
        withUnsafeTemporaryAllocation(of: Wet.self, capacity: n * (y1 - y0)) { old in
            for y in y0..<y1 { (old.baseAddress! + (y - y0) * n).initialize(from: below + y * w + x0, count: n) }
            let from = Shared(UnsafePointer(old.baseAddress!)), to = Shared((below, sheet)), noise = noise, seed = seed
            parallelRanges(y1 - y0, grain: max(16, 16_000 / n)) { part in
                let from = from.value, (below, sheet) = to.value
                for row in part {
                    let y = row + y0, dy = (Float(y) + 0.5 - c.y) * inverse
                    for x in x0..<x1 {
                        let dx = (Float(x) + 0.5 - c.x) * inverse, d2 = dx * dx + dy * dy
                        guard d2 < 1 else { continue }
                        let f = 1 - d2
                        // Not quite even, so that it leaves the marks of a brush.
                        let pull = min(1, f * 2.2) * strength * (0.82 + 0.18 * noise.at(Float(x) * 0.31 + seed, Float(y) * 0.31))
                        let px = clamp(Float(x - x0) - step.x, 0, Float(n - 1) - 0.001), py = clamp(Float(row) - step.y, 0, Float(y1 - y0 - 1) - 0.001)
                        let ix = Int(px), iy = Int(py), u = px - Float(ix), v = py - Float(iy), i = iy * n + ix
                        let top = from[i] + (from[i + 1] - from[i]) * u, low = from[i + n] + (from[i + n + 1] - from[i + n]) * u
                        let back = top + (low - top) * v
                        let at = y * w + x
                        below[at] += (back - below[at]) * pull
                        // Once it has been touched it is paint, all of it.
                        let cover = max(sheet[at].w, min(1, f * 5))
                        var p = below[at] * cover
                        p.w = cover
                        sheet[at] = p
                    }
                }
            }
        }
    }

    // MARK: Onto the layer

    private func insideShares(_ i: Int) -> [UInt8] {
        if let known = inside[i] { return known }
        let side = PaintTile.side, x0 = i % across * side, y0 = i / across * side
        var out = [UInt8](repeating: 0, count: side * side)
        guard let map = painting.map, let part = insidePart else { return out }
        map.parts.withUnsafeBufferPointer { parts in
            for y in y0..<min(height, y0 + side) {
                for x in x0..<min(width, x0 + side) {
                    // The share of nine dots, so the edge isn't a staircase.
                    var n = 0
                    for v in max(0, y - 1)...min(height - 1, y + 1) {
                        for u in max(0, x - 1)...min(width - 1, x + 1) where parts[v * width + u] == part { n += 1 }
                    }
                    out[(y - y0) * side + x - x0] = UInt8(min(255, n * 30))
                }
            }
        }
        inside[i] = out
        return out
    }

    /// Lays the stroke over the layer as it was.
    func blend() {
        guard !changed.isEmpty else { return }
        let side = PaintTile.side
        var work: [(i: Int, x: Range<Int>, y: Range<Int>, from: PaintTile?, to: PaintTile, inside: [UInt8]?)] = []
        for (i, area) in changed {
            let old: PaintTile?
            if let known = before[i] {
                old = known
            } else {
                old = painting.state.layers[layer].tiles[i]
                before[i] = .some(old)
                painting.setTile(old.map(PaintTile.init(copying:)) ?? PaintTile(), i, in: layer)
            }
            work.append((i, area.x, area.y, old, painting.state.layers[layer].tiles[i]!, insidePart == nil ? nil : insideShares(i)))
            painting.mark(i / across..<i / across + 1, i % across..<i % across + 1)
        }
        changed.removeAll(keepingCapacity: true)
        let sheet = Shared(sheet), jobs = work, w = width, across = across, brush = brush
        let strength: Float = brush == .smudge || brush == .brushwork ? 1 : settings.strength
        parallelRanges(jobs.count, grain: 1) { part in
            for job in part {
                let (i, xs, ys, from, to, inside) = jobs[job]
                let x0 = i % across * side, y0 = i / across * side
                for y in ys {
                    for x in xs {
                        var p = sheet.value[y * w + x]
                        let at = (y - y0) * side + x - x0
                        var share = strength
                        if let inside { share *= Float(inside[at]) / 255 }
                        let under = from.map { Wet($0.dots[at]) } ?? .zero
                        if p == .zero || share <= 0 {
                            to.dots[at] = from?.dots[at] ?? .zero
                            continue
                        }
                        p *= share
                        let sum = brush == .erase ? under * (1 - p.w) : p * 255 + under * (1 - p.w)
                        // Half a step of noise, so that soft paint has no bands.
                        let step = UInt32(truncatingIfNeeded: x &* 1_664_525 ^ y &* 22_695_477) &* 2_654_435_761
                        let round = Float(step >> 16) / 65536
                        to.dots[at] = Dot((sum + round).clamped(lowerBound: .zero, upperBound: Wet(repeating: 255)))
                    }
                }
            }
        }
    }
}

extension PaintOver {
    /// Puts the brush down.
    ///
    /// - Parameters:
    ///   - place: in dots of the picture, from its top left.
    ///   - radius: in dots of the picture.
    ///   - staysInside: keep to the thing the stroke starts on.
    /// - Returns: false when the layer in hand can't be seen, so nothing would show.
    @discardableResult
    public func beginStroke(
        _ brush: PaintOverBrush, _ settings: PaintOverSettings, at place: Vec2, radius: Float, staysInside: Bool = false
    ) -> Bool {
        finishStroke()
        finishAdjusting()
        guard current.isVisible, current.opacity > 0.02 else { return false }
        beforeStroke = state
        strokeCount += 1
        stroke = PaintOverStroke(on: self, brush: brush, settings: settings, at: place, radius: radius, staysInside: staysInside)
        return true
    }

    public func moveStroke(to place: Vec2) { stroke?.move(to: place) }

    /// Shows what was added since the last time. Call once for every picture on the screen.
    public func showStroke() { stroke?.blend() }

    public func finishStroke() {
        guard let stroke else { return }
        self.stroke = nil
        stroke.finish()
        if let beforeStroke, stroke.hasPaint { remember(beforeStroke) }
        beforeStroke = nil
    }

    public func cancelStroke() {
        stroke?.cancel()
        stroke = nil
        beforeStroke = nil
    }

    public var isStroking: Bool { stroke != nil }
}
