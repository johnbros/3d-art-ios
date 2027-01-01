import XCTest

/// Shared by the tests: fingers, and pictures of what they did.
extension XCTestCase {
    /// A test can't take a picture while it holds a finger down, so this leaves a note for
    /// the script in check.yml, which takes one from outside shortly after.
    func askForPicture(_ name: String) {
        FileManager.default.createFile(atPath: "/tmp/art3d-picture", contents: Data(name.utf8))
    }

    @MainActor func keepPicture(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }
}

/// Places on the canvas by share of the screen, and drags between them.
@MainActor struct Finger {
    let canvas: XCUIElement

    func place(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        canvas.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    func drag(
        _ x0: CGFloat, _ y0: CGFloat, to x1: CGFloat, _ y1: CGFloat, hold: Double = 0.05, stay: Double = 0
    ) {
        place(x0, y0).press(
            forDuration: hold, thenDragTo: place(x1, y1), withVelocity: 180, thenHoldForDuration: stay)
    }
}
