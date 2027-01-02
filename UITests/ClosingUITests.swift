import XCTest

/// The phone can die at any moment, and the app is given no warning. What was made has to be there
/// afterwards, without anyone having saved it.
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

        // A little further each time, for longer than it ever waits, then gone in the middle of it.
        app.buttons["mode-shapes"].tap()
        sleep(1)
        let began = Date()
        var places = [(Date(), try place(of: canvas))]
        var x = 0.62
        while Date().timeIntervalSince(began) < 20, x > 0.3 {
            finger.drag(x, 0.5, to: x - 0.03, 0.5)
            x -= 0.03
            places.append((Date(), try place(of: canvas)))
        }
        let closed = Date(), after = try reopened(app, canvas)
        keepPicture("q2 closed while busy")
        XCTAssertGreaterThan(distance(places[0].1, places[places.count - 1].1), 0.1, "It was moved")
        let kept = try XCTUnwrap(places.last { distance($0.1, after) < 0.005 }, "\(after) is somewhere it has been: \(places.map(\.1))")
        let lost = closed.timeIntervalSince(kept.0)
        print("ART: \(places.count - 1) changes in \(closed.timeIntervalSince(began)) s without a pause; \(lost) s of them lost")
        // Ten seconds, and time for a slow Mac to write it down.
        XCTAssertLessThan(lost, 14)
    }

    /// Ends the app as an empty battery would: no going to the home screen first.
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
