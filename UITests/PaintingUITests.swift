import XCTest

/// Paints a ball like a ladybug, blends, fills and picks, then tries metal and glass.
final class PaintingUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor func testPainting() {
        let app = XCUIApplication()
        app.launchArguments = ["-startFresh"]
        app.launch()
        let canvas = app.descendants(matching: .any)["canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["mode-paint"].waitForExistence(timeout: 10))
        sleep(2)
        let finger = Finger(canvas: canvas)
        app.buttons["options"].tap()
        app.buttons["Front"].tap()
        app.buttons["mode-paint"].tap()
        sleep(1)
        keepPicture("p1 paint")

        func choose(_ color: String, finish: String? = nil, keeping picture: String? = nil) {
            app.buttons["color"].tap()
            XCTAssertTrue(app.buttons["color-\(color)"].waitForExistence(timeout: 5))
            app.buttons["color-\(color)"].tap()
            if let finish { app.buttons["finish-\(finish)"].tap() }
            if let picture {
                sleep(1)
                keepPicture(picture)
            }
            finger.place(0.5, 0.21).tap()
            sleep(1)
        }
        choose("Red", finish: "shiny", keeping: "p2 colors")
        app.buttons["paint-fill"].tap()
        finger.place(0.5, 0.47).tap()
        sleep(1)
        keepPicture("p3 filled")
        app.buttons["paint-brush"].tap()
        choose("Black", finish: "shiny")
        finger.trace([(0.5, 0.26), (0.5, 0.4), (0.5, 0.55), (0.5, 0.66)])
        for (x, y) in [(0.66, 0.38), (0.8, 0.46), (0.66, 0.54)] {
            finger.trace([(x - 0.02, y), (x, y - 0.012), (x + 0.02, y), (x, y + 0.012)], closed: true, seconds: 0.6)
        }
        sleep(1)
        keepPicture("p4 ladybug")
        choose("Gold", finish: "clay")
        finger.trace([(0.56, 0.62), (0.68, 0.61), (0.8, 0.57)])
        app.buttons["paint-soften"].tap()
        for _ in 0..<3 { finger.trace([(0.56, 0.60), (0.68, 0.59), (0.8, 0.55)]) }
        sleep(1)
        keepPicture("p5 softened")

        // The same color as glass, in front of something to see through it.
        app.buttons["mode-shapes"].tap()
        app.buttons["add"].tap()
        app.buttons["Ring"].tap()
        sleep(2)
        keepPicture("p5 ring")
        choose("Sand", finish: "metal")
        sleep(1)
        keepPicture("p6 metal")
        app.buttons["copy"].tap()
        sleep(1)
        choose("Sky", finish: "glass")
        sleep(1)
        keepPicture("p7 glass")

        app.buttons["send"].tap()
        app.buttons["See it in real life"].tap()
        sleep(6)
        keepPicture("p8 sent")
    }
}
