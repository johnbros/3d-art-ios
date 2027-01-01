import ArtCore
import Foundation

// The phone's half of the Blender round trip, for Blender/tests/round_trip.py.
//
//   ArtExchange make FILE           writes a sample piece, always the same one
//   ArtExchange merge FILE          opens FILE as the phone would, over the sample, and says
//                                   what came of it, as JSON
//
// For more than one trip, a folder holds the phone's side between them:
//
//   ArtExchange FOLDER make FILE    sends the piece as it is now, starting with the sample
//   ArtExchange FOLDER merge FILE   brings FILE in and says what came of it
//   ArtExchange FOLDER push ID      sculpts a shape a little
//   ArtExchange FOLDER move ID      moves one
//   ArtExchange FOLDER drop ID      deletes one

func sample() -> (ArtDocument, piece: UUID) {
    func id(_ n: Int) -> UUID { UUID(uuidString: "00000000-0000-4000-8000-00000000000\(n)")! }
    let head = SceneObject(id: id(1), name: "Head", content: .mesh)
    let horn = SceneObject(
        id: id(2), name: "Horn",
        transform: Transform(
            position: Vec3(0.55, 1.05, 0.1), rotation: Quat(angle: -0.5, axis: Vec3(0.2, 0.1, 1)),
            scale: Vec3(0.2, 0.45, 0.22)),
        content: .mesh)
    let hat = SceneObject(
        id: id(3), name: "Hat", transform: Transform(position: Vec3(0, 1.4, -0.2), scale: Vec3(0.5, 0.3, 0.5)),
        mirrors: false, content: .mesh)
    var mesh = StartingShape.ball.makeMesh(detail: 20)
    // Every kind of data, different on every point, so nothing can be mixed up unnoticed.
    for i in mesh.positions.indices {
        mesh.positions[i] += mesh.positions[i] * (0.05 * sin(Float(i)))
        mesh.colors[i] = PointColor(UInt8(i % 256), UInt8(i * 7 % 256), UInt8(i * 13 % 256), 255)
        mesh.surfaces[i] = PointSurface(
            roughness: UInt8(i * 3 % 256), metallic: UInt8(i * 5 % 256), mask: UInt8(i * 11 % 256),
            clearness: UInt8(i * 17 % 256))
    }
    let meshes = [
        head.id: mesh, horn.id: StartingShape.cone.makeMesh(detail: 10), hat.id: StartingShape.tube.makeMesh(detail: 10),
    ]
    let document = ArtDocument(scene: Scene(objects: [head, horn, hat]), meshes: meshes.mapValues { SculptMesh($0) })
    // Versions have random names. The sample's are always the same, so that a file made from
    // it earlier still fits.
    for object in [head, horn, hat] {
        document.ledger.begin(
            object.id, mesh: meshes[object.id]!,
            place: .init(transform: object.transform, mirrors: object.mirrors), version: "sample")
    }
    return (document, id(9))
}

func files(_ document: ArtDocument) -> [(object: SceneObject, mesh: SculptMesh.Snapshot)] {
    document.scene.objects.map { ($0, document.meshes[$0.id]!.snapshot()) }
}

func make(_ document: ArtDocument, _ piece: UUID) throws -> Data {
    try Exchange.file(piece: piece, title: "Sample", objects: files(document), ledger: &document.ledger)
}

func report(_ data: Data, into document: ArtDocument, _ piece: UUID) throws {
    let exchange = try Exchange(reading: data)
    let plan = document.planMerge(exchange)
    document.merge(plan)
    let objects = document.scene.objects.map { object -> [String: Any] in
        let b = document.meshes[object.id]!.bounds, p = object.transform.position
        return [
            "id": object.id.uuidString, "name": object.name, "mirrors": object.mirrors,
            "points": document.meshes[object.id]!.pointCount, "position": [p.x, p.y, p.z].map(Double.init),
            "top": Double(b.max.y), "fingerprint": Int(Exchange.fingerprint(document.meshes[object.id]!.makeMesh())),
        ]
    }
    let report: [String: Any] = [
        "samePiece": exchange.piece == piece, "changed": plan.changedCount, "added": plan.added.count,
        "removed": plan.removed.count, "conflicts": plan.conflicts.count, "objects": objects,
    ]
    print(String(decoding: try JSONSerialization.data(withJSONObject: report, options: .sortedKeys), as: UTF8.self))
}

func fail() -> Never {
    print("See the top of Sources/ArtExchange/main.swift for how to use this.")
    exit(2)
}

var arguments = Array(CommandLine.arguments.dropFirst())
var (document, piece) = sample()
switch arguments.count {
case 2:
    let url = URL(fileURLWithPath: arguments[1])
    let sent = try make(document, piece)
    if arguments[0] == "make" { try sent.write(to: url) } else {
        try report(try Data(contentsOf: url), into: document, piece)
    }
case 3:
    let store = ArtStore(folder: URL(fileURLWithPath: arguments[0], isDirectory: true))
    if let loaded = try await store.load() { document = loaded.makeDocument() }
    let what = arguments[2], id = UUID(uuidString: what)
    switch arguments[1] {
    case "make": try make(document, piece).write(to: URL(fileURLWithPath: what))
    case "merge": try report(try Data(contentsOf: URL(fileURLWithPath: what)), into: document, piece)
    case "push":
        var mesh = document.meshes[id!]!.makeMesh()
        mesh.positions[0].y += 0.3
        document.perform(.mesh(id!, SculptMesh(mesh)))
    case "move":
        var scene = document.scene
        scene[id!]!.transform.position.y += 1
        document.perform(.scene(scene))
    case "drop":
        var scene = document.scene
        scene[id!] = nil
        document.perform(.group([.mesh(id!, nil), .scene(scene)]))
    default: fail()
    }
    try await store.save(ArtStore.snapshot(of: document, camera: OrbitCamera()))
default: fail()
}
