import XCTest

/// Report a Problem on the Mac: Help › Report a Problem… and Settings both open its
/// window, and it opens again after closing it either way (Cancel, or the close button).
@MainActor
final class MacFeedbackTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = MacUITest.makeApp(library: try MacUITest.makeLibrary())
        app.launch()
        XCTAssertTrue(app.element("library.photo.0").waitForExistence(timeout: 30), "the library never loaded")
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    private var reportText: XCUIElement { app.element("feedback.text") }

    private func openFromHelpMenu() {
        app.menuBars.menuBarItems["Help"].click()
        app.menuItems["Report a Problem…"].click()
        XCTAssertTrue(reportText.waitForExistence(timeout: 5), "Report a Problem didn't open")
    }

    private func waitUntilClosed(_ message: String) {
        let gone = NSPredicate(format: "exists == false")
        let expectation = XCTNSPredicateExpectation(predicate: gone, object: reportText)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 5), .completed, message)
    }

    func testOpensAgainAfterClosing() throws {
        openFromHelpMenu()
        // The send buttons enable once the logs are read.
        let email = app.element("feedback.email")
        XCTAssertTrue(email.waitForExistence(timeout: 5))
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: email)
        XCTAssertEqual(XCTWaiter().wait(for: [enabled], timeout: 20), .completed, "the send buttons never enabled")
        let window = app.windows.containing(.any, identifier: "feedback.text").firstMatch
        let attachment = XCTAttachment(screenshot: window.screenshot())
        attachment.name = "feedback"
        attachment.lifetime = .keepAlways
        add(attachment)

        app.element("feedback.cancel").click()
        waitUntilClosed("Cancel didn't close the report")
        openFromHelpMenu()

        // The window's own close button.
        app.windows.containing(.any, identifier: "feedback.text").firstMatch.buttons[XCUIIdentifierCloseWindow].click()
        waitUntilClosed("the close button didn't close the report")
        openFromHelpMenu()
        app.element("feedback.cancel").click()
        waitUntilClosed("Cancel didn't close the report")

        // From Settings.
        app.typeKey(",", modifierFlags: .command)
        let report = app.element("settings.report")
        XCTAssertTrue(report.waitForExistence(timeout: 5), "Settings has no Report a Problem")
        report.click()
        XCTAssertTrue(reportText.waitForExistence(timeout: 5), "Settings › Report a Problem didn't open it")
    }
}
