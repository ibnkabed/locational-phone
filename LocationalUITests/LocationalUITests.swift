import XCTest

/// Walks the app in the simulator: search by coordinates, the settings and places sheets, then a full
/// change-and-return attempt. With no phone behind LocalDevVPN the change must fail with a clear message,
/// never crash, and «Return the real location» must still work.
final class LocationalUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launch()
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// The location permission sheet, if the simulator still shows it.
    private func dismissSystemAlert() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Allow While Using App", "Allow Once", "Allow"] {
            let b = springboard.buttons[label]
            if b.waitForExistence(timeout: 2) { b.tap(); return }
        }
    }

    func testWalkThrough() throws {
        dismissSystemAlert()
        let search = app.textFields["search"]
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        let status = app.staticTexts["status"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.label, "Ready")
        shot("01-start")

        search.tap()
        search.typeText("21.422487, 39.826206\n")
        let coords = app.staticTexts["coordinates"]
        XCTAssertTrue(coords.waitForExistence(timeout: 10))
        XCTAssertTrue(coords.label.contains("21.422487"), coords.label)
        sleep(2)
        shot("02-place-chosen")

        app.buttons["settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        shot("03-settings")
        app.navigationBars["Settings"].buttons["Done"].tap()

        app.buttons["places"].tap()
        XCTAssertTrue(app.navigationBars["Places"].waitForExistence(timeout: 5))
        shot("04-places")
        app.navigationBars["Places"].buttons["Done"].tap()

        let start = app.buttons["start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        sleep(1)
        shot("05-started")

        // No phone answers at 10.7.0.1 here: the attempt must end in «Failed» with its reason, and the app stays up.
        expectation(for: NSPredicate(format: "label == %@", "Failed"), evaluatedWith: status)
        waitForExpectations(timeout: 120)
        XCTAssertEqual(app.state, .runningForeground)
        shot("06-no-phone-message")

        app.buttons["return"].tap()
        sleep(3)
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(start.isEnabled)
        shot("07-returned")
    }
}
