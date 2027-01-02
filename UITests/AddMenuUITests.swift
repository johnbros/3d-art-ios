import XCTest

/// Looks for what keeps the Add menu open after painting.
final class AddMenuUITests: XCTestCase {
    @MainActor private func attempt(_ name: String, paints: Bool, dabs: Bool = false, goesToPaint: Bool = true, waits: UInt32, shape: String) {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-startFresh"]
        app.launch()
        let canvas = app.descendants(matching: .any)["canvas"]
        _ = canvas.waitForExistence(timeout: 30)
        sleep(2)
        let finger = Finger(canvas: canvas)
        if goesToPaint {
            app.buttons["mode-paint"].tap()
            sleep(1)
        }
        if paints {
            app.buttons["paint-fill"].tap()
            finger.place(0.5, 0.47).tap()
            sleep(1)
        }
        if dabs {
            app.buttons["paint-brush"].tap()
            finger.trace([(0.5, 0.3), (0.5, 0.4), (0.5, 0.5)])
            sleep(1)
        }
        app.buttons["mode-shapes"].tap()
        if waits > 0 { sleep(waits) }
        app.buttons["add"].tap()
        let item = app.buttons[shape]
        let opened = item.waitForExistence(timeout: 5)
        item.tap()
        let closed = item.waitForNonExistence(timeout: 4)
        print("ADDMENU \(name) opened \(opened) closed \(closed)")
        keepPicture("add \(name)")
        XCTAssertTrue(closed, name)
    }

    @MainActor func testA() { attempt("plain ring", paints: false, goesToPaint: false, waits: 1, shape: "Ring") }
    @MainActor func testB() { attempt("quick ring", paints: false, goesToPaint: false, waits: 0, shape: "Ring") }
    @MainActor func testC() { attempt("filled quick ring", paints: true, waits: 0, shape: "Ring") }
    @MainActor func testD() { attempt("filled slow ring", paints: true, waits: 3, shape: "Ring") }
    @MainActor func testE() { attempt("brushed slow ring", paints: false, dabs: true, waits: 3, shape: "Ring") }
    @MainActor func testF() { attempt("filled quick egg", paints: true, waits: 0, shape: "Egg") }
}
