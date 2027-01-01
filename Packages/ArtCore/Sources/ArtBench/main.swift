// Times the work behind one frame of sculpting on bigger and bigger meshes.
// Run with: swift run -c release ArtBench
import ArtCore
import Foundation

func milliseconds(_ body: () -> Void) -> Double {
    let (s, a) = ContinuousClock().measure(body).components
    return Double(s) * 1000 + Double(a) * 1e-15
}

func pad(_ text: String, _ width: Int) -> String {
    String(repeating: " ", count: max(0, width - text.count)) + text
}

func show(_ v: Double) -> String { pad(String(format: "%.2f", v), 9) }

print("triangles    build   finer     hit   brush    points     dab  frame(4)    undo   pack")
var source = StartingShape.ball.makeMesh(detail: 64)
for level in 0..<4 {
    var mesh: SculptMesh!
    let build = milliseconds { mesh = SculptMesh(source) }
    var finer = source
    let subdivide = level < 3 ? milliseconds { finer = source.subdivided() } : 0

    let ray = Ray(origin: Vec3(0.3, 0.2, 5), direction: Vec3(0, 0, -1))
    let hit = milliseconds { for _ in 0..<100 { _ = mesh.hit(by: ray) } } / 100

    for (name, radius) in [("fine", Float(0.05)), ("medium", 0.15), ("wide", 0.45)] {
        let brush = Brush.standard(.build)
        let center = mesh.hit(by: ray)!
        let under = mesh.positions.count { ($0 - center.position).length < radius }
        let stroke = SculptStroke(on: mesh, brush: brush, mirror: true)
        let dab = SculptStroke.Dab(center: center.position, normal: center.normal, radius: radius)
        let dabs = milliseconds { for _ in 0..<20 { stroke.apply(dab) } } / 20
        stroke.finishBatch()
        // What a quick drag asks for between two pictures.
        let frame = milliseconds {
            for _ in 0..<10 {
                for _ in 0..<4 { _ = mesh.hit(by: ray); stroke.apply(dab) }
                stroke.finishBatch()
            }
        } / 10
        let delta = stroke.finish()
        let object = SceneObject(name: "Ball", content: .mesh)
        let document = ArtDocument(scene: Scene(objects: [object]), meshes: [object.id: mesh])
        document.record(delta!, on: object.id)
        let undo = milliseconds { document.undo() }
        let buffer = UnsafeMutablePointer<PackedVertex>.allocate(capacity: mesh.pointCount)
        let pack = milliseconds { for c in mesh.chunks.indices { mesh.pack(chunk: c, into: buffer) } }
        buffer.deallocate()
        print(
            pad("\(mesh.triangleCount)", 9), show(build), show(subdivide), show(hit), pad(name, 7),
            pad("\(under)", 7), show(dabs), show(frame), show(undo), show(pack))
    }
    source = finer
}
