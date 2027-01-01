import Foundation
import Testing

@testable import ArtCore

@Suite struct PaintingTests {
    private let phone = Viewport(size: Vec2(402, 874))
    private let red = Paint(color: PointColor(200, 30, 30, 255))

    private func session() -> SculptSession {
        let s = SculptSession(document: ArtDocument(shape: .ball, detail: 40))
        s.viewport = phone
        s.mode = .paint
        s.paint = red
        return s
    }

    private func drag(_ s: SculptSession, _ a: Vec2, _ b: Vec2, at time: Double) {
        s.touchBegan(.init(id: 1, point: a, time: time))
        for i in 1...12 {
            s.touchMoved(.init(id: 1, point: a + (b - a) * (Float(i) / 12), time: time + 0.02 * Double(i)))
            s.tick(time: time + 0.02 * Double(i))
        }
        s.touchEnded(.init(id: 1, point: b, time: time + 0.3))
        s.tick(time: time + 0.3, strokeBudget: .infinity)
    }

    private func color(_ s: SculptSession, _ p: Vec2) -> PointColor {
        let hit = s.sceneHit(p)!
        return s.document.meshes[hit.object]!.paint(at: hit.local.position)!.color
    }

    @Test func aStrokeColorsWhereItWentAndNowhereElse() {
        let s = session(), before = s.mesh!.makeMesh()
        drag(s, phone.center, phone.center + Vec2(80, 0), at: 0)
        #expect(color(s, phone.center + Vec2(40, 0)) == red.color)
        #expect(color(s, phone.center + Vec2(40, 40)) == Mesh.clayColor)
        // Mirror paints both sides, and the form is the same.
        let painted = s.mesh!.positions.indices.filter { s.mesh!.colors[$0] == red.color }
        #expect(painted.contains { s.mesh!.positions[$0].x > 0.1 } && painted.contains { s.mesh!.positions[$0].x < -0.1 })
        for p in s.mesh!.positions { #expect(abs(p.length - 1) < 0.002) }
        s.undo()
        #expect(s.mesh!.makeMesh() == before)
        s.redo()
        #expect(color(s, phone.center + Vec2(40, 0)) == red.color)
    }

    @Test func aTapLeavesADot() {
        let s = session()
        s.touchBegan(.init(id: 1, point: phone.center, time: 0))
        s.touchEnded(.init(id: 1, point: phone.center, time: 0.05))
        for i in 0..<30 { s.tick(time: 0.1 + Double(i) * 0.03) }
        #expect(color(s, phone.center) == red.color)
    }

    @Test func fillCoversEverythingButWhatIsProtected() {
        let s = session()
        s.mode = .sculpt
        s.kind = .protect
        drag(s, phone.center, phone.center + Vec2(1, 0), at: 0)
        s.mode = .paint
        s.paintTool = .fill
        s.paint.finish = .metal
        drag(s, phone.center + Vec2(0, 90), phone.center + Vec2(0, 91), at: 1)
        let m = s.mesh!
        for v in 0..<m.pointCount {
            if m.surfaces[v].mask == 255 { #expect(m.colors[v] == Mesh.clayColor) }
            if m.surfaces[v].mask == 0 { #expect(m.colors[v] == red.color && m.surfaces[v].metallic == 255) }
        }
        s.undo()
        #expect(s.mesh!.colors.allSatisfy { $0 == Mesh.clayColor })
    }

    @Test func pickingTakesColorAndFinish() {
        let s = session()
        s.paintActive(Paint(color: PointColor(1, 2, 3, 255), finish: .glass))
        s.paintTool = .pick
        drag(s, phone.center, phone.center + Vec2(10, 0), at: 0)
        #expect(s.paint == Paint(color: PointColor(1, 2, 3, 255), finish: .glass))
    }

    @Test func softeningBlendsAnEdge() {
        let s = session()
        drag(s, phone.center, phone.center + Vec2(80, 0), at: 0)
        let sharp = Set(s.mesh!.colors).count
        s.paintTool = .soften
        drag(s, phone.center + Vec2(0, 16), phone.center + Vec2(80, 16), at: 1)
        drag(s, phone.center + Vec2(0, 16), phone.center + Vec2(80, 16), at: 2)
        #expect(Set(s.mesh!.colors).count > sharp)
        for (c, p) in zip(s.mesh!.colors, s.mesh!.positions) where p.z < -0.2 { #expect(c == Mesh.clayColor) }
    }

    @Test func lightTouchesGetThereInTheEnd() {
        var c: UInt8 = 10
        for _ in 0..<255 { c = c.moved(toward: 200, by: 0.001) }
        #expect(c == 200)
        for f in Finish.allCases { #expect(Finish(f.surface) == f) }
    }

    @Test func aWallThatIsKeptStillCanBePainted() {
        let s = session()
        var scene = s.document.scene
        scene.objects[0].isLocked = true
        s.document.preview(scene)
        drag(s, phone.center, phone.center + Vec2(30, 0), at: 0)
        #expect(color(s, phone.center + Vec2(10, 0)) == red.color)
    }
}
