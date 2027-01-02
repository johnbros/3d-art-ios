import Dispatch

/// Makes one continuous skin out of any number of shapes.
///
/// Each shape is turned into a field: at every place on a fine grid, how far is the surface,
/// and is this inside or outside? Fields combine easily (inside either one is inside both
/// together), and a fresh surface of even, four-sided faces is then drawn where the result
/// crosses zero. Hidden parts are gone, so a brush can work straight across the seam.
public enum Fuse {
    public struct Source: Sendable {
        public var mesh: Mesh
        public var matrix: Mat4

        public init(mesh: Mesh, matrix: Mat4 = .identity) {
            self.mesh = mesh; self.matrix = matrix
        }
    }

    /// - Parameters:
    ///   - cell: the size of a face in the result.
    ///   - blend: how far from a seam the two sides start to flow together, in cells.
    /// - Returns: nil when there is no inside to draw a surface around, such as a flat sheet,
    ///   or when the result would be too large.
    public static func fuse(_ sources: [Source], cell: Float, blend: Float = 2.5) -> Mesh? {
        let placed = sources.map(\.baked).filter { $0.faceCount > 0 }
        var box = Bounds.empty
        for m in placed { box.add(m.bounds) }
        guard !box.isEmpty, cell > 0, let grid = Grid(around: box, cell: cell) else { return nil }
        let fields = placed.map { Field($0, grid) }
        var mesh = Skin(fields: fields, grid: grid, blend: blend * cell).mesh
        if placed.count > 1 { mesh?.easeColors() }
        return mesh
    }

    /// A surface around every place where `depth` is above zero. It should grow at about one
    /// for each unit of distance from the surface inward, at least nearby.
    public static func surface(in box: Bounds, cell: Float, depth: @Sendable (Vec3) -> Float) -> Mesh? {
        guard !box.isEmpty, cell > 0, let grid = Grid(around: box, cell: cell) else { return nil }
        return Skin(grid: grid, depth: depth).mesh
    }

    /// A cell size that keeps the finest detail and the thinnest part of the sources, without
    /// going over `triangleLimit`. Nil when a part is too thin for that, and would get lost.
    public static func cellSize(for sources: [Source], triangleLimit: Int) -> Float? {
        var finest = Float.infinity, thinnest = Float.infinity, area: Float = 0, box = Bounds.empty
        for s in sources {
            let m = s.baked
            let a = m.area
            guard m.faceCount > 0, a > 0 else { continue }
            area += a
            finest = min(finest, (a / Float(m.triangleCount) * 2).squareRoot())
            // Measured the way the part is turned, so a slanted board counts as thin too.
            let size = s.mesh.bounds.size, c = s.matrix
            thinnest = min(thinnest, size.x * Vec3(c.c0.x, c.c0.y, c.c0.z).length,
                size.y * Vec3(c.c1.x, c.c1.y, c.c1.z).length, size.z * Vec3(c.c2.x, c.c2.y, c.c2.z).length)
            box.add(m.bounds)
        }
        guard finest < .infinity else { return nil }
        // A surface of this kind has about three triangles for each cell-sized square.
        let coarsest = max((area * 3 / Float(max(triangleLimit, 1))).squareRoot(), max(box.size.x, box.size.y, box.size.z) / Float(Grid.limit - 20))
        let cell = max(min(finest, thinnest / 2.5), coarsest)
        return cell < thinnest / 1.5 ? cell : nil
    }
}

extension Fuse.Source {
    /// The mesh where the matrix puts it. A reflection turns faces inside out, so they are
    /// turned back.
    var baked: Mesh { mesh.transformed(by: matrix) }
}

extension Mesh {
    public func transformed(by matrix: Mat4) -> Mesh {
        if matrix == .identity { return self }
        var out = self
        for i in positions.indices { out.positions[i] = matrix.transformPoint(positions[i]) }
        // Bricks grow along with their wall.
        if surfaces.contains(where: { $0.pattern != 0 }) {
            let grown = Pattern.steps(for: matrix.stretch)
            for i in surfaces.indices where surfaces[i].pattern != 0 {
                out.surfaces[i].grain = UInt8(clamping: Int(surfaces[i].grain) + grown)
                out.surfaces[i].pattern = Pattern.turned(surfaces[i].pattern, by: matrix)
            }
        }
        if matrix.isReflection {
            // The first corner stays first, so each face still splits into the same triangles.
            for f in 0..<faceCount {
                out.corners[Int(faceOffsets[f]) + 1..<Int(faceOffsets[f + 1])].reverse()
            }
        }
        return out
    }

    public var area: Float {
        var total: Float = 0
        for f in 0..<faceCount {
            let c = face(f)
            let a = positions[Int(c.first!)]
            for k in c.indices.dropFirst().dropLast() {
                total += (positions[Int(c[k])] - a).cross(positions[Int(c[k + 1])] - a).length * 0.5
            }
        }
        return total
    }
}

// MARK: The grid

/// Evenly spaced samples. The YZ plane falls exactly between two of them, so shapes that are
/// the same on both sides stay that way.
private struct Grid {
    static let block = 8
    /// Past this many samples a side the numbers stop fitting a phone's memory.
    static let limit = 900

    let cell: Float
    let origin: Vec3
    /// Blocks along each axis.
    let blocks: SIMD3<Int>
    var size: SIMD3<Int> { blocks &* Self.block }

    init?(around box: Bounds, cell: Float) {
        self.cell = cell
        let pad: Float = 4
        // Samples sit at whole numbers plus a half in x. A fixed odd shift in y and z keeps
        // rows from running exactly along edges.
        let low = SIMD3<Int>(
            Int((box.min.x / cell - pad).rounded(.down)), Int((box.min.y / cell - pad).rounded(.down)),
            Int((box.min.z / cell - pad).rounded(.down)))
        let high = SIMD3<Int>(
            Int((box.max.x / cell + pad).rounded(.up)), Int((box.max.y / cell + pad).rounded(.up)),
            Int((box.max.z / cell + pad).rounded(.up)))
        let count = high &- low &+ 1
        guard count.x <= Self.limit, count.y <= Self.limit, count.z <= Self.limit else { return nil }
        origin = Vec3(
            (Float(low.x) + 0.5) * cell, (Float(low.y) + 0.317) * cell, (Float(low.z) + 0.231) * cell)
        blocks = (count &+ (Self.block - 1)) / Self.block
    }

    var blockCount: Int { blocks.x * blocks.y * blocks.z }
    func blockIndex(_ b: SIMD3<Int>) -> Int { (b.z * blocks.y + b.y) * blocks.x + b.x }
    func place(_ i: SIMD3<Int>) -> Vec3 {
        origin + Vec3(Float(i.x), Float(i.y), Float(i.z)) * cell
    }
    func toGrid(_ p: Vec3) -> Vec3 { (p - origin) / cell }
}

// MARK: One shape as a field

/// Distance to a shape's surface, kept only in blocks the surface passes near, plus enough to
/// tell inside from outside anywhere.
private final class Field: @unchecked Sendable {
    /// Distances are exact up to this many cells and only "further" past it.
    static let band: Float = 3

    let mesh: Mesh
    let triangles: [SIMD3<UInt32>]
    /// Where each block's samples start in `distance`, or -1 when the surface is not near.
    private(set) var slot: [Int32]
    /// Signed, in cells. Negative inside.
    private(set) var distance: [Float]
    /// The nearest triangle to each sample.
    private(set) var nearest: [UInt32]

    /// For each row along x: where it crosses the surface, and which way.
    private var rowStart: [UInt32]
    private var crossings: [(x: Float, turn: Int32)]
    private let grid: Grid

    init(_ mesh: Mesh, _ grid: Grid) {
        self.mesh = mesh
        self.grid = grid
        var triangles: [SIMD3<UInt32>] = []
        triangles.reserveCapacity(mesh.triangleCount)
        for f in 0..<mesh.faceCount {
            let c = mesh.face(f), a = c.first!
            for k in c.indices.dropFirst().dropLast() { triangles.append(SIMD3(a, c[k], c[k + 1])) }
        }
        self.triangles = triangles
        slot = []; distance = []; nearest = []; rowStart = []; crossings = []
        let points = mesh.positions.map(grid.toGrid)
        findCrossings(points)
        measure(points)
    }

    /// Whether a sample is inside, by counting the surfaces a row passes on its way there.
    /// Parts of a shape that overlap each other count as inside, too.
    func isInside(_ i: SIMD3<Int>) -> Bool {
        let row = i.z * grid.size.y + i.y
        var turns: Int32 = 0
        for k in Int(rowStart[row])..<Int(rowStart[row + 1]) {
            if crossings[k].x > Float(i.x) { break }
            turns += crossings[k].turn
        }
        return turns > 0
    }

    private func findCrossings(_ points: [Vec3]) {
        let size = grid.size
        var found: [(row: UInt32, x: Float, turn: Int32)] = []
        found.reserveCapacity(triangles.count * 2)

        // Which side of an edge a row passes. Both triangles on an edge ask in the same
        // order, so they always get opposite answers and no row slips between them.
        func side(_ i: UInt32, _ j: UInt32, _ y: Double, _ z: Double) -> Bool {
            let flip = i > j
            let a = points[Int(flip ? j : i)], b = points[Int(flip ? i : j)]
            let v = (Double(b.y) - Double(a.y)) * (z - Double(a.z))
                - (Double(b.z) - Double(a.z)) * (y - Double(a.y))
            return (v > 0) != flip
        }

        for t in triangles {
            let a = points[Int(t.x)], b = points[Int(t.y)], c = points[Int(t.z)]
            let y0 = Int(min(a.y, min(b.y, c.y)).rounded(.up)), y1 = Int(max(a.y, max(b.y, c.y)).rounded(.down))
            let z0 = Int(min(a.z, min(b.z, c.z)).rounded(.up)), z1 = Int(max(a.z, max(b.z, c.z)).rounded(.down))
            guard y0 <= y1, z0 <= z1 else { continue }
            let n = (b - a).cross(c - a)
            for z in z0...z1 {
                for y in y0...y1 {
                    let fy = Double(y), fz = Double(z)
                    let s0 = side(t.x, t.y, fy, fz), s1 = side(t.y, t.z, fy, fz), s2 = side(t.z, t.x, fy, fz)
                    guard s0 == s1, s1 == s2 else { continue }
                    let x = n.x == 0 ? a.x
                        : a.x - ((Float(y) - a.y) * n.y + (Float(z) - a.z) * n.z) / n.x
                    // Entering when the face looks back along the row.
                    found.append((UInt32(z * size.y + y), x, s0 ? -1 : 1))
                }
            }
        }
        rowStart = Array(repeating: 0, count: size.y * size.z + 1)
        for f in found { rowStart[Int(f.row) + 1] += 1 }
        for r in 0..<size.y * size.z { rowStart[r + 1] += rowStart[r] }
        var fill = rowStart
        crossings = Array(repeating: (0, 0), count: found.count)
        for f in found {
            crossings[Int(fill[Int(f.row)])] = (f.x, f.turn)
            fill[Int(f.row)] += 1
        }
        for r in 0..<size.y * size.z where rowStart[r + 1] - rowStart[r] > 1 {
            crossings[Int(rowStart[r])..<Int(rowStart[r + 1])].sort { $0.x < $1.x }
        }
    }

    private func measure(_ points: [Vec3]) {
        let blocks = grid.blocks, block = Grid.block, size = grid.size
        slot = Array(repeating: -1, count: grid.blockCount)
        // Which triangles each layer of blocks has to look at.
        var layers: [[UInt32]] = Array(repeating: [], count: blocks.z)
        var used: Int32 = 0
        func reach(_ t: SIMD3<UInt32>) -> (SIMD3<Int>, SIMD3<Int>) {
            let a = points[Int(t.x)], b = points[Int(t.y)], c = points[Int(t.z)]
            let lo = pointwiseMin(a, pointwiseMin(b, c)) - Self.band
            let hi = pointwiseMax(a, pointwiseMax(b, c)) + Self.band
            return (
                SIMD3(max(0, Int(lo.x.rounded(.up))), max(0, Int(lo.y.rounded(.up))), max(0, Int(lo.z.rounded(.up)))),
                SIMD3(min(size.x - 1, Int(hi.x)), min(size.y - 1, Int(hi.y)), min(size.z - 1, Int(hi.z))))
        }
        for (i, t) in triangles.enumerated() {
            let (lo, hi) = reach(t)
            let b0 = lo / block, b1 = hi / block
            for z in b0.z...b1.z {
                layers[z].append(UInt32(i))
                for y in b0.y...b1.y {
                    for x in b0.x...b1.x {
                        let k = grid.blockIndex(SIMD3(x, y, z))
                        if slot[k] < 0 { slot[k] = used; used += 1 }
                    }
                }
            }
        }
        let volume = block * block * block
        // Squared while measuring.
        distance = Array(repeating: Self.band * Self.band, count: Int(used) * volume)
        nearest = Array(repeating: .max, count: Int(used) * volume)
        distance.withUnsafeMutableBufferPointer { d in
            nearest.withUnsafeMutableBufferPointer { near in
                let io = Shared((d, near))
                let layers = layers, slot = slot, triangles = triangles, grid = grid
                DispatchQueue.concurrentPerform(iterations: blocks.z) { bz in
                    let (d, near) = io.value
                    for i in layers[bz] {
                        let t = triangles[Int(i)]
                        let shape = TriangleShape(points[Int(t.x)], points[Int(t.y)], points[Int(t.z)])
                        let lo = pointwiseMin(shape.a, pointwiseMin(shape.b, shape.c)) - Self.band
                        let hi = pointwiseMax(shape.a, pointwiseMax(shape.b, shape.c)) + Self.band
                        let x0 = max(0, Int(lo.x.rounded(.up))), x1 = min(size.x - 1, Int(hi.x))
                        let y0 = max(0, Int(lo.y.rounded(.up))), y1 = min(size.y - 1, Int(hi.y))
                        let z0 = max(bz * block, Int(lo.z.rounded(.up)))
                        let z1 = min((bz + 1) * block - 1, Int(hi.z))
                        guard z0 <= z1 else { continue }
                        for z in z0...z1 {
                            for y in y0...y1 {
                                for x in x0...x1 {
                                    let at = Int(slot[grid.blockIndex(SIMD3(x / block, y / block, bz))]) * volume
                                        + ((z % block) * block + y % block) * block + x % block
                                    let d2 = shape.distanceSquared(to: Vec3(Float(x), Float(y), Float(z)))
                                    if d2 < d[at] { d[at] = d2; near[at] = i }
                                }
                            }
                        }
                    }
                }
                // Now the sign.
                DispatchQueue.concurrentPerform(iterations: blocks.z) { bz in
                    let d = io.value.0
                    for by in 0..<blocks.y {
                        for bx in 0..<blocks.x {
                            let s = slot[grid.blockIndex(SIMD3(bx, by, bz))]
                            guard s >= 0 else { continue }
                            for z in 0..<block {
                                for y in 0..<block {
                                    for x in 0..<block {
                                        let at = Int(s) * volume + (z * block + y) * block + x
                                        let inside = self.isInside(SIMD3(
                                            bx * block + x, by * block + y, bz * block + z))
                                        d[at] = inside ? -d[at].squareRoot() : d[at].squareRoot()
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

/// A triangle, ready to be asked for the nearest place on it.
struct TriangleShape {
    var a, b, c: Vec3

    init(_ a: Vec3, _ b: Vec3, _ c: Vec3) { self.a = a; self.b = b; self.c = c }

    /// Shares of the three corners at the nearest place.
    @inline(__always)
    func nearest(to p: Vec3) -> Vec3 {
        let ab = b - a, ac = c - a, ap = p - a
        let d1 = ab.dot(ap), d2 = ac.dot(ap)
        if d1 <= 0, d2 <= 0 { return Vec3(1, 0, 0) }
        let bp = p - b
        let d3 = ab.dot(bp), d4 = ac.dot(bp)
        if d3 >= 0, d4 <= d3 { return Vec3(0, 1, 0) }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0, d1 >= 0, d3 <= 0 {
            let v = d1 - d3 == 0 ? 0 : d1 / (d1 - d3)
            return Vec3(1 - v, v, 0)
        }
        let cp = p - c
        let d5 = ab.dot(cp), d6 = ac.dot(cp)
        if d6 >= 0, d5 <= d6 { return Vec3(0, 0, 1) }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0, d2 >= 0, d6 <= 0 {
            let w = d2 - d6 == 0 ? 0 : d2 / (d2 - d6)
            return Vec3(1 - w, 0, w)
        }
        let va = d3 * d6 - d5 * d4
        if va <= 0, d4 - d3 >= 0, d5 - d6 >= 0 {
            let down = (d4 - d3) + (d5 - d6)
            let w = down == 0 ? 0 : (d4 - d3) / down
            return Vec3(0, 1 - w, w)
        }
        let k = 1 / (va + vb + vc)
        return Vec3(va * k, vb * k, vc * k)
    }

    @inline(__always)
    func place(_ w: Vec3) -> Vec3 { a * w.x + b * w.y + c * w.z }

    @inline(__always)
    func distanceSquared(to p: Vec3) -> Float { (place(nearest(to: p)) - p).lengthSquared }
}

// MARK: The new surface

/// Draws a surface where the combined fields cross zero: one point in every cell the surface
/// passes through, and a four-sided face across every grid edge it cuts.
private struct Skin {
    private let fields: [Field]
    private let grid: Grid
    private let blend: Float
    private(set) var mesh: Mesh?

    private static let volume = Grid.block * Grid.block * Grid.block

    init(fields: [Field], grid: Grid, blend: Float) {
        self.fields = fields
        self.grid = grid
        self.blend = blend / grid.cell
        let (slot, values) = combine()
        mesh = build(slot, values)
    }

    init(grid: Grid, depth: @Sendable (Vec3) -> Float) {
        fields = []
        self.grid = grid
        blend = 0
        let block = Grid.block, blocks = grid.blocks
        var values = [Float](repeating: 0, count: grid.blockCount * Self.volume)
        values.withUnsafeMutableBufferPointer { out in
            let io = Shared(out)
            DispatchQueue.concurrentPerform(iterations: grid.blockCount) { k in
                let corner = SIMD3(k % blocks.x, k / blocks.x % blocks.y, k / (blocks.x * blocks.y)) &* block
                for i in 0..<Self.volume {
                    let at = corner &+ SIMD3(i % block, i / block % block, i / (block * block))
                    io.value[k * Self.volume + i] = -depth(grid.place(at)) / grid.cell
                }
            }
        }
        mesh = build((0..<Int32(grid.blockCount)).map { $0 }, values)
    }

    /// Every block where any field has distances, filled with the combined value.
    private func combine() -> (slot: [Int32], values: [Float]) {
        var slot = [Int32](repeating: -1, count: grid.blockCount)
        var used: [Int] = []
        for k in 0..<grid.blockCount where fields.contains(where: { $0.slot[k] >= 0 }) {
            slot[k] = Int32(used.count)
            used.append(k)
        }
        var values = [Float](repeating: 0, count: used.count * Self.volume)
        let block = Grid.block, blocks = grid.blocks
        values.withUnsafeMutableBufferPointer { out in
            let io = Shared(out), used = used, fields = fields, blend = blend
            DispatchQueue.concurrentPerform(iterations: used.count) { u in
                let out = io.value, k = used[u]
                let corner = SIMD3(k % blocks.x, k / blocks.x % blocks.y, k / (blocks.x * blocks.y)) &* block
                for i in 0..<Self.volume {
                    let at = corner &+ SIMD3(i % block, i / block % block, i / (block * block))
                    // Only the two nearest shapes flow together, so their order never matters.
                    var first = Float.infinity, second = Float.infinity
                    for field in fields {
                        let s = field.slot[k]
                        let e = s >= 0 ? field.distance[Int(s) * Self.volume + i]
                            : (field.isInside(at) ? -Field.band : Field.band)
                        if e < first { second = first; first = e } else if e < second { second = e }
                    }
                    out[u * Self.volume + i] = Self.union(first, second, blend)
                }
            }
        }
        return (slot, values)
    }

    /// The smaller of two distances, easing from one to the other where they are close.
    @inline(__always)
    private static func union(_ a: Float, _ b: Float, _ k: Float) -> Float {
        guard k > 0, b < .infinity else { return min(a, b) }
        let h = max(k - abs(a - b), 0) / k
        return min(a, b) - h * h * k * 0.25
    }

    // Corner i of a cell sits at (i & 1, i >> 1 & 1, i >> 2 & 1).
    private static let edges: [(Int, Int)] = [
        (0, 1), (2, 3), (4, 5), (6, 7), (0, 2), (1, 3), (4, 6), (5, 7), (0, 4), (1, 5), (2, 6), (3, 7),
    ]
    /// Corners in order around each side of a cell, and the edges between them.
    private static let sides: [(corners: [Int], edges: [Int])] = {
        [[0, 2, 6, 4], [1, 3, 7, 5], [0, 1, 5, 4], [2, 3, 7, 6], [0, 1, 3, 2], [4, 5, 7, 6]].map { c in
            (c, (0..<4).map { i in
                let a = min(c[i], c[(i + 1) % 4]), b = max(c[i], c[(i + 1) % 4])
                return edges.firstIndex { $0 == (a, b) }!
            })
        }
    }()
    /// For each pattern of inside corners: which point of the cell each edge belongs to, and
    /// how many points there are. Most cells have one. A cell that two separate sheets pass
    /// through gets two, so they never get pinched together.
    private static let patterns: [(owner: [Int8], count: Int)] = (0..<256).map { pattern in
        func inside(_ c: Int) -> Bool { pattern >> c & 1 == 1 }
        var group = Array(0..<12)
        func root(_ e: Int) -> Int { group[e] == e ? e : root(group[e]) }
        for side in sides {
            let cut = (0..<4).filter { inside(side.corners[$0]) != inside(side.corners[($0 + 1) % 4]) }
            if cut.count == 2 {
                group[root(side.edges[cut[0]])] = root(side.edges[cut[1]])
            } else if cut.count == 4 {
                // Two opposite corners are inside. Each keeps its own two edges. Both cells
                // that share this side reach the same answer.
                for i in 0..<4 where inside(side.corners[i]) {
                    group[root(side.edges[i])] = root(side.edges[(i + 3) % 4])
                }
            }
        }
        var owner = [Int8](repeating: -1, count: 12)
        var roots: [Int] = []
        for e in 0..<12 where inside(edges[e].0) != inside(edges[e].1) {
            let r = root(e)
            if !roots.contains(r) { roots.append(r) }
            owner[e] = Int8(roots.firstIndex(of: r)!)
        }
        return (owner, roots.count)
    }

    private func build(_ slot: [Int32], _ values: [Float]) -> Mesh? {
        let block = Grid.block, size = grid.size
        func value(_ i: SIMD3<Int>) -> Float? {
            guard i.x >= 0, i.y >= 0, i.z >= 0, i.x < size.x, i.y < size.y, i.z < size.z else { return nil }
            let s = slot[grid.blockIndex(i / block)]
            guard s >= 0 else { return nil }
            return values[Int(s) * Self.volume + ((i.z % block) * block + i.y % block) * block + i.x % block]
        }

        // Points, and where each cell's points start.
        var positions: [Vec3] = []
        var firstPoint = [UInt32](repeating: .max, count: values.count)
        var patternOf = [UInt8](repeating: 0, count: values.count)
        var busy: [(cell: SIMD3<Int>, at: Int)] = []
        values.withUnsafeBufferPointer { values in
            for k in 0..<grid.blockCount where slot[k] >= 0 {
                let corner = SIMD3(
                    k % grid.blocks.x, k / grid.blocks.x % grid.blocks.y,
                    k / (grid.blocks.x * grid.blocks.y)) &* block
                let start = Int(slot[k]) * Self.volume
                for i in 0..<Self.volume {
                    let local = SIMD3(i % block, i / block % block, i / (block * block))
                    var d = SIMD8<Float>.zero
                    if local.x < block - 1, local.y < block - 1, local.z < block - 1 {
                        let p = start + i
                        d = SIMD8(
                            values[p], values[p + 1], values[p + block], values[p + block + 1],
                            values[p + 64], values[p + 65], values[p + 64 + block], values[p + 65 + block])
                    } else {
                        var known = true
                        for c in 0..<8 {
                            guard let v = value(corner &+ local &+ SIMD3(c & 1, c >> 1 & 1, c >> 2 & 1)) else {
                                known = false
                                break
                            }
                            d[c] = v
                        }
                        if !known { continue }
                    }
                    var pattern = 0
                    for c in 0..<8 where d[c] < 0 { pattern |= 1 << c }
                    guard pattern != 0, pattern != 255 else { continue }
                    let (owner, count) = Self.patterns[pattern]
                    firstPoint[start + i] = UInt32(positions.count)
                    patternOf[start + i] = UInt8(pattern)
                    busy.append((corner &+ local, start + i))
                    for g in 0..<count {
                        var sum = Vec3.zero, n: Float = 0
                        for e in 0..<12 where owner[e] == Int8(g) {
                            let (a, b) = Self.edges[e]
                            let t = d[a] / (d[a] - d[b])
                            let pa = Vec3(Float(a & 1), Float(a >> 1 & 1), Float(a >> 2 & 1))
                            let pb = Vec3(Float(b & 1), Float(b >> 1 & 1), Float(b >> 2 & 1))
                            sum += mix(pa, pb, t); n += 1
                        }
                        let cell = corner &+ local
                        positions.append(Vec3(Float(cell.x), Float(cell.y), Float(cell.z)) + sum / n)
                    }
                }
            }
        }
        guard !positions.isEmpty, positions.count < Int(UInt32.max) else { return nil }

        // A face across each cut edge, joining the four cells around it.
        var corners: [UInt32] = []
        corners.reserveCapacity(positions.count * 4)
        func index(_ cell: SIMD3<Int>) -> Int? {
            guard cell.x >= 0, cell.y >= 0, cell.z >= 0 else { return nil }
            let s = slot[grid.blockIndex(cell / block)]
            guard s >= 0 else { return nil }
            return Int(s) * Self.volume + ((cell.z % block) * block + cell.y % block) * block + cell.x % block
        }
        // For an edge leaving a cell's first corner along x, y or z: the cells around it, in
        // order, and which of their edges it is.
        let around: [[(SIMD3<Int>, Int)]] = [
            [(SIMD3(0, 0, 0), 0), (SIMD3(0, -1, 0), 1), (SIMD3(0, -1, -1), 3), (SIMD3(0, 0, -1), 2)],
            [(SIMD3(0, 0, 0), 4), (SIMD3(0, 0, -1), 6), (SIMD3(-1, 0, -1), 7), (SIMD3(-1, 0, 0), 5)],
            [(SIMD3(0, 0, 0), 8), (SIMD3(-1, 0, 0), 9), (SIMD3(-1, -1, 0), 11), (SIMD3(0, -1, 0), 10)],
        ]
        for (cell, at) in busy {
            let pattern = Int(patternOf[at])
            let startsInside = pattern & 1 == 1
            for axis in 0..<3 where startsInside != (pattern >> (1 << axis) & 1 == 1) {
                var face: [UInt32] = []
                for (step, edge) in around[axis] {
                    guard let i = index(cell &+ step), firstPoint[i] != .max else { break }
                    let owner = Self.patterns[Int(patternOf[i])].owner[edge]
                    guard owner >= 0 else { break }
                    face.append(firstPoint[i] + UInt32(owner))
                }
                guard face.count == 4 else { continue }
                corners += startsInside ? face : face.reversed()
            }
        }
        let faceCount = corners.count / 4
        guard faceCount > 0 else { return nil }
        var result = Mesh(
            positions: positions, faceOffsets: (0...faceCount).map { UInt32($0 * 4) }, corners: corners)
        settle(&result, slot: slot, values: values)
        if !fields.isEmpty { paint(&result) }
        for i in result.positions.indices { result.positions[i] = grid.origin + result.positions[i] * grid.cell }
        return result
    }

    /// Evens out the faces, then puts every point back on the surface. Works in grid units.
    private func settle(_ mesh: inout Mesh, slot: [Int32], values: [Float]) {
        let table = EdgeTable(mesh)
        let block = Grid.block, size = grid.size
        func sample(_ p: Vec3) -> (value: Float, slope: Vec3)? {
            let base = SIMD3(Int(p.x.rounded(.down)), Int(p.y.rounded(.down)), Int(p.z.rounded(.down)))
            guard base.x >= 0, base.y >= 0, base.z >= 0, base.x + 1 < size.x, base.y + 1 < size.y,
                base.z + 1 < size.z
            else { return nil }
            var d = SIMD8<Float>.zero
            for c in 0..<8 {
                let i = base &+ SIMD3(c & 1, c >> 1 & 1, c >> 2 & 1)
                let s = slot[grid.blockIndex(i / block)]
                guard s >= 0 else { return nil }
                d[c] = values[Int(s) * Self.volume + ((i.z % block) * block + i.y % block) * block + i.x % block]
            }
            let f = p - Vec3(Float(base.x), Float(base.y), Float(base.z))
            let x00 = mix(d[0], d[1], f.x), x10 = mix(d[2], d[3], f.x)
            let x01 = mix(d[4], d[5], f.x), x11 = mix(d[6], d[7], f.x)
            let y0 = mix(x00, x10, f.y), y1 = mix(x01, x11, f.y)
            let dx = mix(mix(d[1] - d[0], d[3] - d[2], f.y), mix(d[5] - d[4], d[7] - d[6], f.y), f.z)
            let dy = mix(x10 - x00, x11 - x01, f.z)
            return (mix(y0, y1, f.z), Vec3(dx, dy, y1 - y0))
        }
        for _ in 0..<3 {
            var sum = [Vec3](repeating: .zero, count: mesh.positions.count)
            var tally = [Float](repeating: 0, count: mesh.positions.count)
            for e in table.ends {
                sum[Int(e.x)] += mesh.positions[Int(e.y)]; tally[Int(e.x)] += 1
                sum[Int(e.y)] += mesh.positions[Int(e.x)]; tally[Int(e.y)] += 1
            }
            for v in mesh.positions.indices where tally[v] > 0 {
                let p = mesh.positions[v]
                var q = mix(p, sum[v] / tally[v], 0.6)
                // Two steps down the slope land on the surface again.
                for _ in 0..<2 {
                    guard let (value, slope) = sample(q) else { break }
                    let steep = slope.lengthSquared
                    guard steep > 0.05 else { break }
                    q -= slope * (value / steep)
                }
                // Never further than a cell from where it belongs.
                if (q - p).lengthSquared < 1 { mesh.positions[v] = q }
            }
        }
    }

    /// Color and surface come from the nearest place on the shapes it was made from.
    private func paint(_ mesh: inout Mesh) {
        let block = Grid.block
        for v in mesh.positions.indices {
            let p = mesh.positions[v]
            let i = SIMD3(Int(p.x.rounded()), Int(p.y.rounded()), Int(p.z.rounded()))
            let k = grid.blockIndex(i / block)
            let offset = ((i.z % block) * block + i.y % block) * block + i.x % block
            var best = Float.infinity
            for field in fields {
                let s = field.slot[k]
                guard s >= 0 else { continue }
                let at = Int(s) * Self.volume + offset
                guard field.nearest[at] != .max, abs(field.distance[at]) < best else { continue }
                best = abs(field.distance[at])
                let t = field.triangles[Int(field.nearest[at])]
                let shape = TriangleShape(
                    field.mesh.positions[Int(t.x)], field.mesh.positions[Int(t.y)],
                    field.mesh.positions[Int(t.z)])
                let w = shape.nearest(to: grid.origin + p * grid.cell)
                mesh.colors[v] = PointColor.blend(
                    field.mesh.colors[Int(t.x)], field.mesh.colors[Int(t.y)], field.mesh.colors[Int(t.z)], w)
                mesh.surfaces[v] = PointSurface.blend(
                    field.mesh.surfaces[Int(t.x)], field.mesh.surfaces[Int(t.y)],
                    field.mesh.surfaces[Int(t.z)], w)
            }
        }
    }
}

extension PointColor {
    static func blend(_ a: Self, _ b: Self, _ c: Self, _ w: Vec3) -> Self {
        let v = Vec4(Float(a.x), Float(a.y), Float(a.z), Float(a.w)) * w.x
            + Vec4(Float(b.x), Float(b.y), Float(b.z), Float(b.w)) * w.y
            + Vec4(Float(c.x), Float(c.y), Float(c.z), Float(c.w)) * w.z
        let r = (v + 0.5).clamped(lowerBound: .zero, upperBound: Vec4(repeating: 255))
        return PointColor(UInt8(r.x), UInt8(r.y), UInt8(r.z), UInt8(r.w))
    }
}

extension PointSurface {
    static func blend(_ a: Self, _ b: Self, _ c: Self, _ w: Vec3) -> Self {
        func p(_ s: Self) -> PointColor { PointColor(s.roughness, s.metallic, s.mask, s.clearness) }
        let v = PointColor.blend(p(a), p(b), p(c), w)
        // There is nothing between brick and wood, so the nearest one counts.
        let most = w.x >= w.y && w.x >= w.z ? a : w.y >= w.z ? b : c
        let glow = Float(a.glow) * w.x + Float(b.glow) * w.y + Float(c.glow) * w.z
        return Self(roughness: v.x, metallic: v.y, mask: v.z, clearness: v.w, glow: UInt8(clamp(glow + 0.5, 0, 255)),
            pattern: most.pattern, grain: most.grain,
            wear: UInt8(clamp(Float(a.wear) * w.x + Float(b.wear) * w.y + Float(c.wear) * w.z + 0.5, 0, 255)))
    }
}
