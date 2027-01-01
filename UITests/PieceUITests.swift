import XCTest

/// Makes bigger pieces, from a written list of finger moves and taps. Each was worked out on
/// the core first and holds only what a person could do.
final class PieceUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// An armored beast that roars, and then the ruined hall it lives in, lit for a picture.
    @MainActor func testBeastInARuinedHall() throws { try make("beast", "roar", "hall") }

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

        for step in steps {
            let words = step.split(separator: " ", maxSplits: 1).map(String.init), rest = words.count > 1 ? words[1] : ""
            let numbers = rest.split(separator: " ").compactMap { Double($0) }.map { CGFloat($0) }
            switch words[0] {
            case "tap": app.buttons[rest].tap()
            case "look":
                app.buttons["options"].tap()
                app.buttons[rest].tap()
                usleep(700_000)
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
                app.buttons["brush-\(kind)"].tap()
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
            case "close":
                app.swipeDown(velocity: .fast)
                sleep(2)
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
            case "gone":
                XCTAssertTrue(app.staticTexts[rest].waitForExistence(timeout: 20))
                XCTAssertTrue(app.staticTexts[rest].waitForNonExistence(timeout: 420))
            case "touch": finger.place(numbers[0], numbers[1]).tap()
            case "wait": sleep(UInt32(numbers[0]))
            case "item": menuItem(rest, app).tap()
            case "await":
                let sign = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", rest)).firstMatch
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
