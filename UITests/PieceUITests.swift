import XCTest

/// Makes bigger pieces, from a written list of finger moves and taps. Each was worked out on
/// the core first and holds only what a person could do.
final class PieceUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// What was on the screen when a step went wrong.
    @MainActor override func tearDown() async throws {
        if let run = testRun, !run.hasSucceeded { keepPicture("stopped here") }
    }

    /// An armored beast that roars, and then the ruined hall it lives in, lit for a picture.
    @MainActor func testBeastInARuinedHall() throws { try make("hall") }

    @MainActor private func make(_ names: String...) throws {
        let steps = try names.flatMap { name in
            let list = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "txt"))
            return try String(contentsOf: list, encoding: .utf8).split(separator: "\n").map(String.init)
        }
        let app = XCUIApplication()
        app.launchArguments = ["-startFresh", "-noLessons"]
        app.launch()
        let canvas = app.descendants(matching: .any)["canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        sleep(2)
        let finger = Finger(canvas: canvas)
        // Dials remember where they are, and so does this.
        var size: [String: Double] = [:], strength: [String: Double] = [:]

        for (n, step) in steps.prefix(72).enumerated() {
            if n > 6, n % 3 == 0 || n > 55 { sleep(1); keepPicture("d\(n) before \(step.prefix(12))".replacingOccurrences(of: ".", with: "_")) }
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
            case "drag": finger.drag(numbers[0], numbers[1], to: numbers[2], numbers[3], hold: 0.2)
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
                XCTAssertTrue(app.buttons["finish-\(rest)"].waitForExistence(timeout: 5))
                app.buttons["finish-\(rest)"].tap()
                finger.place(0.5, 0.23).tap()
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
    }

    @MainActor private func turn(_ dial: XCUIElement, by way: CGVector) {
        guard abs(way.dx) + abs(way.dy) > 9 else { return }
        let middle = dial.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(way), withVelocity: 200, thenHoldForDuration: 0.1)
    }
}
