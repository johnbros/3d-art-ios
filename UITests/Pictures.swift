import XCTest

/// Shared by the tests: fingers, and pictures of what they did.
extension XCTestCase {
    /// A test can't take a picture while it holds a finger down, so this leaves a note for
    /// the script in check.yml, which takes one from outside shortly after.
    func askForPicture(_ name: String) {
        FileManager.default.createFile(atPath: "/tmp/art3d-picture", contents: Data(name.utf8))
    }

    @MainActor func keepPicture(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }
}

/// What a person does with the shape controls.
extension XCTestCase {
    @MainActor func addShape(_ name: String, _ app: XCUIApplication) {
        app.buttons["add"].tap()
        XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 5))
        app.buttons[name].tap()
        sleep(2)
    }

    @MainActor func use(_ tool: String, _ app: XCUIApplication) { app.buttons["tool-\(tool)"].tap() }

    /// Colors the picked shape, then taps outside the swatches to put them away.
    @MainActor func color(_ name: String, _ app: XCUIApplication, _ finger: Finger, keeping picture: String? = nil) {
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

/// Places on the canvas by share of the screen, and drags between them.
@MainActor struct Finger {
    let canvas: XCUIElement

    func place(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        canvas.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    func drag(
        _ x0: CGFloat, _ y0: CGFloat, to x1: CGFloat, _ y1: CGFloat, hold: Double = 0.05, stay: Double = 0
    ) {
        place(x0, y0).press(
            forDuration: hold, thenDragTo: place(x1, y1), withVelocity: 180, thenHoldForDuration: stay)
    }
}
