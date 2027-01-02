import XCTest

/// Makes bigger pieces, from a written list of finger moves and taps. Each was worked out on
/// the core first and holds only what a person could do.
final class PieceUITests: PieceMaker {
    /// An armored beast that roars, and then the ruined hall it lives in, lit for a picture.
    @MainActor func testBeastInARuinedHall() throws { try make("beast", "roar", "hall") }
}

/// Builds a room with a roof that fits it exactly, in straight views.
final class RoomUITests: PieceMaker {
    @MainActor func testACeilingOnTheWalls() throws { try make("room") }

    /// Two side walls out of a room's corner, and a ceiling over them that is pulled up into an arch.
    @MainActor func testAnArchedCeiling() throws { try make("arched") }

    /// A hall under half a circle, whose back wall grows to fill it.
    @MainActor func testAVaultedHall() throws { try make("vault") }
}

/// Plays a written list of finger moves and taps.
class PieceMaker: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor func make(_ names: String...) throws {
        let steps = try names.flatMap { name in
            let list = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "txt"))
            return try String(contentsOf: list, encoding: .utf8).split(separator: "\n").map(String.init)
        }
        let app = XCUIApplication()
        app.launchArguments = ["-startFresh", "-noLessons", "-tellTests"]
        app.launch()
        let canvas = app.descendants(matching: .any)["canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        sleep(2)
        let finger = Finger(canvas: canvas)
        // Dials remember where they are, and so does this.
        var size: [String: Double] = [:], strength: [String: Double] = [:]

        /// Longer when it is tried again, for a Mac that is slow to notice.
        var hold = 0.2

        func perform(_ step: String) throws {
            let words = step.split(separator: " ", maxSplits: 1).map(String.init), rest = words.count > 1 ? words[1] : ""
            let numbers = rest.split(separator: " ").compactMap { Double($0) }.map { CGFloat($0) }
            switch words[0] {
            case "tap": app.buttons[rest].tap()
            case "look":
                let dial = app.descendants(matching: .any)["turn"].firstMatch
                let wanted = ["Front": "From the front", "Side": "From the side", "Top": "From above"][rest]
                // Everything after this counts on the view, and a menu can miss a tap while it opens.
                for _ in 0..<4 {
                    app.buttons["options"].tap()
                    app.buttons[rest].tap()
                    usleep(700_000)
                    if dial.value as? String == wanted { break }
                }
                XCTAssertEqual(dial.value as? String, wanted)
            case "add": addShape(rest, app)
            case "color": color(rest, app, finger)
            case "drag": finger.drag(numbers[0], numbers[1], to: numbers[2], numbers[3], hold: hold)
            case "twice":
                finger.place(numbers[0], numbers[1]).doubleTap()
                sleep(1)
            case "trace", "loop":
                let places = stride(from: 0, to: numbers.count, by: 2).map { (numbers[$0], numbers[$0 + 1]) }
                finger.trace(places, closed: words[0] == "loop")
            case "brush":
                let parts = rest.split(separator: " "), kind = String(parts[0])
                // Two of the brushes are for paint.
                app.buttons[["paint": "paint-brush", "soften": "paint-soften"][kind] ?? "brush-\(kind)"].tap()
                let dial = app.buttons["brush"]
                if size[kind] == nil {
                    // "Size 34, strength 50 percent, adds"
                    let said = (dial.value as? String ?? "").split(whereSeparator: { !$0.isNumber }).compactMap { Double($0) }
                    (size[kind], strength[kind]) = (said[0], said[1] / 100)
                }
                let wanted = (Double(parts[1])!, Double(parts[2])!)
                turn(dial, by: CGVector(dx: 0, dy: -110 * log(wanted.0 / size[kind]!)))
                turn(dial, by: CGVector(dx: 220 * (wanted.1 - strength[kind]!), dy: 0))
                (size[kind], strength[kind]) = wanted
            case "keep":
                // See check.yml.
                FileManager.default.createFile(atPath: "/tmp/art3d-keep", contents: Data(rest.utf8))
                sleep(4)
            case "close": closeShareSheet(app)
            case "finish":
                app.buttons["color"].tap()
                let finish = app.buttons["finish-\(rest)"]
                XCTAssertTrue(finish.waitForExistence(timeout: 30))
                finish.tap()
                sleep(1)
                for _ in 0..<4 where finish.exists {
                    finger.place(0.5, 0.23).tap()
                    _ = finish.waitForNonExistence(timeout: 5)
                }
                sleep(1)
            case "piece":
                let tile = app.buttons.matching(identifier: "piece").matching(NSPredicate(format: "label CONTAINS %@", rest)).firstMatch
                XCTAssertTrue(tile.waitForExistence(timeout: 10))
                tile.tap()
            case "see": XCTAssertTrue(seePicture(app, for: 420))
            case "touch": finger.place(numbers[0], numbers[1]).tap()
            case "wait": sleep(UInt32(numbers[0]))
            case "item": menuItem(rest, app).tap()
            case "await":
                let sign = app.descendants(matching: .any).matching(
                    NSPredicate(format: "label CONTAINS %@ OR identifier == %@", rest, "ActivityListView")).firstMatch
                XCTAssertTrue(sign.waitForExistence(timeout: 180), "never saw \(rest)")
            case "time":
                // The strip has a little room at each end.
                let strip = app.descendants(matching: .any)["timeline"].firstMatch, width = strip.frame.width
                strip.coordinate(withNormalizedOffset: CGVector(dx: (12 + numbers[0] * (width - 24)) / width, dy: 0.5)).tap()
                usleep(500_000)
            case "picture":
                sleep(1)
                keepPicture(rest)
            default: XCTFail("No such step: \(step)")
            }
        }

        // A slow machine can miss a finger, and everything after it builds on it. So a step that
        // changes something is followed by what there should be then, as the core worked it out.
        var view: [String] = [], retried = 0, farthest = 0.0
        for (n, step) in steps.enumerated() {
            let kind = step.split(separator: " ")[0]
            if ["is", "has", "did"].contains(kind) { continue }
            let check = n + 1 < steps.count && ["is", "has", "did"].contains(steps[n + 1].split(separator: " ")[0]) ? steps[n + 1] : nil
            if kind == "look" { view = [] }
            guard let check else {
                try perform(step)
                if kind == "look" || kind == "drag" || kind == "twice" || step == "tap turn" {
                    view.append(step)
                    _ = Standing.still(canvas)
                }
                continue
            }
            let before = Standing.still(canvas)
            var isRight = false
            for attempt in 0..<4 where !isRight {
                hold = 0.2 + 0.3 * Double(attempt)
                if attempt > 0 {
                    retried += 1
                    print("step \(n) again: \(step), wanted \(check), got \(Standing.still(canvas))")
                    for _ in 0..<4 where Standing.still(canvas).steps > before.steps { app.buttons["undo"].tap() }
                    for v in view { try perform(v); _ = Standing.still(canvas) }
                }
                try perform(step)
                let now = Standing.still(canvas), off = now.distance(from: check)
                isRight = (kind == "touch" && !check.hasPrefix("did") || now.changes > before.changes) && off < 0.15
                if isRight { farthest = max(farthest, off) }
            }
            if !isRight { keepPicture("stopped here") }
            XCTAssertTrue(isRight, "step \(n): \(step), wanted \(check), got \(Standing.still(canvas))")
        }
        print("\(retried) steps done again, never more than \(farthest) off")
    }

    /// What the app says about itself when it is started for a test like this.
    private struct Standing: CustomStringConvertible {
        /// Goes up with everything that changes, and how many of those can be taken back.
        var changes = -1, steps = 0
        var numbers: [Double] = []
        var description: String { "\(changes) \(numbers)" }

        /// Once nothing is on its way any more.
        @MainActor static func still(_ canvas: XCUIElement) -> Standing {
            var parts: [Substring] = []
            for _ in 0..<50 {
                parts = (canvas.value as? String ?? "").split(separator: "|")
                if parts.count == 3, parts[1] == "still" { break }
                usleep(100_000)
            }
            guard parts.count == 3 else { return Standing() }
            let counts = parts[0].split(separator: " ").compactMap { Int($0) }
            return Standing(changes: counts[0], steps: counts[1], numbers: parts[2].split(separator: " ").compactMap { Double($0) })
        }

        /// How far this is from what there should be, at the worst of its numbers.
        func distance(from check: String) -> Double {
            let wanted = check.split(separator: " ").dropFirst().compactMap { Double($0) }
            return zip(wanted, numbers).map { abs($0 - $1) }.max() ?? 0
        }
    }

    @MainActor private func turn(_ dial: XCUIElement, by way: CGVector) {
        guard abs(way.dx) + abs(way.dy) > 9 else { return }
        let middle = dial.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(way), withVelocity: 200, thenHoldForDuration: 0.1)
    }
}
