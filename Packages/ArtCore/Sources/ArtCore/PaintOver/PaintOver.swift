import Foundation

// Painting on top of a finished picture. The 3D scene gets the space and the light right, and
// what is painted over it adds the mood and the detail.

/// One dot of a layer: red, green and blue as the screen shows them, already multiplied by how
/// much they cover, and then the cover.
///
/// Colors may be brighter than their cover. Such a dot adds light, and doesn't hide what is under
/// it. A dark one that covers a little is a shadow. So paint, light and shade can lie on one layer
/// in the order they were put there, and nobody has to choose a layer for each.
public typealias Dot = SIMD4<UInt8>

/// A whole picture with nothing see-through in it, its rows from the top down.
public final class FlatPicture: @unchecked Sendable {
    public let width: Int
    public let height: Int
    let dots: UnsafeMutablePointer<Dot>

    /// - Parameter fill: writes every dot once. Nobody changes them afterward.
    public init(width: Int, height: Int, fill: (UnsafeMutableBufferPointer<Dot>) -> Void) {
        self.width = width
        self.height = height
        dots = .allocate(capacity: width * height)
        dots.initialize(repeating: Dot(0, 0, 0, 255), count: width * height)
        fill(UnsafeMutableBufferPointer(start: dots, count: width * height))
    }

    deinit { dots.deallocate() }

    public func read<T>(_ body: (UnsafeBufferPointer<Dot>) throws -> T) rethrows -> T {
        try withExtendedLifetime(self) { try body(UnsafeBufferPointer(start: dots, count: width * height)) }
    }
}

/// What each dot of a picture shows: which thing of the scene, and how far away.
public struct PictureMap: Equatable, Sendable {
    public var width: Int
    public var height: Int
    /// 0 where there is only sky.
    public var parts: [UInt8]
    /// From the nearest thing at 1 to the farthest at 65534, in equal steps of zoom. 65535 is the sky.
    public var distances: [UInt16]

    public init(width: Int, height: Int, parts: [UInt8], distances: [UInt16]) {
        precondition(parts.count == width * height && distances.count == width * height)
        self.width = width; self.height = height; self.parts = parts; self.distances = distances
    }

    /// - Parameter seen: for each dot, the number of a thing and its distance. Sky has 0 for both.
    public init(width: Int, height: Int, seen: UnsafeBufferPointer<SIMD2<Float>>) {
        var near = Float.infinity, far: Float = 0
        for s in seen where s.y > 0 { near = min(near, s.y); far = max(far, s.y) }
        let low = log2(max(near, 1e-6)), span = max(log2(max(far, 1e-6)) - low, 1e-3)
        self.width = width
        self.height = height
        parts = seen.map { UInt8(clamping: Int($0.x)) }
        distances = seen.map { s in
            s.y <= 0 ? .max : UInt16(clamp(1 + (log2(s.y) - low) / span * 65533, 1, 65534))
        }
    }
}

/// A square of a layer. Once a stroke is over it never changes, so undo and saving can hold on to
/// it while another one takes its place.
final class PaintTile: @unchecked Sendable {
    static let side = 128
    let dots: UnsafeMutablePointer<Dot>

    init() {
        dots = .allocate(capacity: Self.side * Self.side)
        dots.initialize(repeating: .zero, count: Self.side * Self.side)
    }

    init(copying other: PaintTile) {
        dots = .allocate(capacity: Self.side * Self.side)
        dots.initialize(from: other.dots, count: Self.side * Self.side)
    }

    deinit { dots.deallocate() }

    var isEmpty: Bool {
        UnsafeBufferPointer(start: dots, count: Self.side * Self.side).allSatisfy { $0 == .zero }
    }
}

public struct PaintLayer: Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var opacity: Float
    public var isVisible: Bool
    /// Made from the picture under it, and not by hand.
    public var isBrushwork = false
    /// Row by row. Nil where nothing was ever painted.
    var tiles: [PaintTile?]

    public var isEmpty: Bool { tiles.allSatisfy { $0 == nil } }
}

/// A picture of a scene with paint on it, and the way back through every stroke.
public final class PaintOver {
    public static let layerLimit = 8

    public let width: Int
    public let height: Int
    let across: Int
    let down: Int

    /// Everything undo goes back to.
    struct State {
        var picture: FlatPicture
        var map: PictureMap?
        /// From the bottom up.
        var layers: [PaintLayer]
        var current: UUID
    }

    private(set) var state: State
    public var picture: FlatPicture { state.picture }
    public var map: PictureMap? { state.map }
    public var layers: [PaintLayer] { state.layers }
    public var current: PaintLayer { state.layers.first { $0.id == state.current } ?? state.layers[0] }
    /// Goes up with every change, undo included.
    public private(set) var revision = 0

    private var past: [(state: State, byteCount: Int)] = []
    private var future: [(state: State, byteCount: Int)] = []
    public var undoByteLimit = 320 << 20
    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }

    /// Squares that look different since they were last taken.
    private var dirty: Set<Int>
    var stroke: PaintOverStroke?
    var beforeStroke: State?
    var strokeCount: UInt64 = 0
    /// Set while a slider is being dragged, so that all of it is one step.
    private var adjusting: State?

    public init(picture: FlatPicture, map: PictureMap? = nil) {
        width = picture.width
        height = picture.height
        across = (width + PaintTile.side - 1) / PaintTile.side
        down = (height + PaintTile.side - 1) / PaintTile.side
        let layer = PaintLayer(
            id: UUID(), name: "Paint", opacity: 1, isVisible: true, tiles: Array(repeating: nil, count: across * down))
        state = State(picture: picture, map: map, layers: [layer], current: layer.id)
        dirty = Set(0..<across * down)
    }

    /// A painting as it was saved.
    init?(picture: FlatPicture, map: PictureMap?, layers: [PaintLayer], current: UUID) {
        width = picture.width
        height = picture.height
        across = (width + PaintTile.side - 1) / PaintTile.side
        down = (height + PaintTile.side - 1) / PaintTile.side
        let count = across * down
        guard !layers.isEmpty, layers.allSatisfy({ $0.tiles.count == count }) else { return nil }
        state = State(
            picture: picture, map: map, layers: layers,
            current: layers.contains { $0.id == current } ? current : layers[layers.count - 1].id)
        dirty = Set(0..<count)
    }

    // MARK: Changing it

    /// Makes a change that undo can take back.
    func change(_ change: (inout State) -> Void) {
        finishStroke()
        finishAdjusting()
        let before = state
        change(&state)
        remember(before)
        markAll()
    }

    func remember(_ before: State) {
        revision += 1
        future.removeAll()
        past.append((before, Self.byteCount(from: before, to: state)))
        var total = past.reduce(0) { $0 + $1.byteCount }, drop = 0
        while total > undoByteLimit, drop < past.count - 1 {
            total -= past[drop].byteCount
            drop += 1
        }
        past.removeFirst(drop)
    }

    public func forgetUndo() {
        past = Array(past.suffix(3))
        future = []
    }

    /// What keeping the older of two states costs: only what the newer one doesn't share.
    private static func byteCount(from old: State, to new: State) -> Int {
        var count = 1024
        if old.picture !== new.picture { count += old.picture.width * old.picture.height * 7 }
        for layer in old.layers {
            let other = new.layers.first { $0.id == layer.id }
            for (i, tile) in layer.tiles.enumerated() {
                guard let tile else { continue }
                if other?.tiles[i] !== tile { count += PaintTile.side * PaintTile.side * 4 }
            }
        }
        return count
    }

    public func undo() {
        if stroke != nil { return cancelStroke() }
        finishAdjusting()
        guard let last = past.popLast() else { return }
        future.append((state, last.byteCount))
        go(to: last.state)
    }

    public func redo() {
        finishStroke()
        finishAdjusting()
        guard let next = future.popLast() else { return }
        past.append((state, next.byteCount))
        go(to: next.state)
    }

    private func go(to new: State) {
        state = new
        revision += 1
        markAll()
    }

    /// The same view of the scene, made again after the scene changed. The paint stays.
    ///
    /// - Returns: false if it doesn't have the same size.
    @discardableResult
    public func replacePicture(with new: FlatPicture, map: PictureMap?) -> Bool {
        guard new.width == width, new.height == height else { return false }
        change { $0.picture = new; $0.map = map }
        return true
    }

    // MARK: Layers

    /// Painting goes on in this one.
    public func choose(_ id: UUID) {
        guard state.current != id, state.layers.contains(where: { $0.id == id }) else { return }
        finishStroke()
        state.current = id
        revision += 1
    }

    /// Adds an empty one right above the one in hand.
    @discardableResult
    public func addLayer() -> Bool {
        guard state.layers.count < Self.layerLimit else { return false }
        change { state in
            let used = Set(state.layers.map(\.name))
            let name = (2...).lazy.map { "Paint \($0)" }.first { !used.contains($0) }!
            let layer = PaintLayer(
                id: UUID(), name: name, opacity: 1, isVisible: true, tiles: Array(repeating: nil, count: across * down))
            let at = state.layers.firstIndex { $0.id == state.current } ?? state.layers.count - 1
            state.layers.insert(layer, at: at + 1)
            state.current = layer.id
        }
        return true
    }

    public func deleteLayer(_ id: UUID) {
        guard let i = state.layers.firstIndex(where: { $0.id == id }) else { return }
        change { state in
            if state.layers.count == 1 {
                // There is always one to paint on.
                state.layers[0].tiles = Array(repeating: nil, count: across * down)
                state.layers[0].opacity = 1
                state.layers[0].isVisible = true
                return
            }
            state.layers.remove(at: i)
            if state.current == id { state.current = state.layers[max(0, i - 1)].id }
        }
    }

    /// Moves a layer up, which is toward the viewer, or down.
    public func moveLayer(_ id: UUID, up: Bool) {
        guard let i = state.layers.firstIndex(where: { $0.id == id }), state.layers.indices.contains(up ? i + 1 : i - 1)
        else { return }
        change { $0.layers.swapAt(i, up ? i + 1 : i - 1) }
    }

    public func showLayer(_ id: UUID, _ isVisible: Bool) {
        guard let i = state.layers.firstIndex(where: { $0.id == id }), state.layers[i].isVisible != isVisible else { return }
        change { $0.layers[i].isVisible = isVisible }
    }

    /// Shows how strong a layer is while a slider is dragged. `finishAdjusting` ends it.
    public func setOpacity(_ opacity: Float, of id: UUID) {
        guard let i = state.layers.firstIndex(where: { $0.id == id }) else { return }
        finishStroke()
        if adjusting == nil { adjusting = state }
        state.layers[i].opacity = clamp(opacity, 0, 1)
        revision += 1
        markAll()
    }

    public func finishAdjusting() {
        guard let before = adjusting else { return }
        adjusting = nil
        remember(before)
    }

    // MARK: Looking at it

    /// Everything has to be shown again.
    public func markAll() { dirty = Set(0..<across * down) }

    func mark(_ rows: Range<Int>, _ columns: Range<Int>) {
        for y in rows { for x in columns { dirty.insert(y * across + x) } }
    }

    /// The squares that changed since this was last asked, as places in the picture.
    public func takeChanges() -> [Square] {
        defer { dirty.removeAll(keepingCapacity: true) }
        return dirty.sorted().map { i in
            let x = i % across * PaintTile.side, y = i / across * PaintTile.side
            return Square(x: x, y: y, width: min(PaintTile.side, width - x), height: min(PaintTile.side, height - y))
        }
    }

    public struct Square: Equatable, Sendable { public let x, y, width, height: Int }

    /// Puts squares together on several cores, and hands them over one after the other, with no gap
    /// between their rows.
    public func compose(_ squares: [Square], _ show: (Square, UnsafeRawPointer) -> Void) {
        let size = PaintTile.side * PaintTile.side, batch = 64
        let space = UnsafeMutablePointer<Dot>.allocate(capacity: size * min(batch, squares.count))
        defer { space.deallocate() }
        for first in stride(from: 0, to: squares.count, by: batch) {
            let some = Array(squares[first..<min(first + batch, squares.count)]), out = Shared((self, space))
            parallelRanges(some.count, grain: 2) { work in
                let (me, space) = out.value
                for i in work {
                    me.compose(
                        x: some[i].x, y: some[i].y, width: some[i].width, height: some[i].height, into: space + i * size,
                        rowLength: some[i].width)
                }
            }
            for (i, square) in some.enumerated() { show(square, UnsafeRawPointer(space + i * size)) }
        }
    }

    /// Puts one of those squares together from all the layers.
    ///
    /// - Parameters:
    ///   - out: gets its rows, `rowLength` dots apart.
    ///   - top: the highest layer that counts. Nil for all of them.
    public func compose(
        x: Int, y: Int, width: Int, height: Int, into out: UnsafeMutablePointer<Dot>, rowLength: Int, upTo top: UUID? = nil
    ) {
        let side = PaintTile.side, tile = y / side * across + x / side
        let picture = state.picture
        for row in 0..<height {
            (out + row * rowLength).update(from: picture.dots + (y + row) * self.width + x, count: width)
        }
        for layer in state.layers {
            if layer.isVisible, layer.opacity > 0, let paint = layer.tiles[tile] {
                let share = UInt16((layer.opacity * 255).rounded())
                for row in 0..<height {
                    let from = paint.dots + (y % side + row) * side + x % side, to = out + row * rowLength
                    for i in 0..<width {
                        var c = SIMD4<UInt16>(truncatingIfNeeded: from[i])
                        if c == .zero { continue }
                        if share < 255 { c = times(c, SIMD4(repeating: share)) }
                        let under = SIMD4<UInt16>(truncatingIfNeeded: to[i])
                        let sum = c &+ times(under, SIMD4(repeating: 255 - c.w))
                        to[i] = Dot(truncatingIfNeeded: pointwiseMin(sum, SIMD4(repeating: 255)))
                        to[i].w = 255
                    }
                }
            }
            if layer.id == top { break }
        }
    }

    /// The whole painting as one picture.
    public func flattened() -> FlatPicture {
        finishStroke()
        let side = PaintTile.side
        return FlatPicture(width: width, height: height) { out in
            let to = Shared(out.baseAddress!), me = Shared(self)
            parallelRanges(across * down, grain: 4) { work in
                let me = me.value
                for i in work {
                    let x = i % me.across * side, y = i / me.across * side
                    me.compose(
                        x: x, y: y, width: min(side, me.width - x), height: min(side, me.height - y),
                        into: to.value + y * me.width + x, rowLength: me.width)
                }
            }
        }
    }

    /// The color at a place, as it looks with everything on top, averaged over a small spot.
    public func color(at place: Vec2, radius: Int = 2) -> PointColor {
        let cx = clamp(Int(place.x), 0, width - 1), cy = clamp(Int(place.y), 0, height - 1)
        var sum = SIMD4<Int>.zero, count = 0
        for y in max(0, cy - radius)...min(height - 1, cy + radius) {
            for x in max(0, cx - radius)...min(width - 1, cx + radius) {
                var dot = Dot.zero
                compose(x: x, y: y, width: 1, height: 1, into: &dot, rowLength: 1)
                sum &+= SIMD4(truncatingIfNeeded: dot)
                count += 1
            }
        }
        return PointColor(truncatingIfNeeded: sum / count)
    }

    /// Where the layer in hand is in the stack.
    var currentIndex: Int { state.layers.firstIndex { $0.id == state.current } ?? 0 }

    func setTile(_ tile: PaintTile?, _ i: Int, in layer: Int) { state.layers[layer].tiles[i] = tile }
}

extension PaintOver {
    /// A small picture with one stroke of a brush on it, to choose it by.
    public static func sample(of brush: PaintOverBrush) -> FlatPicture {
        let width = 312, height = 186
        let picture = FlatPicture(width: width, height: height) { dots in
            for y in 0..<height {
                for x in 0..<width {
                    // A dusk with hills, so that every brush has something light, dark and edged to work on.
                    let u = Float(x) / Float(width), v = Float(y) / Float(height)
                    let hill = 0.62 + 0.10 * sin(u * 7 + 0.6) + 0.05 * sin(u * 17)
                    let sky = mix(Vec3(0.25, 0.27, 0.42), Vec3(0.78, 0.52, 0.42), v / 0.7)
                    let c = v > hill ? Vec3(0.17, 0.16, 0.22) + Vec3(repeating: 0.05 * (v - hill)) : sky
                    dots[y * width + x] = Dot(Dot.Scalar(c.x * 255), Dot.Scalar(c.y * 255), Dot.Scalar(c.z * 255), 255)
                }
            }
        }
        let painting = PaintOver(picture: picture)
        let settings = PaintOverSettings.standard(brush), radius: Float = brush == .mist || brush == .light ? 52 : 34
        func place(_ t: Float) -> Vec2 { Vec2(36 + 240 * t, 100 - 34 * sin(t * 2 * .pi)) }
        painting.beginStroke(brush, settings, at: place(0), radius: radius)
        for i in 1...40 { painting.moveStroke(to: place(Float(i) / 40)) }
        painting.finishStroke()
        return painting.flattened()
    }
}

/// Two shares of 255 multiplied, as a share of 255.
@inline(__always)
func times(_ a: SIMD4<UInt16>, _ b: SIMD4<UInt16>) -> SIMD4<UInt16> {
    let t = a &* b &+ 128
    return (t &+ (t &>> 8)) &>> 8
}
