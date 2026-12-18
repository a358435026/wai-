import XCTest

final class VelaUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--vela-demo-test"]
        app.launch()
        XCTAssertTrue(app.buttons["velaStart"].waitForExistence(timeout: 15))
        return app
    }
    func testOfflineDialogueAndTradeSheet() {
        let app = launch()
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Vela home"; shot.lifetime = .keepAlways
        add(shot)
        app.buttons["velaStart"].tap()
        let last = app.staticTexts["velaMessage.4"]
        XCTAssertTrue(last.waitForExistence(timeout: 14))
        XCTAssertTrue(last.label.contains("15 días"))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format:"enabled == true"), object:app.buttons["velaRole"])
        XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:8),.completed)
        app.buttons["velaRole"].tap()
        XCTAssertTrue(app.buttons["velaRole.trade"].waitForExistence(timeout: 5))
        app.buttons["velaRole.trade"].tap()
        XCTAssertTrue(app.buttons["velaTradeQuote"].waitForExistence(timeout: 5))
        app.buttons["velaTradeQuote"].tap()
        XCTAssertTrue(app.textFields["velaSKU"].waitForExistence(timeout: 6))
    }
    func testLanguageAndConnection() {
        let app = launch()
        app.buttons["velaLanguage"].tap()
        XCTAssertTrue(app.buttons["velaPartner.en"].waitForExistence(timeout: 6))
        app.buttons["velaPartner.en"].tap()
        XCTAssertTrue(app.buttons["velaSettings"].waitForExistence(timeout: 6))
        app.buttons["velaSettings"].tap()
        XCTAssertTrue(app.switches["velaDemo"].waitForExistence(timeout: 6))
        app.switches["velaDemo"].firstMatch.coordinate(withNormalizedOffset:CGVector(dx:0.92,dy:0.5)).tap()
        XCTAssertTrue(app.textFields["velaServer"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.secureTextFields["velaToken"].exists)
    }
}
