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

        func addShape(_ name: String) {
            app.buttons["add"].tap()
            XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 5))
            app.buttons[name].tap()
            sleep(2)
        }
        app.buttons["add"].tap()
        sleep(1)
        keepPicture("2 add menu")
        app.buttons["Cone"].tap()
        sleep(2)
        keepPicture("3 cone added")

        // Off the top and down to one side, where a horn would go.
        finger.drag(0.5, 0.28, to: 0.66, 0.40, hold: 0.2)
        sleep(1)
        keepPicture("4 horns")

        app.buttons["tool-turn"].tap()
        sleep(1)
        keepPicture("5 turn")
        app.buttons["tool-size"].tap()
        sleep(1)
        keepPicture("6 size")
        app.buttons["tool-move"].tap()

        addShape("Ball")
        askForPicture("held-move")
        finger.drag(0.5, 0.27, to: 0.5, 0.52, hold: 0.2, stay: 9)
        sleep(1)
        keepPicture("7 nose")

        app.buttons["join"].tap()
        sleep(2)
        keepPicture("8 joining")
        app.buttons["join-now"].tap()
        sleep(4)
        keepPicture("9 joined")
        XCTAssertTrue(app.buttons["undo"].isEnabled)

        app.buttons["mode-sculpt"].tap()
        finger.drag(0.35, 0.5, to: 0.45, 0.62, hold: 0.3)
        sleep(1)
        keepPicture("10 sculpted")

        app.buttons["send"].tap()
        sleep(1)
        keepPicture("11 send menu")
        app.buttons["See it in your room"].tap()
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
        // Something to bring in later: the ball, pulled taller.
        app.buttons["brush-grab"].tap()
        finger.drag(0.5, 0.33, to: 0.5, 0.25, hold: 0.3)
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
        app.buttons["Empty scene"].tap()
        sleep(3)
        keepPicture("r3 empty scene")

        func addShape(_ name: String) {
            app.buttons["add"].tap()
            XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 5))
            app.buttons[name].tap()
            sleep(2)
        }
        addShape("Wall")
        finger.drag(0.5, 0.44, to: 0.35, 0.36, hold: 0.2)
        sleep(1)
        keepPicture("r4 wall")
        addShape("Block")
        finger.drag(0.5, 0.46, to: 0.68, 0.52, hold: 0.2)
        addShape("Tube")
        sleep(1)
        keepPicture("r5 furniture")

        app.buttons["add"].tap()
        sleep(1)
        keepPicture("r6 add menu")
        app.buttons["One of mine"].tap()
        XCTAssertTrue(app.buttons["piece"].waitForExistence(timeout: 5))
        sleep(1)
        keepPicture("r7 choosing")
        app.buttons["piece"].firstMatch.tap()
        sleep(4)
        keepPicture("r8 piece placed")
        app.buttons["turn"].tap()
        sleep(1)
        keepPicture("r9 whole room")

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
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(1)
        keepPicture("r11 back in the room")
    }
}
