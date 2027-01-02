import XCTest

/// Pulls clay and draws lines where near and far matter, and steers them with the depth bar.
final class DepthUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor private func start(_ more: String...) -> (app: XCUIApplication, finger: Finger) {
        let app = XCUIApplication()
        app.launchArguments = ["-startFresh"] + more
        app.launch()
        let canvas = app.descendants(matching: .any)["canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["mode-sculpt"].waitForExistence(timeout: 10))
        sleep(2)
        return (app, Finger(canvas: canvas))
    }

    @MainActor private func slide(_ bar: XCUIElement, by way: CGFloat, stay: Double = 0.1) {
        let middle = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.1, thenDragTo: middle.withOffset(CGVector(dx: way, dy: 0)), withVelocity: 120, thenHoldForDuration: stay)
    }

    @MainActor func testPullingClay() {
        let (app, finger) = start()
        let bar = app.descendants(matching: .any)["depth"].firstMatch
        app.buttons["brush-grab"].tap()
        sleep(4)
        XCTAssertFalse(bar.exists, "Nothing has been pulled yet")
        keepPicture("p1 grab")
        // Down from the forehead, looked at from a little above.
        askForPicture("held-pull")
        finger.drag(0.5, 0.42, to: 0.5, 0.56, hold: 0.3, stay: 7)
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        sleep(2)
        keepPicture("p2 let go")
        askForPicture("held-bar")
        slide(bar, by: -110, stay: 7)
        sleep(2)
        keepPicture("p3 pulled out")
        app.buttons["undo"].tap()
        XCTAssertFalse(app.buttons["undo"].isEnabled, "One pull is one step")
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5))

        // Both thumbs at once.
        finger.drag(0.4, 0.45, to: 0.35, 0.40)
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        askForPicture("held-both")
        finger.drag(0.6, 0.5, to: 0.72, 0.44, while: bar, slides: -90, stay: 7)
        sleep(2)
        keepPicture("p4 both thumbs")

        // A spot, pushed in.
        finger.place(0.5, 0.62).tap()
        sleep(1)
        keepPicture("p5 spot")
        slide(bar, by: 90)
        sleep(2)
        keepPicture("p6 pushed in")
    }
}
