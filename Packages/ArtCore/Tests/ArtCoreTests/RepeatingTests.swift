import Foundation
import Testing

@testable import ArtCore

@Suite struct RepeatingTests {
    private func session(pitch: Float = 0.5, yaw: Float = 0) -> SculptSession {
        let s = SculptSession(document: ArtDocument(scene: Scene(floor: 0)), camera: OrbitCamera(distance: 14, yaw: yaw, pitch: pitch))
        s.viewport = phone
        s.mode = .shapes
        return s
    }

    private func mesh(_ shape: StartingShape) -> SculptMesh { SculptMesh(shape.makeMesh(detail: 12)) }
    private func screen(_ s: SculptSession, _ p: Vec3) -> Vec2 { s.camera.project(p, phone)! }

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

    private func tap(_ s: SculptSession, _ p: Vec2) {
        s.touchBegan(.init(id: 1, point: p, time: 0))
        s.touchEnded(.init(id: 1, point: p, time: 0.05))
        s.tick(time: 100)
    }

    /// Middles of all of them, in order.
    private func middles(_ s: SculptSession) -> [Vec3] {
        s.document.scene.placings(of: s.activeID).map { $0.matrix.transformPoint(s.mesh!.bounds.center) }
    }

    private func row(_ shape: StartingShape = .block) -> SculptSession {
        let s = session()
        s.add(shape, mesh: mesh(shape))
        s.repeatInRow()
        s.frameAll(animated: false)
        return s
    }

    @Test func aRowStandsInLineAndUndoes() {
        let s = row()
        let all = middles(s)
        #expect(all.count == 3)
        #expect(abs(all[1].x - all[0].x - 1.5 * 1.7) < 0.02)
        #expect(all.allSatisfy { abs($0.y - all[0].y) < 1e-5 && abs($0.z - all[0].z) < 1e-5 })
        s.setRepeatCount(7)
        #expect(middles(s).count == 7)
        s.undo()
        #expect(middles(s).count == 3)
        s.undo()
        #expect(s.repeats == nil && middles(s).count == 1)
    }

    @Test func draggingTheLastOneSpreadsTheRow() throws {
        let s = row()
        s.setRepeatCount(5)
        s.frameAll(animated: false)
        let first = middles(s)[0], goal = Vec3(first.x - 2, first.y, first.z + 4)
        drag(s, from: try #require(s.spreadKnob), to: screen(s, goal))
        let all = middles(s)
        #expect((all[4] - goal).length < 0.05, "\(all)")
        #expect((all[2] - (all[0] + all[4]) / 2).length < 1e-3)
        #expect((all[0] - first).length < 1e-5)
        #expect(s.document.stepCount == 4)
        #expect(s.practiced.contains(.spread))
    }

    @Test func aRowSnapsSideBySide() throws {
        let s = row()
        let first = middles(s)[0]
        drag(s, from: try #require(s.spreadKnob), to: screen(s, first + Vec3(2 * 1.7 * 1.03, 0, 0)))
        #expect(abs(middles(s)[1].x - first.x - 1.7) < 1e-3)
    }

    @Test func aRowCanClimbWhenSeenFromTheFront() throws {
        let s = row(.slab)
        s.camera.pitch = 0
        s.frameAll(animated: false)
        let all = middles(s)
        drag(s, from: try #require(s.spreadKnob), to: screen(s, all[2] + Vec3(0, 1, 0)))
        #expect(abs(middles(s)[2].y - all[2].y - 1) < 0.05)
        #expect(abs(middles(s)[1].y - all[1].y - 0.5) < 0.05)
    }

    @Test func aRingStandsAroundWhereItWasAndGrows() throws {
        let s = session()
        s.add(.egg, mesh: mesh(.egg))
        let was = middles(s)[0]
        s.repeatInRing()
        s.frameAll(animated: false)
        let all = middles(s)
        #expect(all.count == 6)
        let far = all.map { ($0 - was).length }
        #expect(far.allSatisfy { abs($0 - far[0]) < 1e-3 } && far[0] > 1)
        // Pulled by the one across, straight out and to the side: only out counts.
        let knob = try #require(s.spreadKnob), end = all[3]
        drag(s, from: knob, to: screen(s, end + (end - was).normalized()))
        let now = middles(s)
        #expect(now.allSatisfy { abs(($0 - was).length - far[0] - 1) < 0.05 }, "\(now)")
    }

    @Test func aRingOnATowerGoesAroundItsTop() {
        let s = session()
        s.add(.tube, mesh: mesh(.tube))
        let tower = s.activeID
        s.add(.block, mesh: mesh(.block))
        var scene = s.document.scene
        let top = s.bounds { $0 == tower }
        scene[s.activeID]!.transform = Transform(position: top.center + Vec3(0, top.size.y / 2 + 0.17, 0), scale: Vec3(repeating: 0.2))
        s.document.perform(.scene(scene))
        s.repeatInRing()
        for p in middles(s) {
            let out = Vec2(p.x - top.center.x, p.z - top.center.z).length
            #expect(out > 0.4 && out < 0.8)
        }
    }

    @Test func whicheverIsTouchedTheyAllMoveTogether() {
        let s = row()
        s.frameAll(animated: false)
        let all = middles(s)
        // The second one, along the ground.
        drag(s, from: screen(s, all[1]), to: screen(s, all[1]) + screen(s, Vec3(0, 0, 1)) - screen(s, .zero))
        #expect(s.activeCopy == 1)
        let now = middles(s)
        for (a, b) in zip(all, now) { #expect(abs((b - a).z - (now[0] - all[0]).z) < 1e-4) }
        #expect(now[1].z > all[1].z + 0.5)
        #expect(now.allSatisfy { abs($0.y - all[0].y) < 1e-3 })
    }

    @Test func turningOneOfARingTurnsEachOnTheSpot() {
        let s = session()
        s.add(.block, mesh: mesh(.block))
        s.repeatInRing()
        s.frameAll(animated: false)
        let all = middles(s)
        tap(s, screen(s, all[2]))
        #expect(s.activeCopy == 2)
        s.tool = .turn
        let ring = s.handles.first { $0.axis == 1 }!
        let i = ring.line.indices.first { ring.isNear[$0] && !(ring.line[$0].x.isNaN) }!
        drag(s, from: ring.line[i], to: ring.line[(i + 6) % 64])
        #expect(s.activeObject!.transform.rotation != .identity)
        for (a, b) in zip(all, middles(s)) { #expect((a - b).length < 1e-3) }
    }

    @Test func sizingOneSizesAllWhereTheyStand() throws {
        let s = row()
        s.frameAll(animated: false)
        let all = middles(s)
        tap(s, screen(s, all[2]))
        s.tool = .size
        let up = try #require(s.handles.first { $0.axis == 1 }?.knob)
        drag(s, from: up, to: up + Vec2(0, -60))
        let t = s.activeObject!.transform
        #expect(t.scale.y > 1.2)
        for (i, place) in s.document.scene.placings(of: s.activeID).enumerated() {
            let b = s.mesh!.bounds.transformed(by: place.matrix)
            #expect(abs(b.min.y) < 1e-3)
            #expect(abs(b.center.x - all[i].x) < 1e-3)
        }
    }

    @Test func unevenOnesStillStandOnTheGround() {
        let s = row()
        s.setRepeatCount(12)
        s.setUneven(true)
        let places = s.document.scene.placings(of: s.activeID)
        let heights = places.map { s.mesh!.bounds.transformed(by: $0.matrix).size.y }
        #expect(Set(heights.map { ($0 * 100).rounded() }).count > 5)
        for p in places { #expect(abs(s.mesh!.bounds.transformed(by: p.matrix).min.y) < 1e-3) }
        let before = places.map(\.matrix)
        s.throwDice()
        #expect(s.document.scene.placings(of: s.activeID).map(\.matrix) != before)
        #expect(s.document.scene.placings(of: s.activeID)[0].matrix == before[0])
    }

    @Test func aStrokeOnOneLandsOnIt() {
        let s = row(.ball)
        s.frameAll(animated: false)
        let all = middles(s)
        s.mode = .sculpt
        drag(s, from: screen(s, all[2]), to: screen(s, all[2] + Vec3(0.2, 0, 0)))
        #expect(s.activeCopy == 2)
        #expect(s.document.stepCount == 3)
        // Dented where the finger was, and not two steps to the right of it.
        #expect(s.mesh!.bounds.max.x < 1.05)
    }

    @Test func mirroredRowsStandOnBothSides() {
        let s = session()
        s.add(.tube, mesh: mesh(.tube))
        var scene = s.document.scene
        scene[s.activeID]!.transform.position.x = 3
        scene[s.activeID]!.mirrors = true
        s.document.perform(.scene(scene))
        s.repeatInRow()
        let places = s.document.scene.placings(of: s.activeID)
        #expect(places.count == 6)
        #expect(places.filter(\.isTwin).count == 3)
        #expect(Set(places.map { ($0.matrix.c3.x * 100).rounded() }).count == 6)
    }

    @Test func splittingUpLooksTheSame() {
        let s = row()
        s.setUneven(true)
        let before = s.document.scene.placings(of: s.activeID).map(\.matrix)
        s.splitUp()
        #expect(s.document.scene.objects.count == 3)
        #expect(s.document.scene.objects.map { s.document.scene.worldMatrix(of: $0.id) } == before)
        s.undo()
        #expect(s.document.scene.objects.count == 1)
    }

    @Test func everyOneIsSentAndSaved() async throws {
        let s = row()
        #expect(USDWriter.parts(of: s.document).count == 3)
        let folder = temporaryFolder()
        try await ArtStore(folder: folder).save(ArtStore.snapshot(of: s.document, camera: s.camera))
        let loaded = try #require(try await ArtStore(folder: folder).load())
        #expect(loaded.scene == s.document.scene)
    }

    // MARK: Keeping together

    /// Three shapes on top of each other.
    private func stack() -> SculptSession {
        let s = session()
        for (i, shape) in [StartingShape.slab, .tube, .ball].enumerated() {
            s.add(shape, mesh: mesh(shape))
            var scene = s.document.scene
            let heights: [Float] = [0.1, 1.2, 3.2]
            scene[s.activeID]!.transform.position = Vec3(1, heights[i], 0.5)
            s.document.perform(.scene(scene))
            s.color = PointColor(UInt8(50 + i * 60), 10, 10, 255)
        }
        return s
    }

    @Test func keptTogetherNothingMelts() throws {
        let s = stack()
        let parts = s.document.scene.objects, box = s.sceneBounds
        let points = parts.reduce(0) { $0 + s.document.meshes[$1.id]!.pointCount }
        s.beginJoining(isTogether: true)
        #expect(s.joining?.count == 2)
        let plan = try #require(s.planTogether())
        #expect(s.finishTogether(plan, with: plan.build()))
        #expect(s.document.scene.objects.count == 1)
        #expect(s.mesh!.pointCount == points)
        #expect(s.activeObject!.parts!.map(\.name) == ["Ball", "Slab", "Tube"])
        #expect((s.sceneBounds.min - box.min).length < 1e-4 && (s.sceneBounds.max - box.max).length < 1e-4)
        #expect((s.activeObject!.transform.position - Vec3(1, 0, 0.5)).length < 1e-4)
    }

    @Test func takenApartEverythingIsWhereItWas() throws {
        let s = stack()
        let boxes = Dictionary(uniqueKeysWithValues: s.document.scene.objects.map { o in (o.name, s.bounds { $0 == o.id }) })
        s.beginJoining(isTogether: true)
        let plan = try #require(s.planTogether())
        _ = s.finishTogether(plan, with: plan.build())
        // Moved meanwhile, and one part sculpted, which adds points.
        s.mode = .sculpt
        drag(s, from: screen(s, Vec3(1, 3.2, 1.4)), to: screen(s, Vec3(1.3, 3.3, 1.3)))
        s.mode = .shapes
        #expect(s.canTakeApart)
        s.takeApart()
        #expect(s.document.scene.objects.count == 3)
        for o in s.document.scene.objects where o.name != "Ball" {
            let b = s.bounds { $0 == o.id }, was = try #require(boxes[o.name])
            #expect((b.min - was.min).length < 1e-3 && (b.max - was.max).length < 1e-3, "\(o.name)")
        }
        for o in s.document.scene.objects {
            #expect(s.document.meshes[o.id]!.makeMesh().edgeReport == (0, 0, 0))
        }
    }

    @Test func aPartCanBeColoredAlone() throws {
        let s = stack()
        s.beginJoining(isTogether: true)
        let plan = try #require(s.planTogether())
        _ = s.finishTogether(plan, with: plan.build())
        s.mode = .paint
        s.paintTool = .fill
        s.paint = Paint(color: PointColor(0, 200, 0, 255), finish: .glow)
        tap(s, screen(s, Vec3(1, 3.2, 0.5)))
        let green = s.mesh!.colors.filter { $0.y == 200 }.count
        #expect(green == StartingShape.ball.makeMesh(detail: 12).positions.count)
        // And now that part lights up what is around it.
        let shines = s.shines
        #expect(shines.count == 1)
        #expect((shines[0].place - Vec3(1, 3.2, 0.5)).length < 0.05)
        #expect(shines[0].color.y > shines[0].color.x)
    }

    @Test func partsOfARingGoOnStandingAroundIt() throws {
        let s = stack()
        s.beginJoining(isTogether: true)
        let plan = try #require(s.planTogether())
        _ = s.finishTogether(plan, with: plan.build())
        s.repeatInRing()
        let box = s.sceneBounds
        s.takeApart()
        #expect(s.document.scene.objects.count == 3)
        #expect((s.sceneBounds.min - box.min).length < 1e-3 && (s.sceneBounds.max - box.max).length < 1e-3)
    }

    @Test func glowIsSavedAndOldFilesStayTheSame() throws {
        var mesh = StartingShape.ball.makeMesh(detail: 4)
        let plain = MeshFile.encode(mesh)
        #expect(!plain.contains("surface2".data(using: .utf8)!))
        #expect(try MeshFile.decode(plain) == mesh)
        mesh.surfaces[3].glow = 200
        (mesh.surfaces[5].pattern, mesh.surfaces[5].grain) = (Pattern.bricks.rawValue, 77)
        #expect(try MeshFile.decode(MeshFile.encode(mesh)) == mesh)
    }
}

extension Data {
    fileprivate func contains(_ other: Data) -> Bool { range(of: other) != nil }
}

@Suite struct PatternTests {
    @Test func everySurfaceStaysWithinReason() {
        for p in Pattern.allCases {
            var seen = Set<Int>()
            for i in 0..<400 {
                let q = Vec3(Float(i % 7) * 0.71, Float(i % 11) * 0.37, Float(i) * 0.113)
                for n in [Vec3(1, 0, 0), Vec3(0, 1, 0), Vec3(0.6, 0, 0.8)] {
                    let look = p.look(at: q, facing: n, up: n.y)
                    #expect(look.tint.min() >= 0 && look.tint.max() < 2 && look.share >= 0 && look.share <= 1, "\(p) \(look)")
                    #expect(abs(p.lean(at: q, facing: n, up: n.y).length - 1) < 1e-3)
                    seen.insert(Int(look.tint.x * 100))
                }
            }
            #expect(p == .plain ? seen.count == 1 : seen.count > 5, "\(p)")
        }
    }

    @Test func bricksGrowWithTheirWallAndWoodFollowsItsBoard() {
        var mesh = StartingShape.block.makeMesh(detail: 3)
        let wood = Pattern.wood.along(Vec3(4, 1, 1))
        for i in mesh.surfaces.indices { (mesh.surfaces[i].pattern, mesh.surfaces[i].grain) = (wood, Pattern.grain(0.25)) }
        let up = Transform(rotation: Quat(angle: .pi / 2, axis: Vec3(0, 0, 1)), scale: Vec3(repeating: 2))
        let turned = mesh.transformed(by: up.matrix)
        #expect(Pattern(turned.surfaces[0]) == .wood)
        #expect(turned.surfaces[0].pattern >> 6 == 1)
        #expect(abs(Pattern.size(turned.surfaces[0].grain) - 0.5) < 0.03)
    }

    @Test func choosingASurfaceBringsItsColorUnlessOneWasChosen() {
        var paint = Paint(color: Mesh.clayColor)
        paint.take(.bricks)
        #expect(paint.color == Pattern.bricks.usualColor)
        paint.take(.marble)
        #expect(paint.color == Pattern.marble.usualColor && paint.finish == .shiny)
        paint.color = PointColor(1, 2, 3, 255)
        paint.finish = .glass
        paint.take(.wood)
        #expect(paint.color == PointColor(1, 2, 3, 255) && paint.finish == .glass)
    }
}

@Suite struct BounceTests {
    @Test func lightBouncesOffWhatItLandsOn() {
        let b = Bench()
        b.add(.slab, nil, Vec3(4, 0.2, 4), at: .zero, Hue.red)
        b.light(.midday)
        let s = SculptSession(document: b.document, camera: OrbitCamera(distance: 10))
        let all = s.bounces(32)
        #expect(all.count > 10)
        let onRed = all.filter { $0.place.y > 0.15 }
        #expect(onRed.count > 3)
        #expect(onRed.contains { $0.way.y > 0.9 })
        #expect(onRed.reduce(0) { $0 + $1.color.x } > 3 * onRed.reduce(0) { $0 + $1.color.z })
        // The whole of it is no more than what came in.
        let area = Float.pi * s.sceneBounds.radius * s.sceneBounds.radius
        #expect(all.reduce(0) { $0 + $1.color.x } < 2 * area)
    }

    @Test func aFlameInTheDarkIsWhereAllOfItComesFrom() {
        let b = Bench()
        b.add(.slab, nil, Vec3(4, 0.2, 4), at: .zero, Hue.white)
        b.add(.ball, nil, Vec3(repeating: 0.2), at: Vec3(0, 1, 0), Hue.orange, .glow)
        b.light(.dark)
        let s = SculptSession(document: b.document, camera: OrbitCamera(distance: 10))
        #expect(s.shines.count == 1)
        let all = s.bounces(32)
        #expect(all.reduce(0) { $0 + $1.color.x } > 5 * all.reduce(0) { $0 + $1.color.z })
    }

    @Test func oldLooksHaveNoHaze() throws {
        let old = Data(#"{"sky":"night","sunYaw":1,"sunPitch":0.5,"brightness":1}"#.utf8)
        #expect(try JSONDecoder().decode(Look.self, from: old).haze == 0)
    }
}
