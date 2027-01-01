import XCTest

/// Uses the app the way a finger would, in the simulator, and keeps pictures of it.
final class SculptingUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor func testSculptingWithAFinger() {
        let app = XCUIApplication()
        app.launchArguments = ["-startFresh"]
        app.launch()

        let canvas = app.descendants(matching: .any)["canvas"]
        let undo = app.buttons["undo"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        XCTAssertTrue(undo.waitForExistence(timeout: 10))
        XCTAssertFalse(undo.isEnabled)
        sleep(2)
        keepPicture("1 start")

        func place(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
            canvas.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
        }
        func drag(_ a: XCUICoordinate, _ b: XCUICoordinate, hold: Double = 0.05, stay: Double = 0) {
            a.press(forDuration: hold, thenDragTo: b, withVelocity: 180, thenHoldForDuration: stay)
        }

        let lesson = app.staticTexts["lesson"]
        func expectLesson(_ start: String) {
            let shown = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "label BEGINSWITH %@", start), object: lesson)
            XCTAssertEqual(XCTWaiter().wait(for: [shown], timeout: 12), .completed, "Waiting for: \(start)")
        }
        expectLesson("Drag on the clay")

        // Face the front, then raise a brow.
        drag(place(0.1, 0.72), place(0.255, 0.72))
        XCTAssertFalse(undo.isEnabled, "Turning is not a change to undo")
        drag(place(0.56, 0.41), place(0.72, 0.40))
        XCTAssertTrue(undo.waitForExistence(timeout: 2) && undo.isEnabled)
        drag(place(0.56, 0.41), place(0.72, 0.40))

        // The lessons move on as each thing is done.
        expectLesson("Pinch")
        keepPicture("2 brow")
        canvas.pinch(withScale: 1.6, velocity: 1)
        expectLesson("Drag the Size dial")
        keepPicture("3 pinched")
        app.buttons["turn"].tap()
        sleep(1)

        let size = app.buttons["brush"]
        func onDial(_ y: CGFloat) -> XCUICoordinate {
            size.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: y))
        }
        askForPicture("held-size")
        drag(onDial(0.5), onDial(-0.4), stay: 10)
        expectLesson("Tap the Size dial")
        drag(onDial(0.5), onDial(1.4))
        size.tap()
        expectLesson("Tap with two fingers")

        // Dig an eye, and take it back with two fingers.
        drag(place(0.60, 0.455), place(0.67, 0.455), hold: 0.3)
        askForPicture("held-eye")
        drag(place(0.60, 0.455), place(0.67, 0.455), hold: 0.3, stay: 10)
        let redo = app.buttons["redo"]
        XCTAssertFalse(redo.isEnabled, "Nothing has been undone yet")
        canvas.twoFingerTap()
        sleep(1)
        XCTAssertTrue(redo.isEnabled)
        XCTAssertFalse(lesson.exists, "Every lesson is done")
        keepPicture("3 eye")
        redo.tap()

        // Move in and work finer.
        place(0.64, 0.455).doubleTap()
        sleep(1)
        drag(place(0.35, 0.47), place(0.6, 0.47), hold: 0.3)
        XCTAssertFalse(redo.isEnabled)
        keepPicture("4 zoomed in")
        app.buttons["turn"].tap()
        sleep(1)

        app.buttons["brush-grab"].tap()
        drag(place(0.5, 0.49), place(0.5, 0.54), hold: 0.3)
        keepPicture("5 nose")

        // Three-quarter view, by the dial.
        let dial = app.buttons["turn"]
        dial.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: dial.coordinate(withNormalizedOffset: CGVector(dx: 1.0, dy: 0.7)))
        sleep(1)
        keepPicture("5 turned")

        app.buttons["detail"].tap()
        XCTAssertTrue(app.staticTexts["notice"].waitForExistence(timeout: 10))
        keepPicture("5 told about detail")
        sleep(3)
        app.buttons["options"].tap()
        app.buttons["Show speed"].tap()
        XCTAssertTrue(app.staticTexts["speed"].waitForExistence(timeout: 5))
        sleep(1)
        keepPicture("6 finer")

        undo.tap()
        undo.tap()
        XCTAssertTrue(app.buttons["redo"].isEnabled)

        // The art survives leaving and being closed.
        XCUIDevice.shared.press(.home)
        sleep(4)
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(undo.waitForExistence(timeout: 30))
        sleep(2)
        keepPicture("7 reopened")

        app.buttons["shapes"].tap()
        sleep(1)
        keepPicture("8 shapes")
        app.buttons["Cone"].tap()
        sleep(2)
        keepPicture("9 cone")
        XCTAssertTrue(undo.isEnabled)
    }

    /// A test can't take a picture while it holds a finger down, so this leaves a note for
    /// the script in check.yml, which takes one from outside shortly after.
    private func askForPicture(_ name: String) {
        FileManager.default.createFile(atPath: "/tmp/art3d-picture", contents: Data(name.utf8))
    }

    @MainActor private func keepPicture(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }
}
