import XCTest

@MainActor final class VisualSmokeTests: XCTestCase {
  func testExistingSessionScreens() async throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
    guard app.buttons["Создать дело"].waitForExistence(timeout: 20) else {
      throw XCTSkip("Run the real login test first on this simulator")
    }
    capture(app, "visual-feed")
    app.buttons["Рядом"].tap()
    XCTAssertTrue(app.buttons["Использовать мою геопозицию"].waitForExistence(timeout: 10))
    capture(app, "visual-nearby")
    let drawer = app.buttons["nearbyDrawer"]
    let start = drawer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 110)))
    XCTAssertEqual(drawer.label, "Развернуть список")
    // MapKit resizes its tiles after the SwiftUI panel has settled.
    try await Task.sleep(for: .seconds(1))
    capture(app, "settled-nearby-map")
    let bottom = drawer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    bottom.press(forDuration: 0.1, thenDragTo: bottom.withOffset(CGVector(dx: 0, dy: -140)))
    XCTAssertTrue(app.buttons["5 км"].waitForExistence(timeout: 5))
    app.buttons["Активность"].tap()
    XCTAssertTrue(app.buttons["Чаты"].waitForExistence(timeout: 10))
    capture(app, "visual-activity")
    app.buttons["Профиль"].tap()
    XCTAssertTrue(app.buttons["Мои дела"].waitForExistence(timeout: 10))
    capture(app, "visual-profile")
  }
  func testNativeTabsAndModalControls() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
    guard app.buttons["Создать дело"].waitForExistence(timeout: 20) else {
      throw XCTSkip("Requires an existing real local API session")
    }
    let tabs = app.tabBars.firstMatch
    XCTAssertTrue(tabs.waitForExistence(timeout: 5), "The navigation must use the native tab bar")
    let create = app.buttons["Создать дело"]
    XCTAssertGreaterThan(create.frame.midX, tabs.buttons["Профиль"].frame.midX)
    for title in ["Лента", "Рядом", "Активность", "Профиль"] {
      let tab = tabs.buttons[title]
      XCTAssertTrue(tab.exists)
      tab.tap()
      XCTAssertTrue(tab.isSelected)
      create.tap()
      let close = app.navigationBars.buttons["Отмена"]
      XCTAssertTrue(close.waitForExistence(timeout: 5))
      XCTAssertFalse(
        app.staticTexts["Отмена"].exists,
        "The close action must be an icon with an accessibility label")
      if title == "Лента" { capture(app, "native-composer") }
      // UIKit's native toolbar may report the 36pt glass circle as its AX frame.
      // Exercise the actual 44pt hit region instead of measuring that decoration.
      let edge = title == "Рядом" ? CGVector(dx: 0, dy: 21) : CGVector(dx: -21, dy: 0)
      close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        .withOffset(edge).tap()
      if app.buttons["Сохранить черновик"].waitForExistence(timeout: 1) {
        app.buttons["Сохранить черновик"].tap()
      }
      XCTAssertTrue(tab.waitForExistence(timeout: 5))
      XCTAssertTrue(tab.isSelected, "Dismissal must preserve the section that opened the composer")
      XCTAssertFalse(create.isSelected)
    }
    tabs.buttons["Лента"].tap()
    capture(app, "native-feed")
    app.buttons["Фильтры"].tap()
    let done = app.navigationBars.buttons["Готово"]
    XCTAssertTrue(done.waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["Готово"].exists)
    capture(app, "native-filter")
    done.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      .withOffset(CGVector(dx: 21, dy: 0)).tap()
    XCTAssertTrue(tabs.buttons["Лента"].waitForExistence(timeout: 5))
    XCTAssertTrue(tabs.buttons["Лента"].isSelected)
  }
  private func capture(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
