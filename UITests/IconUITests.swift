import XCTest

final class IconUITests: XCTestCase {
    @MainActor func testHomeScreen() {
        let app = XCUIApplication()
        app.launch()
        sleep(4)
        XCUIDevice.shared.press(.home)
        sleep(4)
    }
}
