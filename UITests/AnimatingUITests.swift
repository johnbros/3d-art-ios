import XCTest

/// Makes a ball hop, poses it by hand at two moments, then puts bones in it and bends it.
final class AnimatingUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor func testAnimating() {
        let app = XCUIApplication()
        app.launchArguments = ["-startFresh"]
        app.launch()
        let canvas = app.descendants(matching: .any)["canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["mode-animate"].waitForExistence(timeout: 10))
        sleep(2)
        let finger = Finger(canvas: canvas)
        app.buttons["mode-shapes"].tap()
        // Something with a top and a bottom, which a bend shows on.
        app.buttons["delete"].tap()
        addShape("Egg", app)
        color("Orange", app, finger)
        app.buttons["mode-animate"].tap()
        sleep(1)
        keepPicture("n1 animate")

        app.buttons["moves"].tap()
        XCTAssertTrue(app.buttons["Hop"].waitForExistence(timeout: 5))
        keepPicture("n2 moves")
        app.buttons["Hop"].tap()
        XCTAssertEqual(app.buttons["play"].label, "Pause")
        sleep(1)
        keepPicture("n3 hopping")
        usleep(300_000)
        keepPicture("n3 hopping later")
        app.buttons["play"].tap()
        XCTAssertEqual(app.buttons["play"].label, "Play")
        app.buttons["undo"].tap()
        // With nothing to play, it says what it needs.
        app.buttons["play"].tap()
        XCTAssertEqual(app.buttons["play"].label, "Play")
        XCTAssertTrue(app.staticTexts["notice"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["notice"].label.hasPrefix("Nothing moves yet"), app.staticTexts["notice"].label)

        // By hand: a later time, then a move.
        let time = app.descendants(matching: .any)["timeline"].firstMatch
        time.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: time.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5)))
        finger.drag(0.5, 0.5, to: 0.75, 0.42)
        sleep(1)
        keepPicture("n4 second pose")
        XCTAssertEqual(app.buttons["play"].value as? String ?? "", "")
        app.buttons["time options"].tap()
        sleep(1)
        keepPicture("n5 time options")
        app.buttons["End as it began"].tap()
        time.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap()
        sleep(1)
        keepPicture("n6 in between")
        app.buttons["undo"].tap()
        app.buttons["undo"].tap()

        // Bones: one up from the bottom, a second from its end.
        app.buttons["animate-bones"].tap()
        sleep(1)
        keepPicture("n7 bones")
        finger.drag(0.5, 0.58, to: 0.5, 0.47, hold: 0.1)
        finger.drag(0.5, 0.47, to: 0.5, 0.36, hold: 0.1)
        sleep(2)
        keepPicture("n8 two bones")
        app.buttons["bones done"].tap()
        sleep(2)
        keepPicture("n9 ready to bend")
        finger.drag(0.5, 0.36, to: 0.72, 0.42, hold: 0.1)
        sleep(1)
        keepPicture("n10 bent")
        app.buttons["mode-scene"].tap()
        sleep(2)
        keepPicture("n11 bent in a scene")

        // A model that moves, for the checker to look at.
        app.buttons["mode-animate"].tap()
        app.buttons["moves"].tap()
        app.buttons["Sway"].tap()
        sleep(1)
        app.buttons["send"].tap()
        menuItem("3D model", app).tap()
        sleep(8)
        keepPicture("n12 sending")
    }
}
