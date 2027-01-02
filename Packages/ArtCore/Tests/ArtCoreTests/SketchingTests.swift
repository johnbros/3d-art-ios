import Foundation
import Testing

@testable import ArtCore

@Suite struct SketchingTests {
    private func session(_ shape: StartingShape? = .ball) -> SculptSession {
        let document = shape.map { ArtDocument(shape: $0, detail: 24) } ?? ArtDocument()
        let s = SculptSession(document: document, camera: OrbitCamera(distance: 7, yaw: 0, pitch: 0))
        s.viewport = phone
        s.mode = .draw
        s.mirror = false
        return s
    }

    private func draw(_ s: SculptSession, _ points: [Vec2], hold: Double = 0) {
        var time = 1.0
        s.touchBegan(.init(id: 1, point: points[0], time: time))
        for p in points.dropFirst() {
            time += 0.016
            s.touchMoved(.init(id: 1, point: p, time: time))
            s.tick(time: time)
        }
        if hold > 0 {
            s.tick(time: time + 0.01)
            time += hold
            s.tick(time: time)
        }
        s.touchEnded(.init(id: 1, point: points.last!, time: time))
        s.tick(time: time + 1)
    }

    private func line(_ a: Vec2, _ b: Vec2) -> [Vec2] { (0...30).map { a + (b - a) * (Float($0) / 30) } }
    private func screen(_ s: SculptSession, _ p: Vec3) -> Vec2 { s.camera.project(p, phone)! }
    private func lines(_ s: SculptSession) -> [Drawing.Line] {
        s.document.scene.objects.flatMap { object -> [Drawing.Line] in
            if case .drawing(let d) = object.content { d.lines } else { [] }
        }
    }

    @Test func aLineOnASurfaceStaysOnIt() {
        let s = session()
        draw(s, line(screen(s, Vec3(-0.5, 0.3, 0.8)), screen(s, Vec3(0.5, 0.3, 0.8))))
        let drawn = lines(s)
        #expect(drawn.count == 1)
        for p in drawn[0].points { #expect(abs(p.position.length - 1) < p.radius, "\(p.position.length)") }
        #expect(s.document.scene.objects.count == 2 && s.lineMesh == nil)
        // The next goes into the same sketch.
        draw(s, line(screen(s, Vec3(-0.5, 0, 0.9)), screen(s, Vec3(0.5, 0, 0.9))))
        #expect(s.document.scene.objects.count == 2 && lines(s).count == 2)
        s.undo()
        #expect(lines(s).count == 1)
        s.undo()
        #expect(s.document.scene.objects.count == 1 && s.document.meshes.count == 1)
    }

    @Test func aLineCanLeaveTheSurfaceLikeAWhisker() {
        let s = session()
        draw(s, line(screen(s, Vec3(0.3, 0, 0.9)), phone.center + Vec2(190, 0)))
        let points = lines(s)[0].points
        #expect(abs(points.first!.position.length - 1) < 0.05)
        #expect(points.last!.position.length > 1.2)
        // No jump where it comes off.
        for (a, b) in zip(points, points.dropFirst()) { #expect((a.position - b.position).length < 1.2) }
        // And no kink: seen from above it never turns sharply.
        let ways = zip(points, points.dropFirst()).map { ($1.position - $0.position).normalized() }
        for (a, b) in zip(ways, ways.dropFirst()) { #expect(a.dot(b) > 0.75, "\(a) \(b)") }
        // It stays in front of the ball.
        for p in points { #expect(p.position.length > 0.98) }
    }

    @Test func aLineOverTheEdgeAndBackHasNoSpike() {
        let s = session()
        let out = screen(s, Vec3(0.3, 0, 0.95)), far = phone.center + Vec2(175, 0), back = screen(s, Vec3(0.3, 0.4, 0.85))
        draw(s, line(out, far) + line(far, back))
        let points = lines(s)[0].points
        #expect(abs(points.last!.position.length - 1) < 0.05)
        for (a, b) in zip(points, points.dropFirst()) {
            let way = b.position - a.position, across = Vec3(way.x, way.y, 0).length
            #expect(abs(way.z) < max(across, 0.02) * 3, "\(a.position) \(b.position)")
        }
    }

    @Test func aLineOnAFlatTopStaysOnItUpToTheEdge() {
        let s = session(.block)
        s.camera = OrbitCamera(distance: 7, yaw: 0, pitch: 0.35)
        let box = s.sceneBounds, top = box.max.y
        let from = screen(s, Vec3(0.1, top, box.max.z * 0.7)), to = screen(s, Vec3(0.1, top, box.min.z * 0.85))
        draw(s, line(from, to + Vec2(0, -30)))
        let flat = lines(s)[0].points.filter { abs($0.position.y - top) < 0.03 }
        #expect(flat.first!.position.z > 0.5 && flat.last!.position.z < -0.6, "\(flat.last!.position)")
    }

    @Test func fromAboveALineLiesFlatOnTheFloor() {
        let s = SculptSession(document: ArtDocument(scene: Scene(floor: 0)), camera: OrbitCamera(distance: 12, yaw: 0, pitch: 1))
        s.viewport = phone
        s.mirror = false
        s.mode = .draw
        draw(s, line(Vec2(200, 600), Vec2(200, 120)))
        let near = lines(s)[0].points.filter { $0.position.z > -10 }
        #expect(!near.isEmpty && near.allSatisfy { $0.position.y < 0.05 })
    }

    @Test func fromTheSideALineStandsUpFromTheFloor() {
        let s = place()
        draw(s, line(Vec2(200, 600), Vec2(230, 300)))
        let points = lines(s)[0].points, foot = points[0].position
        #expect(abs(foot.y) < 0.05 && points.last!.position.y > 2)
        for p in points { #expect(abs(p.position.z - foot.z) < 1e-3, "\(p.position)") }
        // Begun at the top, it stands on its lower end all the same, and never goes underground.
        draw(s, line(Vec2(100, 300), Vec2(90, 640)))
        let other = lines(s)[1].points
        #expect(abs(other.last!.position.y) < 0.05 && other.first!.position.y > 2)
        for p in other { #expect(p.position.y > -0.05 && abs(p.position.z - other[0].position.z) < 1e-3) }
        #expect((screen(s, other[0].position) - Vec2(100, 300)).length < 2)
    }

    @Test func somethingFlatDrawnOnTheFloorLiesThere() {
        let s = place()
        draw(s, line(Vec2(120, 560), Vec2(280, 530)))
        #expect(lines(s)[0].points.allSatisfy { abs($0.position.y) < 0.1 })
        // A puddle, as it looks from here.
        draw(s, (0...60).map { Vec2(200 + 90 * cos(Float($0) / 60 * 2 * .pi), 680 + 30 * sin(Float($0) / 60 * 2 * .pi)) })
        #expect(lines(s)[1].points.allSatisfy { abs($0.position.y) < 0.1 })
        // A hoop stands up.
        draw(s, (0...60).map { Vec2(320 + 50 * cos(Float($0) / 60 * 2 * .pi), 640 + 50 * sin(Float($0) / 60 * 2 * .pi)) })
        let hoop = lines(s)[2].points.map(\.position.y)
        #expect(hoop.max()! > 0.8 && abs(hoop.min()!) < 0.1, "\(hoop.max()!) \(hoop.min()!)")
    }

    private func circle(_ c: Vec2, _ r: Float) -> [Vec2] {
        (0...60).map { c + Vec2(cos(Float($0) / 60 * 2 * .pi - .pi / 2), sin(Float($0) / 60 * 2 * .pi - .pi / 2)) * r }
    }

    @Test func aPersonDrawnHeadFirstStandsInOnePiece() {
        let s = place()
        draw(s, circle(Vec2(200, 400), 25))
        let alone = lines(s)[0].points[0].position
        draw(s, line(Vec2(201, 428), Vec2(200, 600)))
        draw(s, line(Vec2(200, 480), Vec2(250, 470)))
        let drawn = lines(s)
        let foot = drawn[1].points.last!.position
        #expect(abs(foot.y) < 0.05 && alone.z < foot.z - 2)
        for l in drawn { for p in l.points { #expect(abs(p.position.z - foot.z) < 1e-2, "\(p.position.z) \(foot.z)") } }
        // The head still looks the same.
        #expect(abs(screen(s, drawn[0].points[0].position).y - 375) < 2)
        // Taking the body back takes the head back to where it was.
        s.undo(); s.undo()
        #expect((lines(s)[0].points[0].position - alone).length < 1e-4)
    }

    @Test func aPuffedHeadComesAlongToo() throws {
        let s = place()
        s.pen = .puff
        draw(s, circle(Vec2(200, 400), 25))
        let plan = try #require(s.takePuff()), built = try #require(plan.build())
        s.finishPuff(plan, with: built)
        let head = s.activeID
        s.pen = .line
        // An eye first, which sits on the head and goes with it.
        draw(s, line(Vec2(195, 398), Vec2(205, 398)))
        draw(s, line(Vec2(200, 430), Vec2(200, 600)))
        let foot = lines(s)[1].points.last!.position, at = s.bounds { $0 == head }.center
        #expect(abs(at.z - foot.z) < 0.1 && (screen(s, at) - Vec2(200, 400)).length < 4, "\(at) \(foot)")
        #expect(abs(lines(s)[0].points[0].position.z - at.z) < 0.5)
        // Pushing the body keeps the head where it has come to.
        s.steer(by: 10)
        s.endSteering()
        #expect((s.bounds { $0 == head }.center - at).length < 1e-3 && lines(s).count == 2)
    }

    @Test func aBodyDrawnUpToTheHeadBringsItNearer() {
        let s = place()
        draw(s, circle(Vec2(200, 400), 25))
        draw(s, line(Vec2(200, 600), Vec2(200, 428)))
        let z = lines(s)[1].points[0].position.z
        for l in lines(s) { for p in l.points { #expect(abs(p.position.z - z) < 1e-2) } }
    }

    @Test func aBodyDrawnAgainAfterUndoStillTakesTheHeadAlong() {
        let s = place()
        draw(s, circle(Vec2(200, 400), 25))
        draw(s, line(Vec2(201, 428), Vec2(200, 560)))
        s.undo()
        draw(s, line(Vec2(201, 428), Vec2(200, 600)))
        let z = lines(s)[1].points[0].position.z
        #expect(lines(s).count == 2)
        for l in lines(s) { for p in l.points { #expect(abs(p.position.z - z) < 1e-2) } }
    }

    @Test func aCloudInBetweenStaysInTheSky() throws {
        let s = place()
        draw(s, circle(Vec2(200, 400), 25))
        s.pen = .puff
        draw(s, circle(Vec2(320, 90), 30))
        let plan = try #require(s.takePuff()), built = try #require(plan.build())
        s.finishPuff(plan, with: built)
        let cloud = s.activeID, before = s.bounds { $0 == cloud }
        s.pen = .line
        draw(s, line(Vec2(201, 428), Vec2(200, 600)))
        #expect(s.bounds { $0 == cloud } == before)
        let z = lines(s)[1].points[0].position.z
        #expect(abs(lines(s)[0].points[0].position.z - z) < 1e-2)
    }

    @Test func aLineThatGoesUpPastTheHorizonIsKeptWhole() {
        let s = place()
        s.camera.pitch = 0.2
        draw(s, line(Vec2(60, 420), Vec2(300, 414)) + line(Vec2(300, 414), Vec2(310, 60)))
        #expect(abs(screen(s, lines(s)[0].points.last!.position).y - 60) < 6)
        #expect(lines(s)[0].points.allSatisfy { $0.position.y > -0.1 })
    }

    @Test func aStraightLineStandsWhereItsOwnLowerEndIs() {
        let s = place()
        s.touchBegan(.init(id: 1, point: Vec2(200, 560), time: 1))
        var time = 1.0
        func go(_ a: Vec2, _ b: Vec2) {
            for p in line(a, b) {
                time += 0.016
                s.touchMoved(.init(id: 1, point: p, time: time))
                s.tick(time: time)
            }
        }
        go(Vec2(200, 560), Vec2(205, 680))
        time += 0.01; s.tick(time: time)
        time += 0.7; s.tick(time: time)
        #expect(s.line!.isStraight)
        go(Vec2(205, 680), Vec2(210, 300))
        s.touchEnded(.init(id: 1, point: Vec2(210, 300), time: time))
        let points = lines(s)[0].points
        #expect(points.count == 2 && abs(points[0].position.y) < 0.05 && points[1].position.y > 2)
    }

    @Test func turningTheViewLeavesWhatIsDrawnWhereItIs() {
        let s = place()
        draw(s, line(Vec2(330, 560), Vec2(330, 400)))
        s.touchBegan(.init(id: 1, point: Vec2(120, 600), time: 1))
        var time = 1.0
        for i in 1...20 {
            time += 0.016
            s.touchMoved(.init(id: 1, point: Vec2(120, 600 - Float(i) * 6), time: time))
            s.tick(time: time)
        }
        let begun = s.line!.places[0].position
        for _ in 0..<10 { s.turn(by: Vec2(5, 0)); time += 0.016; s.tick(time: time) }
        for i in 1...30 {
            time += 0.016
            s.touchMoved(.init(id: 1, point: Vec2(120 + Float(i) * 7, 480), time: time))
            s.tick(time: time)
        }
        s.touchEnded(.init(id: 1, point: Vec2(330, 480), time: time))
        #expect((lines(s)[1].points[0].position - begun).length < 0.02)
        for p in lines(s)[1].points { #expect(p.position.length < 30) }
    }

    @Test func aPuffStandsOnItsLowestPoint() throws {
        let s = place()
        s.pen = .puff
        draw(s, (0...40).map { Vec2(200 + 40 * cos(Float($0) / 40 * 2 * .pi), 480 + 70 * sin(Float($0) / 40 * 2 * .pi)) })
        let plan = try #require(s.takePuff()), built = try #require(plan.build())
        s.finishPuff(plan, with: built)
        #expect(abs(s.sceneBounds.min.y) < 0.15, "\(s.sceneBounds.min.y)")
    }

    @Test func aDrawingInTheAirGoesOnAtTheSameDepthAndANewOneStandsElsewhere() {
        let s = place()
        draw(s, line(Vec2(200, 600), Vec2(200, 420)))
        let depth = lines(s)[0].points[0].position.z
        // A head above the body, with only floor far behind it.
        draw(s, (0...30).map { Vec2(200 + 25 * cos(Float($0) / 30 * 2 * .pi), 380 + 25 * sin(Float($0) / 30 * 2 * .pi)) })
        for p in lines(s)[1].points { #expect(abs(p.position.z - depth) < 1e-3) }
        // Another one farther back, and one right beside the first one's foot.
        draw(s, line(Vec2(330, 480), Vec2(330, 380)))
        #expect(abs(lines(s)[2].points[0].position.y) < 0.05 && lines(s)[2].points[0].position.z < depth - 1)
        draw(s, line(Vec2(160, 598), Vec2(150, 560)))
        #expect(abs(lines(s)[3].points[0].position.y) < 0.05)
    }

    private func place() -> SculptSession {
        let s = SculptSession(document: ArtDocument(scene: Scene(floor: 0)), camera: OrbitCamera(distance: 12, yaw: 0, pitch: 0.42))
        s.viewport = phone
        s.mirror = false
        s.mode = .draw
        return s
    }

    @Test func aLineGoesOverWhatSticksOutOfItsPane() {
        let s = session()
        // From the air on the left, over the ball, and out into the air again.
        draw(s, line(phone.center + Vec2(-195, 0), phone.center + Vec2(195, 0)))
        let points = lines(s)[0].points
        #expect(points.map(\.position.z).max()! > 0.95)
        #expect(abs(points.first!.position.z) < 0.02 && abs(points.last!.position.z) < 0.02)
        for p in points { #expect(p.position.length > 0.97) }
    }

    @Test func aLinePassesBehindWhatStandsInFront() {
        let s = session()
        s.drawDepth = Vec3(0, 0, -3)
        draw(s, line(phone.center + Vec2(-195, 0), phone.center + Vec2(195, 0)))
        #expect(lines(s)[0].points.allSatisfy { abs($0.position.z + 3) < 1e-3 })
    }

    @Test func endsThatTouchMeet() {
        let s = session(nil)
        s.drawDepth = Vec3(0, 0, -1)
        draw(s, line(Vec2(300, 300), Vec2(300, 500)))
        // One that starts far from it at another depth, and ends on it.
        s.linesStick = true
        s.drawDepth = Vec3(0, 0, 1)
        draw(s, line(Vec2(100, 400), Vec2(298, 400)))
        let end = lines(s)[1].points.last!.position
        #expect(abs(end.z + 1) < 0.02, "\(end)")
        #expect((screen(s, lines(s)[1].points.first!.position) - Vec2(100, 400)).length < 1)
    }

    @Test func aRopeSlopesFromOneThingToAnotherThatIsNearer() {
        let far = SceneObject(name: "Far", transform: Transform(position: Vec3(-1, 0, -2), scale: Vec3(repeating: 0.5)), mirrors: false, content: .mesh)
        let near = SceneObject(name: "Near", transform: Transform(position: Vec3(0.8, 0, 1), scale: Vec3(repeating: 0.5)), mirrors: false, content: .mesh)
        let ball = StartingShape.ball.makeMesh(detail: 24)
        let s = SculptSession(
            document: ArtDocument(scene: Scene(objects: [far, near]), meshes: [far.id: SculptMesh(ball), near.id: SculptMesh(ball)]),
            camera: OrbitCamera(distance: 7, yaw: 0, pitch: 0))
        s.viewport = phone
        s.mirror = false
        s.mode = .draw
        draw(s, line(screen(s, Vec3(-1, 0, -1.5)), screen(s, Vec3(0.8, 0, 1.5))))
        let points = lines(s)[0].points
        #expect(points.first!.position.z < -1.4 && points.last!.position.z > 1.4)
        for (a, b) in zip(points, points.dropFirst()) {
            let way = b.position - a.position
            #expect(abs(way.z) < 6 * max(0.02, abs(way.x)), "\(a.position) \(b.position)")
        }
    }

    @Test func aRopeStaysInTheAirInFrontOfWhatIsFarBehind() {
        let s = place()
        s.add(.ball, mesh: SculptMesh(StartingShape.ball.makeMesh(detail: 24)))
        s.mode = .draw
        let middle = s.activeObject!.transform.position, at = screen(s, middle)
        // From the ball across nothing but distant floor.
        draw(s, line(at, Vec2(385, at.y - 20)))
        for p in lines(s)[0].points { #expect(p.position.z > middle.z - 1.1, "\(p.position)") }
    }

    // MARK: Nearer and farther

    @Test func theLastLineCanBePushedAndStaysOneStep() {
        let s = session(nil)
        draw(s, line(Vec2(80, 300), Vec2(300, 300)))
        draw(s, line(Vec2(80, 400), Vec2(300, 400)))
        #expect(!s.steersNext && s.canSteer)
        for _ in 0..<5 { s.steer(by: 12); s.tick(time: 9) }
        #expect(s.lineMesh != nil && s.glass != nil && s.sideView != nil && s.isStroking)
        s.endSteering()
        #expect(s.lineMesh == nil && lines(s).count == 2 && s.document.stepCount == 2 && !s.steersNext)
        #expect(lines(s)[0].points.allSatisfy { abs($0.position.z) < 1e-3 })
        #expect(lines(s)[1].points.allSatisfy { $0.position.z < -0.3 })
        // The next one in the air goes on there.
        draw(s, line(Vec2(80, 600), Vec2(300, 600)))
        #expect(lines(s)[2].points.allSatisfy { $0.position.z < -0.3 })
        s.undo(); s.undo(); s.undo()
        #expect(s.document.scene.objects.isEmpty && s.steersNext)
    }

    @Test func aFirstLineCanBePushedToo() {
        let s = session(nil)
        draw(s, line(Vec2(80, 300), Vec2(300, 300)))
        s.steer(by: -40)
        #expect(s.document.scene.objects.isEmpty && s.lineMesh != nil)
        s.endSteering()
        #expect(lines(s).count == 1 && lines(s)[0].points[0].position.z > 0.15 && s.document.stepCount == 1)
    }

    @Test func whereTheNextLineGoesCanBeSetFirst() {
        let s = session()
        #expect(s.steersNext)
        s.steer(by: -250)
        #expect(s.glass != nil && !s.document.canUndo)
        s.endSteering()
        #expect(!s.linesStick)
        // It goes on showing where that is, without keeping the phone busy, until a line is there.
        s.tick(time: 1); s.tick(time: 9)
        #expect(!s.tick(time: 10) && s.showsNext && !s.isNextHidden && s.glass!.isWide && s.sideView != nil)
        #expect(s.glass!.tip.z > 1.2 && s.steeredPlace == s.glass!.tip)
        // In front of the ball, and not on it.
        draw(s, line(phone.center + Vec2(-60, 0), phone.center + Vec2(60, 0)))
        let z = lines(s)[0].points[0].position.z
        #expect(!s.showsNext && abs(s.steeredPlace!.z - z) < 1e-3)
        #expect(z > 1.2 && lines(s)[0].points.allSatisfy { abs($0.position.z - z) < 1e-3 })
        // With a line there, it can still be told to leave that alone.
        s.steersNext = true
        s.steer(by: 50)
        s.endSteering()
        #expect(lines(s)[0].points[0].position.z == z)
        draw(s, line(phone.center + Vec2(-60, 90), phone.center + Vec2(60, 90)))
        #expect(lines(s)[1].points[0].position.z < z - 0.2 && !s.steersNext)
    }

    @Test func itSaysWhenTheNextLineWouldBeOutOfSight() {
        let s = session()
        s.steersNext = true
        // On the ball, lines stick to it.
        #expect(s.showsNext && !s.isNextHidden && s.linesStick)
        s.steer(by: -2)
        s.endSteering()
        #expect(s.isNextHidden)
        // Turning the view brings its picture from the side along.
        s.tick(time: 1)
        let before = s.sideView!
        s.camera.yaw = 0.8
        #expect(s.tick(time: 2) && s.sideView! != before && !s.tick(time: 3))
        // Back to lines that stick, and there is nothing to show.
        s.linesStick = true
        #expect(!s.showsNext && !s.isNextHidden)
        s.tick(time: 4); s.tick(time: 6)
        #expect(s.sideView == nil)
    }

    @Test func theOtherThumbTakesALineAwayOrCloser() {
        let s = session(nil)
        s.touchBegan(.init(id: 1, point: Vec2(100, 400), time: 1))
        for i in 1...40 {
            let t = 1 + Double(i) * 0.016
            s.touchMoved(.init(id: 1, point: Vec2(100 + Float(i) * 5, 400), time: t))
            if i > 15 { s.steer(by: -4) }
            s.tick(time: t)
        }
        s.touchEnded(.init(id: 1, point: Vec2(300, 400), time: 2))
        s.endSteering()
        let points = lines(s)[0].points
        #expect(abs(points.first!.position.z) < 1e-3 && points.last!.position.z > 0.4)
        #expect((screen(s, points.last!.position) - Vec2(300, 400)).length < 6)
        for (a, b) in zip(points, points.dropFirst()) { #expect(b.position.z >= a.position.z - 1e-3) }
    }

    @Test func aPuffCanBePushed() throws {
        let s = session()
        s.pen = .puff
        draw(s, (0...40).map { Vec2(200 + 50 * cos(Float($0) / 40 * 2 * .pi), 180 + 34 * sin(Float($0) / 40 * 2 * .pi)) })
        let plan = try #require(s.takePuff()), built = try #require(plan.build())
        s.finishPuff(plan, with: built)
        let before = s.activeObject!.transform.position
        s.steer(by: 30)
        s.endSteering()
        #expect(s.activeObject!.transform.position.z < before.z - 0.1 && s.canSteer && !s.steersNext)
        // Like a line, it is still the one step it was.
        #expect(s.document.stepCount == 1)
        s.undo()
        #expect(s.document.scene.objects.count == 1)
        s.redo()
        #expect(s.document.scene.objects.last!.transform.position.z < before.z - 0.1)
    }

    @Test func pushingALineUnderWayGoesOnFromWhereItIs() {
        let s = session()
        s.touchBegan(.init(id: 1, point: phone.center + Vec2(-60, 0), time: 1))
        for i in 1...10 { s.touchMoved(.init(id: 1, point: phone.center + Vec2(-60 + Float(i) * 9, 0), time: 1 + Double(i) * 0.016)) }
        let before = s.line!.places.last!.position
        s.steer(by: -1)
        s.touchMoved(.init(id: 1, point: phone.center + Vec2(34, 0), time: 1.3))
        #expect(abs(s.line!.places.last!.position.z - before.z) < 0.05)
    }

    @Test func aPuffInTheMiddleStaysOnePiece() throws {
        let s = session(nil)
        s.mirror = true
        s.pen = .puff
        s.camera.yaw = 0.4
        draw(s, circle(screen(s, .zero), 60))
        let plan = try #require(s.takePuff()), built = try #require(plan.build())
        s.finishPuff(plan, with: built)
        #expect(!s.document.scene.isPair(s.activeID))
        s.showSheet(true)
        let sheet = s.sheet!.center
        s.steer(by: 30)
        s.steer(by: 30)
        s.endSteering()
        #expect(!s.document.scene.isPair(s.activeID) && s.sheet!.center == sheet && s.activeObject!.transform.position.z < -0.1)
    }

    @Test func paperCanBePushedAway() {
        let s = session()
        s.showSheet(true)
        s.tick(time: 0)
        s.tick(time: 10)
        let z = s.sheet!.center.z
        s.steer(by: -100)
        s.endSteering()
        #expect(s.sheet!.center.z > z + 0.3 && s.linesStick)
        // Farther is farther from behind as well.
        s.camera.yaw = .pi
        s.steer(by: 100)
        #expect(s.sheet!.center.z > z + 0.6)
    }

    @Test func aLineOverTheEdgeDoesNotDiveToTheFloorFarBehind() {
        let s = SculptSession(
            document: ArtDocument(scene: Scene(objects: [], floor: 0)), camera: OrbitCamera(distance: 9, yaw: 0, pitch: 0.35))
        s.viewport = phone
        s.mirror = false
        s.add(.ball, mesh: SculptMesh(StartingShape.ball.makeMesh(detail: 24)))
        s.mode = .draw
        let middle = s.activeObject!.transform.position
        let from = screen(s, middle + Vec3(0, 0.3, 0.9)), up = screen(s, middle + Vec3(0, 1.6, 0))
        draw(s, line(from, Vec2(from.x + 10, up.y)))
        let points = lines(s)[0].points
        for p in points { #expect((p.position - middle).length < 2, "\(p.position)") }
    }

    @Test func inEmptySpaceALineFacesTheViewer() {
        let s = session(nil)
        draw(s, line(Vec2(60, 250), Vec2(300, 420)))
        #expect(lines(s).count == 1 && lines(s)[0].points.allSatisfy { abs($0.position.z) < 1e-4 })
        #expect(s.document.meshes.count == 1)
    }

    @Test func restingAtTheEndPullsItStraight() {
        let s = session(nil)
        let wobbly = (0...40).map { Vec2(60 + Float($0) * 6, 300 + 14 * sin(Float($0) * 0.5)) }
        draw(s, wobbly, hold: 0.7)
        #expect(lines(s)[0].points.count == 2)
        #expect(s.snapCount == 1)
    }

    @Test func aStraightLineAcrossABallFromBesideItStaysInFrontOfTheBall() {
        let s = session()
        let left = screen(s, Vec3(-1, 0, 0)) - Vec2(20, 0), right = screen(s, Vec3(1, 0, 0)) + Vec2(20, 0)
        draw(s, line(left, right), hold: 0.7)
        #expect(s.snapCount == 1)
        let points = lines(s)[0].points
        #expect(points.allSatisfy { $0.position.length > 1 - $0.radius }, "\(points.map(\.position.length))")
        #expect(points.contains { $0.position.z > 0.9 })
    }

    @Test func comingBackToTheStartClosesTheLine() {
        let s = session(nil)
        draw(s, (0...60).map { i in
            let a = Float(i) / 60 * 2 * .pi
            return Vec2(200 + 80 * cos(a), 400 + 80 * sin(a))
        })
        #expect(lines(s)[0].isClosed)
        let report = s.mesh!.makeMesh().edgeReport
        #expect(report.borders == 0 && report.flipped == 0)
    }

    @Test func aTapLeavesADotOnBothSides() {
        let s = session()
        s.mirror = true
        s.penColor = PointColor(20, 20, 20, 255)
        let eye = screen(s, Vec3(0.3, 0.3, 0.9))
        s.touchBegan(.init(id: 1, point: eye, time: 1))
        s.touchEnded(.init(id: 1, point: eye, time: 1.05))
        #expect(lines(s).count == 1 && lines(s)[0].isMirrored)
        #expect(s.mesh!.makeMesh().pieceCount == 2)
        #expect(s.mesh!.colors.allSatisfy { $0.x == 20 })
    }

    @Test func erasingCutsALineAndUndoesAsOneStep() {
        let s = session(nil)
        draw(s, line(Vec2(60, 400), Vec2(340, 400)))
        let before = s.document.scene, mesh = s.mesh!
        s.pen = .erase
        draw(s, line(Vec2(200, 340), Vec2(200, 460)))
        #expect(lines(s).count == 2)
        s.undo()
        #expect(s.document.scene == before && s.mesh === mesh)
        s.redo()
        #expect(lines(s).count == 2)
        draw(s, line(Vec2(40, 400), Vec2(360, 400)))
        #expect(s.document.scene.objects.isEmpty && s.document.meshes.isEmpty)
        s.undo()
        #expect(lines(s).count == 2)
    }

    @Test func aTapErasesToo() {
        let s = session(nil)
        draw(s, line(Vec2(60, 400), Vec2(340, 400)))
        s.pen = .erase
        draw(s, [Vec2(200, 401)])
        #expect(lines(s).count == 2)
    }

    @Test func aLongScribbleStaysQuickAndWhole() {
        let s = session(nil)
        s.touchBegan(.init(id: 1, point: Vec2(40, 200), time: 0))
        var time = 0.0
        func scribble(_ rows: Range<Int>) {
            for row in rows {
                for i in 0...60 {
                    time += 0.008
                    let x = Float(row % 2 == 0 ? i : 60 - i)
                    s.touchMoved(.init(id: 1, point: Vec2(40 + x * 5, 200 + Float(row) * 10), time: time))
                    if i % 10 == 0 { s.tick(time: time) }
                }
            }
        }
        scribble(0..<30)
        let shown = s.lineMesh!, box = shown.makeMesh().bounds
        // Most of it is straight, so few of the thousands of places are needed.
        #expect(shown.triangleCount < 20_000, "\(shown.triangleCount)")
        s.touchEnded(.init(id: 1, point: Vec2(40, 490), time: time))
        s.tick(time: time + 1)
        let kept = s.mesh!.makeMesh().bounds
        #expect((kept.center - box.center).length < 0.02 && abs(kept.radius - box.radius) < 0.02)
    }

    @Test func onlyASketchInSightTurnsToClay() {
        let s = session()
        draw(s, line(Vec2(60, 300), Vec2(340, 300)))
        #expect(s.hasSketch)
        var scene = s.document.scene
        scene[s.activeID]!.isLocked = true
        s.document.perform(.scene(scene))
        #expect(!s.hasSketch && s.planClay() == nil)
    }

    @Test func aSketchMadeIntoOneOfAPairKeepsItsLinesWhereTheyAre() throws {
        let s = session(nil)
        draw(s, line(Vec2(230, 300), Vec2(340, 420)))
        var scene = s.document.scene
        scene[s.activeID]!.mirrors = true
        scene[s.activeID]!.transform.position.x = 0.5
        s.document.perform(.scene(scene))
        let twin = s.document.scene.places(of: s.activeID)[1]
        let before = s.mesh!.makeMesh().transformed(by: twin).bounds
        s.mode = .shapes
        s.isOnTwin = true
        s.mirror = false
        let object = try #require(s.activeObject)
        guard case .drawing(let drawing) = object.content else { return #expect(Bool(false)) }
        for mesh in [s.mesh!.makeMesh(), drawing.makeMesh()] {
            let after = mesh.transformed(by: object.transform.matrix).bounds
            #expect((after.center - before.center).length < 1e-4)
        }
    }

    @Test func anOutlineFillsIntoASolidWhereItWasDrawn() throws {
        let s = session()
        s.pen = .puff
        s.penColor = PointColor(200, 50, 40, 255)
        let c = screen(s, Vec3(0.5, 0.9, 0.3))
        draw(s, (0...40).map { i in
            let a = Float(i) / 40 * 2 * .pi
            return c + Vec2(50 * cos(a), 34 * sin(a))
        })
        let plan = try #require(s.takePuff()), built = try #require(plan.build())
        #expect(s.takePuff() == nil)
        s.finishPuff(plan, with: built)
        let box = s.bounds { $0 == s.activeID }, at = screen(s, box.center)
        #expect((at - c).length < 4, "\(at) \(c)")
        #expect(built.mesh.makeMesh().volume > 0 && built.mesh.colors.allSatisfy { $0.x == 200 })
        s.undo()
        #expect(s.document.scene.objects.count == 1)
    }

    @Test func aMirroredOutlineAcrossTheMiddleComesOutAlike() throws {
        let s = session(nil)
        s.mirror = true
        s.pen = .puff
        // Lopsided on purpose.
        draw(s, (0...40).map { i in
            let a = Float(i) / 40 * 2 * .pi
            return phone.center + Vec2(12 + 90 * cos(a), 60 * sin(a) + 20 * cos(a))
        })
        let plan = try #require(s.takePuff()), built = try #require(plan.build())
        s.finishPuff(plan, with: built)
        let b = s.bounds { $0 == s.activeID }
        #expect(abs(b.min.x + b.max.x) < 0.01 && !s.document.scene.isPair(s.activeID))
        #expect(built.mesh.makeMesh().edgeReport.borders == 0)
    }

    @Test func aSheetKeepsLinesFlat() {
        let s = session()
        s.camera.yaw = 0.4
        s.camera.pitch = 0.2
        s.showSheet(true)
        s.tick(time: 0)
        s.tick(time: 10)
        #expect(s.camera.yaw == 0 && s.camera.pitch == 0)
        draw(s, line(phone.center + Vec2(-100, -50), phone.center + Vec2(100, 60)))
        let depth = s.sheet!.center.z
        #expect(lines(s)[0].points.allSatisfy { abs($0.position.z - depth) < 1e-4 })
        // Turning doesn't move the sheet.
        s.turn(by: Vec2(60, 0))
        draw(s, line(phone.center + Vec2(-50, -50), phone.center + Vec2(50, 60)))
        #expect(lines(s)[1].points.allSatisfy { abs($0.position.z - depth) < 1e-3 })
        s.showSheet(false)
        #expect(s.sheet == nil)
    }

    @Test func linesAreSavedAsLinesAndComeBack() async throws {
        let s = session()
        draw(s, line(screen(s, Vec3(-0.5, 0.3, 0.8)), screen(s, Vec3(0.5, 0.3, 0.8))))
        let folder = temporaryFolder()
        #expect(try await ArtStore(folder: folder).save(ArtStore.snapshot(of: s.document, camera: s.camera)) == 1)
        let loaded = try #require(try await ArtStore(folder: folder).load())
        #expect(loaded.scene == s.document.scene && loaded.meshes.count == 2)
        #expect(loaded.meshes[s.activeID]?.pointCount == s.mesh?.pointCount)
    }

    @Test func aSketchBecomesClayToSculpt() throws {
        let s = session(nil)
        s.penRadius = 14
        draw(s, line(Vec2(80, 300), Vec2(300, 500)))
        draw(s, line(Vec2(300, 300), Vec2(80, 500)))
        let plan = try #require(s.planClay()), clay = try #require(plan.build())
        #expect(s.finishJoin(plan, with: clay))
        #expect(s.activeObject?.content == .mesh && !s.hasSketch)
        let mesh = clay.makeMesh()
        #expect(mesh.pieceCount == 1 && mesh.edgeReport.borders == 0)
        s.undo()
        #expect(s.hasSketch)
    }

    @Test func aMovedSketchTakesNewLinesWhereTheyAreDrawn() {
        let s = session(nil)
        draw(s, line(Vec2(80, 300), Vec2(300, 300)))
        var scene = s.document.scene
        scene[s.activeID]!.transform = Transform(
            position: Vec3(0.2, 0.5, 0), rotation: Quat(angle: 0.6, axis: Vec3(0, 1, 0)), scale: Vec3(repeating: 1.5))
        s.document.perform(.scene(scene))
        s.drawDepth = .zero
        let a = Vec2(100, 420), b = Vec2(280, 460)
        draw(s, line(a, b))
        #expect(s.document.scene.objects.count == 1)
        let m = s.document.scene.worldMatrix(of: s.activeID), points = lines(s)[1].points
        #expect((screen(s, m.transformPoint(points.first!.position)) - a).length < 1)
        #expect((screen(s, m.transformPoint(points.last!.position)) - b).length < 1)
    }

    @Test func aSecondFingerTakesBackALineJustBegun() {
        let s = session(nil)
        s.touchBegan(.init(id: 1, point: Vec2(200, 400), time: 1))
        s.touchMoved(.init(id: 1, point: Vec2(208, 400), time: 1.02))
        s.tick(time: 1.02)
        s.touchBegan(.init(id: 2, point: Vec2(100, 400), time: 1.03))
        #expect(s.line == nil && s.lineMesh == nil && !s.document.canUndo)
    }
}
