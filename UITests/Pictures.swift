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

/// What a person does with the shape controls.
extension XCTestCase {
    /// Writes in the one field there is, once it really has the keyboard, which a slow Mac can
    /// take a while over.
    @MainActor func write(_ text: String, _ app: XCUIApplication) {
        let field = app.textFields.firstMatch
        // The first keyboard of a simulator takes so long to come up that a look at the screen
        // meanwhile can run out of time, and that ends the test.
        sleep(10)
        XCTAssertTrue(field.waitForExistence(timeout: 30))
        for _ in 0..<5 {
            if field.value(forKey: "hasKeyboardFocus") as? Bool == true { break }
            field.tap()
            sleep(1)
        }
        field.typeText(text)
    }

    @MainActor func addShape(_ name: String, _ app: XCUIApplication) {
        app.buttons["add"].tap()
        XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 30))
        let item = app.buttons[name]
        item.tap()
        // A menu that is still opening can miss a tap.
        if !item.waitForNonExistence(timeout: 5) { item.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap() }
        sleep(2)
    }

    /// Waits for a finished picture to come up.
    @MainActor func seePicture(_ app: XCUIApplication, for seconds: TimeInterval) -> Bool {
        app.buttons["Done"].waitForExistence(timeout: seconds)
    }

    /// Swipes the system's share sheet away, which is how a person closes it.
    ///
    /// - Parameter name: the button under it that has to be back in reach.
    @MainActor func closeShareSheet(_ app: XCUIApplication, backTo name: String = "send") {
        let button = app.buttons[name].firstMatch
        for _ in 0..<4 {
            app.swipeDown(velocity: .fast)
            sleep(2)
            if button.exists, button.isHittable { return }
        }
        XCTFail("The share sheet stayed")
    }

    /// A menu item by its title. Its label can go on with a line of explanation.
    @MainActor func menuItem(_ title: String, _ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    @MainActor func use(_ tool: String, _ app: XCUIApplication) { app.buttons["tool-\(tool)"].tap() }

    /// Colors the picked shape, then taps outside the swatches to put them away.
    @MainActor func color(_ name: String, _ app: XCUIApplication, _ finger: Finger, keeping picture: String? = nil) {
        // Joining puts the tools away until it is done.
        XCTAssertTrue(app.buttons["color"].waitForExistence(timeout: 180))
        app.buttons["color"].tap()
        let swatch = app.buttons["color-\(name)"]
        XCTAssertTrue(swatch.waitForExistence(timeout: 30))
        swatch.tap()
        sleep(1)
        if let picture { keepPicture(picture) }
        // A Mac that is short of breath can miss a tap. One more is harmless only while they show.
        for _ in 0..<4 where swatch.exists {
            finger.place(0.5, 0.23).tap()
            _ = swatch.waitForNonExistence(timeout: 5)
        }
        sleep(1)
        XCTAssertFalse(swatch.exists)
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

    /// Moves along a curve through these places, the way a hand draws. XCTest only offers
    /// straight drags, so this uses the pieces those are made from, which have no public names.
    ///
    /// - Parameter rest: how long to hold still at the end.
    func trace(_ places: [(CGFloat, CGFloat)], closed: Bool = false, seconds: Double = 1.2, rest: Double = 0) {
        var points = places.map { CGPoint(x: canvas.frame.minX + canvas.frame.width * $0.0, y: canvas.frame.minY + canvas.frame.height * $0.1) }
        // Cutting corners a few times turns them into a smooth curve.
        for _ in 0..<4 {
            var next: [CGPoint] = closed ? [] : [points[0]]
            for i in 0..<(closed ? points.count : points.count - 1) {
                let a = points[i], b = points[(i + 1) % points.count]
                next.append(CGPoint(x: a.x * 0.75 + b.x * 0.25, y: a.y * 0.75 + b.y * 0.25))
                next.append(CGPoint(x: a.x * 0.25 + b.x * 0.75, y: a.y * 0.25 + b.y * 0.75))
            }
            if !closed { next.append(points[points.count - 1]) }
            points = next
        }
        if closed { points.append(points[0]) }

        let moves = points.enumerated().map { ($1, $0 == 0 ? 0 : 0.05 + seconds * Double($0) / Double(points.count - 1)) }
        play([(moves, seconds + 0.1 + rest)])
    }

    /// Holds one finger down on the way between two places while another one slides along a
    /// control, as two thumbs do.
    func drag(
        _ x0: CGFloat, _ y0: CGFloat, to x1: CGFloat, _ y1: CGFloat, while control: XCUIElement, slides way: CGFloat,
        stay: Double = 0
    ) {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: canvas.frame.minX + canvas.frame.width * x, y: canvas.frame.minY + canvas.frame.height * y)
        }
        let a = at(x0, y0), b = at(x1, y1), middle = CGPoint(x: control.frame.midX, y: control.frame.midY)
        let one = (0...20).map { i -> (CGPoint, Double) in
            let t = CGFloat(i) / 20
            return (CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), Double(t) * 0.8)
        }
        let two = (0...20).map { i -> (CGPoint, Double) in
            let t = CGFloat(i) / 20
            return (CGPoint(x: middle.x + way * t, y: middle.y), 1 + Double(t) * 0.8)
        }
        play([(one, 2.4 + stay), (two, 2 + stay)])
    }

    private func play(_ fingers: [(points: [(CGPoint, Double)], lift: Double)]) {
        func make(_ name: String) -> NSObject {
            (NSClassFromString(name) as! NSObject.Type).perform(NSSelectorFromString("alloc")).takeUnretainedValue() as! NSObject
        }
        func method<T>(_ object: NSObject, _ name: String, _: T.Type) -> (T, Selector) {
            let selector = NSSelectorFromString(name)
            XCTAssertTrue(object.responds(to: selector), "XCTest no longer has \(name)")
            return (unsafeBitCast(object.method(for: selector), to: T.self), selector)
        }
        typealias Start = @convention(c) (NSObject, Selector, CGPoint, Double) -> NSObject
        typealias Move = @convention(c) (NSObject, Selector, CGPoint, Double) -> Void
        typealias Lift = @convention(c) (NSObject, Selector, Double) -> Void
        typealias Named = @convention(c) (NSObject, Selector, NSString, Int) -> NSObject
        typealias Add = @convention(c) (NSObject, Selector, NSObject) -> Void
        typealias Play = @convention(c) (NSObject, Selector, NSObject, @escaping @convention(block) (Bool, NSError?) -> Void) -> Void

        let empty = make("XCSynthesizedEventRecord")
        let (named, namedName) = method(empty, "initWithName:interfaceOrientation:", Named.self)
        let record = named(empty, namedName, "Draw", 1)
        let (add, addName) = method(record, "addPointerEventPath:", Add.self)
        for finger in fingers {
            let blank = make("XCPointerEventPath")
            let (start, startName) = method(blank, "initForTouchAtPoint:offset:", Start.self)
            let path = start(blank, startName, finger.points[0].0, finger.points[0].1)
            let (move, moveName) = method(path, "moveToPoint:atOffset:", Move.self)
            for (p, time) in finger.points.dropFirst() { move(path, moveName, p, time) }
            let (lift, liftName) = method(path, "liftUpAtOffset:", Lift.self)
            lift(path, liftName, finger.lift)
            add(record, addName, path)
        }
        let player = XCUIDevice.shared.perform(NSSelectorFromString("eventSynthesizer")).takeUnretainedValue() as! NSObject
        let (play, playName) = method(player, "synthesizeEvent:completion:", Play.self)
        let done = XCTestExpectation(description: "drawn")
        play(player, playName, record) { worked, error in
            XCTAssertTrue(worked, error.map { "\($0)" } ?? "")
            done.fulfill()
        }
        XCTAssertEqual(XCTWaiter().wait(for: [done], timeout: 40), .completed)
    }
}
