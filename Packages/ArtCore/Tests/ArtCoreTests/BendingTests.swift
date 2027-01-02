import Foundation
import Testing

@testable import ArtCore

@Suite struct BendingTests {
    private func mesh(_ shape: StartingShape, _ detail: Int = 24) -> SculptMesh { SculptMesh(shape.makeMesh(detail: detail)) }

    private func room(detail: Int = 24) -> SculptSession {
        let s = SculptSession(document: ArtDocument(scene: Scene(floor: 0)), camera: .overAPlace)
        s.viewport = phone
        s.mode = .shapes
        s.addRoom(floor: mesh(.slab), back: mesh(.wall, detail), side: mesh(.wall))
        settle(s)
        return s
    }

    private func settle(_ s: SculptSession) { for i in 0..<60 { s.tick(time: 1000 + Double(i) * 0.016) } }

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

    private func box(_ s: SculptSession, _ id: ObjectID? = nil) -> Bounds { s.bounds { $0 == id ?? s.activeID } }
    private func id(_ s: SculptSession, _ name: String) -> ObjectID { s.document.scene.objects.first { $0.name == name }!.id }

    @Test func everyCurveHasAWayBack() {
        for (half, thick, isBoard) in [(3.5, 0.2, true), (1, 0.5, true), (1, 1.6, false), (2, 0.4, false)] {
            for height in [0.001, 0.02, 0.3, 0.8, half - thick, half, 1.7 * half] {
                let c = Curve(half: half, thick: thick, height: height, isBoard: isBoard)
                for x in stride(from: -half, through: half, by: half / 7) {
                    for y in stride(from: -0.1 * thick, through: 1.1 * thick, by: thick / 5) {
                        let p = SIMD2(x, y), q = c.flatten(c.bow(p)) - p
                        #expect((q * q).sum() < 1e-10, "\(half) \(thick) \(height) at \(p): \(c.bow(p)) and back \(c.flatten(c.bow(p)))")
                    }
                }
            }
        }
    }

    @Test func aBoardsEndsStayLevelAndFlush() {
        for height in [0.05, 0.5, 1.5, 3, 3.3, 5] {
            let c = Curve(half: 3.5, thick: 0.2, height: height, isBoard: true)
            for y in stride(from: 0.0, through: 0.2, by: 0.02) {
                let end = c.bow(SIMD2(3.5, y))
                // Somewhere on the corner between the wall's top and its outside.
                #expect(abs(end.y) < 1e-6 || abs(end.x - 3.5) < 1e-6, "\(height) \(end)")
                #expect(end.x < 3.5 + 1e-9 && end.y > -1e-9)
            }
            #expect(abs(c.bow(SIMD2(0, 0)).y - height) < 1e-6)
            #expect(abs(c.bow(SIMD2(0, 0.2)).y - height - 0.2) < 1e-6)
        }
    }

    @Test func aCeilingFitsOnTheWallsAndArches() throws {
        let s = room(), side = box(s, id(s, "Side wall"))
        #expect(s.addCeiling(mesh(.slab, 48)))
        settle(s)
        let flat = box(s), all = box(s, id(s, "Floor"))
        #expect(s.activeObject?.name == "Ceiling" && s.tool == .bend)
        #expect(abs(flat.min.y - side.max.y) < 1e-4)
        #expect(abs(flat.min.x - all.min.x) < 1e-3 && abs(flat.max.x - all.max.x) < 1e-3)
        s.look(yaw: 0, pitch: 0)
        settle(s)
        #expect(s.archDirection == .sideways)
        let handle = try #require(s.handles.first), points = s.mesh!.positions
        #expect(s.handles.count == 1 && handle.direction.y > 0.99)
        drag(s, from: handle.knob!, to: handle.knob! - Vec2(0, 60))
        let bowed = box(s)
        #expect(bowed.max.y > flat.max.y + 1 && abs(bowed.min.y - flat.min.y) < 1e-3, "\(flat) \(bowed)")
        #expect(abs(bowed.min.x - flat.min.x) < 1e-3 && abs(bowed.max.x - flat.max.x) < 1e-3 && abs(bowed.size.z - flat.size.z) < 1e-3)
        // Every face still looks out.
        expectSound(s.mesh!)
        // Pulled back down it is flat again, exactly as it was.
        let steps = s.document.stepCount
        s.bend(to: .flat)
        #expect(s.document.stepCount == steps + 1 && s.activeObject?.arch?.height == 0)
        #expect(zip(s.mesh!.positions, points).allSatisfy { ($0 - $1).length < 1e-4 })
        s.undo()
        #expect(box(s) == bowed && s.activeObject?.arch?.height ?? 0 > 0)
        s.undo()
        #expect(s.activeObject?.arch?.height == 0 && s.mesh!.positions == points)
    }

    private func expectSound(_ mesh: SculptMesh) {
        #expect(mesh.positions.allSatisfy(\.isFinite) && mesh.normals.allSatisfy { abs($0.length - 1) < 1e-3 })
        var volume: Float = 0
        for t in 0..<mesh.triangleCount {
            let p = (0..<3).map { mesh.positions[Int(mesh.triangleIndices[t * 3 + $0])] }
            volume += p[0].dot(p[1].cross(p[2])) / 6
        }
        #expect(volume > 0)
    }

    @Test func aHalfCircleIsOne() {
        let s = room()
        _ = s.addCeiling(mesh(.slab, 48))
        settle(s)
        s.bend(to: .round)
        #expect(s.readyArch == .round)
        let b = box(s)
        #expect(abs(b.size.y - b.size.x / 2) < 0.01, "\(b)")
        // The thickness is the same all the way round, and its feet are as wide as a wall.
        let m = s.activeMatrix, points = s.mesh!.positions.map(m.transformPoint), middle = Vec3(b.center.x, b.min.y, 0)
        let far = points.map { Vec2($0.x - middle.x, $0.y - middle.y).length }
        #expect(far.min()! > b.size.x / 2 - 0.21 && far.max()! < b.size.x / 2 + 0.01, "\(far.min()!) \(far.max()!) \(b)")
        s.turnArch()
        #expect(s.readyArch == .round && s.archDirection == .frontToBack)
        let turned = box(s)
        #expect(abs(turned.size.y - turned.size.z / 2) < 0.01 && abs(turned.min.y - b.min.y) < 1e-3)
    }

    @Test func whatWasSculptedOnAnArchGoesAlong() {
        let s = room()
        _ = s.addCeiling(mesh(.slab, 48))
        settle(s)
        s.bend(to: .low)
        // A bump under the middle.
        s.evenOutScale()
        let mesh = s.mesh!, low = mesh.positions.indices.min { abs(mesh.positions[$0].x) + abs(mesh.positions[$0].z) + mesh.positions[$0].y < abs(mesh.positions[$1].x) + abs(mesh.positions[$1].z) + mesh.positions[$1].y }!
        mesh.positions[low].y -= 0.4
        mesh.refreshBounds(movedIn: mesh.chunks.indices)
        let before = s.activeObject!.arch!
        #expect(before.stretched(to: s.activeObject!.transform.scale).height == before.height)
        s.bend(to: .flat)
        let bump = s.activeMatrix.transformPoint(s.mesh!.positions[low])
        #expect(abs(box(s).max.y - 3.21) < 2e-3, "\(box(s))")
        #expect(abs(bump.y - (3.01 - 0.4)) < 0.02, "\(bump)")
    }

    @Test func endWallsReachUpToTheArchAndFollowIt() {
        let s = room(detail: 60), back = id(s, "Back wall"), was = box(s, back), level = s.document.meshes[back]!.positions
        _ = s.addCeiling(mesh(.slab, 48))
        settle(s)
        s.look(yaw: 0, pitch: 0)
        settle(s)
        #expect(s.gaps.isEmpty)
        s.bend(to: .round)
        #expect(s.gaps == [back])
        s.fillGaps()
        #expect(s.gaps.isEmpty)
        func expectFilled() {
            // From the middle of the back wall's top, the arch is right there, all the way along.
            let wall = s.document.meshes[back]!, m = s.document.scene.worldMatrix(of: back), ceiling = box(s)
            #expect(abs(box(s, back).min.y - was.min.y) < 1e-4)
            for x in stride(from: Float(-3.1), through: 3.1, by: 0.2) {
                let y = wall.positions.map(m.transformPoint).filter { abs($0.x - x) < 0.15 }.map(\.y).max()!
                let up = s.sceneHit(Ray(origin: Vec3(x, was.min.y + 0.5, -2.5), direction: Vec3(0, 1, 0)))!
                #expect(up.object == s.activeID && y > up.position.y - 0.02 && y < ceiling.max.y, "\(x) \(y) \(up.position.y)")
            }
            expectSound(wall)
        }
        expectFilled()
        s.bend(to: .low)
        expectFilled()
        // Across and back, pulled below flat and up again, it is the very wall it was.
        s.turnArch()
        #expect(near(box(s, back), was))
        s.turnArch()
        for _ in 0..<4 { s.bend(to: .flat); s.bend(to: .round) }
        expectFilled()
        s.bend(to: .flat)
        #expect(near(box(s, back), was) && zip(s.document.meshes[back]!.positions, level).allSatisfy { ($0 - $1).length < 2e-4 })
        let knob = s.handles.first!.knob!
        drag(s, from: knob, to: knob + Vec2(0, 30))
        #expect(s.activeObject!.arch!.height < 0 && near(box(s, back), was), "\(box(s, back))")
        while s.document.scene[back]!.meets != nil { s.undo() }
        #expect(s.gaps == [back] && box(s, back) == was)
    }

    private func near(_ a: Bounds, _ b: Bounds) -> Bool { (a.min - b.min).length < 1e-3 && (a.max - b.max).length < 1e-3 }

    private func filled(_ s: SculptSession) -> ObjectID {
        _ = s.addCeiling(mesh(.slab, 48))
        settle(s)
        s.look(yaw: 0, pitch: 0)
        settle(s)
        s.bend(to: .round)
        s.fillGaps()
        return id(s, "Back wall")
    }

    private func top(_ s: SculptSession, _ wall: ObjectID, at x: Float) -> Float {
        let m = s.document.scene.worldMatrix(of: wall)
        return s.document.meshes[wall]!.positions.map(m.transformPoint).filter { abs($0.x - x) < 0.15 }.map(\.y).max()!
    }

    @Test func aFilledWallKeepsUpWithACeilingThatIsMovedOrSized() {
        let s = room(detail: 60), back = filled(s), steps = s.document.stepCount
        // Taller.
        s.tool = .size
        let up = s.handles.first { $0.direction.y > 0.9 }!.knob!
        drag(s, from: up, to: up - Vec2(0, 40))
        #expect(s.document.stepCount == steps + 1)
        let b = box(s)
        #expect(b.max.y > 6.8 && top(s, back, at: 0) > b.max.y - 0.35 && top(s, back, at: 0) < b.max.y, "\(b) \(top(s, back, at: 0))")
        s.undo()
        #expect(abs(top(s, back, at: 0) - 6.41) < 0.05)
        // Off to one side, and back.
        var scene = s.document.scene
        scene[s.activeID]!.transform.position.x += 12
        s.document.perform(.scene(scene))
        s.tool = .bend
        s.bend(to: .flat)
        #expect(abs(top(s, back, at: 0) - 6.41) < 0.05, "what is elsewhere is left alone")
        scene = s.document.scene
        scene[s.activeID]!.transform.position.x -= 12
        s.document.perform(.scene(scene))
        s.bend(to: .low)
        #expect(abs(top(s, back, at: 0) - box(s).max.y + 0.1) < 0.05, "\(top(s, back, at: 0)) \(box(s))")
    }

    @Test func anotherCeilingStartsFromLevelWalls() {
        let s = room(), side = box(s, id(s, "Side wall")), back = filled(s), first = s.activeID
        // There is one already, so that one is picked.
        let count = s.document.scene.objects.count
        #expect(s.addCeiling(mesh(.slab, 48)) && s.activeID == first && s.document.scene.objects.count == count)
        s.deleteActive()
        #expect(abs(box(s, back).max.y - side.max.y) < 1e-3 && s.document.scene[back]!.meets == nil)
        s.undo()
        #expect(box(s, back).max.y > 6 && s.document.scene[back]!.meets == first)
        s.redo()
        #expect(s.addCeiling(mesh(.slab, 48)))
        let b = box(s)
        #expect(abs(b.min.y - side.max.y) < 1e-3 && b.size.z > 5 && b.size.x > 6.9, "\(b)")
    }

    @Test func aCeilingFitsOneWallAndTurnedOnes() {
        let s = room(), side = id(s, "Side wall"), back = id(s, "Back wall")
        var scene = s.document.scene
        let all = scene.objects.map(\.id), turn = Quat(angle: 0.5, axis: Vec3(0, 1, 0))
        for id in all where !scene.isPair(id) {
            scene[id]!.transform.position = turn.rotate(scene[id]!.transform.position)
            scene[id]!.transform.rotation = (turn * scene[id]!.transform.rotation).normalized
        }
        s.document.perform(.scene(scene))
        #expect(s.addCeiling(mesh(.slab, 48)))
        #expect(abs(abs(s.activeObject!.transform.rotation.rotate(Vec3(1, 0, 0)).x) - cos(0.5)) < 0.01)
        #expect(s.activeObject!.transform.scale.x > 2.9 && s.activeObject!.transform.scale.z > 2.9, "\(s.activeObject!.transform.scale)")
        s.undo(); s.undo()
        scene = s.document.scene
        scene[side] = nil
        s.document.perform(.scene(scene))
        #expect(s.addCeiling(mesh(.slab, 48)))
        #expect(box(s).size.z > 4 && abs(box(s).min.z - box(s, back).min.z) < 1e-3, "\(box(s))")
    }

    @Test func aQuickPullBelowFlatTakesTheWallDownToo() {
        let s = room(), back = id(s, "Back wall"), was = box(s, back)
        _ = filled(s)
        s.bend(to: .low)
        settle(s)
        let knob = s.handles.first!.knob!
        s.touchBegan(.init(id: 1, point: knob, time: 0))
        s.touchMoved(.init(id: 1, point: knob + Vec2(0, 20), time: 0.01))
        s.touchMoved(.init(id: 1, point: knob + Vec2(0, 140), time: 0.02))
        s.touchEnded(.init(id: 1, point: knob + Vec2(0, 140), time: 0.03))
        s.tick(time: 100)
        #expect(s.activeObject!.arch!.height < -0.3 && near(box(s, back), was), "\(box(s, back))")
    }

    @Test func aFilledWallFollowsThoughItsTopWasPulled() {
        let s = room(detail: 60), back = filled(s), wall = s.document.meshes[back]!
        let high = wall.positions.indices.max { wall.positions[$0].y < wall.positions[$1].y }!
        wall.positions[high].y += 0.1
        wall.refreshBounds(movedIn: wall.chunks.indices)
        s.bend(to: .low)
        #expect(top(s, back, at: 2) < box(s).max.y, "\(top(s, back, at: 2)) \(box(s))")
    }

    @Test func aRoomTurnedByAnyAngleGetsOneCeilingThatFits() {
        for angle in [Float(0.03), 0.1, 0.4, 1.2] {
            let s = room()
            var scene = s.document.scene
            let turn = Quat(angle: angle, axis: Vec3(0, 1, 0))
            for id in scene.objects.map(\.id) {
                scene[id]!.transform.position = turn.rotate(scene[id]!.transform.position)
                scene[id]!.transform.rotation = (turn * scene[id]!.transform.rotation).normalized
            }
            s.document.perform(.scene(scene))
            #expect(s.addCeiling(mesh(.slab, 48)))
            let size = s.mesh!.bounds.size * s.activeObject!.transform.scale, count = s.document.scene.objects.count, first = s.activeID
            #expect(abs(size.x - 7) < 0.02 && abs(size.z - 7) < 0.02, "\(angle) \(size)")
            s.bend(to: .low)
            let back = id(s, "Back wall"), side = id(s, "Side wall"), walls = [back, side].map { s.document.meshes[$0]!.positions }
            s.fillGaps()
            #expect(s.addCeiling(mesh(.slab, 48)) && s.activeID == first && s.document.scene.objects.count == count)
            s.bend(to: .flat)
            for (id, points) in zip([back, side], walls) {
                #expect(zip(s.document.meshes[id]!.positions, points).allSatisfy { ($0 - $1).length < 1e-3 })
            }
        }
    }

    @Test func aStraightLineBends() {
        let s = SculptSession(document: ArtDocument(scene: Scene(floor: 0)), camera: OrbitCamera(distance: 9, yaw: 0, pitch: 0.2))
        s.viewport = phone
        s.mode = .shapes
        // A rod with points at its ends only.
        s.add(.tube, mesh: mesh(.tube))
        let rod = s.mesh!
        for i in 0..<rod.pointCount { rod.positions[i].y = rod.positions[i].y > 0 ? 1 : -1 }
        rod.refreshBounds(movedIn: rod.chunks.indices)
        var scene = s.document.scene
        scene[s.activeID]!.transform.scale = Vec3(0.2, 1, 0.2)
        s.document.perform(.scene(scene))
        s.tool = .bend
        let was = rod.pointCount
        s.bend(to: .round)
        #expect(s.mesh!.pointCount > was && box(s).size.x > 0.9, "\(box(s))")
        s.undo()
        #expect(s.mesh! === rod && rod.pointCount == was)
    }

    @Test func aReadyArchNeverFoldsAndHasAWayBack() {
        for (shape, size) in [(StartingShape.block, Vec3(0.55, 1.5, 1)), (.ball, Vec3(0.55, 1.5, 1)), (.cone, Vec3(1, 1.4, 1))] {
            let s = SculptSession(document: ArtDocument(shape: shape, detail: 24))
            s.viewport = phone
            s.mode = .shapes
            var scene = s.document.scene
            scene[s.activeID]!.transform.scale = size
            s.document.perform(.scene(scene))
            s.tool = .bend
            let points = s.mesh!.positions
            for ready in [ReadyArch.low, .round] {
                s.bend(to: ready)
                expectSound(s.mesh!)
                s.bend(to: .flat)
                #expect(zip(s.mesh!.positions, points).allSatisfy { ($0 - $1).length < 2e-3 }, "\(shape) \(ready)")
            }
        }
    }

    @Test func theTwinOfAShapeBendsToo() {
        let s = SculptSession(document: ArtDocument(shape: .ball, detail: 24))
        s.viewport = phone
        s.mode = .shapes
        s.add(.tube, mesh: mesh(.tube))
        var scene = s.document.scene
        scene[s.activeID]!.transform = Transform(position: Vec3(1.2, 0.5, 0), scale: Vec3(0.12, 0.6, 0.12))
        s.document.perform(.scene(scene))
        s.isOnTwin = true
        s.tool = .bend
        let knob = s.handles.first!.knob!, root = s.camera.project(s.activeMatrix.transformPoint(.zero), s.viewport)!
        let steps = s.document.stepCount
        let way: Vec2 = knob - root
        drag(s, from: knob, to: knob + way * (40 / way.length))
        #expect(s.document.stepCount == steps + 1 && abs(s.activeObject?.arch?.height ?? 0) > 0.1 && s.isOnTwin)
    }

    @Test func aPipeTurnsTheOtherWay() {
        let s = SculptSession(document: ArtDocument(scene: Scene(floor: 0)), camera: OrbitCamera(distance: 9, yaw: 0, pitch: 0.2))
        s.viewport = phone
        s.mode = .shapes
        s.add(.tube, mesh: mesh(.tube))
        var scene = s.document.scene
        scene[s.activeID]!.transform.scale = Vec3(0.3, 1, 0.3)
        s.document.perform(.scene(scene))
        s.tool = .bend
        s.bend(to: .round)
        let b = box(s)
        s.turnArch()
        #expect(abs(box(s).size.z - b.size.x) < 0.02 && abs(box(s).size.x - b.size.z) < 0.02)
    }

    @Test func whatStandsComesDownWithItsArch() {
        let s = SculptSession(document: ArtDocument(scene: Scene(floor: 0)), camera: OrbitCamera(distance: 9, yaw: 0, pitch: 0.1))
        s.viewport = phone
        s.mode = .shapes
        s.add(.slab, mesh: mesh(.slab, 48))
        s.tool = .bend
        settle(s)
        let was = box(s), knob = s.handles.first!.knob!
        drag(s, from: knob, to: knob + Vec2(0, 60))
        #expect(s.activeObject!.arch!.height < 0 && abs(box(s).min.y - was.min.y) < 1e-3)
        s.bend(to: .flat)
        #expect(near(box(s), was), "\(was) \(box(s))")
    }

    @Test func aBumpUnderACeilingLeavesItsEndsOnTheWalls() {
        let s = room(), side = box(s, id(s, "Side wall"))
        _ = s.addCeiling(mesh(.slab, 48))
        settle(s)
        let m = s.mesh!, low = m.positions.indices.min { abs(m.positions[$0].x) + abs(m.positions[$0].z) + m.positions[$0].y < abs(m.positions[$1].x) + abs(m.positions[$1].z) + m.positions[$1].y }!
        m.positions[low].y -= 0.6
        m.refreshBounds(movedIn: m.chunks.indices)
        for _ in 0..<2 {
            s.bend(to: .round)
            let p = s.mesh!.positions.map(s.activeMatrix.transformPoint), foot = p.filter { $0.x > 3.3 }.map(\.y).min()!
            #expect(abs(foot - side.max.y) < 2e-3, "\(foot) \(side.max.y)")
            s.bend(to: .flat)
        }
    }

    @Test func longThingsBendLikeAPipe() {
        let s = SculptSession(document: ArtDocument(scene: Scene(floor: 0)), camera: OrbitCamera(distance: 9, yaw: 0, pitch: 0.2))
        s.viewport = phone
        s.mode = .shapes
        s.add(.tube, mesh: mesh(.tube))
        var scene = s.document.scene
        scene[s.activeID]!.transform.scale = Vec3(0.3, 1, 0.3)
        s.document.perform(.scene(scene))
        s.tool = .bend
        #expect(s.archDirection == .sideways)
        let flat = box(s)
        s.bend(to: .round)
        let b = box(s)
        #expect(abs(b.min.y - flat.min.y) < 0.3 && b.size.x > flat.size.x + 0.5)
        expectSound(s.mesh!)
    }

    @Test func everyShapeCanBeBowedAsFarAsItGoes() {
        for shape in StartingShape.allCases {
            let s = SculptSession(document: ArtDocument(shape: shape, detail: 24))
            s.viewport = phone
            s.mode = .shapes
            s.tool = .bend
            #expect(s.canBend && s.handles.count == 1, "\(shape)")
            guard let knob = s.handles.first?.knob else { continue }
            drag(s, from: knob, to: knob - Vec2(0, 500))
            #expect(s.activeObject?.arch != nil && s.activeObject?.mirrors == true, "\(shape)")
            expectSound(s.mesh!)
            let low = s.mesh!.positions.map(\.x).min()!, high = s.mesh!.positions.map(\.x).max()!
            #expect(abs(low + high) < 1e-3, "\(shape) stays alike on both sides")
        }
    }

    @Test func aPieceWithAnArchOpensAgain() async throws {
        let s = room()
        _ = s.addCeiling(mesh(.slab))
        s.bend(to: .low)
        let data = try JSONEncoder().encode(s.document.scene)
        #expect(try JSONDecoder().decode(Scene.self, from: data) == s.document.scene)
    }

    @Test func withoutWallsThereIsNoCeiling() {
        let s = SculptSession(document: ArtDocument(scene: Scene(floor: 0)))
        s.viewport = phone
        s.mode = .shapes
        #expect(!s.addCeiling(mesh(.slab)) && s.document.scene.objects.isEmpty)
    }
}
