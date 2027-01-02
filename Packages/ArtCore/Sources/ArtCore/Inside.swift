import Foundation

/// The inside of a shape, as small cells, and which of them touch without the surface between them.
///
/// Two parts that nearly touch, such as an arm beside a body, share cells when the gap is smaller
/// than a cell. So what counts is whether the middle of a cell is inside, and whether the surface
/// comes between the middles of two cells.
struct Inside: Sendable {
    let cell: Float
    /// How many cells there are to work with.
    var count: Int { cells.count }

    private let origin: Vec3
    private let nx, ny, nz: Int
    /// Where each cell to work with is, and where each place is in that list, or -1.
    private let cells: [Int]
    private let place: [Int32]
    /// For each cell, which of the 27 around it can be stepped to.
    private let ways: [UInt32]

    init(positions: [Vec3], triangles: [UInt32], cellsAlong: Int) {
        var box = Bounds.empty
        for p in positions { box.add(p) }
        let size = box.size
        let cell = max(max(size.x, size.y, size.z) / Float(cellsAlong), 1e-5)
        self.cell = cell
        let origin = box.min - Vec3(repeating: cell * 1.5)
        self.origin = origin
        let n = [Int(size.x / cell) + 4, Int(size.y / cell) + 4, Int(size.z / cell) + 4]
        (nx, ny, nz) = (n[0], n[1], n[2])
        let stride = [1, n[0], n[0] * n[1]], all = n[0] * n[1] * n[2]

        // Every line of cells is followed from one side to the other, along each of the three
        // ways, counting the surfaces it goes in and out of. Where shapes overlap it is in two.
        var votes = [UInt8](repeating: 0, count: all)
        /// One bit for each way: the surface lies between this cell and the one before it.
        var walls = [UInt8](repeating: 0, count: all)
        for axis in 0..<3 {
            let u = (axis + 1) % 3, v = (axis + 2) % 3
            var crossings = [(line: Int32, at: Float, turn: Int32)]()
            for t in Swift.stride(from: 0, to: triangles.count, by: 3) {
                let a = (positions[Int(triangles[t])] - origin) / cell, b = (positions[Int(triangles[t + 1])] - origin) / cell
                let c = (positions[Int(triangles[t + 2])] - origin) / cell
                let low = max(0, Int((min(a[u], b[u], c[u]) - 0.5).rounded(.up))), high = min(n[u] - 1, Int((max(a[u], b[u], c[u]) - 0.5).rounded(.down)))
                let left = max(0, Int((min(a[v], b[v], c[v]) - 0.5).rounded(.up))), right = min(n[v] - 1, Int((max(a[v], b[v], c[v]) - 0.5).rounded(.down)))
                guard low <= high, left <= right else { continue }
                for i in low...high {
                    for j in left...right {
                        let p = Vec2(Float(i) + 0.5, Float(j) + 0.5)
                        func flat(_ q: Vec3) -> Vec2 { Vec2(q[u], q[v]) }
                        let ab = Self.isLeft(p, flat(a), flat(b)), bc = Self.isLeft(p, flat(b), flat(c))
                        guard ab == bc, bc == Self.isLeft(p, flat(c), flat(a)) else { continue }
                        let normal = (b - a).cross(c - a)
                        guard normal[axis] != 0 else { continue }
                        let at = a[axis] - ((p.x - a[u]) * normal[u] + (p.y - a[v]) * normal[v]) / normal[axis]
                        crossings.append((Int32(i + n[u] * j), at, ab ? -1 : 1))
                    }
                }
            }
            crossings.sort { ($0.line, $0.at) < ($1.line, $1.at) }
            var k = 0
            while k < crossings.count {
                let line = Int(crossings[k].line), first = k
                while k < crossings.count, Int(crossings[k].line) == line { k += 1 }
                // Something open, that the line goes into and never comes out of, has no say.
                guard crossings[first..<k].reduce(0, { $0 + Int($1.turn) }) == 0 else { continue }
                let start = line % n[u] * stride[u] + line / n[u] * stride[v]
                var depth: Int32 = 0, next = first
                for i in 0..<n[axis] {
                    var wasOut = depth == 0
                    while next < k, crossings[next].at < Float(i) + 0.5 { depth += crossings[next].turn; next += 1; if depth == 0 { wasOut = true } }
                    let here = start + i * stride[axis]
                    if depth != 0 { votes[here] += 1 }
                    if wasOut { walls[here] |= 1 << UInt8(axis) }
                }
            }
        }

        // Parts thinner than a cell have no middles inside. Their surface stands in for them.
        var isOpen = votes.map { $0 >= 2 }
        let solid = isOpen
        var skin = [Bool](repeating: false, count: all)
        for t in Swift.stride(from: 0, to: triangles.count, by: 3) {
            let a = positions[Int(triangles[t])], b = positions[Int(triangles[t + 1])], c = positions[Int(triangles[t + 2])]
            let long = max((b - a).length, (c - a).length, (c - b).length)
            // Points close enough together to leave no gap.
            let m = max(1, Int((long / cell * 2).rounded(.up)))
            for i in 0...m {
                for j in 0...(m - i) {
                    let q = (a + (b - a) * (Float(i) / Float(m)) + (c - a) * (Float(j) / Float(m)) - origin) / cell
                    let x = min(max(Int(q.x), 0), n[0] - 1), y = min(max(Int(q.y), 0), n[1] - 1), z = min(max(Int(q.z), 0), n[2] - 1)
                    skin[x + n[0] * (y + n[1] * z)] = true
                }
            }
        }
        // Cells never lie at the very edge of the box, so there is always one on either side.
        let steps = Self.steps.map { $0.0 + n[0] * ($0.1 + n[1] * $0.2) }
        let thin = skin.indices.filter { i in
            skin[i] && !solid[i] && !steps.contains { let j = i + $0; return j >= 0 && j < all && solid[j] }
        }
        for i in thin { isOpen[i] = true }
        // And what joins them to the rest.
        for i in thin {
            for s in steps {
                let j = i + s
                guard j >= 0, j < all, skin[j], !isOpen[j], steps.contains(where: { let k = j + $0; return k >= 0 && k < all && solid[k] }) else { continue }
                isOpen[j] = true
            }
        }

        let cells = isOpen.indices.filter { isOpen[$0] }
        var place = [Int32](repeating: -1, count: all)
        for (k, i) in cells.enumerated() { place[i] = Int32(k) }
        self.cells = cells
        self.place = place

        /// One step along one way, without going through the surface.
        func goes(_ i: Int, _ axis: Int, _ way: Int) -> Bool {
            let j = i + way * stride[axis]
            guard j >= 0, j < all, isOpen[j] else { return false }
            return !solid[i] || !solid[j] || walls[way > 0 ? j : i] & (1 << UInt8(axis)) == 0
        }
        /// A slanted step goes wherever straight ones lead. With nothing in between to go
        /// through, as in a thin slanted limb, it goes too.
        func reaches(_ i: Int, _ d: (Int, Int, Int)) -> Bool {
            let parts = [d.0, d.1, d.2]
            if parts.count(where: { $0 != 0 }) == 1 { let a = parts.firstIndex { $0 != 0 }!; return goes(i, a, parts[a]) }
            let end = i + d.0 * stride[0] + d.1 * stride[1] + d.2 * stride[2]
            guard end >= 0, end < all, isOpen[end] else { return false }
            var isEmptyBetween = true
            for a in 0..<3 where parts[a] != 0 {
                let next = i + parts[a] * stride[a]
                guard next >= 0, next < all, isOpen[next] else { continue }
                isEmptyBetween = false
                var rest = parts
                rest[a] = 0
                if goes(i, a, parts[a]), reaches(next, (rest[0], rest[1], rest[2])) { return true }
            }
            return isEmptyBetween
        }
        ways = cells.map { i in
            var bits: UInt32 = 0
            for (k, d) in Self.steps.enumerated() where reaches(i, d) { bits |= 1 << UInt32(k) }
            return bits
        }
    }

    /// Whether a point is left of a line. A point on the line gets the same answer from the
    /// triangles on both of its sides, so it is never counted twice or not at all.
    private static func isLeft(_ p: Vec2, _ a: Vec2, _ b: Vec2) -> Bool {
        let isTurned = (a.x, a.y) > (b.x, b.y), s = isTurned ? b : a, e = isTurned ? a : b
        let side = (e.x - s.x) * (p.y - s.y) - (e.y - s.y) * (p.x - s.x) >= 0
        return side != isTurned
    }

    private static let steps: [(Int, Int, Int)] = (-1...1).flatMap { z in (-1...1).flatMap { y in (-1...1).compactMap { x in
        x == 0 && y == 0 && z == 0 ? nil : (x, y, z)
    } } }

    private func index(_ p: Vec3) -> (Int, Int, Int) {
        let q = (p - origin) / cell
        return (min(max(Int(q.x), 1), nx - 2), min(max(Int(q.y), 1), ny - 2), min(max(Int(q.z), 1), nz - 2))
    }

    private func middle(_ i: Int) -> Vec3 {
        origin + Vec3(Float(i % nx) + 0.5, Float(i / nx % ny) + 0.5, Float(i / (nx * ny)) + 0.5) * cell
    }

    /// The cell nearest to a place, no more than two cells away.
    private func nearest(to p: Vec3) -> Int? {
        let (x, y, z) = index(p)
        for reach in 0...2 {
            var best: (Int, Float)?
            for Z in max(0, z - reach)...min(nz - 1, z + reach) {
                for Y in max(0, y - reach)...min(ny - 1, y + reach) {
                    for X in max(0, x - reach)...min(nx - 1, x + reach) {
                        let i = X + nx * (Y + ny * Z), d = (middle(i) - p).lengthSquared
                        if place[i] >= 0, d < best?.1 ?? .infinity { best = (Int(place[i]), d) }
                    }
                }
            }
            if let best { return best.0 }
        }
        return nil
    }

    // MARK: Bones

    /// For every cell, how much each bone counts there. All nothing where none reaches.
    func shares(of bones: [Skeleton.Bone]) -> [Float] {
        let count = bones.count, deep = depths()
        var fields = [(far: [Float], thick: [Float])](repeating: ([], []), count: count)
        fields.withUnsafeMutableBufferPointer { out in
            let out = Shared(out)
            parallelRanges(count, grain: 1) { range in
                for b in range { out.value[b] = distances(from: bones[b].head, to: bones[b].tail, deep) }
            }
        }
        var result = [Float](repeating: 0, count: cells.count * count)
        for n in cells.indices {
            BoneSkin.share(fields.map { $0.far[n] }, fields.map { $0.thick[n] }, cell) { result[n * count + $0] = $1 }
        }
        return result
    }

    /// How far every cell is from a bone, going through cells, and how thick the shape is around
    /// the bone where that way begins. Infinitely far where there is no way.
    private func distances(from a: Vec3, to b: Vec3, _ deep: [Float]) -> ([Float], [Float]) {
        let n = max(1, Int(((b - a).length / cell * 2).rounded(.up)))
        // Not the very ends, where two bones meet and neither is nearer.
        let spots = (0...n).compactMap { nearest(to: a + (b - a) * (0.04 + 0.92 * Float($0) / Float(n))) }
        let mean = spots.reduce(0) { $0 + deep[$1] } / Float(max(spots.count, 1))
        // A bone through a thin neck into a big head is thin at the neck. But its start, deep in
        // the chest, doesn't make it thick.
        let window = max(1, Int(mean / cell))
        var thick: [Int: Float] = [:]
        for (k, j) in spots.enumerated() {
            let near = spots[max(0, k - window)...min(spots.count - 1, k + window)]
            thick[j] = min(mean, near.reduce(0) { $0 + deep[$1] } / Float(near.count))
        }
        let (far, from) = walk(from: thick.keys.sorted().map { ($0, 0) })
        return (far, from.map { thick[Int($0)] ?? 0 })
    }

    /// How deep inside the shape every cell is.
    private func depths() -> [Float] {
        let straight: UInt32 = Self.steps.enumerated().reduce(0) { bits, s in
            abs(s.element.0) + abs(s.element.1) + abs(s.element.2) == 1 ? bits | 1 << UInt32(s.offset) : bits
        }
        return walk(from: cells.indices.filter { ways[$0] & straight != straight }.map { ($0, cell / 2) }).far
    }

    private func walk(from starts: [(Int, Float)]) -> (far: [Float], from: [Int32]) {
        var far = [Float](repeating: .infinity, count: cells.count), from = [Int32](repeating: -1, count: cells.count)
        var heap = Heap()
        for (j, d) in starts { far[j] = d; from[j] = Int32(j); heap.push(d, j) }
        let steps = Self.steps.map { s in (Int32(s.0 + nx * (s.1 + ny * s.2)), Vec3(Float(s.0), Float(s.1), Float(s.2)).length * cell) }
        while let (d, i) = heap.pop() {
            guard d <= far[i] else { continue }
            for (k, step) in steps.enumerated() where ways[i] & (1 << UInt32(k)) != 0 {
                let j = Int(place[cells[i] + Int(step.0)])
                guard d + step.1 < far[j] else { continue }
                far[j] = d + step.1
                from[j] = from[i]
                heap.push(d + step.1, j)
            }
        }
        return (far, from)
    }

    /// Each cell a little more like the ones it touches.
    func softened(_ shares: [Float], _ count: Int) -> [Float] {
        var result = shares
        let straight = Self.steps.enumerated().filter { abs($0.element.0) + abs($0.element.1) + abs($0.element.2) == 1 }
            .map { (UInt32(1) << UInt32($0.offset), $0.element.0 + nx * ($0.element.1 + ny * $0.element.2)) }
        result.withUnsafeMutableBufferPointer { out in
            let out = Shared(out)
            parallelRanges(cells.count, grain: 1024) { range in
                for n in range {
                    var around: Float = 1
                    for (bit, step) in straight where ways[n] & bit != 0 {
                        around += 1
                        let j = Int(place[cells[n] + step]) * count
                        for b in 0..<count { out.value[n * count + b] += shares[j + b] }
                    }
                    for b in 0..<count { out.value[n * count + b] /= around }
                }
            }
        }
        return result
    }

    /// The cells around a point of the surface, on its own side, and how much each counts there.
    func around(_ p: Vec3, facing n: Vec3) -> [(Int, Float)] {
        // A little way in, so the other side of a narrow gap is out of reach.
        let p = p - n * (cell * 0.6), q = (p - origin) / cell - Vec3(repeating: 0.5)
        let x = Int(q.x.rounded(.down)), y = Int(q.y.rounded(.down)), z = Int(q.z.rounded(.down))
        let f = q - Vec3(Float(x), Float(y), Float(z))
        var out: [(corner: Int, cell: Int, share: Float)] = []
        for k in 0..<8 {
            let X = x + (k & 1), Y = y + (k >> 1 & 1), Z = z + (k >> 2)
            guard X >= 0, Y >= 0, Z >= 0, X < nx, Y < ny, Z < nz else { continue }
            let j = place[X + nx * (Y + ny * Z)]
            guard j >= 0 else { continue }
            out.append((k, Int(j), (k & 1 == 1 ? f.x : 1 - f.x) * (k & 2 == 2 ? f.y : 1 - f.y) * (k & 4 == 4 ? f.z : 1 - f.z)))
        }
        guard let best = out.max(by: { $0.share < $1.share }), best.share > 0 else {
            return nearest(to: p).map { [($0, Float(1))] } ?? []
        }
        return out.compactMap { c in
            if c.cell == best.cell { return (c.cell, c.share) }
            let d = ((c.corner & 1) - (best.corner & 1), (c.corner >> 1 & 1) - (best.corner >> 1 & 1), (c.corner >> 2) - (best.corner >> 2))
            let k = (d.0 + 1) + 3 * (d.1 + 1) + 9 * (d.2 + 1)
            return ways[best.cell] & (1 << UInt32(k > 13 ? k - 1 : k)) != 0 ? (c.cell, c.share) : nil
        }
    }

    private struct Heap {
        private var items: [(Float, Int)] = []

        mutating func push(_ d: Float, _ i: Int) {
            items.append((d, i))
            var k = items.count - 1
            while k > 0, items[(k - 1) / 2].0 > items[k].0 { items.swapAt(k, (k - 1) / 2); k = (k - 1) / 2 }
        }

        mutating func pop() -> (Float, Int)? {
            guard let top = items.first else { return nil }
            let last = items.removeLast()
            if !items.isEmpty {
                items[0] = last
                var k = 0
                while true {
                    var s = k
                    for c in [2 * k + 1, 2 * k + 2] where c < items.count && items[c].0 < items[s].0 { s = c }
                    if s == k { break }
                    items.swapAt(k, s); k = s
                }
            }
            return top
        }
    }
}
