import XCTest

/// The system can end the app at any moment, and gives no warning. What was made has to be there
/// afterwards, without anyone having saved it. Whether it has also reached the disk, for when the
/// battery runs out, can't be seen from here: the core waits for that, see ArtStore.
final class ClosingUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor func testClosedWithoutWarning() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-startFresh", "-noLessons", "-tellTests"]
        app.launch()
        let canvas = app.descendants(matching: .any)["canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        app.buttons["mode-shapes"].tap()
        sleep(1)
        let finger = Finger(canvas: canvas)
        let start = try place(of: canvas)

        // One change, then a short pause, which is all it waits for.
        finger.drag(0.5, 0.5, to: 0.62, 0.5, hold: 0.1)
        sleep(3)
        let moved = try place(of: canvas)
        XCTAssertGreaterThan(distance(start, moved), 0.1, "It was moved")
        XCTAssertLessThan(distance(moved, try reopened(app, canvas)), 0.01, "It is where it was left")
        keepPicture("q1 closed after a pause")

        // A little further each time, with hardly a pause, for longer than it ever waits. Then gone.
        app.buttons["mode-shapes"].tap()
        sleep(1)
        let began = Date()
        var places = [(Date(), try place(of: canvas))]
        var x = 0.62
        while Date().timeIntervalSince(began) < 24, x > 0.15 {
            finger.drag(x, 0.5, to: x - 0.03, 0.5)
            x -= 0.03
            places.append((Date(), try place(of: canvas)))
        }
        let closed = Date(), after = try reopened(app, canvas)
        keepPicture("q2 closed while busy")
        XCTAssertGreaterThan(distance(places[0].1, places[places.count - 1].1), 0.1, "It was moved")
        let kept = try XCTUnwrap(places.last { distance($0.1, after) < 0.005 }, "\(after) is somewhere it has been: \(places.map(\.1))")
        let lost = closed.timeIntervalSince(kept.0), took = closed.timeIntervalSince(began)
        print("ART: \(places.count - 1) changes in \(took) s; \(lost) s of them lost")
        // Long enough that it can't pass without having saved on the way.
        XCTAssertGreaterThan(took, 16)
        // Ten seconds, and time for a slow Mac to write it down.
        XCTAssertLessThan(lost, 14)
    }

    /// When the phone is full, that has to be said for as long as it is so, and nothing may be lost
    /// by going on to something else.
    @MainActor func testAFullPhone() throws {
        let full = "/tmp/art3d-full"
        FileManager.default.createFile(atPath: full, contents: nil)
        defer { try? FileManager.default.removeItem(atPath: full) }
        let app = XCUIApplication()
        app.launchArguments = ["-startFresh", "-noLessons", "-tellTests", "-actsFull"]
        app.launch()
        let canvas = app.descendants(matching: .any)["canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        XCTAssertTrue(app.alerts.buttons["OK"].waitForExistence(timeout: 30), "It says so once")
        keepPicture("q3 a full phone")
        app.alerts.buttons["OK"].tap()
        app.buttons["mode-shapes"].tap()
        sleep(1)
        Finger(canvas: canvas).drag(0.5, 0.5, to: 0.62, 0.5, hold: 0.1)
        XCTAssertTrue(app.buttons["try now"].waitForExistence(timeout: 10), "It goes on saying so")
        keepPicture("q4 not saved yet")
        let moved = try place(of: canvas)

        // Something else can't take its place, and it says why.
        app.buttons["pieces"].tap()
        XCTAssertTrue(app.buttons["new-piece"].waitForExistence(timeout: 10))
        sleep(2)
        app.buttons["new-piece"].tap()
        XCTAssertTrue(menuItem("Character or object", app).waitForExistence(timeout: 10))
        sleep(1)
        menuItem("Character or object", app).tap()
        XCTAssertTrue(app.alerts.buttons["OK"].waitForExistence(timeout: 30))
        keepPicture("q5 stays open")
        app.alerts.buttons["OK"].tap()
        app.buttons["Close"].tap()
        sleep(2)
        XCTAssertLessThan(distance(moved, try place(of: canvas)), 0.01, "It is still there")

        // There is room again.
        try FileManager.default.removeItem(atPath: full)
        // It may have tried by itself meanwhile.
        if app.buttons["try now"].exists { app.buttons["try now"].tap() }
        XCTAssertTrue(app.buttons["try now"].waitForNonExistence(timeout: 30))
        XCTAssertLessThan(distance(moved, try reopened(app, canvas)), 0.01, "And now it is safe")
    }

    /// Ends the app where it stands: no going to the home screen first.
    @MainActor private func reopened(_ app: XCUIApplication, _ canvas: XCUIElement) throws -> [Double] {
        app.terminate()
        app.launchArguments = ["-noLessons", "-tellTests"]
        app.launch()
        XCTAssertTrue(canvas.waitForExistence(timeout: 30))
        sleep(2)
        return try place(of: canvas)
    }

    @MainActor private func place(of canvas: XCUIElement) throws -> [Double] {
        let parts = (canvas.value as? String ?? "").split(separator: "|")
        return try XCTUnwrap(parts.count == 3 ? parts[2] : nil, "The app says how things stand")
            .split(separator: " ").compactMap { Double($0) }
    }

    private func distance(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count else { return .infinity }
        return zip(a, b).map { ($0 - $1) * ($0 - $1) }.reduce(0, +).squareRoot()
    }
}
