import XCTest

/// Moves in close to carve an eye, then protects a part, works around it, and hides it.
final class DetailUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor func testFineDetail() {
        let app = XCUIApplication()
        app.launchArguments = ["-startFresh"]
        app.launch()
        let canvas = app.descendants(matching: .any)["canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["brush-crease"].waitForExistence(timeout: 10))
        sleep(2)
        let finger = Finger(canvas: canvas)
        app.buttons["options"].tap()
        app.buttons["Front"].tap()
        sleep(1)
        app.buttons["options"].tap()
        app.buttons["Show speed"].tap()

        // A brow and a socket from afar, then the eye from close by.
        finger.trace([(0.58, 0.41), (0.67, 0.39), (0.76, 0.42)])
        finger.trace([(0.58, 0.41), (0.67, 0.39), (0.76, 0.42)])
        finger.place(0.67, 0.45).doubleTap()
        sleep(1)
        finger.place(0.5, 0.47).doubleTap()
        sleep(1)
        keepPicture("f1 close")
        app.buttons["brush-crease"].tap()
        for _ in 0..<2 {
            finger.trace([(0.2, 0.47), (0.35, 0.38), (0.6, 0.36), (0.82, 0.47)])
            finger.trace([(0.2, 0.47), (0.4, 0.55), (0.62, 0.55), (0.82, 0.47)])
        }
        finger.trace([(0.42, 0.45), (0.5, 0.41), (0.58, 0.45), (0.58, 0.49), (0.5, 0.52), (0.42, 0.49)], closed: true)
        for x in stride(from: 0.28, through: 0.76, by: 0.08) {
            finger.trace([(x, 0.36), (x - 0.01 + (x - 0.5) * 0.12, 0.33), (x + (x - 0.5) * 0.25, 0.305)], seconds: 0.4)
        }
        sleep(1)
        keepPicture("f2 eye up close")
        app.buttons["options"].tap()
        app.buttons["Front"].tap()
        sleep(1)
        // Once more, to see all of it.
        app.buttons["options"].tap()
        app.buttons["Front"].tap()
        sleep(1)
        keepPicture("f3 both eyes")

        app.buttons["brush-protect"].tap()
        finger.trace([(0.3, 0.55), (0.5, 0.57), (0.7, 0.55)])
        finger.trace([(0.3, 0.59), (0.5, 0.61), (0.7, 0.59)])
        sleep(1)
        keepPicture("f4 protected")
        app.buttons["brush-grab"].tap()
        finger.drag(0.5, 0.64, to: 0.5, 0.72, hold: 0.2)
        sleep(1)
        keepPicture("f5 pulled around it")
        app.buttons["brush-protect"].tap()
        app.buttons["hide blue"].tap()
        sleep(1)
        keepPicture("f6 hidden")
        app.buttons["show blue"].tap()
        app.buttons["clear blue"].tap()
        XCTAssertTrue(app.buttons["hide blue"].waitForNonExistence(timeout: 5), "Nothing is blue, and there is still a button to hide it")

        app.buttons["detail"].tap()
        sleep(1)
        keepPicture("f7 detail menu")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Even out")).firstMatch.tap()
        sleep(3)
        keepPicture("f8 evened out")
    }
}
