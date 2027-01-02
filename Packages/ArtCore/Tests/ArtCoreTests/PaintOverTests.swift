import Foundation
import Testing

@testable import ArtCore

/// Painting over a picture of a scene.
struct PaintOverTests {
    /// Gray, with a light square in the middle that is another thing, and nearer.
    private func makePainting(_ size: Int = 300, isMapped: Bool = true) -> PaintOver {
        func isMiddle(_ i: Int) -> Bool { abs(i % size - size / 2) < 50 && abs(i / size - size / 2) < 50 }
        let picture = FlatPicture(width: size, height: size) { dots in
            for i in dots.indices { dots[i] = isMiddle(i) ? Dot(200, 190, 180, 255) : Dot(90, 90, 100, 255) }
        }
        let map = PictureMap(
            width: size, height: size, parts: (0..<size * size).map { isMiddle($0) ? 2 : 1 },
            distances: (0..<size * size).map { isMiddle($0) ? 1000 : 50000 })
        return PaintOver(picture: picture, map: isMapped ? map : nil)
    }

    private func drag(
        _ painting: PaintOver, _ brush: PaintOverBrush, _ places: [Vec2], radius: Float = 24, strength: Float = 1,
        color: PointColor = PointColor(220, 40, 30, 255), staysInside: Bool = false
    ) {
        let set = PaintOverSettings(color: color, radius: radius, strength: strength)
        painting.beginStroke(brush, set, at: places[0], radius: radius, staysInside: staysInside)
        for (a, b) in zip(places, places.dropFirst()) {
            for i in 1...12 { painting.moveStroke(to: a + (b - a) * (Float(i) / 12)); painting.showStroke() }
        }
        painting.finishStroke()
    }

    private func dots(_ p: PaintOver) -> [Dot] { p.flattened().read(Array.init) }

    @Test(arguments: PaintOverBrush.allCases)
    func everyBrushLeavesAMarkThatCanBeUndone(_ brush: PaintOverBrush) {
        let p = makePainting()
        let clean = dots(p)
        if brush == .erase { drag(p, .paint, [Vec2(60, 60), Vec2(240, 200)]) }
        let before = dots(p)
        drag(p, brush, [Vec2(60, 60), Vec2(240, 200)])
        let after = dots(p)
        #expect(before != after)
        #expect(after.allSatisfy { $0.w == 255 })
        p.undo()
        #expect(dots(p) == before)
        p.redo()
        #expect(dots(p) == after)
        while p.canUndo { p.undo() }
        #expect(dots(p) == clean)
    }

    @Test(arguments: PaintOverBrush.allCases)
    func aTapDoesSomethingToo(_ brush: PaintOverBrush) {
        let p = makePainting()
        drag(p, .paint, [Vec2(100, 100), Vec2(200, 200)], radius: 40)
        let before = dots(p)
        // On an edge, since there is nothing to smudge inside one color, and a tap doesn't pull.
        drag(p, brush, [Vec2(150, 150)])
        if brush != .smudge { #expect(dots(p) != before) }
    }

    @Test func paintReachesTheColorItWasGiven() {
        let p = makePainting()
        drag(p, .paint, [Vec2(40, 60), Vec2(260, 60)], radius: 30)
        let c = p.color(at: Vec2(100, 60), radius: 8)
        #expect(c.x > 150 && c.y < 90 && c.z < 90)
    }

    @Test func aStrokeCanStayInsideWhatItStartedOn() {
        let p = makePainting()
        let before = dots(p)
        drag(p, .paint, [Vec2(150, 150), Vec2(10, 150)], radius: 30, staysInside: true)
        let after = dots(p)
        for i in after.indices where after[i] != before[i] {
            #expect(abs(i % 300 - 150) <= 51 && abs(i / 300 - 150) <= 51)
        }
        #expect(after[150 * 300 + 110] != before[150 * 300 + 110])
    }

    @Test func mistLiesBehindWhatIsNearer() {
        let p = makePainting()
        let before = dots(p)
        for _ in 0..<4 { drag(p, .mist, [Vec2(40, 150), Vec2(260, 150)], radius: 70, color: PointColor(255, 255, 255, 255)) }
        let after = dots(p)
        #expect(after[150 * 300 + 150] == before[150 * 300 + 150])
        #expect(after[150 * 300 + 60].x > before[150 * 300 + 60].x + 20)
    }

    @Test func lightAddsAndShadowTakesAway() {
        let p = makePainting(), place = 150 * 300 + 60
        let before = dots(p)[place]
        drag(p, .light, [Vec2(40, 150), Vec2(90, 150)], color: PointColor(255, 200, 120, 255))
        let lit = dots(p)[place]
        #expect(lit.x > before.x && lit.y > before.y)
        p.undo()
        drag(p, .shadow, [Vec2(40, 150), Vec2(90, 150)], color: PointColor(20, 22, 40, 255))
        let dark = dots(p)[place]
        #expect(dark.x < before.x && dark.y < before.y)
    }

    @Test func smudgingNeverBrightensPastWhatWasThere() {
        let p = makePainting()
        drag(p, .smudge, [Vec2(60, 150), Vec2(240, 150), Vec2(60, 150)], radius: 30)
        for d in dots(p) { #expect(d.x <= 202 && d.x >= 86) }
        #expect(dots(p)[150 * 300 + 92] != Dot(90, 90, 100, 255))
    }

    @Test func aCancelledStrokeNeverHappened() {
        let p = makePainting()
        let before = dots(p)
        p.beginStroke(.paint, .standard(.paint), at: Vec2(50, 50), radius: 20)
        p.moveStroke(to: Vec2(200, 200))
        p.showStroke()
        p.cancelStroke()
        #expect(dots(p) == before)
        #expect(!p.canUndo)
        #expect(p.layers[0].isEmpty)
    }

    // MARK: Layers

    @Test func layersLieOnTopOfEachOtherAndCanBeHiddenMovedAndFaded() {
        let p = makePainting(), place = 60 * 300 + 150
        drag(p, .paint, [Vec2(40, 60), Vec2(260, 60)], color: PointColor(250, 20, 20, 255))
        #expect(p.addLayer())
        drag(p, .paint, [Vec2(40, 60), Vec2(260, 60)], color: PointColor(20, 20, 250, 255))
        #expect(dots(p)[place].z > dots(p)[place].x)
        p.showLayer(p.current.id, false)
        #expect(dots(p)[place].x > dots(p)[place].z)
        // Nothing would show, so nothing is painted.
        #expect(!p.beginStroke(.paint, .standard(.paint), at: .zero, radius: 5))
        p.undo()
        p.moveLayer(p.current.id, up: false)
        #expect(dots(p)[place].x > dots(p)[place].z)
        p.undo()
        let steps = (0..<10).map { Float($0) / 10 }
        for o in steps { p.setOpacity(o, of: p.current.id) }
        p.finishAdjusting()
        p.undo()
        #expect(p.current.opacity == 1)
        p.deleteLayer(p.current.id)
        #expect(p.layers.count == 1)
        p.deleteLayer(p.current.id)
        #expect(p.layers.count == 1 && p.layers[0].isEmpty)
    }

    @Test func thereIsAnEndToLayers() {
        let p = makePainting(64)
        while p.addLayer() {}
        #expect(p.layers.count == PaintOver.layerLimit)
        #expect(Set(p.layers.map(\.name)).count == PaintOver.layerLimit)
    }

    @Test func undoForgetsTheOldestFirstAndKeepsTheLast() {
        let p = makePainting()
        p.undoByteLimit = 1 << 20
        for i in 0..<20 { drag(p, .paint, [Vec2(20, Float(20 + i * 10)), Vec2(280, Float(20 + i * 10))]) }
        var steps = 0
        while p.canUndo { p.undo(); steps += 1 }
        #expect(steps > 0 && steps < 20)
    }

    @Test func onlySquaresThatChangedAreShownAgain() {
        let p = makePainting()
        #expect(p.takeChanges().count == 9)
        #expect(p.takeChanges().isEmpty)
        drag(p, .paint, [Vec2(20, 20), Vec2(60, 60)], radius: 10)
        let changes = p.takeChanges(), all = dots(p)
        #expect(changes == [PaintOver.Square(x: 0, y: 0, width: 128, height: 128)])
        p.compose(changes) { square, dots in
            let d = dots.assumingMemoryBound(to: Dot.self)
            #expect(d[40 * 128 + 40] == all[40 * 300 + 40])
        }
    }

    @Test(arguments: PaintOverBrush.allCases)
    func everyBrushHasASample(_ brush: PaintOverBrush) { #expect(PaintOver.sample(of: brush).width == 312) }

    // MARK: The link to the scene

    @Test func aNewPictureOfTheSameViewKeepsThePaint() {
        let p = makePainting()
        drag(p, .paint, [Vec2(40, 60), Vec2(260, 60)])
        let painted = dots(p)[60 * 300 + 150]
        let new = FlatPicture(width: 300, height: 300) { $0.update(repeating: Dot(10, 200, 10, 255)) }
        #expect(p.replacePicture(with: new, map: nil))
        #expect(dots(p)[280 * 300 + 20] == Dot(10, 200, 10, 255))
        let now = dots(p)[60 * 300 + 150]
        #expect(abs(Int(now.x) - Int(painted.x)) < 30)
        p.undo()
        #expect(dots(p)[280 * 300 + 20] == Dot(90, 90, 100, 255))
        #expect(!p.replacePicture(with: FlatPicture(width: 20, height: 20) { _ in }, map: nil))
    }

    @Test func aWholePictureTurnsIntoStrokesThatKeepItsColorsAndEdges() {
        let p = makePainting()
        drag(p, .paint, [Vec2(40, 60), Vec2(260, 60)])
        let before = dots(p)
        p.finishBrushwork(p.planBrushwork().build())
        #expect(p.layers.count == 2 && p.layers[0].isBrushwork && p.hasBrushwork)
        let after = dots(p)
        #expect(after != before)
        var off = 0
        for i in after.indices where abs(Int(after[i].x) - Int(before[i].x)) > 45 { off += 1 }
        #expect(off < after.count / 100)
        // Doing it again doesn't add another layer.
        p.finishBrushwork(p.planBrushwork().build())
        #expect(p.layers.count == 2)
        #expect(p.current.name == "Paint")
    }

    @Test func distancesRunFromNearToFarAndTheSkyIsFarthest() {
        let seen: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(1, 2), SIMD2(2, 4), SIMD2(3, 8)]
        let map = seen.withUnsafeBufferPointer { PictureMap(width: 2, height: 2, seen: $0) }
        #expect(map.parts == [0, 1, 2, 3])
        #expect(map.distances[0] == .max && map.distances[1] < map.distances[2] && map.distances[2] < map.distances[3])
        #expect(abs(Int(map.distances[2]) - 32767) < 3)
    }

    // MARK: Saving

    private func folder() -> URL { URL.temporaryDirectory.appending(path: "paint-\(UUID())", directoryHint: .isDirectory) }

    @Test func itComesBackAsItWas() async throws {
        let piece = folder(), id = UUID(), p = makePainting()
        defer { try? FileManager.default.removeItem(at: piece) }
        drag(p, .paint, [Vec2(40, 60), Vec2(260, 160)])
        p.addLayer()
        drag(p, .light, [Vec2(40, 200), Vec2(260, 200)])
        p.setOpacity(0.6, of: p.current.id)
        p.finishAdjusting()
        let view = PaintOverView(camera: OrbitCamera(distance: 7), shape: .wide, viewport: Viewport(size: Vec2(402, 874), topInset: 100))
        let store = PaintOverStore(folder: PaintOverStore.place(of: id, in: piece))
        #expect(try await store.save(PaintOverStore.snapshot(of: p, view: view), makesThumbnail: { Data([UInt8($0.width / 2)]) }) == 4)
        #expect(PaintOverStore.list(in: piece).map(\.id) == [id])
        #expect(try Data(contentsOf: PaintOverStore.list(in: piece)[0].thumbnail) == Data([150]))
        #expect(abs(try #require(PaintOverStore.taken(of: id, in: piece)).timeIntervalSinceNow) < 60)
        let back = try await PaintOverStore(folder: PaintOverStore.place(of: id, in: piece)).load()
        #expect(back.view == view)
        #expect(dots(back.painting) == dots(p))
        #expect(back.painting.map == p.map)
        #expect(back.painting.current.id == p.current.id && back.painting.layers.map(\.name) == p.layers.map(\.name))
    }

    @Test func onlyWhatChangedIsWrittenAgain() async throws {
        let piece = folder(), id = UUID(), p = makePainting(), place = PaintOverStore.place(of: id, in: piece)
        defer { try? FileManager.default.removeItem(at: piece) }
        let store = PaintOverStore(folder: place)
        drag(p, .paint, [Vec2(40, 60), Vec2(260, 160)])
        #expect(try await store.save(PaintOverStore.snapshot(of: p, view: nil)) == 3)
        #expect(try await store.save(PaintOverStore.snapshot(of: p, view: nil)) == 0)
        drag(p, .paint, [Vec2(40, 90), Vec2(260, 190)])
        #expect(try await store.save(PaintOverStore.snapshot(of: p, view: nil)) == 1)
        // What nothing mentions any more is cleared out.
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.path).count { $0.hasSuffix(".paint") } == 3)
        // Opened again, it also knows what it has.
        let again = PaintOverStore(folder: place), back = try await again.load()
        #expect(try await again.save(PaintOverStore.snapshot(of: back.painting, view: nil)) == 0)
        PaintOverStore.delete(id, in: piece)
        #expect(PaintOverStore.list(in: piece).isEmpty)
    }

    @Test func aDamagedOneIsSaidToBe() async throws {
        let piece = folder(), id = UUID(), p = makePainting(64), place = PaintOverStore.place(of: id, in: piece)
        defer { try? FileManager.default.removeItem(at: piece) }
        try await PaintOverStore(folder: place).save(PaintOverStore.snapshot(of: p, view: nil))
        let name = try #require(FileManager.default.contentsOfDirectory(atPath: place.path).first { $0.hasPrefix("picture") })
        var data = try Data(contentsOf: place.appending(path: name))
        data[200] ^= 1
        try data.write(to: place.appending(path: name))
        await #expect(throws: ArtStore.Failure.self) { _ = try await PaintOverStore(folder: place).load() }
    }

    @Test func aStrokeUnderWayIsntSavedHalfDone() async throws {
        let piece = folder(), p = makePainting(64), store = PaintOverStore(folder: piece)
        defer { try? FileManager.default.removeItem(at: piece) }
        p.beginStroke(.paint, .standard(.paint), at: Vec2(5, 5), radius: 10)
        p.moveStroke(to: Vec2(50, 50))
        p.showStroke()
        try await store.save(PaintOverStore.snapshot(of: p, view: nil))
        #expect(try await PaintOverStore(folder: piece).load().painting.layers[0].isEmpty)
    }

    // MARK: On the screen

    @Test func zoomingKeepsWhatIsBetweenTheFingersAndNeverLosesThePicture() {
        let view = Viewport(size: Vec2(402, 874), topInset: 120, bottomInset: 200), size = Vec2(1800, 2400)
        var s = PaintOverSight.whole(size, in: view)
        #expect(s.corner.x >= 0 && s.corner.y >= 120)
        #expect(s.toScreen(size).x <= 402 && s.toScreen(size).y <= 674)
        let finger = Vec2(210, 380), held = s.toPicture(finger)
        s.move(by: .zero, zoom: 2, around: finger, size, in: view)
        #expect((s.toPicture(finger) - held).length < 0.5)
        for _ in 0..<50 { s.move(by: Vec2(90, -70), zoom: 1, around: finger, size, in: view) }
        let low = s.toScreen(.zero), high = s.toScreen(size)
        #expect(low.x < 402 && high.y > 120)
        for _ in 0..<50 { s.move(by: .zero, zoom: 3, around: finger, size, in: view) }
        #expect(s.scale <= 8)
        #expect(s.jumped(to: finger, size, in: view) == PaintOverSight.whole(size, in: view))
    }
}
