import XCTest

final class DiagUITests: XCTestCase {
    @MainActor func testHandlesAfterColor() {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-startFresh", "-noLessons"]
        app.launch()
        let canvas = app.descendants(matching: .any)["canvas"]
        _ = canvas.waitForExistence(timeout: 30)
        sleep(2)
        let finger = Finger(canvas: canvas)
        app.buttons["mode-shapes"].tap()
        sleep(1)
        for (i, colors) in [false, true].enumerated() {
            addShape("Ball", app)
            keepPicture("z\(i) 1 added")
            if colors {
                app.buttons["color"].tap()
                sleep(1)
                app.buttons["color-Dark brown"].tap()
                sleep(1)
                keepPicture("z\(i) 2 swatches")
                finger.place(0.5, 0.23).tap()
                sleep(1)
                keepPicture("z\(i) 3 put away")
            }
            app.buttons["tool-size"].tap()
            sleep(1)
            keepPicture("z\(i) 4 size")
            app.buttons["options"].tap()
            app.buttons["Front"].tap()
            sleep(2)
            keepPicture("z\(i) 5 front")
            app.buttons["tool-move"].tap()
        }
    }
}
