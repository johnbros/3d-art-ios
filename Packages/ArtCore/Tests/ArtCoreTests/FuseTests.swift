import Foundation
import Testing

@testable import ArtCore

@Suite struct FuseTests {
    private func ball(_ detail: Int = 24, at p: Vec3 = .zero, size: Float = 1) -> Fuse.Source {
        .init(
            mesh: StartingShape.ball.makeMesh(detail: detail),
            matrix: Transform(position: p, scale: Vec3(repeating: size)).matrix)
    }

    @Test func oneBallComesBackAsABall() throws {
        let mesh = try #require(Fuse.fuse([ball(40)], cell: 0.05))
        try mesh.validate()
        let report = mesh.edgeReport
        #expect(report.borders == 0 && report.crowded == 0 && report.flipped == 0)
        #expect(abs(mesh.volume - 4 * .pi / 3) < 0.04)
        for p in mesh.positions { #expect(abs(p.length - 1) < 0.006) }
    }

    @Test func twoBallsBecomeOneSkinWithNothingHidden() throws {
        let mesh = try #require(Fuse.fuse([ball(at: Vec3(-0.6, 0, 0)), ball(at: Vec3(0.6, 0, 0))], cell: 0.06, blend: 0))
        let report = mesh.edgeReport
        #expect(report.borders == 0 && report.crowded == 0 && report.flipped == 0)
        // Two unit balls 1.2 apart share a lens of this volume.
        let h: Float = 0.4, lens = 2 * Float.pi * h * h * (3 - h) / 3
        #expect(abs(mesh.volume - (8 * .pi / 3 - lens)) < 0.06)
        for p in mesh.positions {
            #expect((p - Vec3(-0.6, 0, 0)).length > 0.97 && (p - Vec3(0.6, 0, 0)).length > 0.97)
        }
        #expect(mesh.pieceCount == 1)
    }

    @Test func bothSidesStayAlike() throws {
        let arm = Fuse.Source(
            mesh: StartingShape.tube.makeMesh(detail: 20),
            matrix: Transform(position: Vec3(0.9, 0.2, 0.1), rotation: Quat(angle: 1, axis: Vec3(1, 0.3, 1)), scale: Vec3(0.3, 0.8, 0.3)).matrix)
        let other = Fuse.Source(mesh: arm.mesh, matrix: .mirrorX * arm.matrix)
        let mesh = try #require(Fuse.fuse([ball(), arm, other], cell: 0.05))
        #expect(mesh.volume > 4)
        // The ball's own faces are not split alike on both sides, so a few points slide along
        // the surface by less than a cell.
        #expect(mesh.worstAsymmetry(grid: 0.05) < 0.03)
    }

    @Test func separateShapesStaySeparate() throws {
        let mesh = try #require(Fuse.fuse([ball(at: Vec3(-2, 0, 0)), ball(at: Vec3(2, 0, 0), size: 0.5)], cell: 0.08))
        #expect(mesh.pieceCount == 2)
    }

    @Test func colorAndMaskComeAlong() throws {
        var red = ball(at: Vec3(-0.7, 0, 0)), blue = ball(at: Vec3(0.7, 0, 0))
        red.mesh.colors = red.mesh.colors.map { _ in PointColor(250, 0, 0, 255) }
        red.mesh.surfaces = red.mesh.surfaces.map { _ in PointSurface(mask: 200) }
        blue.mesh.colors = blue.mesh.colors.map { _ in PointColor(0, 0, 250, 255) }
        let mesh = try #require(Fuse.fuse([red, blue], cell: 0.08))
        for (i, p) in mesh.positions.enumerated() where abs(p.x) > 0.3 {
            #expect(mesh.colors[i] == (p.x < 0 ? PointColor(250, 0, 0, 255) : PointColor(0, 0, 250, 255)))
            #expect(mesh.surfaces[i].mask == (p.x < 0 ? 200 : 0))
        }
    }

    @Test func aShapeThatCrossesItselfIsCleanedUp() throws {
        var mesh = StartingShape.ball.makeMesh(detail: 30)
        // Push one side through the other.
        for i in mesh.positions.indices where mesh.positions[i].z > 0.6 { mesh.positions[i].z -= 2.2 }
        let clean = try #require(Fuse.fuse([.init(mesh: mesh)], cell: 0.06))
        let report = clean.edgeReport
        #expect(report.borders == 0 && report.flipped == 0)
    }

    @Test func everyShapeSurvivesAtSeveralSizes() throws {
        for shape in StartingShape.allCases {
            let source = Fuse.Source(mesh: shape.makeMesh(detail: 16))
            // A board is too thin for the coarsest grid to measure well.
            let isThin = shape == .slab || shape == .wall
            for cell: Float in isThin ? [0.05, 0.03] : [0.13, 0.071, 0.05] {
                let mesh = try #require(Fuse.fuse([source], cell: cell))
                let report = mesh.edgeReport
                #expect(report.borders == 0 && report.crowded == 0 && report.flipped == 0, "\(shape) \(cell)")
                #expect(abs(mesh.volume / source.mesh.volume - 1) < 0.08, "\(shape) \(cell)")
            }
        }
    }

    @Test func aFlatSheetHasNoInside() {
        #expect(Fuse.fuse([.init(mesh: plane(8))], cell: 0.1) == nil)
    }

    @Test func theCellSizeFollowsTheFinestShapeUpToTheLimit() {
        let fine = ball(40), coarse = ball(10, size: 3)
        let cell = Fuse.cellSize(for: [fine, coarse], triangleLimit: 10_000_000)
        #expect(abs(cell - 0.036) < 0.01)
        let capped = Fuse.cellSize(for: [fine, coarse], triangleLimit: 20_000)
        #expect(capped > cell)
        #expect(Fuse.fuse([fine, coarse], cell: capped)!.triangleCount < 30_000)
    }
}

extension Mesh {
    /// The furthest any point is from the mirror image of another. `grid` is about the
    /// spacing of the points.
    func worstAsymmetry(grid: Float) -> Float {
        func key(_ p: Vec3) -> SIMD3<Int> {
            SIMD3(Int((p.x / grid).rounded()), Int((p.y / grid).rounded()), Int((p.z / grid).rounded()))
        }
        var cells: [SIMD3<Int>: [Vec3]] = [:]
        for p in positions { cells[key(p), default: []].append(p) }
        var worst: Float = 0
        for p in positions {
            let k = key(p.mirroredX)
            var nearest = Float.infinity
            for i in 0..<27 {
                let step = SIMD3(i % 3 - 1, i / 3 % 3 - 1, i / 9 - 1)
                for q in cells[k &+ step] ?? [] { nearest = min(nearest, (q - p.mirroredX).length) }
            }
            worst = max(worst, nearest)
        }
        return worst
    }

    /// How many separate bodies it is made of.
    var pieceCount: Int {
        var group = Array(positions.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while group[i] != i { group[i] = group[group[i]]; i = group[i] }
            return i
        }
        for f in 0..<faceCount {
            let c = Array(face(f))
            for v in c.dropFirst() { group[root(Int(v))] = root(Int(c[0])) }
        }
        return Set(corners.map { root(Int($0)) }).count
    }
}
