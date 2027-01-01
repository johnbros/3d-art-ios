import Testing

@testable import ArtCore

@Suite struct MeshTests {
    @Test(arguments: StartingShape.allCases)
    func startingShapesAreSound(shape: StartingShape) throws {
        let mesh = shape.makeMesh(detail: 12)
        try mesh.validate()
        let edges = mesh.edgeReport
        #expect(edges.borders == 0 && edges.crowded == 0 && edges.flipped == 0)
        #expect(mesh.volume > 0.3)
        #expect(mesh.corners.count == mesh.faceCount * 4)
        // V - E + F is 2 for a ball-like surface and 0 for a ring.
        let euler = mesh.positions.count - mesh.faceCount * 2 + mesh.faceCount
        #expect(euler == (shape == .ring ? 0 : 2))
        #expect(mesh.bounds.size.max() > 1.5 && mesh.bounds.size.max() < 2.5)
    }

    @Test(arguments: StartingShape.allCases)
    func startingShapesMatchTheirMirrorImage(shape: StartingShape) {
        let mesh = shape.makeMesh(detail: 8)
        for p in mesh.positions {
            let nearest = mesh.positions.map { ($0 - p.mirroredX).length }.min()!
            #expect(nearest < 1e-5)
        }
    }

    @Test func facesAreEvenEnoughToSculpt() {
        for shape in StartingShape.allCases {
            let mesh = shape.makeMesh(detail: 32)
            let lengths = EdgeTable(mesh).ends.map {
                (mesh.positions[Int($0.x)] - mesh.positions[Int($0.y)]).length
            }.sorted()
            // The widest edges set how fine a detail can be.
            #expect(lengths[lengths.count * 99 / 100] < lengths[lengths.count / 2] * 2.2, "\(shape)")
        }
    }

    @Test func subdividingCountsAndStaysClosed() throws {
        let mesh = StartingShape.ring.makeMesh(detail: 4)
        let fine = mesh.subdivided()
        try fine.validate()
        #expect(fine.faceCount == mesh.faceCount * 4)
        #expect(fine.edgeReport.borders == 0 && fine.edgeReport.flipped == 0)
        #expect(abs(fine.volume - mesh.volume) / mesh.volume < 0.1)
    }

    @Test func subdividingKeepsAFlatSheetFlatAndItsBorder() throws {
        let fine = plane(4).subdivided()
        try fine.validate()
        #expect(fine.positions.allSatisfy { $0.z == 0 })
        #expect(fine.edgeReport.borders == 4 * 4 * 2)
    }

    @Test func subdividingCarriesPaint() {
        var mesh = plane(2)
        let red = PointColor(255, 0, 0, 255), blue = PointColor(0, 0, 255, 255)
        mesh.colors = mesh.positions.map { $0.x < 0 ? red : blue }
        mesh.surfaces = mesh.positions.map { PointSurface(mask: $0.x < 0 ? 255 : 0) }
        let fine = mesh.subdivided()
        for (p, v) in zip(fine.positions, fine.colors.indices) {
            if p.x < -0.4 { #expect(fine.colors[v] == red && fine.surfaces[v].mask == 255) }
            if p.x > 0.1 { #expect(fine.colors[v] == blue && fine.surfaces[v].mask == 0) }
        }
        #expect(fine.colors.contains(PointColor(128, 0, 128, 255)))
    }

    @Test func facesWithMoreSidesSubdivide() throws {
        let pentagon = Mesh(
            positions: [Vec3(0, 1, 0), Vec3(-1, 0.3, 0), Vec3(-0.6, -0.8, 0), Vec3(0.6, -0.8, 0), Vec3(1, 0.3, 0)],
            faces: [[0, 1, 2, 3, 4]])
        #expect(pentagon.triangleCount == 3)
        let fine = pentagon.subdivided()
        try fine.validate()
        #expect(fine.faceCount == 5)
    }

    @Test func badMeshesAreRefused() {
        var mesh = plane(2)
        mesh.corners[3] = 99
        #expect(throws: Mesh.Problem.cornerOutOfRange) { try mesh.validate() }
        mesh = plane(2)
        mesh.positions[0].x = .nan
        #expect(throws: Mesh.Problem.notFinite) { try mesh.validate() }
        mesh = plane(2)
        mesh.faceOffsets[1] = 2
        #expect(throws: Mesh.Problem.faceSize) { try mesh.validate() }
        mesh = plane(2)
        mesh.colors.removeLast()
        #expect(throws: Mesh.Problem.attributeCount) { try mesh.validate() }
    }
}
