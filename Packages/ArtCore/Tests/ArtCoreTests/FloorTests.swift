import Foundation
import Testing

@testable import ArtCore

@Suite struct FloorTests {
    /// An empty place, seen from above and in front.
    private func session() -> SculptSession {
        let s = SculptSession(
            document: ArtDocument(scene: Scene(floor: 0)), camera: OrbitCamera(distance: 12, yaw: 0, pitch: 0.5))
        s.viewport = phone
        s.mode = .shapes
        return s
    }

    private func mesh(_ shape: StartingShape) -> SculptMesh { SculptMesh(shape.makeMesh(detail: 16)) }

    private func drag(_ s: SculptSession, from a: Vec2, to b: Vec2) {
        s.touchBegan(.init(id: 1, point: a, time: 0))
        for i in 1...20 {
            s.touchMoved(.init(id: 1, point: a + (b - a) * (Float(i) / 20), time: Double(i) * 0.01))
            s.tick(time: Double(i) * 0.01)
        }
        s.touchEnded(.init(id: 1, point: b, time: 0.3))
        s.tick(time: 100)
        s.tick(time: 200)
    }

    private func screen(_ s: SculptSession, _ p: Vec3) -> Vec2 { s.camera.project(p, phone)! }
    private func box(_ s: SculptSession, _ id: ObjectID? = nil) -> Bounds {
        s.bounds { $0 == id ?? s.activeID }
    }

    @Test func shapesArriveStandingOnTheFloorApartFromEachOther() {
        let s = session()
        for shape in [StartingShape.block, .tube, .wall, .ball] {
            s.add(shape, mesh: mesh(shape))
            #expect(abs(box(s).min.y) < 1e-4, "\(shape)")
            #expect(s.activeObject!.mirrors == false)
        }
        let boxes = s.document.scene.objects.map { box(s, $0.id) }
        for (i, a) in boxes.enumerated() {
            for b in boxes[(i + 1)...] {
                let gap = pointwiseMax(a.min, b.min) - pointwiseMin(a.max, b.max)
                #expect(max(gap.x, gap.z) > -1e-3)
            }
        }
    }

    @Test func draggingSlidesAlongTheFloorUnderTheFinger() {
        let s = session()
        s.add(.block, mesh: mesh(.block))
        let p = s.activeObject!.transform.position
        let to = Vec3(1.2, p.y, 1.1)
        drag(s, from: screen(s, p), to: screen(s, p) + screen(s, Vec3(to.x, 0, to.z)) - screen(s, Vec3(p.x, 0, p.z)))
        let now = s.activeObject!.transform.position
        #expect((now - to).length < 0.05)
        #expect(abs(box(s).min.y) < 1e-4)
        #expect(s.document.scene.places(of: s.activeID).count == 1)
    }

    @Test func thingsCanBePutOnTopOfOtherThings() {
        let s = session()
        s.add(.slab, mesh: mesh(.slab))
        let table = s.activeID
        var scene = s.document.scene
        scene[table]!.transform.position = Vec3(0, 1.5, 0)
        s.document.perform(.scene(scene))
        s.add(.ball, mesh: mesh(.ball))
        let p = s.activeObject!.transform.position
        drag(s, from: screen(s, p), to: screen(s, p) + screen(s, Vec3(0.2, 1.6, 0.1)) - screen(s, Vec3(p.x, 0, p.z)))
        #expect(abs(box(s).min.y - 1.6) < 1e-3)
        #expect(s.activeObject!.transform.rotation == .identity)
    }

    @Test func aShapePushedToAWallStandsAgainstIt() {
        let s = session()
        s.add(.wall, mesh: mesh(.wall))
        let wall = s.activeID
        var scene = s.document.scene
        scene[wall]!.transform = Transform(position: Vec3(0, 2, -2), scale: Vec3(3, 2, 1))
        s.document.perform(.scene(scene))
        s.add(.block, mesh: mesh(.block))
        let p = s.activeObject!.transform.position
        drag(s, from: screen(s, p), to: screen(s, p) + screen(s, Vec3(0.5, 0.3, -1.9)) - screen(s, Vec3(p.x, 0, p.z)))
        let b = box(s)
        // The wall's edges are soft, so what stands against it may lean off by a hair.
        #expect(abs(b.min.z + 1.9) < 0.01, "\(b)")
        #expect(abs(b.min.y) < 1e-3, "\(b)")
    }

    @Test func turningAndSizingLeaveItOnTheFloor() {
        let s = session()
        s.add(.block, mesh: mesh(.block))
        let p = s.activeObject!.transform.position
        s.tool = .size
        drag(s, from: screen(s, p), to: screen(s, p) + Vec2(0, -60))
        #expect(s.activeObject!.transform.scale.x > 1.2 && abs(box(s).min.y) < 1e-3)
        s.tool = .turn
        drag(s, from: screen(s, s.activeObject!.transform.position), to: screen(s, s.activeObject!.transform.position) + Vec2(40, 50))
        // The box around a turned box is loose, so measure the points themselves.
        let low = s.mesh!.positions.map { s.activeMatrix.transformPoint($0).y }.min()!
        #expect(abs(low) < 1e-3)
    }

    @Test func aWholeRoomFitsInTheFrame() {
        let s = session()
        for (place, size) in [(Vec3(0, 2, -4), Vec3(4, 2, 1)), (Vec3(-4, 2, 0), Vec3(0.1, 2, 4)), (Vec3(2, 1, 3), Vec3(1, 1, 1))] {
            s.add(.wall, mesh: mesh(.wall))
            var scene = s.document.scene
            scene[s.activeID]!.transform = Transform(position: place, scale: size)
            s.document.perform(.scene(scene))
        }
        for yaw: Float in [0, 0.6, 2] {
            s.camera.yaw = yaw
            s.frameAll(animated: false)
            let b = s.sceneBounds
            for i in 0..<8 {
                let p = screen(s, Vec3(
                    i & 1 == 0 ? b.min.x : b.max.x, i & 2 == 0 ? b.min.y : b.max.y, i & 4 == 0 ? b.min.z : b.max.z))
                #expect(p.x > -12 && p.x < 414 && p.y > 100 && p.y < 704, "\(yaw) \(p)")
            }
        }
    }

    @Test func theFloorIsSavedAndOldFilesHaveNone() throws {
        let scene = Scene(floor: 0.5)
        let data = try JSONEncoder().encode(scene)
        #expect(try JSONDecoder().decode(Scene.self, from: data) == scene)
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        json["floor"] = nil
        let old = try JSONDecoder().decode(Scene.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.floor == nil)
    }

    @Test func wallsAndSlabsAreSoundMeshes() {
        for shape in [StartingShape.slab, .wall] {
            let mesh = shape.makeMesh(detail: 20), report = mesh.edgeReport
            #expect(report.borders == 0 && report.crowded == 0 && report.flipped == 0)
            #expect(mesh.volume > 0.75 && mesh.volume < 0.81)
        }
    }
}
