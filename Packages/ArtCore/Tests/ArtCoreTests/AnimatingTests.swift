import Foundation
import Testing

@testable import ArtCore

@Suite struct AnimatingTests {
    private func session(_ shape: StartingShape = .ball, detail: Int = 24) -> SculptSession {
        let document = ArtDocument(shape: shape, detail: detail)
        let s = SculptSession(document: document, camera: OrbitCamera(distance: 9, yaw: 0, pitch: 0))
        s.viewport = Viewport(size: Vec2(402, 874))
        s.mode = .animate
        return s
    }

    private func screen(_ s: SculptSession, _ p: Vec3) -> Vec2 { s.camera.project(p, s.viewport)! }

    private func drag(_ s: SculptSession, _ a: Vec2, _ b: Vec2, at start: Double = 0) {
        s.touchBegan(.init(id: 1, point: a, time: start))
        for i in 1...20 {
            let t = start + Double(i) * 0.016
            s.touchMoved(.init(id: 1, point: a + (b - a) * (Float(i) / 20), time: t))
            s.tick(time: t)
        }
        s.touchEnded(.init(id: 1, point: b, time: start + 0.4))
        s.tick(time: start + 1)
    }

    private func place(_ s: SculptSession) -> Transform { s.activeObject!.transform }

    // MARK: Curves

    @Test func aCurveGoesThroughEveryPoseAndNeverPast() {
        var dice = Dice(state: 3)
        for _ in 0..<50 {
            var at = 0.0
            let keys = (0..<5).map { _ -> Motion.Key in
                at += Double.random(in: 0.1...1, using: &dice)
                return .init(time: at, transform: Transform(position: Vec3(Float.random(in: -3...3, using: &dice), 0, 0)))
            }
            let track = Motion.Track(object: UUID(), keys: keys)
            for k in keys { #expect(abs(track.transform(at: k.time)!.position.x - k.transform.position.x) < 1e-4) }
            for (a, b) in zip(keys, keys.dropFirst()) {
                let (x, y) = (a.transform.position.x, b.transform.position.x)
                for i in 0...20 {
                    let v = track.transform(at: a.time + (b.time - a.time) * Double(i) / 20)!.position.x
                    #expect(v >= min(x, y) - 1e-3 && v <= max(x, y) + 1e-3)
                }
            }
        }
        // It doesn't stop at a pose on the way.
        let way = Motion.Track(object: UUID(), keys: (0...2).map {
            .init(time: Double($0), transform: Transform(position: Vec3(Float($0), 0, 0)))
        })
        #expect(way.transform(at: 1.05)!.position.x - way.transform(at: 0.95)!.position.x > 0.08)
        #expect(way.transform(at: 0.05)!.position.x < 0.02)
    }

    @Test func aSteadySpinNeverSlowsDown() {
        let s = session()
        s.add(.spin)
        let track = s.motion.tracks[0]
        var last = track.transform(at: 0)!.rotation
        for i in 1...40 {
            let now = track.transform(at: Double(i) / 40 * s.motion.duration)!.rotation
            let d = last.inverse * now
            #expect(abs(2 * acos(min(1, abs(d.w))) - 2 * .pi / 40) < 0.002)
            last = now
        }
        #expect(!s.jumpsAtTheEnd)
    }

    @Test func playingStepsBackForWhatWouldLeaveTheView() {
        let s = session()
        s.frameAll(animated: false)
        let close = s.camera.distance
        s.setTime(1)
        drag(s, screen(s, .zero), screen(s, Vec3(3, 0, 0)))
        s.setTime(0)
        s.togglePlay()
        for i in 0...60 { s.tick(time: Double(i) / 30) }
        #expect(s.camera.distance > close * 1.3)
        s.togglePlay()
        // Someone who went in close to look at something stays there.
        s.camera.distance = close * 0.3
        s.togglePlay()
        for i in 61...120 { s.tick(time: Double(i) / 30) }
        #expect(abs(s.camera.distance - close * 0.3) < 0.01)
    }

    // MARK: Poses

    @Test func movingSomethingAtALaterMomentMakesItGoThere() {
        let s = session()
        s.setTime(1)
        drag(s, screen(s, .zero), screen(s, Vec3(1, 0, 0)))
        #expect(s.keyTimes == [0, 1] && place(s).position.x > 0.8)
        let x = place(s).position.x
        s.setTime(0)
        #expect(place(s) == .identity)
        s.setTime(0.5)
        #expect(abs(place(s).position.x - x / 2) < 0.02)
        s.undo()
        #expect(s.motion.isEmpty && place(s) == .identity)
        s.redo()
        #expect(abs(place(s).position.x - x / 2) < 0.02)
        // Elsewhere it stands where it starts, and the file says so too.
        s.mode = .shapes
        #expect(place(s) == .identity && ArtStore.snapshot(of: s.document, camera: s.camera).scene.objects[0].transform == .identity)
    }

    @Test func playingGoesRoundAndChangesNothing() {
        let s = session()
        s.add(.float)
        #expect(s.isPlaying)
        let revision = s.document.revision, steps = s.document.stepCount
        var highest: Float = 0
        for i in 0..<200 {
            #expect(s.tick(time: 10 + Double(i) * 0.016))
            highest = max(highest, place(s).position.y)
            #expect(s.time < s.motion.duration)
        }
        #expect(highest > 0.25 && s.document.revision == revision && s.document.stepCount == steps)
        s.togglePlay()
        #expect(!s.isPlaying)
        s.undo()
        #expect(s.motion.isEmpty)
    }

    @Test func movingItOutsideOfAnimatingTakesItsWholeWayAlong() {
        let s = session()
        s.add(.float)
        let high = s.motion.tracks[0].keys[1].transform.position
        s.mode = .shapes
        var scene = s.document.scene
        scene.objects[0].transform = Transform(position: Vec3(5, 0, 0), rotation: Quat(angle: .pi / 2, axis: Vec3(0, 0, 1)), scale: Vec3(2, 2, 2))
        s.document.perform(.scene(scene))
        let keys = s.motion.tracks[0].keys
        #expect(keys[0].transform == scene.objects[0].transform)
        #expect((keys[1].transform.position - (Vec3(5, 0, 0) + Vec3(-high.y, 0, 0))).length < 1e-4 && keys[1].transform.scale == Vec3(2, 2, 2))
        s.undo()
        #expect(s.motion.tracks[0].keys[1].transform.position == high)
        s.deleteActive()
        #expect(s.motion.isEmpty)
        s.undo()
        #expect(!s.motion.isEmpty)
    }

    @Test func posesCanBeTakenOutRepeatedAndStretchedInTime() {
        let s = session()
        s.setTime(1)
        drag(s, screen(s, .zero), screen(s, Vec3(1, 0, 0)))
        #expect(s.jumpsAtTheEnd)
        s.endAsItBegan()
        #expect(s.keyTimes == [0, 1, 2] && !s.jumpsAtTheEnd)
        s.setDuration(4)
        #expect(s.keyTimes == [0, 2, 4] && s.time == 2)
        #expect(s.hasPoseHere)
        s.removePose()
        #expect(s.keyTimes == [0, 4] && place(s).position.x == 0)
        s.setTime(1.02)
        s.addPose()
        #expect(s.keyTimes == [0, 1, 4])
        // Near a pose it goes to the pose.
        s.setTime(1.05)
        #expect(s.time == 1)
    }

    @Test func everyReadyMoveEndsWhereItBegan() {
        for move in ReadyMove.allCases {
            let s = session()
            s.add(move)
            #expect(!s.jumpsAtTheEnd && s.motion.tracks[0].keys.count > 2, "\(move)")
            #expect(s.isPlaying)
            s.clearMotion()
            #expect(s.motion.isEmpty && place(s) == .identity)
        }
    }

    // MARK: Bones

    /// A tall tube with three bones up the middle.
    private func worm() -> SculptSession {
        let document = ArtDocument(shape: .tube, detail: 24)
        var scene = document.scene
        scene.objects[0].transform.scale = Vec3(1, 3, 1)
        document.perform(.scene(scene))
        let s = SculptSession(document: document, camera: OrbitCamera(distance: 16, yaw: 0, pitch: 0))
        s.viewport = Viewport(size: Vec2(402, 874))
        s.mode = .animate
        s.animateTool = .bones
        drag(s, screen(s, Vec3(0.02, -2.6, 0)), screen(s, Vec3(0, -1, 0)))
        drag(s, screen(s, Vec3(0, -1, 0)), screen(s, Vec3(0.02, 1, 0)), at: 2)
        drag(s, screen(s, Vec3(0, 1, 0)), screen(s, Vec3(0, 2.6, 0)), at: 4)
        return s
    }

    @Test func bonesGrowFromEachOtherInsideTheShape() throws {
        let s = worm()
        let bones = try #require(s.activeObject?.skeleton).bones
        #expect(bones.count == 3 && bones[1].parent == bones[0].id && bones[2].parent == bones[1].id)
        for b in bones {
            // In the middle, both ways, though the finger only touched the front.
            #expect(abs(b.head.x) < 1e-4 && abs(b.head.z) < 0.02 && abs(b.tail.z) < 0.02)
        }
        #expect(bones[1].head == bones[0].tail)
        s.undo()
        #expect(s.activeObject!.skeleton!.bones.count == 2)
        s.redo()
        s.pickedBone = bones[1].id
        s.removeBone()
        #expect(s.activeObject!.skeleton!.bones.count == 1)
    }

    @Test func bonesToOneSideComeInPairs() throws {
        let s = session()
        s.animateTool = .bones
        drag(s, screen(s, Vec3(0, -0.5, 0)), screen(s, Vec3(0, 0.3, 0)))
        drag(s, screen(s, Vec3(0, 0.3, 0)), screen(s, Vec3(0.6, 0.3, 0)), at: 2)
        drag(s, screen(s, Vec3(0.6, 0.3, 0)), screen(s, Vec3(0.75, -0.1, 0)), at: 4)
        let b = try #require(s.activeObject?.skeleton).bones
        #expect(b.count == 5)
        #expect(b[2].twin == b[1].id && b[2].parent == b[0].id && b[2].tail == b[1].tail.mirroredX)
        #expect(b[4].parent == b[2].id)
        s.pickedBone = b[1].id
        s.removeBone()
        #expect(s.activeObject!.skeleton!.bones.count == 1)
    }

    @Test func aLegDrawnOnItsOwnStartsWhereTheLegIsAndHangsOnTheBody() throws {
        // A long body seen from its front end, with a leg under it near the viewer.
        let body = StartingShape.ball.makeMesh(detail: 40).transformed(by: Transform(position: .zero, scale: Vec3(0.7, 0.5, 1.5)).matrix)
        let leg = StartingShape.ball.makeMesh(detail: 24)
            .transformed(by: Transform(position: Vec3(0, -0.8, 1), scale: Vec3(0.2, 0.6, 0.2)).matrix)
        let object = SceneObject(name: "Animal", mirrors: false, content: .mesh)
        let session = SculptSession(document: ArtDocument(
            scene: Scene(objects: [object]), meshes: [object.id: SculptMesh(.gathered([body, leg]))]))
        session.viewport = Viewport(size: Vec2(400, 800))
        session.mode = .animate
        session.animateTool = .bones
        session.look(yaw: .pi / 2, pitch: 0)
        for i in 0..<60 { session.tick(time: Double(i) / 30) }
        func drag(_ a: Vec3, _ b: Vec3) throws {
            let from = try #require(session.camera.project(a, session.viewport)), to = try #require(session.camera.project(b, session.viewport))
            session.touchBegan(.init(id: 1, point: from, time: 10))
            for i in 1...20 { session.touchMoved(.init(id: 1, point: from + (to - from) * (Float(i) / 20), time: 10.2 + Double(i) / 60)) }
            session.touchEnded(.init(id: 1, point: to, time: 11))
        }
        try drag(Vec3(0, 0, -1), Vec3(0, 0, 0.8))
        session.look(yaw: 0, pitch: 0)
        for i in 60..<120 { session.tick(time: Double(i) / 30) }
        try drag(Vec3(0, -0.3, 1), Vec3(0, -1.2, 1))
        let bones = try #require(session.activeObject?.skeleton?.bones)
        try #require(bones.count == 2)
        #expect(bones[1].parent == bones[0].id)
        #expect(abs(bones[1].tail.z - 1) < 0.1)
        #expect(bones[1].head.z > 0.6)
    }

    @Test func aPointGoesWithTheBoneNearestToItThroughTheShape() throws {
        // Two legs side by side, joined at the top. Straight across they nearly touch.
        let leg = StartingShape.tube.makeMesh(detail: 24)
        func at(_ x: Float) -> Mat4 { Transform(position: Vec3(x, 0, 0), scale: Vec3(0.5, 2, 0.5)).matrix }
        let hip = StartingShape.ball.makeMesh(detail: 24).transformed(by: Transform(position: Vec3(0, 2, 0), scale: Vec3(1.2, 0.5, 0.6)).matrix)
        let mesh = SculptMesh(.gathered([leg.transformed(by: at(-0.56)), leg.transformed(by: at(0.56)), hip]))
        let a = UUID(), b = UUID(), c = UUID()
        let skeleton = Skeleton(bones: [
            .init(id: a, head: Vec3(0, 2.4, 0), tail: Vec3(0, 1.9, 0)),
            .init(id: b, parent: a, head: Vec3(-0.56, 1.7, 0), tail: Vec3(-0.56, -1.9, 0)),
            .init(id: c, parent: a, head: Vec3(0.56, 1.7, 0), tail: Vec3(0.56, -1.9, 0)),
        ])
        let started = ContinuousClock.now
        let skin = BoneSkin(mesh.snapshot(), skeleton)
        print("skin", mesh.pointCount, ContinuousClock.now - started)
        func share(_ v: Int, _ bone: Int) -> Int { (0..<4).reduce(0) { $0 + (Int(skin.weights[v].bones[$1]) == bone ? Int(skin.weights[v].shares[$1]) : 0) } }
        for v in mesh.positions.indices {
            let p = mesh.positions[v], w = skin.weights[v]
            #expect((0..<4).reduce(0) { $0 + Int(w.shares[$1]) } == 65535)
            guard p.y < 0.5 else { continue }
            #expect(share(v, p.x < 0 ? 1 : 2) > 58000, "\(p) \(w)")
            #expect(share(v, p.x < 0 ? 2 : 1) < 3000, "\(p) \(w)")
        }
    }

    /// A thick body on four legs, with a spike on its back.
    private func animal() -> (mesh: SculptMesh, skeleton: Skeleton) {
        func part(_ shape: StartingShape, _ position: Vec3, _ scale: Vec3) -> Mesh {
            shape.makeMesh(detail: 24).transformed(by: Transform(position: position, scale: scale).matrix)
        }
        let feet = [Vec3(0.55, -0.7, 0.8), Vec3(-0.55, -0.7, 0.8), Vec3(0.55, -0.7, -0.8), Vec3(-0.55, -0.7, -0.8)]
        let parts = [part(.ball, .zero, Vec3(0.9, 0.8, 1.5)), part(.cone, Vec3(0, 1, 0.6), Vec3(0.12, 0.4, 0.12))]
            + feet.map { part(.ball, $0, Vec3(0.3, 0.6, 0.3)) }
        let mesh = Fuse.fuse(parts.map { Fuse.Source(mesh: $0) }, cell: 0.06)!
        let hip = UUID(), chest = UUID()
        var bones = [Skeleton.Bone(id: hip, head: Vec3(0, 0, -1), tail: .zero), .init(id: chest, parent: hip, head: .zero, tail: Vec3(0, 0, 1))]
        bones += feet.map { .init(parent: $0.z > 0 ? chest : hip, head: Vec3($0.x, -0.2, $0.z), tail: Vec3($0.x, -1.1, $0.z)) }
        return (SculptMesh(mesh), Skeleton(bones: bones))
    }

    @Test func liftingALegLeavesTheBackAndTheBellyAlone() throws {
        var (mesh, skeleton) = animal()
        let skin = BoneSkin(mesh, skeleton)
        skeleton.bones[2].turn = Quat(angle: -1.6, axis: Vec3(1, 0, 0))
        let m = skeleton.matrices
        var wrong: [String] = []
        for v in mesh.positions.indices {
            let p = mesh.positions[v], moved = skin.move(p, v, by: m)
            if p.y > 0.6, (moved - p).length > 0.01 { wrong.append("the back \(p) \(moved)") }
            if abs(p.x) < 0.15, p.y < 0, (moved - p).length > 0.25 { wrong.append("the belly \(p) \(moved)") }
            if p.x > 0, p.z > 0, p.y < -1, moved.z < p.z + 0.4 { wrong.append("the foot \(p) \(moved)") }
            for n in mesh.neighbors[v] {
                // Next to each other before, next to each other after.
                let far = (mesh.positions[Int(n)] - p).length, now = (skin.move(mesh.positions[Int(n)], Int(n), by: m) - moved).length
                if now > far * 6 + 0.01 { wrong.append("torn \(p) \(far) \(now)") }
            }
        }
        #expect(wrong.isEmpty, "\(wrong.count) \(wrong.prefix(5))")
        // The view makes room for the leg where it is now.
        let box = skin.bounds(by: m), points = mesh.positions.indices.map { skin.move(mesh.positions[$0], $0, by: m) }
        let front = points.map(\.z).max()!
        #expect(points.allSatisfy { ($0 - box.center).x.magnitude <= box.size.x / 2 + 1e-3 && ($0 - box.center).z.magnitude <= box.size.z / 2 + 1e-3 })
        #expect(front > mesh.bounds.max.z + 0.1 && box.max.z < front + 0.4, "\(front) \(box) \(mesh.bounds)")
    }

    @Test func lightFallsOnABentShapeAsItWouldOnOneMadeThatWay() throws {
        var (mesh, skeleton) = animal()
        let skin = BoneSkin(mesh, skeleton)
        skeleton.bones[1].turn = Quat(angle: 0.7, axis: Vec3(0, 1, 0))
        skeleton.bones[2].turn = Quat(angle: -1.2, axis: Vec3(1, 0, 0))
        let m = skeleton.matrices
        var bent = mesh.makeMesh()
        for (v, saved) in mesh.savedIndex.enumerated() { bent.positions[Int(saved)] = skin.move(mesh.positions[v], v, by: m) }
        let faces = bent.smoothNormals(), before = mesh.makeMesh().smoothNormals()
        var off = 0, apart = 0
        for (v, saved) in mesh.savedIndex.enumerated() {
            let n = skin.turn(before[Int(saved)], at: mesh.positions[v], v, by: m), real = faces[Int(saved)]
            if n.dot(real) < 0.8 { off += 1 }
            if n.dot(real) < 0 { apart += 1 }
        }
        #expect(off * 50 < mesh.pointCount, "\(off) of \(mesh.pointCount)")
        #expect(apart * 400 < mesh.pointCount, "\(apart) of \(mesh.pointCount)")
    }

    private func part(_ shape: StartingShape, _ position: Vec3, _ scale: Vec3) -> Mesh {
        shape.makeMesh(detail: 24).transformed(by: Transform(position: position, scale: scale).matrix)
    }

    /// The most, and the middling, share that one bone has of some points.
    private func share(_ skin: BoneSkin, _ bone: Int, _ mesh: SculptMesh, _ where: (Vec3) -> Bool) -> (most: Float, mean: Float) {
        var most: Float = 0, sum: Float = 0, count: Float = 0
        for v in mesh.positions.indices where `where`(mesh.positions[v]) {
            let w = skin.weights[v], s = (0..<4).reduce(Float(0)) { $0 + (Int(w.bones[$1]) == bone ? w.share($1) : 0) }
            most = max(most, s); sum += s; count += 1
        }
        return (most, sum / max(count, 1))
    }

    @Test func aBigHeadDoesNotCarryTheShoulders() {
        let parts = [part(.ball, Vec3(0, 0, 0), Vec3(0.6, 1.1, 0.5)), part(.tube, Vec3(0, 1.2, 0), Vec3(0.2, 0.5, 0.2)), part(.ball, Vec3(0, 2.4, 0), Vec3(1, 1, 1))]
        let mesh = SculptMesh(Fuse.fuse(parts.map { Fuse.Source(mesh: $0) }, cell: 0.07)!), body = UUID()
        let skin = BoneSkin(mesh, Skeleton(bones: [
            .init(id: body, head: Vec3(0, -0.8, 0), tail: Vec3(0, 1, 0)), .init(parent: body, head: Vec3(0, 1, 0), tail: Vec3(0, 3, 0)),
        ]))
        #expect(share(skin, 1, mesh) { $0.y < 0.7 }.most < 0.1)
        #expect(share(skin, 1, mesh) { $0.y > 1.8 }.mean > 0.95)
    }

    @Test func limbsThatNearlyTouchStayApart() {
        for gap: Float in [0.02, 0.08] {
            let x = 0.4 + gap / 2, at = { (x: Float) in Transform(position: Vec3(x, 0, 0), scale: Vec3(0.4, 2, 0.4)).matrix }
            let leg = StartingShape.tube.makeMesh(detail: 24), hip = part(.ball, Vec3(0, 2.1, 0), Vec3(1, 0.4, 0.5))
            let mesh = SculptMesh(.gathered([leg.transformed(by: at(-x)), leg.transformed(by: at(x)), hip])), a = UUID()
            let skin = BoneSkin(mesh, Skeleton(bones: [
                .init(id: a, head: Vec3(0, 2.4, 0), tail: Vec3(0, 2, 0)),
                .init(parent: a, head: Vec3(-x, 1.7, 0), tail: Vec3(-x, -1.9, 0)), .init(parent: a, head: Vec3(x, 1.7, 0), tail: Vec3(x, -1.9, 0)),
            ]))
            let left = share(skin, 2, mesh) { $0.x < 0 && $0.y < 0.8 }, right = share(skin, 1, mesh) { $0.x > 0 && $0.y < 0.8 }
            #expect(max(left.most, right.most) < 0.08, "\(gap) \(left) \(right)")
        }
    }

    @Test func aFloatingPieceStaysWhole() {
        let mesh = SculptMesh(.gathered([part(.tube, .zero, Vec3(0.3, 2, 0.3)), part(.ball, Vec3(0.9, 0.05, 0), Vec3(0.3, 0.3, 0.3))])), a = UUID()
        let skin = BoneSkin(mesh, Skeleton(bones: [
            .init(id: a, head: Vec3(0, -1.9, 0), tail: .zero), .init(parent: a, head: .zero, tail: Vec3(0, 1.9, 0)),
        ]))
        let ball = mesh.positions.indices.filter { mesh.positions[$0].x > 0.5 }
        #expect(!ball.isEmpty && Set(ball.map { skin.weights[$0].bones[0] }).count == 1)
        #expect(ball.allSatisfy { skin.weights[$0].share(0) == 1 })
    }

    @Test func manyLimbsFromOnePlaceBendWithoutSpikes() {
        let ways = (0..<8).map { k in Vec3(cos(Float(k) * .pi / 4), 0, sin(Float(k) * .pi / 4)) }
        let parts = [part(.ball, .zero, Vec3(0.6, 0.4, 0.6))] + ways.flatMap { w in (1...5).map { part(.ball, w * (Float($0) * 0.35), Vec3(0.22, 0.2, 0.22)) } }
        let mesh = SculptMesh(Fuse.fuse(parts.map { Fuse.Source(mesh: $0) }, cell: 0.06)!)
        var skeleton = Skeleton(bones: ways.map { .init(head: .zero, tail: $0 * 1.8) })
        let skin = BoneSkin(mesh, skeleton)
        skeleton.bones[0].turn = Quat(angle: 0.6, axis: Vec3(0, 0, 1))
        let m = skeleton.matrices
        var longest: Float = 0
        for v in mesh.positions.indices {
            for n in mesh.neighbors[v] {
                let p = mesh.positions[v], q = mesh.positions[Int(n)], far = (q - p).length
                if far > 0.01 { longest = max(longest, (skin.move(q, Int(n), by: m) - skin.move(p, v, by: m)).length / far) }
            }
        }
        #expect(longest < 4, "\(longest)")
    }

    @Test func bendingTurnsABoneAndTheShapeFollows() throws {
        let s = worm()
        s.animateTool = .pose
        let plan = try #require(s.planSkin())
        s.finishSkin(plan, with: plan.build())
        #expect(s.planSkin() == nil)
        s.setTime(1)
        drag(s, screen(s, Vec3(0, 2.6, 0)), screen(s, Vec3(1.4, 1.9, 0)), at: 8)
        #expect(s.keyTimes == [0, 1])
        let skeleton = try #require(s.activeObject?.skeleton), id = s.activeID
        let top = s.document.scene.worldMatrix(of: id).transformPoint(skeleton.matrices[2].transformPoint(skeleton.bones[2].tail))
        #expect((top - Vec3(1.4, 1.9, 0)).length < 0.12, "\(top)")
        // The foot stays. The top goes along.
        let skin = try #require(s.skin(of: id)), mesh = s.mesh!, m = skeleton.matrices
        for v in mesh.positions.indices {
            let p = mesh.positions[v], moved = skin.move(p, v, by: m)
            if p.y < -1.8 { #expect((moved - p).length < 0.06, "\(p) \(moved)") }
        }
        let high = mesh.positions.indices.filter { mesh.positions[$0].y > 2.85 }.map { skin.move(mesh.positions[$0], $0, by: m) }
        #expect(high.reduce(0) { $0 + $1.x } / Float(high.count) > 1)
        // A tap finds it where it shows, and not where it was before it was bent.
        s.animateTool = .move
        func tap(_ p: Vec3, at time: Double) {
            s.touchBegan(.init(id: 1, point: screen(s, p), time: time))
            s.touchEnded(.init(id: 1, point: screen(s, p), time: time + 0.05))
            s.tick(time: time + 1)
        }
        tap(Vec3(-0.5, 2.9, 0), at: 9)
        #expect(!s.isPicked)
        let middle = high.reduce(.zero, +) / Float(high.count)
        tap(middle, at: 11)
        #expect(s.isPicked)
        // So does a drag, and what stands behind where it was is found as well.
        let spot = s.activeObject!.transform.position
        s.isPicked = false
        drag(s, screen(s, middle), screen(s, middle + Vec3(0.3, 0, 0)), at: 14)
        #expect(s.activeObject!.transform.position.x > spot.x + 0.2)
        s.undo()
        #expect(s.activeObject!.transform.position == spot)
        s.setTime(0)
        #expect(s.activeObject!.skeleton!.turns.isEmpty)
        s.setTime(0.5)
        #expect(!s.activeObject!.skeleton!.turns.isEmpty)
        // Sculpting is always on the shape as it was made, and makes the skin be worked out anew.
        s.mode = .sculpt
        #expect(s.activeObject!.skeleton!.turns.isEmpty)
        drag(s, screen(s, .zero), screen(s, Vec3(0, 0.3, 0)), at: 12)
        #expect(s.skin(of: id) == nil && s.planSkin() != nil)
    }

    @Test func pullingAHandBendsTheArm() {
        var s = Skeleton()
        let root = UUID(), upper = UUID(), lower = UUID()
        s.bones = [
            .init(id: root, head: .zero, tail: Vec3(0, 1, 0)), .init(id: upper, parent: root, head: Vec3(0, 1, 0), tail: Vec3(1, 1, 0.1)),
            .init(id: lower, parent: upper, head: Vec3(1, 1, 0.1), tail: Vec3(2, 1, 0)),
        ]
        s.reach(for: Vec3(1, 2, 0), with: lower)
        #expect((s.matrices[2].transformPoint(s.bones[2].tail) - Vec3(1, 2, 0)).length < 0.03)
        #expect(s.bones[0].turn == .identity && s.bones[1].turn != .identity)
        // Too far: stretched out toward it, and no longer than it is.
        s.reach(for: Vec3(9, 1, 0), with: lower)
        let end = s.matrices[2].transformPoint(s.bones[2].tail)
        #expect((end - Vec3(0, 1, 0)).length < 2.02 && end.x > 1.9)
        // The upper arm alone turns only itself.
        s.reach(for: Vec3(0, 3, 0), with: upper)
        #expect(s.bones[0].turn == .identity && (s.matrices[1].transformPoint(s.bones[1].tail) - Vec3(0, 2, 0)).length < 0.03)
    }

    @Test func severalShapesArePutTogetherAsTheyAre() throws {
        let s = session()
        s.mode = .shapes
        s.add(.cone, mesh: SculptMesh(StartingShape.cone.makeMesh(detail: 8)))
        s.mode = .animate
        #expect(s.needsGathering)
        let faces = s.document.scene.objects.reduce(0) { $0 + s.document.meshes[$1.id]!.makeMesh().faceCount * s.document.scene.places(of: $1.id).count }
        let plan = try #require(s.planGather())
        #expect(s.finishGather(plan, with: plan.build()))
        #expect(!s.needsGathering && s.mesh!.makeMesh().faceCount == faces && s.document.scene.objects.count == 1)
        s.undo()
        #expect(s.document.scene.objects.count == 2 && s.needsGathering)
    }

    @Test func aSentModelMovesTheWayItDoesHere() throws {
        let s = worm()
        s.animateTool = .pose
        s.setTime(1)
        drag(s, screen(s, Vec3(0, 2.6, 0)), screen(s, Vec3(1.4, 1.9, 0)), at: 8)
        var scene = s.document.scene
        // To one side, so that it has a twin, and something else that only hops.
        scene.objects[0].transform.position.x = 2
        for i in scene.motion.tracks.indices { scene.motion.tracks[i].change { $0.transform.position.x = 2 } }
        let ball = SceneObject(name: "Ball", transform: Transform(position: Vec3(0, 5, 0)), content: .mesh)
        scene.objects.append(ball)
        s.document.perform(.group([.mesh(ball.id, SculptMesh(StartingShape.ball.makeMesh(detail: 6))), .scene(scene)]))
        let worm = s.activeID
        s.activeID = ball.id
        s.add(.hop)
        let plan = try #require(s.planSkin()), skin = plan.build()
        let parts = USDWriter.parts(of: s.document, skins: [worm: skin])
        #expect(parts.count == 3 && parts.allSatisfy { $0.moves?.matrices.count == 61 } && parts[1].moves?.bones != nil)
        let model = USDWriter.model(parts, name: "Test"), text = String(decoding: model.text, as: UTF8.self)
        #expect(text.contains("endTimeCode = 60") && text.components(separatedBy: "def SkelRoot").count == 3)
        // For a look with USD's own tools: the model, and where one point should be at the end.
        if let out = ProcessInfo.processInfo.environment["ART_OUT"] {
            try model.text.write(to: URL(fileURLWithPath: out + "/moving.usda"))
            let mesh = s.document.meshes[worm]!, end = s.document.scene.posed(at: 1), m = end[worm]!.skeleton!.matrices
            let v = mesh.positions.indices.max { mesh.positions[$0].y < mesh.positions[$1].y }!
            let at = end.worldMatrix(of: worm).transformPoint(skin.move(mesh.positions[v], v, by: m))
            try "\(mesh.savedIndex[v]) \(at.x) \(at.y) \(at.z)".write(toFile: out + "/moving.txt", atomically: true, encoding: .utf8)
        }
        // Without motion nothing about time is written.
        s.activeID = worm
        s.clearMotion()
        s.activeID = ball.id
        s.clearMotion()
        #expect(!String(decoding: USDWriter.model(USDWriter.parts(of: s.document), name: "T").text, as: UTF8.self).contains("timeSamples"))
    }

    private func boned(_ scale: Vec3 = .one) throws -> SculptSession {
        let document = ArtDocument(shape: .tube, detail: 24), session = SculptSession(document: document)
        session.viewport = Viewport(size: Vec2(400, 800))
        let id = session.activeID
        var scene = document.scene
        let low = Skeleton.Bone(head: Vec3(0, -0.9, 0), tail: Vec3(0, 0, 0))
        scene[id]!.skeleton = Skeleton(bones: [low, .init(parent: low.id, head: Vec3(0, 0, 0), tail: Vec3(0, 0.9, 0))])
        scene[id]!.transform.scale = scale
        document.preview(scene)
        return session
    }

    @Test(arguments: ReadyMove.allCases) func nothingSplitsInTwoOnItsWay(move: ReadyMove) throws {
        let session = try boned()
        session.mode = .animate
        session.add(move)
        for i in 0...20 { #expect(session.document.scene.posed(at: 0.1 * Double(i)).places(of: session.activeID).count == 1) }
        // By hand too, while the finger is still down and after.
        session.clearMotion()
        session.animateTool = .move
        session.setTime(1)
        let p = try #require(session.camera.project(.zero, session.viewport))
        session.touchBegan(.init(id: 1, point: p, time: 0))
        for i in 1...20 { session.touchMoved(.init(id: 1, point: p + Vec2(Float(i) * 5, 0), time: 0.1 + Double(i) / 60)) }
        #expect(abs(session.document.scene.worldMatrix(of: session.activeID).c3.x) > 0.1)
        #expect(session.document.scene.places(of: session.activeID).count == 1)
        session.touchEnded(.init(id: 1, point: p + Vec2(100, 0), time: 1))
        #expect(session.keyTimes == [0, 1] && session.document.scene.places(of: session.activeID).count == 1)
        session.undo()
        #expect(session.motion.isEmpty && session.document.scene.places(of: session.activeID).count == 1)
    }

    @Test func undoingWhatPlaysStopsIt() throws {
        let session = try boned()
        session.mode = .animate
        session.add(.hop)
        #expect(session.isPlaying)
        session.undo()
        #expect(!session.isPlaying)
        session.add(.hop)
        session.clearMotion()
        #expect(!session.isPlaying)
    }

    @Test func bonesGrowWithTheirShape() throws {
        let session = try boned(Vec3(1, 2, 1)), id = session.activeID
        session.mode = .animate
        session.add(.hop)
        session.mode = .sculpt
        let before = session.sceneBounds
        session.evenOutScale()
        let object = try #require(session.document.scene[id])
        #expect(object.transform.scale == .one && object.skeleton?.bones[1].tail == Vec3(0, 1.8, 0))
        #expect((session.sceneBounds.max - before.max).length < 1e-4)
        #expect(session.motion[id]!.keys.allSatisfy { abs($0.transform.scale.y - 1) < 0.25 })
    }

    @Test func aReadyMoveKeepsTheBendsPosedByHand() throws {
        let session = try boned(), id = session.activeID
        session.mode = .animate
        var scene = session.document.scene
        let bone = scene[id]!.skeleton!.bones[1].id, turn = Quat(angle: 0.7, axis: Vec3(1, 0, 0))
        scene.motion[id] = .init(object: id, keys: [
            .init(time: 0, transform: scene[id]!.transform), .init(time: 1.3, transform: scene[id]!.transform, turns: [bone: turn]),
        ])
        session.document.perform(.scene(scene))
        session.add(.spin)
        let pose = try #require(session.motion[id]?.pose(at: 1.3))
        #expect(abs(pose.turns[bone]!.dot(turn)) > 0.9999)
        #expect(abs(pose.transform.rotation.dot(scene[id]!.transform.rotation)) < 0.9)
    }

    @Test func aCreatureThatGetsAHatKeepsItsBonesAndMoves() throws {
        for joins in [false, true] {
            let session = try boned(Vec3(1.5, 1.5, 1.5)), id = session.activeID
            var scene = session.document.scene
            scene[id]!.transform.position = Vec3(0, 1, 0)
            session.document.preview(scene)
            session.mode = .animate
            session.add(.sway)
            session.togglePlay()
            let bone = try #require(scene[id]?.skeleton?.bones[1])
            let old = session.document.scene.posed(at: 0.5).worldMatrix(of: id).transformPoint(bone.tail)
            session.add(.ball, mesh: SculptMesh(StartingShape.ball.makeMesh(detail: 8)))
            #expect(!session.gatheringLosesMotion)
            if joins {
                session.pick(at: session.camera.project(Vec3(0, 0.6, 0), session.viewport)!)
                session.beginJoining()
                let plan = try #require(session.planJoin())
                #expect(session.finishJoin(plan, with: try #require(plan.build())))
            } else {
                let plan = try #require(session.planGather())
                #expect(session.finishGather(plan, with: plan.build()))
            }
            let new = session.activeID
            #expect(session.motion.tracks.map(\.object) == [new])
            let moved = try #require(session.document.scene[new]?.skeleton?.bones[1])
            let now = session.document.scene.posed(at: 0.5).worldMatrix(of: new).transformPoint(moved.tail)
            #expect((now - old).length < 1e-3, "\(joins) \(now) \(old)")
        }
    }

    @Test func whatComesFromElsewhereLandsAtRest() throws {
        let session = try boned(), id = session.activeID
        session.mode = .animate
        session.add(.float)
        session.setTime(1)
        session.changingAtRest {
            var scene = session.document.scene
            #expect(abs(scene[id]!.transform.position.y) < 1e-6)
            scene[id]!.transform.position = Vec3(0, 0, 2)
            session.document.perform(.scene(scene))
        }
        #expect(session.document.scene[id]!.transform.position.y > 0.1)
        #expect(abs(session.document.scene[id]!.transform.position.z - 2) < 1e-5)
    }

    @Test func aPosedPieceIsPlacedAsItIsPosed() throws {
        let session = try boned(), id = session.activeID
        var scene = session.document.scene
        scene.motion[id] = .init(object: id, keys: [
            .init(time: 0, transform: scene[id]!.transform, turns: [scene[id]!.skeleton!.bones[1].id: Quat(angle: .pi / 2, axis: Vec3(0, 0, 1))]),
        ])
        session.document.perform(.scene(scene))
        let box = try #require(USDWriter.gatheredAsPosed(session.document)).bounds
        #expect(box.min.x < -0.95 && box.max.y < 0.9)
    }

    @Test func wallsStayOutOfIt() {
        let session = SculptSession(document: ArtDocument(scene: Scene(floor: 0)))
        session.viewport = Viewport(size: Vec2(400, 800))
        func make(_ s: StartingShape) -> SculptMesh { SculptMesh(s.makeMesh(detail: 6)) }
        session.addRoom(floor: make(.slab), back: make(.wall), side: make(.wall))
        session.mode = .animate
        #expect(!session.canPose(at: session.viewport.center))
        session.add(.spin)
        #expect(session.motion.isEmpty)
    }

    @Test func aSceneShowsTheMomentThatWasChosen() {
        let document = ArtDocument(shape: .ball, detail: 20), session = SculptSession(document: document)
        session.viewport = Viewport(size: Vec2(400, 800))
        session.mode = .animate
        session.add(.hop)
        session.togglePlay()
        session.setTime(1)
        let high = session.sceneBounds.center.y, low = session.restingBounds.center.y
        #expect(high > low + 0.5)
        session.mode = .scene
        #expect(session.sceneBounds.center.y == high)
        // Setting up a light there must not take the movement along with it.
        let before = session.motion
        #expect(session.addLamp())
        #expect(session.motion == before)
        session.mode = .shapes
        #expect(abs(session.sceneBounds.center.y - low) < 1e-5)
        #expect(session.motion == before)
        #expect(session.motionBounds.max.y > session.restingBounds.max.y + 0.5)

        let shown = session.showing(moment: 1) { session.document.scene.objects[0].transform.position.y }
        #expect(shown > document.scene.objects[0].transform.position.y + 0.5)
    }

    @Test func aStretchedSketchKeepsItsStretchWithBonesIn() async throws {
        let s = SculptSession(document: ArtDocument(), camera: OrbitCamera(distance: 9, yaw: 0, pitch: 0))
        s.viewport = Viewport(size: Vec2(402, 874))
        s.mode = .draw
        s.penRadius = 20
        drag(s, Vec2(200, 560), Vec2(200, 360))
        let id = s.activeID
        guard case .drawing = s.document.scene[id]?.content else { Issue.record("It should be a drawing"); return }
        var scene = s.document.scene
        scene[id]?.transform.scale = Vec3(1, 1.5, 1)
        s.document.perform(.scene(scene))
        let tall = s.bounds { $0 == id }.size.y
        s.mode = .animate
        s.animateTool = .bones
        drag(s, Vec2(200, 520), Vec2(200, 400), at: 5)
        #expect(s.activeObject?.skeleton?.bones.count == 1)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        s.setTime(1)
        try await ArtStore(folder: folder).save(ArtStore.snapshot(of: s.document, camera: s.camera, time: s.time))
        let loaded = try #require(try await ArtStore(folder: folder).load())
        let again = SculptSession(document: loaded.makeDocument(), camera: loaded.camera, time: loaded.time)
        #expect(abs(again.bounds { $0 == id }.size.y - tall) < tall * 0.02)
        #expect(again.time == 1)
    }

    @Test func playingAlwaysShowsSomethingMoving() {
        let s = session()
        s.add(.hop)
        s.add(.spin)
        #expect(s.isPlaying, "A second one plays too")
        s.togglePlay()
        s.animateTool = .bones
        s.togglePlay()
        #expect(s.isPlaying && s.animateTool == .move)
        s.togglePlay()
        s.clearMotion()
        // Two poses, then one of them is taken back while it plays.
        s.setTime(0)
        s.addPose()
        s.setTime(1)
        drag(s, screen(s, place(s).position), screen(s, place(s).position) + Vec2(60, 0), at: 10)
        s.togglePlay()
        #expect(s.isPlaying)
        s.undo()
        #expect(!s.isPlaying && !s.tick(time: 20))
    }

    @Test func whatPlaysIsRememberedFromWhereItBegan() {
        let s = session()
        s.add(.hop)
        for i in 0...10 { s.tick(time: 30 + Double(i) * 0.05) }
        #expect(s.time > 0.2 && s.chosenTime == 0)
        s.togglePlay()
        #expect(s.chosenTime == s.time && s.time > 0.2)
    }

    @Test func aBodyWithBonesStaysInHand() throws {
        let s = try boned()
        s.mode = .animate
        s.animateTool = .bones
        s.touchBegan(.init(id: 1, point: Vec2(20, 150), time: 5))
        s.touchEnded(.init(id: 1, point: Vec2(20, 150), time: 5.05))
        s.tick(time: 6)
        #expect(s.isPicked)
    }

    @Test func undoingALengthNeverLeavesTheTimePastTheEnd() {
        let s = session()
        s.add(.float)
        s.togglePlay()
        let was = s.motion.duration
        s.setDuration(10)
        s.setTime(9)
        s.undo()
        #expect(s.motion.duration == was && s.time <= was)
    }

    @Test func takingOutTheFirstPoseNeverMakesATwin() {
        let s = session()
        s.setTime(1)
        drag(s, screen(s, .zero), screen(s, .zero) + Vec2(80, 0))
        #expect(s.keyTimes.count == 2 && !s.document.scene.isPair(s.activeID))
        s.setTime(0)
        s.removePose()
        #expect(s.keyTimes == [1] && s.document.scene.places(of: s.activeID).count == 1)
        s.undo()
        #expect(s.activeObject?.mirrors == true && s.keyTimes.count == 2)
    }

    @Test func outsideOfAnimatingATwinShowsWhileItIsDragged() {
        let s = session()
        s.add(.float)
        s.togglePlay()
        s.mode = .shapes
        let from = screen(s, .zero)
        s.touchBegan(.init(id: 1, point: from, time: 0))
        for i in 1...20 {
            s.touchMoved(.init(id: 1, point: from + Vec2(Float(i) * 6, 0), time: Double(i) * 0.016))
            s.tick(time: Double(i) * 0.016)
        }
        #expect(s.isMoving && s.document.scene.places(of: s.activeID).count == 2)
        let shown = s.document.scene
        s.touchEnded(.init(id: 1, point: from + Vec2(120, 0), time: 0.4))
        #expect(s.document.scene == shown)
    }

    @Test func bonesCanBeDrawnOnEitherOfAPair() {
        let s = session()
        var scene = s.document.scene
        scene[s.activeID]?.transform.position = Vec3(1.2, 0, 0)
        s.document.perform(.scene(scene))
        s.animateTool = .bones
        // The one on the other side.
        drag(s, screen(s, Vec3(-1.2, -0.5, 0)), screen(s, Vec3(-1.5, 0.5, 0)))
        let bone = s.activeObject?.skeleton?.bones.first
        #expect(bone != nil && abs(bone!.tail.x - 0.3) < 0.1 && abs(bone!.head.y + 0.5) < 0.1)
        #expect(s.boneLines.count == 2)
    }

    @Test func joiningKeepsTheOneThingThatMoves() throws {
        let s = session()
        s.add(.hop)
        s.togglePlay()
        s.mode = .shapes
        let mover = s.activeID
        s.add(StartingShape.ball, mesh: SculptMesh(StartingShape.ball.makeMesh(detail: 12)))
        #expect(s.activeID != mover && s.motion[s.activeID] == nil)
        s.beginJoining()
        let plan = try #require(s.planJoin())
        #expect(plan.objects.count == 2 && !s.joiningLosesMotion(plan))
        #expect(s.finishJoin(plan, with: SculptMesh(StartingShape.ball.makeMesh(detail: 12))))
        #expect(s.motion[s.activeID]?.keys.count == 7)
    }

    @Test func motionAndBonesAreSaved() async throws {
        let s = worm()
        s.animateTool = .pose
        s.setTime(1)
        drag(s, screen(s, Vec3(0, 2.6, 0)), screen(s, Vec3(1.4, 1.9, 0)), at: 8)
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try await ArtStore(folder: folder).save(ArtStore.snapshot(of: s.document, camera: s.camera))
        let back = try await ArtStore(folder: folder).load()!.makeDocument()
        #expect(back.scene == s.document.scene.atRest && back.scene.motion.tracks[0].keys[1].turns.isEmpty == false)
        // A piece from before there were bones still opens.
        let old = #"{"time":1,"transform":{"position":[0,0,0],"rotation":{"x":0,"y":0,"z":0,"w":1},"scale":[1,1,1]}}"#
        #expect((try? JSONDecoder().decode(Motion.Key.self, from: Data(old.utf8))) != nil)
    }
}
