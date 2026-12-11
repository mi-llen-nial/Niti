import XCTest

extension LiveFlowTests {
  /// Uses real authentication and notification lookup on an isolated, seeded local API.
  func testSystemPushOpensExactChatAndCommentAcrossLaunchStates() async throws {
    #if targetEnvironment(simulator)
    guard let trigger = ProcessInfo.processInfo.environment["NITI_TEST_PUSH_ROUTES_URL"].flatMap(URL.init(string:)),
          trigger.host == "127.0.0.1",
          let caseID = ProcessInfo.processInfo.environment["NITI_TEST_PUSH_CASE_ID"],
          let messageID = ProcessInfo.processInfo.environment["NITI_TEST_PUSH_MESSAGE_ID"] else {
      throw XCTSkip("Run scripts/test-ios-push-routes.py with a disposable simulator and local test database")
    }
    continueAfterFailure = false
    let app = try await signInSeededUser("dina@example.com")
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    app.tabBars.buttons["Профиль"].tap()
    let permission = springboard.alerts.firstMatch
    if permission.waitForExistence(timeout: 5) {
      let allow = permission.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "Разрешить"])).firstMatch
      XCTAssertTrue(allow.exists)
      allow.tap()
    }

    func tapPush(_ event: String) async throws {
      let (_, response) = try await URLSession.shared.data(from: trigger.appendingPathComponent(event))
      XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
      let banner = springboard.descendants(matching: .any)["NotificationShortLookView"].firstMatch
      XCTAssertTrue(banner.waitForExistence(timeout: 12))
      banner.tap()
      XCTAssertTrue(app.wait(for: .runningForeground, timeout: 12))
    }

    func verifyChat() {
      XCTAssertTrue(app.navigationBars["serik_demo"].waitForExistence(timeout: 15))
      let message = app.descendants(matching: .any)["chatMessage-\(messageID)"].firstMatch
      XCTAssertTrue(message.waitForExistence(timeout: 15))
      XCTAssertTrue(message.isHittable, "The push target must be visible without scrolling")
      XCTAssertTrue(app.staticTexts["Футляр передали на остановке."].exists)
    }

    app.terminate()
    try await tapPush("chat")
    verifyChat()

    // A different event must replace the already presented navigation state.
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 8))
    try await tapPush("comment")
    XCTAssertTrue(app.navigationBars["Объявление"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.staticTexts["У нашей смены осталась общая фотография. Попробую найти знакомых."].waitForExistence(timeout: 15))
    XCTAssertFalse(app.navigationBars["serik_demo"].exists)
    app.buttons["Закрыть"].tap()
    XCTAssertTrue(app.tabBars.buttons["Входящие"].waitForExistence(timeout: 8))

    // A deep-link sheet must finish dismissing before the next push opens a chat.
    app.open(try XCTUnwrap(URL(string: "niti://case/\(caseID)")))
    XCTAssertTrue(app.navigationBars["Объявление"].waitForExistence(timeout: 10))
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 8))
    try await tapPush("chat")
    verifyChat()
    app.buttons["Закрыть"].tap()
    app.tabBars.buttons["Лента"].tap()

    // Foreground delivery follows the same route and may reopen the same event.
    try await tapPush("chat")
    verifyChat()
    #endif
  }
}
