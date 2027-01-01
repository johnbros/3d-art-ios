import XCTest

/// Builds a small character from shapes, joins it, sends it, and finds it in the gallery.
final class ShapesUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor func testBuildingFromShapes() {
        let app = XCUIApplication()
        app.launchArguments = ["-startFresh"]
        app.launch()
        let canvas = app.descendants(matching: .any)["canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["mode-shapes"].waitForExistence(timeout: 10))
        sleep(2)
        let finger = Finger(canvas: canvas)

        app.buttons["mode-shapes"].tap()
        sleep(1)
        keepPicture("1 shapes")

        color("Orange", app, finger)
        app.buttons["add"].tap()
        sleep(1)
        keepPicture("2 add menu")
        app.buttons["Ball"].tap()
        sleep(2)
        keepPicture("3 head added")
        use("size", app)
        finger.drag(0.5, 0.36, to: 0.5, 0.25, hold: 0.2)
        sleep(1)
        keepPicture("4 head sized")
        use("move", app)
        color("Orange", app, finger, keeping: "4 colors")

        // Ears: off the top and a little to one side. The other side follows.
        addShape("Cone", app)
        finger.drag(0.5, 0.37, to: 0.57, 0.40, hold: 0.2)
        sleep(1)
        keepPicture("5 ears")
        color("Brown", app, finger)
        use("turn", app)
        sleep(1)
        keepPicture("6 turn")
        use("move", app)

        // Feet.
        addShape("Ball", app)
        askForPicture("held-move")
        finger.drag(0.5, 0.35, to: 0.59, 0.66, hold: 0.2, stay: 9)
        sleep(1)
        color("Cream", app, finger)

        // A nose, on the middle of the face.
        addShape("Ball", app)
        use("size", app)
        finger.drag(0.5, 0.36, to: 0.5, 0.49, hold: 0.2)
        use("move", app)
        finger.drag(0.5, 0.36, to: 0.43, 0.47, hold: 0.2)
        color("Black", app, finger)
        keepPicture("7 nose")

        app.buttons["join"].tap()
        sleep(2)
        keepPicture("8 joining")
        app.buttons["join-now"].tap()
        sleep(4)
        keepPicture("9 joined")
        XCTAssertTrue(app.buttons["undo"].isEnabled)

        app.buttons["mode-sculpt"].tap()
        // Smooth over the seam around the neck.
        app.buttons["brush-smooth"].tap()
        for _ in 0..<2 { finger.drag(0.44, 0.53, to: 0.58, 0.53, hold: 0.3) }
        sleep(4)
        keepPicture("10 sculpted")

        app.buttons["send"].tap()
        sleep(1)
        keepPicture("11 send menu")
        app.buttons["See it in real life"].tap()
        sleep(8)
        keepPicture("12 preview")
        app.terminate()

        app.launchArguments = []
        app.launch()
        XCTAssertTrue(app.buttons["send"].waitForExistence(timeout: 30))
        sleep(2)
        app.buttons["send"].tap()
        app.buttons["3D model"].tap()
        sleep(15)
        keepPicture("13 share sheet")
    }

    /// Lays out a room in a new project, brings in a piece made on its own, changes the
    /// original, and updates the copy.
    @MainActor func testLayingOutARoom() {
        let app = XCUIApplication()
        app.launchArguments = ["-startFresh"]
        app.launch()
        let canvas = app.descendants(matching: .any)["canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["pieces"].waitForExistence(timeout: 10))
        sleep(2)
        let finger = Finger(canvas: canvas)
        // Someone to bring in later: a body, a head and two ears.
        app.buttons["mode-shapes"].tap()
        color("Orange", app, finger)
        addShape("Ball", app)
        use("size", app)
        finger.drag(0.5, 0.36, to: 0.5, 0.25, hold: 0.2)
        use("move", app)
        color("Orange", app, finger)
        addShape("Cone", app)
        finger.drag(0.5, 0.37, to: 0.57, 0.40, hold: 0.2)
        color("Brown", app, finger)
        sleep(3)

        app.buttons["pieces"].tap()
        XCTAssertTrue(app.buttons["new-folder"].waitForExistence(timeout: 10))
        app.buttons["new-folder"].tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("Castle")
        app.buttons["Make"].tap()
        XCTAssertTrue(app.buttons["folder"].waitForExistence(timeout: 5))
        sleep(1)
        keepPicture("r1 projects")
        app.buttons["folder"].tap()
        sleep(1)
        app.buttons["new-piece"].tap()
        sleep(1)
        keepPicture("r2 new menu")
        app.buttons["Room or scene"].tap()
        sleep(3)
        keepPicture("r3 empty scene")

        XCTAssertTrue(app.buttons["add a room"].waitForExistence(timeout: 10))
        app.buttons["add a room"].tap()
        sleep(1)
        keepPicture("r4 room")
        // A bed along the wall.
        addShape("Block", app)
        use("size", app)
        sleep(1)
        finger.drag(0.49, 0.397, to: 0.49, 0.435, hold: 0.2)
        finger.drag(0.385, 0.52, to: 0.30, 0.545, hold: 0.2)
        keepPicture("r5 bed")
        use("move", app)
        finger.drag(0.47, 0.49, to: 0.36, 0.475, hold: 0.2)
        color("Blue", app, finger)
        // A table: a short tube with a slab on top.
        addShape("Tube", app)
        use("size", app)
        finger.drag(0.563, 0.49, to: 0.563, 0.60, hold: 0.2)
        use("move", app)
        finger.drag(0.563, 0.49, to: 0.76, 0.53, hold: 0.2)
        color("Dark brown", app, finger)
        addShape("Slab", app)
        finger.drag(0.562, 0.512, to: 0.77, 0.525, hold: 0.2)
        color("Brown", app, finger)
        // The walls and the floor take a color like anything else.
        finger.place(0.82, 0.46).tap()
        color("Teal", app, finger)
        finger.place(0.2, 0.44).tap()
        color("Teal", app, finger)
        finger.place(0.55, 0.62).tap()
        color("Sand", app, finger)
        sleep(1)
        keepPicture("r5 furniture")

        app.buttons["add"].tap()
        sleep(1)
        keepPicture("r6 add menu")
        app.buttons["From My art"].tap()
        XCTAssertTrue(app.buttons["piece"].waitForExistence(timeout: 5))
        sleep(1)
        keepPicture("r7 choosing")
        app.buttons["piece"].firstMatch.tap()
        sleep(4)
        keepPicture("r8 piece placed")
        finger.drag(0.545, 0.49, to: 0.51, 0.54, hold: 0.2)
        sleep(1)
        finger.place(0.5, 0.25).tap()
        sleep(1)
        keepPicture("r9 whole room")
        finger.place(0.82, 0.46).tap()
        sleep(1)
        keepPicture("r9 wall picked")

        // Back to the original, change it, and return to the room.
        app.buttons["pieces"].tap()
        sleep(2)
        keepPicture("r10 in the project")
        app.navigationBars.buttons.firstMatch.tap()
        sleep(1)
        app.buttons["piece"].firstMatch.tap()
        sleep(3)
        app.buttons["mode-sculpt"].tap()
        app.buttons["brush-grab"].tap()
        finger.drag(0.5, 0.5, to: 0.62, 0.6, hold: 0.3)
        sleep(3)
        app.buttons["pieces"].tap()
        sleep(2)
        app.buttons["folder"].tap()
        sleep(1)
        app.buttons["piece"].firstMatch.tap()
        sleep(4)
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.51)).tap()
        sleep(1)
        keepPicture("r11 back in the room")
    }

    // MARK: Hands

    @MainActor private func addShape(_ name: String, _ app: XCUIApplication) {
        app.buttons["add"].tap()
        XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 5))
        app.buttons[name].tap()
        sleep(2)
    }

    @MainActor private func use(_ tool: String, _ app: XCUIApplication) { app.buttons["tool-\(tool)"].tap() }

    /// Colors the picked shape, then taps outside the swatches to put them away.
    @MainActor private func color(_ name: String, _ app: XCUIApplication, _ finger: Finger, keeping picture: String? = nil) {
        app.buttons["color"].tap()
        let swatch = app.buttons["color-\(name)"]
        XCTAssertTrue(swatch.waitForExistence(timeout: 5))
        swatch.tap()
        sleep(1)
        if let picture { keepPicture(picture) }
        finger.place(0.5, 0.23).tap()
        sleep(1)
        XCTAssertFalse(swatch.exists)
    }
}
