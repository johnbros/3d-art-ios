import XCTest

/// Taps every choice there is in every menu. A row that lay over the tools once couldn't be tapped
/// at all, and nothing but a finger finds that out.
final class MenusUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor private func open() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-startFresh", "-noLessons"]
        app.launch()
        XCTAssertTrue(app.buttons["mode-shapes"].waitForExistence(timeout: 30))
        sleep(3)
        return app
    }

    /// Opens something and picks from it, which has to close it.
    @MainActor private func pick(_ item: String, from button: String, _ app: XCUIApplication) {
        let choice = app.buttons[item].firstMatch
        app.buttons[button].tap()
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "\(button) has no \(item)")
        // One that is still opening can miss a tap.
        sleep(1)
        choice.tap()
        XCTAssertTrue(choice.waitForNonExistence(timeout: 5), "\(item) in \(button) doesn't answer")
        sleep(1)
    }

    @MainActor func testEveryShape() {
        let app = open()
        app.buttons["mode-shapes"].tap()
        for shape in ["Ball", "Egg", "Block", "Tube", "Cone", "Ring", "Slab", "Wall"] { pick(shape, from: "add", app) }
        keepPicture("m1 every shape")
        pick("From My art", from: "add", app)
        sleep(1)
        keepPicture("m2 from my art")
    }

    @MainActor func testEverySky() {
        let app = open()
        app.buttons["mode-scene"].tap()
        sleep(1)
        for sky in ["Studio", "Morning", "Midday", "Sunset", "Night", "Dark"] { pick(sky, from: "sky", app) }
        for shape in ["Tall", "Square", "Wide"] { pick(shape, from: "shape", app) }
        pick("Keep this view", from: "views", app)
        keepPicture("m3 dark and wide")
    }

    @MainActor func testEveryMove() {
        let app = open()
        app.buttons["mode-animate"].tap()
        sleep(1)
        for move in ["Spin", "Float", "Sway", "Hop"] {
            pick(move, from: "moves", app)
            if app.buttons["play"].label == "Pause" { app.buttons["play"].tap() }
        }
        pick("Hold still here", from: "time options", app)
        pick("Delete all movement", from: "time options", app)
        keepPicture("m4 still again")
    }

    /// A room needs a floor, so asking for one in a piece without starts a scene.
    @MainActor func testARoomFromAPiece() {
        let app = open()
        app.buttons["mode-shapes"].tap()
        pick("Room", from: "add", app)
        XCTAssertTrue(app.buttons["Start a scene"].waitForExistence(timeout: 5))
        keepPicture("m3 room in a piece")
        app.buttons["Start a scene"].tap()
        XCTAssertTrue(app.staticTexts["notice"].waitForExistence(timeout: 20))
        sleep(2)
        keepPicture("m4 a room")
        // Every straight view, each told by the dial too.
        let dial = app.descendants(matching: .any)["turn"].firstMatch
        for (view, said) in [("front", "From the front"), ("side", "From the side"), ("top", "From above"), ("angle", "At an angle")] {
            app.buttons["look-\(view)"].tap()
            sleep(1)
            XCTAssertEqual(dial.value as? String, said)
            keepPicture("m4 \(view)")
        }
        // A ceiling, every arch for it, and the wall under its end.
        pick("Ceiling", from: "add", app)
        sleep(2)
        keepPicture("m4 ceiling")
        for arch in ["low", "round", "turn"] {
            app.buttons["arch-\(arch)"].tap()
            sleep(1)
            keepPicture("m4 arch \(arch)")
        }
        app.buttons["arch-turn"].tap()
        XCTAssertTrue(app.buttons["fill it"].waitForExistence(timeout: 15))
        app.buttons["fill it"].tap()
        sleep(1)
        XCTAssertFalse(app.buttons["fill it"].exists)
        keepPicture("m4 filled")
        app.buttons["arch-flat"].tap()
        pick("Block", from: "add", app)
        app.buttons["mode-paint"].tap()
        app.buttons["color"].tap()
        app.buttons["Black"].firstMatch.tap()
        sleep(1)
        keepPicture("m5 black")
    }
}
