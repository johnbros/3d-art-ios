import XCTest

/// Draws a face on a ball, gives it ears, rubs something out, and sketches on a flat sheet.
final class DrawingUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor func testDrawing() {
        let app = XCUIApplication()
        app.launchArguments = ["-startFresh"]
        app.launch()
        let canvas = app.descendants(matching: .any)["canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["mode-draw"].waitForExistence(timeout: 10))
        sleep(2)
        let finger = Finger(canvas: canvas)
        app.buttons["mode-shapes"].tap()
        color("Orange", app, finger)
        app.buttons["options"].tap()
        app.buttons["Front"].tap()
        app.buttons["mode-draw"].tap()
        sleep(1)
        keepPicture("d1 draw")

        func ink(_ name: String) {
            app.buttons["color"].tap()
            XCTAssertTrue(app.buttons["color-\(name)"].waitForExistence(timeout: 5))
            app.buttons["color-\(name)"].tap()
            finger.place(0.5, 0.23).tap()
            sleep(1)
        }
        func thickness(up: CGFloat) {
            let dial = app.otherElements["pen-size"].exists ? app.otherElements["pen-size"] : app.descendants(matching: .any)["pen-size"]
            let middle = dial.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            middle.press(forDuration: 0.1, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: -up)))
        }
        ink("Black")
        thickness(up: 85)
        finger.place(0.64, 0.45).tap()
        thickness(up: -110)
        finger.trace([(0.5, 0.56), (0.55, 0.585), (0.62, 0.555)])
        finger.trace([(0.60, 0.39), (0.66, 0.375), (0.72, 0.395)])
        sleep(1)
        keepPicture("d2 face")
        ink("White")
        finger.trace([(0.72, 0.53), (0.85, 0.52), (0.95, 0.50)])
        finger.trace([(0.72, 0.55), (0.85, 0.56), (0.95, 0.57)])

        app.buttons["pen-puff"].tap()
        sleep(1)
        keepPicture("d3 puff")
        ink("Brown")
        askForPicture("held-draw")
        finger.trace(
            [(0.58, 0.34), (0.66, 0.24), (0.80, 0.24), (0.84, 0.32), (0.78, 0.40), (0.68, 0.39)], closed: true,
            seconds: 5)
        sleep(3)
        keepPicture("d4 ears")

        let view = app.descendants(matching: .any)["turn"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        view.press(forDuration: 0.1, thenDragTo: view.withOffset(CGVector(dx: -80, dy: 25)))
        sleep(1)
        keepPicture("d5 from the side")

        app.buttons["pen-erase"].tap()
        finger.trace([(0.80, 0.50), (0.84, 0.60), (0.9, 0.5), (0.92, 0.62)])
        sleep(1)
        keepPicture("d6 erased")
        app.buttons["undo"].tap()

        // A flat drawing in a new, empty scene.
        app.buttons["pieces"].tap()
        sleep(1)
        app.buttons["new-piece"].tap()
        app.buttons["Room or scene"].tap()
        sleep(3)
        app.buttons["mode-draw"].tap()
        app.buttons["sheet"].tap()
        sleep(2)
        app.buttons["pen-line"].tap()
        finger.trace([(0.3, 0.55), (0.3, 0.4), (0.5, 0.3), (0.7, 0.4), (0.7, 0.55)], closed: true)
        finger.trace([(0.4, 0.55), (0.42, 0.45), (0.58, 0.46), (0.6, 0.55)], rest: 0)
        finger.trace([(0.25, 0.6), (0.5, 0.605), (0.78, 0.6)], rest: 1)
        sleep(1)
        keepPicture("d7 sheet")
        app.buttons["sheet"].tap()
        view.press(forDuration: 0.1, thenDragTo: view.withOffset(CGVector(dx: -60, dy: 30)))
        app.buttons["make clay"].tap()
        sleep(4)
        keepPicture("d8 clay")
    }
}
