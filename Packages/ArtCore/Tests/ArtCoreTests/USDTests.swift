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
        let text = String(decoding: USDWriter.model(parts, name: "Test").text, as: UTF8.self)
        #expect(text.contains("def Mesh \"Ball\""))
        #expect(text.contains("def Mesh \"Horn__left__1\""))
        #expect(text.contains("def Mesh \"Horn__left__1_mirrored\""))
        #expect(text.contains("displayName = \"Horn \\\"left\\\" 1\""))
    }

    @Test func eachFinishAndColorGetsItsOwnSurface() {
        let d = ArtDocument(shape: .ball, detail: 8), id = d.scene.objects[0].id
        func text() -> String { String(decoding: USDWriter.model(USDWriter.parts(of: d), name: "x").text, as: UTF8.self) }
        #expect(!text().contains("GeomSubset") && !text().contains("UsdUVTexture"))
        d.perform(.sculpt(id, d.meshes[id]!.filling(with: Paint(color: PointColor(10, 20, 30, 255), finish: .glass))))
        #expect(text().contains("inputs:metallic = 0.0") && !text().contains("inputs:opacity = 1"))

        // One half another color and metal: a picture, and two surfaces that use it.
        let mesh = d.meshes[id]!
        var delta = mesh.filling(with: Paint(color: PointColor(200, 20, 30, 255), finish: .metal))
        for i in delta.pieces.indices {
            for (k, v) in mesh.chunks[delta.pieces[i].chunk].points.enumerated() where mesh.positions[v].y < 0.1 {
                delta.pieces[i].colors![k] = mesh.colors[v]
                delta.pieces[i].surfaces![k] = mesh.surfaces[v]
            }
        }
        d.perform(.sculpt(id, delta))
        let model = USDWriter.model(USDWriter.parts(of: d), name: "x"), t = text()
        #expect(t.components(separatedBy: "def GeomSubset").count == 3)
        #expect(t.components(separatedBy: "UsdUVTexture").count == 3)
        let p = model.paint!
        #expect(p.bytes.count == p.width * p.height * 4)
        if let out = ProcessInfo.processInfo.environment["ART_OUT"] {
            try? Archive.pack([("model.usda", model.text), (USDWriter.Model.paintName, p.png())])
                .write(to: URL(filePath: out))
        }
    }

    /// Looks each corner up in the picture, the way a viewer does.
    @Test func thePictureHasEveryCornersColor() throws {
        var mesh = StartingShape.ball.makeMesh(detail: 6)
        var dice = Dice(state: 4)
        mesh.colors = mesh.positions.map { _ in PointColor(UInt8(dice.next() % 256), UInt8(dice.next() % 256), 9, 255) }
        var atlas = PaintAtlas(faces: mesh.faceCount), out = USDWriter.Text()
        atlas.add(mesh, to: &out)
        let list = String(decoding: out.bytes, as: UTF8.self)
        let inside = list.components(separatedBy: " = [")[1].components(separatedBy: "]")[0]
        let numbers = inside.split(whereSeparator: { "(), []=".contains($0) }).compactMap { Float($0) }
        try #require(numbers.count == mesh.corners.count * 2)
        for (k, v) in mesh.corners.enumerated() {
            let x = Int(numbers[k * 2] * Float(atlas.pixels.width)), y = Int((1 - numbers[k * 2 + 1]) * Float(atlas.pixels.height))
            let at = (y * atlas.pixels.width + x) * 4, c = mesh.colors[Int(v)]
            #expect(abs(Int(atlas.pixels.bytes[at]) - Int(c.x)) < 2 && abs(Int(atlas.pixels.bytes[at + 1]) - Int(c.y)) < 2)
        }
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
