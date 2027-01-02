import XCTest

/// Takes a picture of a small scene and paints over it, with every kind of brush, then comes back
/// to it later.
final class PaintOverUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor func testPaintingOverAPicture() {
        let app = XCUIApplication()
        app.launchArguments = ["-startFresh", "-noLessons"]
        app.launch()
        let canvas = app.descendants(matching: .any)["canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        sleep(2)
        let finger = Finger(canvas: canvas)
        app.buttons["pieces"].tap()
        sleep(1)
        app.buttons["new-piece"].tap()
        app.buttons["Room or scene"].tap()
        sleep(3)
        app.buttons["add a room"].tap()
        sleep(3)
        for (shape, name, x) in [("Tube", "Sand", 0.3), ("Ball", "Orange", 0.66)] as [(String, String, CGFloat)] {
            addShape(shape, app)
            color(name, app, finger)
            finger.drag(0.49, 0.5, to: x, 0.56, hold: 0.2)
            sleep(1)
        }
        app.buttons["mode-scene"].tap()
        sleep(1)
        app.buttons["sky"].tap()
        XCTAssertTrue(app.buttons["Sunset"].waitForExistence(timeout: 5))
        app.buttons["Sunset"].tap()
        sleep(1)
        app.buttons["picture"].tap()
        XCTAssertTrue(seePicture(app, for: 300))
        keepPicture("v1 picture")
        app.buttons["paint over"].tap()

        let painting = app.descendants(matching: .any)["painting"]
        XCTAssertTrue(painting.waitForExistence(timeout: 30))
        sleep(2)
        keepPicture("v2 ready to paint")
        let brush = Finger(canvas: painting)
        app.buttons["do it"].tap()
        XCTAssertTrue(app.buttons["do it"].waitForNonExistence(timeout: 60))
        sleep(6)
        keepPicture("v3 brush strokes")

        func use(_ name: String) {
            // From another tool, the first tap takes the brush in hand, and the next opens the box.
            let button = app.buttons["painting-brush"], choice = app.buttons["paint-brush-\(name)"]
            button.tap()
            if !choice.waitForExistence(timeout: 3) { button.tap() }
            XCTAssertTrue(choice.waitForExistence(timeout: 10))
            if name == "rough" {
                sleep(5)
                keepPicture("v4 brushes")
            }
            choice.tap()
            XCTAssertTrue(choice.waitForNonExistence(timeout: 10))
            sleep(1)
        }
        use("rough")
        brush.trace([(0.12, 0.35), (0.3, 0.3), (0.5, 0.38), (0.7, 0.3)])
        use("light")
        brush.trace([(0.75, 0.3), (0.6, 0.4), (0.5, 0.5)])
        use("mist")
        brush.trace([(0.2, 0.33), (0.5, 0.36), (0.8, 0.32)])
        brush.trace([(0.8, 0.4), (0.5, 0.42), (0.2, 0.38)])
        use("leaves")
        brush.trace([(0.2, 0.36), (0.3, 0.4), (0.28, 0.5), (0.34, 0.58)])
        brush.place(0.8, 0.6).tap()
        sleep(1)
        use("sparks")
        brush.trace([(0.4, 0.3), (0.6, 0.45), (0.5, 0.55)])
        use("shadow")
        brush.trace([(0.1, 0.62), (0.5, 0.66), (0.9, 0.62)])
        sleep(5)
        keepPicture("v5 painted")

        // A color out of the picture, and back to the brush by itself.
        app.buttons["painting-pick"].tap()
        brush.place(0.66, 0.53).tap()
        sleep(1)
        XCTAssertTrue(app.buttons["painting-brush"].isSelected)
        use("paint")
        askForPicture("v6 stroke under way")
        brush.drag(0.3, 0.45, to: 0.7, 0.5, hold: 0.2, stay: 6)
        painting.pinch(withScale: 2.4, velocity: 2)
        sleep(2)
        keepPicture("v7 closer")
        brush.place(0.5, 0.45).doubleTap()
        sleep(2)
        app.buttons["undo painting"].tap()

        app.buttons["layers"].tap()
        XCTAssertTrue(app.buttons["add layer"].waitForExistence(timeout: 10))
        app.buttons["add layer"].tap()
        sleep(1)
        keepPicture("v8 layers")
        app.buttons["Delete Paint 2"].tap()
        brush.place(0.5, 0.78).tap()
        XCTAssertTrue(app.buttons["add layer"].waitForNonExistence(timeout: 10))

        app.buttons["done painting"].tap()
        XCTAssertTrue(app.buttons["picture"].waitForExistence(timeout: 60))
        sleep(2)
        // The scene changes, and the picture under the paint follows.
        app.buttons["sky"].tap()
        XCTAssertTrue(app.buttons["Night"].waitForExistence(timeout: 5))
        app.buttons["Night"].tap()
        sleep(22)
        app.buttons["picture"].tap()
        sleep(1)
        keepPicture("v9 paintings")
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'ago' OR label CONTAINS[c] 'now'")).firstMatch.tap()
        XCTAssertTrue(painting.waitForExistence(timeout: 60))
        let update = app.buttons["update"]
        XCTAssertTrue(update.waitForExistence(timeout: 20))
        update.tap()
        XCTAssertTrue(update.waitForNonExistence(timeout: 300))
        sleep(15)
        keepPicture("w1 at night")
    }
}
