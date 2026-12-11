import XCTest

final class AppUpdateUITests: XCTestCase {
  @MainActor func testOptionalAndRequiredUpdatesOpenTestFlight() {
    for mode in ["optional", "required"] {
      let app = XCUIApplication()
      app.launchEnvironment["NITI_UI_TEST_UPDATE_MODE"] = mode
      app.launch()
      XCTAssertTrue(app.staticTexts["Доступно обновление"].waitForExistence(timeout: 8))
      app.buttons["Обновить"].tap()
      if mode == "optional" {
        app.buttons["Не сейчас"].tap()
      } else {
        XCTAssertFalse(app.buttons["Не сейчас"].exists)
        app.buttons["Проверить снова"].tap()
      }
      let destination = app.staticTexts["update-destination"]
      XCTAssertTrue(destination.waitForExistence(timeout: 5))
      XCTAssertEqual(destination.label, "https://apps.apple.com/app/testflight/id899247664")
      XCTAssertFalse(app.staticTexts["Доступно обновление"].exists)
      app.terminate()
    }
  }
}

