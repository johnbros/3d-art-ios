import Foundation
import Testing

@testable import ArtCore

@Suite struct StagingTests {
    private let phone = Viewport(size: Vec2(402, 874))

    private func session() -> SculptSession {
        let s = SculptSession(document: ArtDocument(shape: .ball, detail: 24))
        s.viewport = phone
        s.mode = .scene
        return s
    }

    @Test func aLampIsPickedUpMovedAndUndone() throws {
        let s = session()
        #expect(s.addLamp())
        let light = try #require(s.lamp)
        #expect(light.shape == .lamp && light.reach > 0.3 && s.lampCount == 1)
        let at = s.document.scene.objects.last!.transform.position
        #expect(at.length > 1)
        #expect(s.handles.count >= 2)
        // Dragging the lamp moves it. Dragging anything else turns the view.
        let p = s.camera.project(at, phone)!
        func drag(_ a: Vec2, _ time: Double) {
            s.touchBegan(.init(id: 1, point: a, time: time))
            for i in 1...10 { s.touchMoved(.init(id: 1, point: a + Vec2(5 * Float(i), 0), time: time + 0.02 * Double(i))) }
            s.touchEnded(.init(id: 1, point: a + Vec2(50, 0), time: time + 0.3))
            s.tick(time: time + 0.3)
        }
        drag(p, 0)
        #expect((s.document.scene.objects.last!.transform.position - at).length > 0.1)
        let yaw = s.camera.yaw, scene = s.document.scene
        drag(phone.center, 1)
        #expect(s.camera.yaw != yaw && s.document.scene == scene)
        s.undo()
        #expect(s.document.scene.objects.last!.transform.position == at)
        s.undo()
        #expect(s.lampCount == 0 && !s.canUndo)
        for _ in 0..<SculptSession.lampLimit { #expect(s.addLamp()) }
        #expect(!s.addLamp())
    }

    @Test func draggingAControlIsOneStep() {
        let s = session()
        let before = s.look.toSun
        for _ in 0..<20 { s.turnSun(by: Vec2(5, -3)) }
        s.finishAdjusting()
        #expect((s.look.toSun - before).length > 0.1 && abs(s.look.toSun.length - 1) < 1e-5)
        s.addLamp()
        for i in 0..<10 { s.setLamp { $0.reach = 1 + Float(i) } }
        s.undo()
        #expect(s.lamp!.reach < 1.5)
        s.undo()
        #expect(s.look.toSun != before && s.lampCount == 0)
        s.undo()
        #expect(s.document.scene.look == nil && !s.canUndo)
    }

    @Test func skiesAndViewsAreSaved() async throws {
        let s = session()
        s.choose(.sunset)
        s.keepShot(.wide)
        s.camera.yaw += 1
        s.keepShot(.square)
        s.addLamp()
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try await ArtStore(folder: folder).save(ArtStore.snapshot(of: s.document, camera: s.camera))
        let back = try await ArtStore(folder: folder).load()!
        #expect(back.scene == s.document.scene && back.meshes.count == 2)
        #expect(back.scene.shots.map(\.name) == ["View 1", "View 2"])
        #expect(s.show(shot: back.scene.shots[0].id) == .wide)
        for i in 0..<40 { s.tick(time: Double(i) * 0.02) }
        #expect(abs(s.camera.yaw - back.scene.shots[0].camera.yaw) < 1e-4)
        s.deleteShot(back.scene.shots[0].id)
        #expect(s.document.scene.shots.count == 1)
        // A lamp is light, not something to send as a shape or join on.
        #expect(USDWriter.parts(of: s.document).count == 1)
        s.mode = .shapes
        #expect(!s.canJoin)
        s.mode = .paint
        #expect(s.activeObject?.light == nil)
    }

    @Test func aPictureShowsExactlyWhatIsInItsFrame() {
        let s = session()
        for shape in PictureShape.allCases {
            let frame = phone.frame(shape)
            #expect(abs(frame.size.x / frame.size.y - shape.ratio) < 1e-3)
            let m = s.camera.projection(phone, showing: frame) * s.camera.viewMatrix
            // What is at a corner of the frame on screen is at the corner of the picture.
            let corner = frame.center - frame.size / 2
            let ray = s.camera.ray(through: corner, phone), p = m * Vec4(ray.at(3), 1)
            #expect(abs(p.x / p.w + 1) < 1e-3 && abs(p.y / p.w - 1) < 1e-3)
        }
    }
}
