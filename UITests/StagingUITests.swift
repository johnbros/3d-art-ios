import XCTest

/// Lights a small still life: a sky, the sun, a lamp, a kept view and a finished picture.
final class StagingUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor func testStaging() {
        let app = XCUIApplication()
        app.launchArguments = ["-startFresh"]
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
        for (shape, name, x) in [("Ball", "Orange", 0.3), ("Cone", "Green", 0.68)] as [(String, String, CGFloat)] {
            addShape(shape, app)
            color(name, app, finger)
            finger.drag(0.5, 0.5, to: x, 0.56)
            sleep(1)
        }
        keepPicture("e1 still life")

        app.buttons["mode-scene"].tap()
        sleep(1)
        keepPicture("e2 scene")
        func sky(_ name: String) {
            app.buttons["sky"].tap()
            XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 5))
            app.buttons[name].tap()
            sleep(1)
        }
        sky("Sunset")
        let sun = app.descendants(matching: .any)["sun"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        sun.press(forDuration: 0.1, thenDragTo: sun.withOffset(CGVector(dx: -60, dy: 0)))
        sleep(1)
        keepPicture("e3 sunset")
        app.buttons["views"].tap()
        app.buttons["Keep this view"].tap()

        sky("Night")
        app.buttons["lamp"].tap()
        sleep(1)
        finger.drag(0.5, 0.45, to: 0.46, 0.4)
        sleep(1)
        keepPicture("e4 lamp at night")
        app.buttons["picture"].tap()
        // Many quick pictures are added up, which a simulator is slow at.
        let progress = app.staticTexts["Making your picture"]
        XCTAssertTrue(progress.waitForExistence(timeout: 20))
        XCTAssertTrue(progress.waitForNonExistence(timeout: 300))
        sleep(3)
        keepPicture("e5 finished")
    }
}
