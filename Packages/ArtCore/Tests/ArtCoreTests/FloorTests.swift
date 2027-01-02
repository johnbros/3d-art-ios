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

    @Test func aVideoGoesAllTheWayRoundWithoutPumping() {
        let view = Viewport(size: Vec2(1080, 1080)), long = Bounds(min: Vec3(-2, 0, -0.3), max: Vec3(2, 1, 0.3))
        let start = OrbitCamera(distance: 5, yaw: 0.4, pitch: 0.3)
        let around = (0...20).map { start.turning(around: long, view, isPlace: false, at: Float($0) / 20) }
        #expect(around.allSatisfy { $0.distance == around[0].distance })
        #expect(abs(around[20].yaw - around[0].yaw - 2 * .pi) < 1e-4 && around[10].yaw > 3)
        for camera in around {
            for i in 0..<8 {
                let corner = Vec3(i & 1 == 0 ? -2 : 2, i & 2 == 0 ? 0 : 1, i & 4 == 0 ? -0.3 : 0.3)
                let p = camera.project(corner, view)!
                #expect(p.x > 0 && p.x < 1080 && p.y > 0 && p.y < 1080)
            }
        }
        // In a room it swings, and never far enough to get behind a wall.
        let room = (0...20).map { start.turning(around: long, view, isPlace: true, at: Float($0) / 20).yaw - start.yaw }
        #expect(room.allSatisfy { abs($0) < 0.51 } && room.contains { $0 > 0.4 } && room.contains { $0 < -0.4 })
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

    @Test func aTableTopFindsTheMiddleOfItsLeg() {
        let s = session()
        s.add(.tube, mesh: mesh(.tube))
        let leg = s.activeID
        var scene = s.document.scene
        scene[leg]!.transform = Transform(position: Vec3(1.5, 0.5, 0), scale: Vec3(repeating: 0.5))
        s.document.perform(.scene(scene))
        let top = box(s, leg).max.y
        s.add(.slab, mesh: mesh(.slab))
        let p = s.activeObject!.transform.position
        // Aimed a little to one side and a little low, as a thumb would.
        let aim = screen(s, Vec3(1.6, top - 0.1, 0.4))
        drag(s, from: screen(s, p), to: screen(s, p) + aim - screen(s, Vec3(p.x, 0, p.z)))
        let b = box(s)
        #expect(abs(b.min.y - top) < 1e-3 && abs(b.center.x - 1.5) < 0.01 && abs(b.center.z) < 0.01, "\(b) \(top)")
    }

    /// A room with a block in the middle of it.
    private func furnished() -> SculptSession {
        let s = session()
        s.camera = OrbitCamera(distance: 12, yaw: 0.6, pitch: 0.42)
        s.addRoom(floor: mesh(.slab), back: mesh(.wall), side: mesh(.wall))
        s.tick(time: 0)
        s.tick(time: 10)
        s.add(.block, mesh: mesh(.block))
        return s
    }

    @Test func aRoomStandsStillWhileFurnitureMoves() {
        let s = furnished(), room = Array(s.document.scene.objects.prefix(3))
        #expect(room.map(\.name) == ["Floor", "Back wall", "Side wall"] && room.allSatisfy(\.isLocked))
        #expect(abs(box(s).min.y - 0.01) < 1e-3, "On the floor slab, not through it")
        #expect(!s.isKeptStill && !s.handles.isEmpty)
        // A finger on the back wall turns the view.
        let yaw = s.camera.yaw, onWall = screen(s, Vec3(1.5, 2.6, -3.3))
        drag(s, from: onWall, to: onWall + Vec2(50, 0))
        #expect(s.camera.yaw != yaw)
        #expect(Array(s.document.scene.objects.prefix(3)) == room)
        // A tap picks it, and letting it go makes it a shape like any other.
        s.pick(at: screen(s, Vec3(1.5, 2.6, -3.3)))
        #expect(s.activeObject?.name == "Back wall" && s.isKeptStill && s.handles.isEmpty)
        s.isKeptStill = false
        #expect(!s.handles.isEmpty)
        s.undo()
        #expect(s.isKeptStill)
        s.undo()
        s.undo()
        #expect(s.document.scene.objects.isEmpty, "The whole room is one step to undo")
    }

    @Test func anArrowStopsAtTheWallsToo() throws {
        let s = furnished()
        func pull() throws {
            let knob = try #require(s.handles.first { $0.axis == 2 }?.knob), middle = screen(s, box(s).center)
            drag(s, from: knob, to: knob + (middle - knob) * 9)
        }
        try pull()
        #expect(abs(box(s).min.z + 3.3) < 0.02, "\(box(s))")
        // Something small in between doesn't open the wall.
        s.undo()
        let block = s.activeID
        s.add(.ball, mesh: mesh(.ball))
        s.document.preview({
            var scene = s.document.scene
            scene[s.activeID]?.transform = Transform(position: Vec3(box(s, block).center.x, 0.86, -2.4), scale: Vec3(0.2, 0.2, 0.2))
            return scene
        }())
        s.activeID = block
        try pull()
        #expect(abs(box(s).min.z + 3.3) < 0.02, "\(box(s))")
        // Without Stick it goes anywhere.
        s.sticks = false
        try pull()
        #expect(box(s).min.z < -4)
    }

    @Test func furnitureStopsAtTheWalls() {
        let s = furnished()
        let p = s.activeObject!.transform.position
        // Its foot would be on the floor, but half of it through both walls.
        drag(s, from: screen(s, p), to: screen(s, p) + screen(s, Vec3(-3, 0.01, -2.9)) - screen(s, Vec3(p.x, 0.01, p.z)))
        let b = box(s)
        #expect(abs(b.min.x + 3.3) < 0.02 && abs(b.min.z + 3.3) < 0.02, "\(b)")
        #expect(abs(b.min.y - 0.01) < 1e-3, "\(b)")
        // Sizing leaves it on the slab.
        s.tool = .size
        drag(s, from: screen(s, b.center), to: screen(s, b.center) + Vec2(0, 50))
        #expect(s.activeObject!.transform.scale.x < 0.9 && abs(box(s).min.y - 0.01) < 1e-3)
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

    // MARK: A ceiling

    /// Two side walls with a flat piece in the air over them, seen almost straight on.
    private func roofless() -> SculptSession {
        let s = session()
        s.addRoom(floor: mesh(.slab), back: mesh(.wall), side: mesh(.wall))
        s.add(.slab, mesh: mesh(.slab))
        var scene = s.document.scene
        // The back wall has been moved over to the other side.
        scene.objects[1].transform = Transform(
            position: Vec3(3.4, 1.51, 0), rotation: Quat(angle: .pi / 2, axis: Vec3(0, 1, 0)), scale: Vec3(3.5, 1.5, 1))
        scene.objects[1].isLocked = false
        scene[s.activeID]!.transform = Transform(position: Vec3(0.3, 4.2, 0.4), scale: Vec3(3.5, 1, 3.5))
        s.document.perform(.scene(scene))
        s.camera = OrbitCamera(target: Vec3(0, 2, 0), distance: 13, yaw: 0.02, pitch: 0.12)
        return s
    }

    @Test func aCeilingInTheAirKeepsItsDepth() {
        let s = roofless(), p = s.activeObject!.transform.position
        let from = screen(s, p + Vec3(0.8, 0, 3.4))
        drag(s, from: from, to: from + Vec2(20, 30))
        let now = s.activeObject!.transform.position
        #expect(now.z == p.z, "\(now)")
        #expect(now.x > p.x && now.y < p.y && now.y > 3)
        // The same from higher up and from the side, where another direction is the depth.
        s.camera = OrbitCamera(target: Vec3(0, 2, 0), distance: 13, yaw: 1.3, pitch: 0.4)
        drag(s, from: screen(s, now), to: screen(s, now) + Vec2(-25, -30))
        #expect(s.activeObject!.transform.position.x == now.x && s.activeObject!.transform.position.y > now.y)
    }

    @Test func aCeilingClicksOntoTheWalls() {
        let s = roofless()
        s.camera.yaw = 0
        s.camera.pitch = 0
        s.camera.lens = OrbitCamera.flatLens
        let wall = box(s, s.document.scene.objects[2].id), p = s.activeObject!.transform.position
        let from = screen(s, p), to = screen(s, Vec3(0, wall.max.y + 0.1, p.z)) + Vec2(4, -5)
        s.touchBegan(.init(id: 1, point: from, time: 0))
        for i in 1...20 {
            s.touchMoved(.init(id: 1, point: from + (to - from) * (Float(i) / 20), time: Double(i) * 0.01))
            s.tick(time: Double(i) * 0.01)
        }
        #expect(s.guides.count == 2)
        guard case .lined(let lineup)? = s.measure else { return #expect(Bool(false), "\(String(describing: s.measure))") }
        #expect(lineup.kind == .onTop)
        s.touchEnded(.init(id: 1, point: to, time: 0.3))
        s.tick(time: 100)
        let b = box(s)
        #expect(abs(b.min.y - wall.max.y) < 1e-4 && abs(b.center.x) < 1e-4, "\(b)")
        #expect(s.activeObject!.transform.position.z == p.z)
        #expect(s.guides.isEmpty)
    }

    @Test func depthHasAHandleSeenStraightOn() {
        let s = roofless()
        s.camera.yaw = 0
        s.camera.pitch = 0
        s.camera.lens = OrbitCamera.flatLens
        let handle = s.handles.first { $0.axis == 2 }!
        #expect(handle.isSlanting && s.handles.count == 3)
        let p = s.activeObject!.transform.position
        drag(s, from: handle.knob!, to: handle.knob! + Vec2(-20, 16))
        let now = s.activeObject!.transform.position
        #expect(now.z > p.z + 0.3 && now.x == p.x && now.y == p.y, "\(now)")
    }

    @Test func seenFromAboveAThingGoesOnStanding() {
        let s = session()
        s.add(.slab, mesh: mesh(.slab))
        let rug = s.activeID
        s.add(.block, mesh: mesh(.block))
        s.camera = OrbitCamera(target: .zero, distance: 12, yaw: 0, pitch: .pi / 2)
        s.camera.lens = OrbitCamera.flatLens
        let p = s.activeObject!.transform.position
        for to in [Vec3(2.9, 0, 2.3), Vec3(0.1, 0, 0.3)] {
            let now = s.activeObject!.transform.position
            drag(s, from: screen(s, now), to: screen(s, Vec3(to.x, now.y, to.z)))
            let after = s.activeObject!.transform.position, isOnRug = box(s, rug).min.x < after.x && after.x < box(s, rug).max.x
            #expect(abs(box(s).min.y - (isOnRug ? box(s, rug).max.y : 0)) < 1e-3, "\(after)")
        }
        #expect(s.activeObject!.transform.position != p)
    }

    @Test func pullingOneSideLeavesTheOtherWhereItIs() {
        let s = roofless()
        s.tool = .size
        for axis in 0..<3 {
            let before = box(s), handle = s.handles.first { $0.axis == axis }!
            let way = handle.knob! - handle.line[0], out = way / way.length
            drag(s, from: handle.knob!, to: handle.knob! + out * 30)
            let after = box(s)
            let moved = [after.min[axis] - before.min[axis], after.max[axis] - before.max[axis]].filter { abs($0) > 1e-3 }
            #expect(moved.count == 1, "\(axis) \(before) \(after)")
        }
        // What is alike on both sides grows both ways.
        let pet = SculptSession(document: ArtDocument(shape: .ball, detail: 16))
        pet.viewport = phone
        pet.mode = .shapes
        pet.tool = .size
        let handle = pet.handles.first { $0.axis == 0 }!
        drag(pet, from: handle.knob!, to: handle.knob! + Vec2(30, 0))
        let b = box(pet)
        #expect(b.max.x > 1.1 && abs(b.min.x + b.max.x) < 1e-4)
    }

    @Test func aPulledSideStopsLevelWithWhatIsThere() {
        let s = roofless()
        s.tool = .size
        s.camera.yaw = 0
        let wall = box(s, s.document.scene.objects[1].id).max.x
        let handle = s.handles.first { $0.axis == 0 }!, right = handle.knob!.x > handle.line[0].x
        #expect(right)
        let point = s.camera.worldPerPoint(at: box(s).center, phone)
        drag(s, from: handle.knob!, to: handle.knob! + Vec2((wall - box(s).max.x) / point + 4, 0))
        #expect(abs(box(s).max.x - wall) < 1e-4, "\(box(s)) \(wall)")
    }

    @Test func theViewCanBeTurnedBack() {
        let s = roofless(), home = OrbitCamera.overAPlace
        func rest() { for i in 0..<60 { s.tick(time: 10 + Double(i) * 0.016) } }
        s.look(yaw: 0, pitch: .pi / 2)
        rest()
        #expect(s.camera.isFlat)
        s.turn(by: Vec2(60, 0))
        rest()
        #expect(!s.camera.isFlat && s.camera.lens == 1 && s.camera.pitch < 1.2)
        s.resetView()
        rest()
        #expect(abs(s.camera.yaw - home.yaw) < 1e-4 && abs(s.camera.pitch - home.pitch) < 1e-4)
    }

    /// A camera that sees everything the same size, whatever its depth.
    private func flat(yaw: Float = 0, pitch: Float = 0) -> OrbitCamera {
        var c = OrbitCamera(target: Vec3(0, 1, 0), distance: 14, yaw: yaw, pitch: pitch)
        c.lens = OrbitCamera.flatLens
        return c
    }

    @Test func straightViewsStillHaveWallsAndAFloor() {
        let s = furnished()
        s.camera = flat()
        let p = s.activeObject!.transform.position
        drag(s, from: screen(s, p), to: screen(s, p) + Vec2(-230, 20))
        #expect(box(s).min.x > -3.31 && box(s).min.x < -3.2, "\(box(s))")
        #expect(box(s).min.y > -1e-3)
    }

    @Test func seenFromAboveAThingLandsOnATable() {
        let s = session()
        s.add(.block, mesh: mesh(.block))
        let table = s.activeID
        s.add(.ball, mesh: mesh(.ball))
        var scene = s.document.scene
        scene[table]!.transform.position = Vec3(0, 0.85, 0)
        scene[s.activeID]!.transform = Transform(position: Vec3(2, 0.3, 0), scale: Vec3(repeating: 0.3))
        s.document.perform(.scene(scene))
        s.camera = flat(pitch: .pi / 2)
        drag(s, from: screen(s, Vec3(2, 0.3, 0)), to: screen(s, Vec3(0.1, 0.3, 0.1)))
        #expect(abs(box(s).min.y - box(s, table).max.y) < 1e-3)
    }

    @Test func aTwinIsDraggedAlongTheFloorToo() {
        let s = session()
        s.add(.block, mesh: mesh(.block))
        var scene = s.document.scene
        scene[s.activeID]!.mirrors = true
        scene[s.activeID]!.transform.position = Vec3(2.5, 0.85, 0)
        s.document.perform(.scene(scene))
        let at = screen(s, Vec3(-2.5, 0.85, 0))
        drag(s, from: at, to: at + Vec2(0, 60))
        #expect(s.isOnTwin && s.activeObject!.transform.position.z > 0.5, "\(s.isOnTwin) \(s.activeObject!.transform.position)")
        #expect(abs(box(s).min.y) < 1e-3, "\(box(s))")
    }

    @Test func turningTheViewWhileAShapeIsHeldDoesntFlingIt() {
        let s = roofless()
        let at = screen(s, s.activeObject!.transform.position)
        s.touchBegan(.init(id: 1, point: at, time: 0))
        for i in 1...20 {
            s.touchMoved(.init(id: 1, point: at + Vec2(Float(i) * 4, 0), time: Double(i) * 0.01))
            s.tick(time: Double(i) * 0.01)
        }
        let held = s.activeObject!.transform.position
        for i in 0..<14 {
            s.turn(by: Vec2(15, 0))
            s.touchMoved(.init(id: 1, point: at + Vec2(80 + Float(i % 2), 0), time: 0.3 + Double(i) * 0.01))
            #expect((s.activeObject!.transform.position - held).length < 0.4, "\(i) \(s.activeObject!.transform.position)")
        }
    }

    @Test func aStraightViewThatWasZoomedTurnsAroundWhatIsNear() {
        let s = SculptSession(document: ArtDocument(shape: .ball, detail: 24))
        s.viewport = phone
        s.look(yaw: 0, pitch: 0)
        for i in 0..<60 { s.tick(time: Double(i) * 0.016) }
        #expect(s.camera.isFlat)
        var t = 10.0
        let c = screen(s, .zero)
        for _ in 0..<2 {
            for (id, side) in [(1, Float(-1)), (2, 1)] { s.touchBegan(.init(id: id, point: c + Vec2(side * 30, 0), time: t)) }
            for i in 1...20 {
                t += 0.016
                for (id, side) in [(1, Float(-1)), (2, 1)] { s.touchMoved(.init(id: id, point: c + Vec2(side * Float(30 + i * 4), 0), time: t)) }
                s.tick(time: t)
            }
            for (id, side) in [(1, Float(-1)), (2, 1)] { s.touchEnded(.init(id: id, point: c + Vec2(side * 110, 0), time: t)) }
            t += 1
            s.tick(time: t)
        }
        for _ in 0..<60 {
            t += 0.016
            s.turn(by: Vec2(1, 0))
            s.tick(time: t)
        }
        #expect(!s.camera.isFlat && s.camera.position.length > 1.02, "\(s.camera)")
    }

    @Test func seenFromAboveAWallLinesUpWithTheFloor() {
        let s = furnished()
        s.add(.wall, mesh: mesh(.wall))
        s.camera = flat(pitch: .pi / 2)
        let b = box(s), edge = box(s, s.document.scene.objects[0].id).max.x
        let at = screen(s, b.center)
        drag(s, from: at, to: screen(s, Vec3(edge - b.size.x / 2, b.center.y, 1)) + Vec2(4, 0))
        #expect(abs(box(s).max.x - edge) < 1e-3, "\(box(s)) \(edge)")
        #expect(abs(box(s).min.y - 0.01) < 1e-3)
    }
}
