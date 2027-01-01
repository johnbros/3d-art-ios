import Foundation
import Testing

@testable import ArtCore

@Suite struct PlacingTests {
    private func character() -> ArtDocument {
        let d = ArtDocument(shape: .ball, detail: 8)
        var scene = d.scene
        let ear = SceneObject(
            name: "Ear", transform: Transform(position: Vec3(0.6, 1, 0), scale: Vec3(repeating: 0.3)), content: .mesh)
        scene.objects.append(ear)
        d.perform(.group([.mesh(ear.id, SculptMesh(StartingShape.cone.makeMesh(detail: 6))), .scene(scene)]))
        return d
    }

    private func place() -> SculptSession {
        let s = SculptSession(document: ArtDocument(scene: Scene(floor: 0)), camera: OrbitCamera(distance: 12, yaw: 0, pitch: 0.5))
        s.viewport = phone
        s.mode = .shapes
        return s
    }

    @Test func aPieceGathersIntoOneMeshWithItsTwins() throws {
        let d = character(), parts = USDWriter.parts(of: d)
        let mesh = USDWriter.gathered(parts)
        try mesh.validate()
        #expect(mesh.pieceCount == 3)
        let report = mesh.edgeReport
        #expect(report.borders == 0 && report.flipped == 0)
        #expect(abs(mesh.bounds.min.x + mesh.bounds.max.x) < 1e-4)
        let ball = d.meshes[d.scene.objects[0].id]!.makeMesh().volume
        #expect(mesh.volume > ball)
    }

    @Test func aPlacedPieceStandsOnTheFloorAndRemembersItsOriginal() {
        let s = place(), original = UUID()
        s.place(SculptMesh(USDWriter.gathered(USDWriter.parts(of: character()))), name: "Knight", from: original, changed: .distantPast)
        #expect(s.activeObject?.name == "Knight" && s.activeSource == original)
        #expect(abs(s.sceneBounds.min.y) < 1e-4)
        s.addCopy(of: s.activeID, mesh: SculptMesh(s.mesh!.makeMesh()))
        #expect(s.activeSource == original && s.activeObject?.name == "Knight 2")
    }

    @Test func updatingChangesEveryCopyWhereItStands() {
        let s = place(), original = UUID()
        s.place(SculptMesh(StartingShape.ball.makeMesh(detail: 8)), name: "Knight", from: original, changed: .distantPast)
        s.addCopy(of: s.activeID, mesh: SculptMesh(s.mesh!.makeMesh()))
        s.add(.block, mesh: SculptMesh(StartingShape.block.makeMesh(detail: 4)))
        let before = s.document.scene.objects.map(\.transform)
        let block = s.document.meshes[s.activeID]!
        // The new version is taller, and reaches lower.
        let taller = StartingShape.ball.makeMesh(detail: 8).transformed(by: Transform(scale: Vec3(1, 2, 1)).matrix)
        s.update(from: original, changed: .distantFuture) { SculptMesh(taller) }
        for (i, object) in s.document.scene.objects.enumerated() {
            #expect(object.transform.position.x == before[i].position.x && object.transform.position.z == before[i].position.z)
            #expect(abs(s.bounds { $0 == object.id }.min.y) < 1e-4)
        }
        #expect(s.document.meshes[s.activeID]! === block)
        #expect(abs(s.bounds { $0 == s.document.scene.objects[0].id }.max.y - 4) < 1e-3)
        #expect(s.document.scene.objects[0].sourceChanged == .distantFuture && s.document.scene.objects[2].sourceChanged == nil)
        s.undo()
        #expect(s.document.scene.objects.map(\.transform) == before)
    }
}
