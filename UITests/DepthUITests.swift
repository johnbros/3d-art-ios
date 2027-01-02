import XCTest

/// Pulls clay and draws lines where near and far matter, and steers them with the depth bar.
final class DepthUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor private func start(_ more: String...) -> (app: XCUIApplication, finger: Finger) {
        let app = XCUIApplication()
        app.launchArguments = ["-startFresh"] + more
        app.launch()
        let canvas = app.descendants(matching: .any)["canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["mode-sculpt"].waitForExistence(timeout: 10))
        sleep(2)
        return (app, Finger(canvas: canvas))
    }

    @MainActor private func slide(_ bar: XCUIElement, by way: CGFloat, stay: Double = 0.1) {
        let middle = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.1, thenDragTo: middle.withOffset(CGVector(dx: way, dy: 0)), withVelocity: 120, thenHoldForDuration: stay)
    }

    @MainActor func testPullingClay() {
        let (app, finger) = start()
        let bar = app.descendants(matching: .any)["depth"].firstMatch
        app.buttons["brush-grab"].tap()
        sleep(4)
        XCTAssertFalse(bar.exists, "Nothing has been pulled yet")
        keepPicture("p1 grab")
        // Down from the forehead, looked at from a little above.
        askForPicture("held-pull")
        finger.drag(0.5, 0.42, to: 0.5, 0.56, hold: 0.3, stay: 7)
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        sleep(2)
        keepPicture("p2 let go")
        askForPicture("held-bar")
        slide(bar, by: -110, stay: 7)
        sleep(2)
        keepPicture("p3 pulled out")
        app.buttons["undo"].tap()
        XCTAssertFalse(app.buttons["undo"].isEnabled, "One pull is one step")
        XCTAssertTrue(bar.waitForNonExistence(timeout: 5))

        // Both thumbs at once.
        finger.drag(0.4, 0.45, to: 0.35, 0.40)
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        askForPicture("held-both")
        finger.drag(0.6, 0.5, to: 0.72, 0.44, while: bar, slides: -90, stay: 7)
        sleep(2)
        keepPicture("p4 both thumbs")

        // A spot, pushed in.
        finger.place(0.5, 0.62).tap()
        sleep(1)
        keepPicture("p5 spot")
        slide(bar, by: 90)
        sleep(2)
        keepPicture("p6 pushed in")
    }

    @MainActor func testDrawingInDepth() {
        let (app, finger) = start("-noLessons")
        let bar = app.descendants(matching: .any)["depth"].firstMatch
        app.buttons["mode-draw"].tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["depth-last"].isEnabled)
        sleep(1)
        keepPicture("q1 draw")
        // A ring around the ball: over the front of it, and through the air beside it.
        askForPicture("held-ring")
        finger.trace([(0.06, 0.47), (0.3, 0.52), (0.7, 0.52), (0.94, 0.47)], seconds: 3, rest: 5)
        sleep(2)
        keepPicture("q2 ring")
        finger.trace([(0.1, 0.30), (0.25, 0.27), (0.4, 0.29)])
        XCTAssertTrue(app.buttons["depth-last"].isSelected)
        askForPicture("held-push")
        slide(bar, by: -100, stay: 7)
        sleep(2)
        keepPicture("q3 pushed")
        app.buttons["depth-next"].tap()
        let notice = app.staticTexts["notice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        askForPicture("held-next")
        slide(bar, by: 110, stay: 7)
        sleep(1)
        XCTAssertTrue(notice.label.contains("behind"), notice.label)
        keepPicture("q4 next")
        XCTAssertEqual(app.buttons["line-stick"].value as? String, "Off")
        slide(bar, by: -140)
        slide(bar, by: -140)
        slide(bar, by: -60)
        sleep(2)
        XCTAssertFalse(notice.label.contains("behind"), notice.label)
        keepPicture("q4 in front")
        finger.trace([(0.1, 0.60), (0.5, 0.58), (0.9, 0.60)])
        sleep(1)
        keepPicture("q5 drawn in front")
        XCTAssertFalse(app.descendants(matching: .any)["side-view"].exists)
    }

    /// Puts a pull and a line right afterwards, with a finger that shakes and lands a little off.
    @MainActor func testMovingItAfterwards() {
        let (app, finger) = start()
        let grip = app.descendants(matching: .any)["grip"].firstMatch
        func nudge(by way: CGVector, stay: Double = 0) {
            let size = finger.canvas.frame.size, at = CGPoint(x: grip.frame.midX + 13, y: grip.frame.midY - 11)
            finger.trace((0...8).map { i in
                let t = CGFloat(i) / 8, off: CGFloat = i == 0 || i == 8 ? 0 : i % 2 == 0 ? 4 : -4
                return ((at.x + way.dx * t + off) / size.width, (at.y + way.dy * t - off) / size.height)
            }, rest: stay)
        }
        app.buttons["brush-grab"].tap()
        sleep(1)
        keepPicture("n1 how big")
        sleep(3)
        finger.drag(0.45, 0.38, to: 0.36, 0.26)
        XCTAssertTrue(grip.waitForExistence(timeout: 5))
        sleep(2)
        keepPicture("n2 pulled")
        let before = grip.frame
        askForPicture("held-nudge")
        nudge(by: CGVector(dx: 150, dy: 30), stay: 7)
        sleep(2)
        keepPicture("n3 moved")
        XCTAssertGreaterThan(grip.frame.midX, before.midX + 40)
        XCTAssertLessThan(grip.frame.midX, before.midX + 80, "Slower than the finger")
        app.buttons["undo"].tap()
        XCTAssertFalse(app.buttons["undo"].isEnabled, "It is still one step")
        XCTAssertTrue(grip.waitForNonExistence(timeout: 5))

        app.buttons["mode-draw"].tap()
        finger.trace([(0.35, 0.40), (0.45, 0.37), (0.55, 0.40)])
        XCTAssertTrue(grip.waitForExistence(timeout: 5))
        sleep(1)
        keepPicture("n4 drawn")
        nudge(by: CGVector(dx: -60, dy: 130))
        sleep(1)
        keepPicture("n5 line moved")
        sleep(3)
        keepPicture("n6 a little later")
        finger.place(grip.frame.midX / finger.canvas.frame.width, grip.frame.midY / finger.canvas.frame.height).tap()
        XCTAssertTrue(app.staticTexts["notice"].waitForExistence(timeout: 5))
        app.buttons["undo"].tap()
        XCTAssertFalse(app.buttons["undo"].isEnabled, "One line is one step, and a tap on the grip draws nothing")
    }

    /// Lumps as big as a finger pulls them, rubbed away, and creases as they come.
    @MainActor func testSmoothingLumps() {
        let (app, finger) = start("-noLessons")
        app.buttons["mirror"].tap()
        app.buttons["brush-grab"].tap()
        finger.drag(0.45, 0.42, to: 0.45, 0.36)
        finger.drag(0.62, 0.50, to: 0.66, 0.46)
        finger.drag(0.35, 0.53, to: 0.35, 0.58)
        sleep(2)
        keepPicture("s1 lumps")
        app.buttons["brush-smooth"].tap()
        func rub() {
            finger.trace((0...9).map { i in (i % 2 == 0 ? 0.25 : 0.75, 0.36 + 0.025 * CGFloat(i)) }, seconds: 3)
        }
        rub()
        sleep(1)
        keepPicture("s2 rubbed once")
        rub()
        rub()
        sleep(1)
        keepPicture("s3 rubbed three times")
        app.buttons["brush-crease"].tap()
        finger.trace([(0.25, 0.42), (0.5, 0.39), (0.75, 0.43)])
        finger.trace([(0.3, 0.52), (0.5, 0.56), (0.7, 0.52)])
        sleep(1)
        keepPicture("s4 creases")
    }

    /// A small camp, drawn with nothing but a finger, the way someone who has never used 3D would:
    /// each thing where it should appear, and the person from the head down.
    @MainActor func testDrawingACamp() {
        let (app, finger) = start("-noLessons")
        app.buttons["pieces"].tap()
        sleep(1)
        app.buttons["new-piece"].tap()
        app.buttons["Room or scene"].tap()
        sleep(3)
        app.buttons["mode-draw"].tap()
        sleep(1)

        func ink(_ name: String) {
            app.buttons["color"].tap()
            XCTAssertTrue(app.buttons["color-\(name)"].waitForExistence(timeout: 30))
            app.buttons["color-\(name)"].tap()
            finger.place(0.5, 0.23).tap()
            XCTAssertTrue(app.buttons["color-\(name)"].waitForNonExistence(timeout: 10))
        }
        func thickness(up: CGFloat) {
            let dial = app.descendants(matching: .any)["pen-size"].firstMatch
            let middle = dial.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            middle.press(forDuration: 0.1, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: -up)))
        }
        func puff(_ places: [(CGFloat, CGFloat)]) {
            finger.trace(places, closed: true)
            sleep(3)
        }
        ink("Brown")
        thickness(up: 70)
        askForPicture("held-trunk")
        finger.trace([(0.30, 0.62), (0.31, 0.52), (0.28, 0.42), (0.31, 0.33)], seconds: 3, rest: 0.3)
        thickness(up: -55)
        finger.trace([(0.295, 0.45), (0.38, 0.40), (0.46, 0.37)])
        finger.trace([(0.29, 0.40), (0.22, 0.36), (0.16, 0.31)])
        finger.trace([(0.31, 0.34), (0.36, 0.29), (0.37, 0.25)])
        finger.trace([(0.62, 0.66), (0.70, 0.64), (0.78, 0.63)])
        finger.trace([(0.63, 0.63), (0.70, 0.645), (0.79, 0.66)])
        app.buttons["pen-puff"].tap()
        ink("Dark green")
        puff([(0.06, 0.31), (0.14, 0.25), (0.25, 0.28), (0.20, 0.35)])
        puff([(0.27, 0.26), (0.37, 0.21), (0.48, 0.25), (0.38, 0.30)])
        puff([(0.39, 0.36), (0.48, 0.30), (0.58, 0.35), (0.49, 0.40)])
        ink("Orange")
        puff([(0.65, 0.64), (0.64, 0.57), (0.70, 0.49), (0.75, 0.57), (0.75, 0.64)])
        sleep(1)
        keepPicture("r1 tree and fire")
        ink("Cream")
        puff([(0.52, 0.53), (0.56, 0.50), (0.60, 0.53), (0.56, 0.56)])
        ink("Blue")
        app.buttons["pen-line"].tap()
        finger.trace([(0.56, 0.56), (0.555, 0.62), (0.56, 0.67)])
        finger.trace([(0.56, 0.60), (0.60, 0.60), (0.63, 0.615)])
        sleep(1)
        keepPicture("r2 camp")
        app.buttons["turn"].tap()
        sleep(1)
        let view = app.descendants(matching: .any)["turn"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        view.press(forDuration: 0.1, thenDragTo: view.withOffset(CGVector(dx: -70, dy: 0)))
        sleep(1)
        keepPicture("r3 camp from the side")
    }
}
