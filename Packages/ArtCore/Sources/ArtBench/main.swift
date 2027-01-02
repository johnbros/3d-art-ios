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

// Joining a finely made ball with a box of only six large faces. Each large face is near a great
// many of the new points, and that once made this take a minute.
let corners = (0..<8).map { Vec3($0 & 1 == 0 ? -2 : 2, $0 & 2 == 0 ? -2 : 2, $0 & 4 == 0 ? -2 : 2) }
let box = Mesh(positions: corners, faces: [[0, 4, 6, 2], [1, 3, 7, 5], [0, 1, 5, 4], [2, 6, 7, 3], [0, 2, 3, 1], [4, 5, 7, 6]])
let parts = [
    Fuse.Source(mesh: box, matrix: Transform(rotation: Quat(angle: 0.7, axis: Vec3(1, 0.4, 0.2).normalized())).matrix),
    Fuse.Source(mesh: StartingShape.ball.makeMesh(detail: 120), matrix: Transform(position: Vec3(0, 3, 0)).matrix),
]
guard let cell = Fuse.cellSize(for: parts, triangleLimit: 200_000) else { fatalError("nothing to join") }
var even: Mesh?
let joining = milliseconds { even = Fuse.fuse(parts, cell: cell) }
guard let even else { fatalError("joining made nothing") }
var joined: SculptMesh!
let restoring = milliseconds { joined = Fuse.restoringDetail(even, of: parts, cell: cell, triangleLimit: 400_000) }
print("join a box and a fine ball: \(even.triangleCount) triangles in\(show(joining)), fine marks back to \(joined.triangleCount) in\(show(restoring))")
guard restoring < 5000 else {
    print("error: bringing fine marks back took longer than five seconds")
    exit(1)
}

// Bones in something as fine as a sculpt gets.
let fine = SculptMesh(StartingShape.ball.makeMesh(detail: 64).subdivided().subdivided().subdivided())
var skeleton = Skeleton()
for i in 0..<8 {
    let a = Float(i) * .pi / 4
    skeleton.bones.append(.init(head: .zero, tail: Vec3(cos(a), sin(a), 0) * 0.9))
}
let snapshot = fine.snapshot()
let boning = milliseconds { _ = BoneSkin(snapshot, skeleton) }
print("8 bones in \(fine.triangleCount) triangles:\(show(boning))")
