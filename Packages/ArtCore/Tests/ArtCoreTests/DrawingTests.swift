import Foundation
import Testing

@testable import ArtCore

@Suite struct LineTests {
    private func line(_ n: Int = 20, closed: Bool = false, _ place: (Float) -> Vec3) -> Drawing.Line {
        Drawing.Line(
            points: (0..<n).map { .init(position: place(Float($0) / Float(closed ? n : n - 1)), radius: 0.1) },
            color: PointColor(1, 2, 3, 255), isClosed: closed)
    }

    @Test func aStraightLineIsARoundedRod() throws {
        let mesh = try #require(line { Vec3($0 * 2, 0, 0) }.makeTube())
        try mesh.validate()
        let report = mesh.edgeReport
        #expect(report.borders == 0 && report.crowded == 0 && report.flipped == 0)
        let round: Float = .pi * 0.01 * 2 + 4 / 3 * .pi * 0.001
        #expect(mesh.volume > round * 0.9 && mesh.volume < round)
        #expect(abs(mesh.bounds.max.x - 2.1) < 1e-4 && mesh.colors.allSatisfy { $0 == PointColor(1, 2, 3, 255) })
    }

    @Test func curvesAndLoopsStaySound() throws {
        let spiral = line(80) { t in Vec3(cos(t * 12), t * 2, sin(t * 12)) }
        let knot = line(120, closed: true) { t in
            let a = t * 2 * .pi
            return Vec3(sin(a) + 2 * sin(2 * a), cos(a) - 2 * cos(2 * a), -sin(3 * a))
        }
        for l in [spiral, knot] {
            let mesh = try #require(l.makeTube()), report = mesh.edgeReport
            #expect(report.borders == 0 && report.crowded == 0 && report.flipped == 0)
            #expect(mesh.volume > 0)
        }
        // No twist where the loop meets itself: every side edge is about as long as the gap.
        let mesh = knot.makeTube()!
        let longest = (0..<mesh.faceCount).map { f -> Float in
            let c = Array(mesh.face(f)).map { mesh.positions[Int($0)] }
            return (c[3] - c[0]).length
        }.max()!
        #expect(longest < 0.7)
    }

    @Test func aTapIsADotAndNothingIsNothing() {
        #expect(line(1) { _ in .zero }.makeTube()?.edgeReport.borders == 0)
        #expect(Drawing.Line(points: [], color: .zero).makeTube() == nil)
        #expect(Drawing().makeMesh().faceCount == 0)
    }

    @Test func aMirroredLineShowsOnBothSides() {
        var l = line { Vec3(1 + $0, 0, 0) }
        l.isMirrored = true
        let mesh = Drawing(lines: [l]).makeMesh()
        #expect(mesh.pieceCount == 2 && abs(mesh.bounds.min.x + mesh.bounds.max.x) < 1e-5 && mesh.volume > 0)
    }

    @Test func tidyingCalmsAShakyLineAndKeepsItsEnds() {
        var dice = Dice(state: 8)
        let trail = (0..<300).map { i in
            Drawing.Point(
                position: Vec3(Float(i) * 0.01, .random(in: -0.004...0.004, using: &dice), 0), radius: 0.05)
        }
        let tidy = Drawing.tidy(trail)
        #expect(tidy.count < 30)
        #expect(tidy.first == trail.first && tidy.last == trail.last)
    }

    @Test func erasingTheMiddleLeavesTwoLines() {
        let d = Drawing(lines: [line(2) { Vec3($0 * 4, 0, 0) }, line { Vec3($0, 3, 0) }])
        let e = d.erased { abs($0.x - 2) < 0.5 && $0.y < 1 }
        #expect(e.lines.count == 3)
        let lengths = e.lines.map { ($0.points.last!.position - $0.points[0].position).length }
        #expect(abs(lengths[0] - 1.5) < 0.1 && abs(lengths[1] - 1.5) < 0.1 && lengths[2] == 1)
        #expect(d.erased { _ in true }.lines.isEmpty)
        #expect(d.erased { _ in false } == d)
    }
}

@Suite struct PuffTests {
    private func circle(_ r: Float, _ n: Int = 60) -> [Vec2] {
        (0..<n).map { let a = Float($0) / Float(n) * 2 * .pi; return Vec2(cos(a), sin(a)) * r }
    }

    @Test func aCircleBecomesABall() throws {
        let mesh = try #require(Puff.inflate(circle(1)))
        let report = mesh.edgeReport
        #expect(report.borders == 0 && report.crowded == 0 && report.flipped == 0)
        #expect(abs(mesh.volume / (4 * .pi / 3) - 1) < 0.06, "\(mesh.volume)")
        for p in mesh.positions { #expect(abs(p.length - 1) < 0.07) }
    }

    @Test func aStarKeepsItsPointsAndOneBody() throws {
        let star = (0..<10).map { i -> Vec2 in
            let a = Float(i) / 10 * 2 * .pi, r: Float = i % 2 == 0 ? 1 : 0.45
            return Vec2(sin(a), cos(a)) * r
        }
        for outline in [star, star.reversed()] {
            let mesh = try #require(Puff.inflate(outline))
            let report = mesh.edgeReport
            #expect(report.borders == 0 && report.flipped == 0 && mesh.pieceCount == 1)
            #expect(mesh.bounds.max.y > 0.9 && mesh.bounds.size.z > 0.5 && mesh.volume > 0)
        }
    }

    @Test func aLineHasNothingToFill() {
        #expect(Puff.inflate([Vec2(0, 0), Vec2(1, 0), Vec2(2, 0)]) == nil)
        #expect(Puff.inflate([Vec2(0, 0), Vec2(1, 0)]) == nil)
    }
}
