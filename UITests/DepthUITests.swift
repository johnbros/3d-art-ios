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

    @MainActor func testDrawingInDepth() {
        let (app, finger) = start("-noLessons")
        let bar = app.descendants(matching: .any)["depth"].firstMatch
        app.buttons["mode-draw"].tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["depth-last"].isEnabled)
        sleep(1)
        keepPicture("q1 draw")
        // A ring around the ball: over the front of it, and through the air beside it.
        askForPicture("held-ring")
        finger.trace([(0.06, 0.47), (0.3, 0.52), (0.7, 0.52), (0.94, 0.47)], seconds: 3, rest: 5)
        sleep(2)
        keepPicture("q2 ring")
        finger.trace([(0.1, 0.30), (0.25, 0.27), (0.4, 0.29)])
        XCTAssertTrue(app.buttons["depth-last"].isSelected)
        askForPicture("held-push")
        slide(bar, by: -100, stay: 7)
        sleep(2)
        keepPicture("q3 pushed")
        app.buttons["depth-next"].tap()
        askForPicture("held-next")
        slide(bar, by: 110, stay: 7)
        sleep(1)
        keepPicture("q4 next")
        XCTAssertEqual(app.buttons["line-stick"].value as? String, "Off")
        finger.trace([(0.1, 0.60), (0.5, 0.58), (0.9, 0.60)])
        sleep(1)
        keepPicture("q5 behind")

        // A little figure and a tree on a floor.
        app.buttons["pieces"].tap()
        sleep(1)
        app.buttons["new-piece"].tap()
        app.buttons["Room or scene"].tap()
        sleep(3)
        app.buttons["mode-draw"].tap()
        app.buttons["line-stick"].tap()
        sleep(1)
        askForPicture("held-body")
        finger.trace([(0.4, 0.62), (0.41, 0.5), (0.4, 0.42)], seconds: 3, rest: 0.3)
        finger.trace([(0.35, 0.36), (0.45, 0.36), (0.45, 0.42), (0.35, 0.42)], closed: true)
        finger.trace([(0.3, 0.5), (0.4, 0.47), (0.5, 0.5)])
        finger.trace([(0.75, 0.50), (0.76, 0.42), (0.75, 0.34)])
        sleep(1)
        keepPicture("q6 figure")
        let view = app.descendants(matching: .any)["turn"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        view.press(forDuration: 0.1, thenDragTo: view.withOffset(CGVector(dx: -90, dy: 0)))
        sleep(1)
        keepPicture("q7 turned")
    }
}
