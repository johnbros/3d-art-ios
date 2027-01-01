import Foundation
import Testing

@testable import ArtCore

@Suite struct USDTests {
    private func document() -> ArtDocument {
        let d = ArtDocument(shape: .ball, detail: 8)
        var scene = d.scene
        let horn = SceneObject(
            name: "Horn \"left\" 1", transform: Transform(position: Vec3(0.5, 1, 0), scale: Vec3(0.2, 0.4, 0.2)),
            content: .mesh)
        scene.objects.append(horn)
        d.perform(.group([.mesh(horn.id, SculptMesh(StartingShape.cone.makeMesh(detail: 6))), .scene(scene)]))
        return d
    }

    @Test func aTwinIsWrittenAsItsOwnPart() {
        let parts = USDWriter.parts(of: document())
        #expect(parts.map(\.isTwin) == [false, false, true])
        let text = String(decoding: USDWriter.model(parts, name: "Test"), as: UTF8.self)
        #expect(text.contains("def Mesh \"Ball\""))
        #expect(text.contains("def Mesh \"Horn__left__1\""))
        #expect(text.contains("def Mesh \"Horn__left__1_mirrored\""))
        #expect(text.contains("displayName = \"Horn \\\"left\\\" 1\""))
    }

    @Test func hiddenObjectsAreLeftOut() {
        let d = document()
        var scene = d.scene
        scene.objects[1].isVisible = false
        d.perform(.scene(scene))
        #expect(USDWriter.parts(of: d).count == 1)
    }

    @Test func numbersAreWrittenPlainly() {
        var t = USDWriter.Text()
        for v: Float in [0, 1, -0.5, 12.25, -0.000001, 0.1, 1e-9] { t.add(v); t.add(" ") }
        t.add(0); t.add(" "); t.add(1203)
        #expect(String(decoding: t.bytes, as: UTF8.self) == "0 1 -0.5 12.25 -0.000001 0.1 0 0 1203")
    }

    @Test func packagedFilesStartOnA64ByteBoundary() {
        let data = Archive.pack([("model.usda", Data("#usda 1.0\n".utf8)), ("a/b.png", Data([1, 2, 3]))])
        func at(_ text: String) -> Int { data.range(of: Data(text.utf8))!.lowerBound }
        #expect(at("#usda") % 64 == 0)
        #expect(data.range(of: Data([1, 2, 3]))!.lowerBound % 64 == 0)
        #expect(data.suffix(22).prefix(4) == Data([0x50, 0x4b, 5, 6]))
    }
}
