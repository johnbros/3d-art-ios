import XCTest

/// Both halves of a trip through Blender. In between, check.yml gives the file the first half
/// made to a real Blender, which puts a hat on the character.
final class BlenderUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor func testSendingToBlender() {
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
        addShape("Ball", app)
        finger.drag(0.5, 0.35, to: 0.5, 0.33, hold: 0.2)
        color("Gold", app, finger)

        app.buttons["send"].tap()
        XCTAssertTrue(app.buttons["Blender"].waitForExistence(timeout: 5))
        sleep(1)
        keepPicture("b1 send menu")
        app.buttons["Blender"].tap()
        sleep(2)
        keepPicture("b2 blender steps")
        app.buttons["Send the add-on"].tap()
        sleep(8)
        keepPicture("b3 add-on")
        // The share sheet belongs to the system. Swiping it away is how a person closes it.
        app.swipeDown(velocity: .fast)
        sleep(2)
        app.buttons["Send Piece 1"].tap()
        sleep(8)
        keepPicture("b4 piece")
    }

    /// Opens the file the way AirDrop or a tap in Messages would.
    @MainActor func testComingBackFromBlender() throws {
        let file = URL(fileURLWithPath: "/tmp/art3d-from-blender.art3d")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: file.path), "Only after Blender has made the file")
        let app = XCUIApplication()
        app.launchArguments = []
        app.open(file)
        let notice = app.staticTexts["notice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 30))
        keepPicture("b5 back from blender")
        XCTAssertTrue(notice.label.hasPrefix("From Blender: 3 new"), notice.label)
        sleep(5)
        app.buttons["turn"].tap()
        sleep(1)
        keepPicture("b6 with a hat")
        XCTAssertTrue(app.buttons["undo"].isEnabled)
        app.buttons["undo"].tap()
        sleep(1)
        keepPicture("b7 undone")
    }
}
