import XCTest

/// Uses the real local API and Mailpit. No production auth bypass or fixed OTP.
@MainActor final class LiveFlowTests: XCTestCase {
  private let api = URL(
    string:
      Bundle(for: LiveFlowTests.self).object(forInfoDictionaryKey: "NITI_TEST_API_URL") as? String
      ?? "http://127.0.0.1:8000")!
  private let mail = URL(string: "http://127.0.0.1:8025")!

  private func register(_ app: XCUIApplication, checkGuide: Bool) async throws -> String {
    guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else {
      throw XCTSkip("Requires the local API and Mailpit")
    }
    continueAfterFailure = false
    do {
      let (_, response) = try await URLSession.shared.data(
        from: api.appendingPathComponent("health/ready"))
      guard (response as? HTTPURLResponse)?.statusCode == 200 else {
        throw XCTSkip("Local API must be ready")
      }
    } catch { throw XCTSkip("Run make up for the live UI test") }
    app.launchArguments = [
      "-ui-testing-reset-session", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU",
    ]
    app.launch()
    XCTAssertTrue(app.buttons["Продолжить с почтой"].waitForExistence(timeout: 15))
    XCTAssertFalse(app.alerts.firstMatch.exists, "A clean launch must not show a storage error")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "Niti").firstMatch.exists)
    if checkGuide {
      app.buttons["Карта"].tap()
      XCTAssertTrue(app.staticTexts["Что случилось рядом"].exists)
      app.buttons["Подсказка"].tap()
      XCTAssertTrue(app.staticTexts["Узнали пропажу?"].exists)
      app.buttons["Объявление"].tap()
      screenshot(app, "00-niti-start")
    }
    app.buttons["Продолжить с почтой"].tap()
    let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10).lowercased()
    let email = "ui-\(suffix)@example.com"
    let emailField = app.textFields["emailField"]
    XCTAssertTrue(emailField.waitForExistence(timeout: 5))
    emailField.tap()
    emailField.typeText(email)
    let requestedAt = Date()
    app.buttons["requestCodeButton"].tap()
    let otp = app.secureTextFields["otpField"]
    XCTAssertTrue(otp.waitForExistence(timeout: 15))
    let code = try await codeFor(email, after: requestedAt)
    otp.tap()
    otp.typeText(code)
    app.buttons["verifyButton"].tap()
    let username = app.textFields["usernameField"]
    XCTAssertTrue(username.waitForExistence(timeout: 15))
    username.tap()
    username.typeText("ui_\(suffix)")
    let district = app.buttons["onboardingDistrict"]
    XCTAssertTrue(district.waitForExistence(timeout: 5))
    district.tap()
    let firstDistrict = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Алатауский"))
      .firstMatch
    if firstDistrict.waitForExistence(timeout: 5) {
      firstDistrict.tap()
    } else {
      app.staticTexts["Алатауский"].tap()
    }
    toggle(app, "adultToggle")
    toggle(app, "termsToggle")
    app.buttons["finishOnboardingButton"].tap()
    XCTAssertTrue(app.buttons["Создать дело"].waitForExistence(timeout: 15))
    app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    return suffix
  }

  func testRealEmailOnboardingFeedAndComposer() async throws {
    let app = XCUIApplication()
    let suffix = try await register(app, checkGuide: true)
    screenshot(app, "01-live-feed")
    app.buttons["Рядом"].tap()
    XCTAssertTrue(app.buttons["Использовать мою геопозицию"].waitForExistence(timeout: 8))
    let drawer = app.buttons["nearbyDrawer"]
    drawer.tap()
    XCTAssertEqual(drawer.label, "Развернуть список")
    XCTAssertFalse(app.buttons["5 км"].exists)
    screenshot(app, "02a-nearby-map")
    drawer.tap()
    XCTAssertTrue(app.buttons["5 км"].waitForExistence(timeout: 3))
    app.buttons["5 км"].tap()
    screenshot(app, "02-live-nearby")
    app.buttons["Создать дело"].tap()
    let story =
      "Встретились на открытой лекции о городе. Хочу вернуть забытую закладку и продолжить разговор."
    input(app, "caseStoryField", text: story)
    input(app, "casePlaceField", text: "Городская библиотека")
    let caseDistrict = app.buttons["caseDistrictPicker"]
    reveal(app, caseDistrict)
    caseDistrict.tap()
    if app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Алатауский")).firstMatch
      .waitForExistence(timeout: 5)
    {
      app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Алатауский")).firstMatch.tap()
    } else {
      app.staticTexts["Алатауский"].tap()
    }
    let chooseMap = app.buttons["Выбрать место на карте"]
    reveal(app, chooseMap)
    chooseMap.tap()
    XCTAssertTrue(app.buttons["Выбрать точку"].waitForExistence(timeout: 8))
    app.buttons["Выбрать точку"].tap()
    input(app, "caseWhenField", text: "Вчера вечером")
    input(app, "caseQuestionField", text: "Какого цвета была обложка книги?")
    let answer = app.textFields["caseAnswerField"]
    reveal(app, answer)
    answer.tap()
    answer.typeText("бирюзовая")
    if app.buttons["Готово"].exists { app.buttons["Готово"].tap() }
    toggle(app, "searchAllowedToggle")
    screenshot(app, "03-live-composer")
    let publish = app.buttons["publishCaseButton"]
    XCTAssertTrue(publish.isEnabled)
    publish.tap()
    XCTAssertTrue(app.buttons["Подтвердить результат"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.staticTexts[story].exists)
    screenshot(app, "04-live-case")
    app.buttons["Закрыть"].tap()
    app.buttons["Активность"].tap()
    screenshot(app, "05-live-activity")
    app.buttons["Профиль"].tap()
    XCTAssertTrue(app.staticTexts["ui_\(suffix)"].waitForExistence(timeout: 8))
    screenshot(app, "06-live-profile")
    let settings = app.buttons["Настройки"]
    reveal(app, settings)
    settings.tap()
    XCTAssertTrue(app.buttons["Сохранить профиль"].waitForExistence(timeout: 5))
    screenshot(app, "07-live-settings")
    app.terminate()
    app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
    XCTAssertTrue(app.buttons["Создать дело"].waitForExistence(timeout: 20))
    app.buttons["Профиль"].tap()
    XCTAssertTrue(app.staticTexts["ui_\(suffix)"].waitForExistence(timeout: 8))
    screenshot(app, "08-niti-restored-session")
  }

  func testSavedSessionLostPhoto() async throws {
    let app = XCUIApplication()
    _ = try await register(app, checkGuide: false)
    app.buttons["Создать дело"].tap()
    app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Категория")).firstMatch.tap()
    app.collectionViews.cells.buttons["Пропажи и находки"].firstMatch.tap()
    app.buttons["addCasePhotos"].tap()
    let assets = app.images.matching(NSPredicate(format: "label BEGINSWITH %@", "Фотография,"))
    XCTAssertTrue(assets.element(boundBy: 1).waitForExistence(timeout: 10))
    assets.element(boundBy: 1).tap()
    assets.element(boundBy: 0).tap()
    app.navigationBars["Фото"].buttons["Готово"].tap()
    XCTAssertTrue(app.buttons["Удалить фото 2"].waitForExistence(timeout: 10), app.debugDescription)
    app.navigationBars.buttons["Отмена"].tap()
    app.buttons["Сохранить черновик"].tap()
    XCTAssertTrue(app.navigationBars["Новое дело"].waitForNonExistence(timeout: 5))
    app.terminate()
    app.launch()
    XCTAssertTrue(app.buttons["Создать дело"].waitForExistence(timeout: 12))
    app.buttons["Создать дело"].tap()
    XCTAssertTrue(app.buttons["Удалить фото 2"].waitForExistence(timeout: 8))
    screenshot(app, "photo-composer")
    input(app, "caseStoryField", text: "Нашли связку ключей у входа в библиотеку.")
    input(app, "casePlaceField", text: "Возле библиотеки")
    reveal(app, app.buttons["caseDistrictPicker"])
    app.buttons["caseDistrictPicker"].tap()
    app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Алатауский")).firstMatch.tap()
    let map = app.buttons["Выбрать место на карте"]
    reveal(app, map)
    map.tap()
    app.buttons["Найти место"].tap()
    let search = app.textFields["placeSearchField"]
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.typeText("Гоголя")
    let result = app.collectionViews.cells.buttons.firstMatch
    if result.waitForExistence(timeout: 8) && result.isHittable {
      result.tap()
    }
    if app.buttons["Закрыть поиск"].exists && app.buttons["Закрыть поиск"].isHittable {
      app.buttons["Закрыть поиск"].tap()
    }
    app.buttons["Выбрать точку"].tap()
    input(app, "caseWhenField", text: "Утром")
    let publish = app.buttons["publishCaseButton"]
    XCTAssertTrue(publish.isEnabled)
    publish.tap()
    let gallery = app.buttons["Открыть фотографии, 2"]
    XCTAssertTrue(gallery.waitForExistence(timeout: 15))
    screenshot(app, "photo-case")
    gallery.tap()
    XCTAssertTrue(app.navigationBars["1 из 2"].waitForExistence(timeout: 6))
    XCTAssertTrue(app.images["casePhotoPixels"].waitForExistence(timeout: 5))
    screenshot(app, "photo-fullscreen")
    app.swipeLeft()
    XCTAssertTrue(app.navigationBars["2 из 2"].waitForExistence(timeout: 5))
  }

  private func codeFor(_ email: String, after requestedAt: Date) async throws -> String {
    for _ in 0..<25 {
      let (data, _) = try await URLSession.shared.data(
        from: mail.appendingPathComponent("api/v1/messages"))
      if let listing = try JSONSerialization.jsonObject(with: data) as? [String: Any],
        let messages = listing["messages"] as? [[String: Any]]
      {
        for message in messages {
          let recipients = message["To"] as? [[String: Any]] ?? []
          let created = message["Created"] as? String ?? ""
          let dateFormat = ISO8601DateFormatter()
          dateFormat.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
          let date =
            dateFormat.date(from: created) ?? ISO8601DateFormatter().date(from: created)
            ?? .distantPast
          if date >= requestedAt.addingTimeInterval(-1),
            recipients.contains(where: { $0["Address"] as? String == email }),
            let id = message["ID"] as? String
          {
            let (body, _) = try await URLSession.shared.data(
              from: mail.appendingPathComponent("api/v1/message/\(id)"))
            let json = try JSONSerialization.jsonObject(with: body) as? [String: Any]
            XCTAssertTrue((json?["Subject"] as? String ?? "").contains("Niti"))
            XCTAssertEqual((json?["From"] as? [String: Any])?["Name"] as? String, "Niti")
            let text = json?["Text"] as? String ?? ""
            let pattern = try NSRegularExpression(pattern: "(?<![0-9])[0-9]{6}(?![0-9])")
            if let match = pattern.firstMatch(
              in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text)
            {
              return String(text[range])
            }
          }
        }
      }
      try await Task.sleep(for: .seconds(1))
    }
    XCTFail("Mailpit did not receive the expected message")
    throw NSError(domain: "NitiLiveTest", code: 1)
  }

  func testSeededChatAndLargeText() async throws {
    continueAfterFailure = false
    do {
      let (_, response) = try await URLSession.shared.data(
        from: api.appendingPathComponent("health/ready"))
      guard (response as? HTTPURLResponse)?.statusCode == 200 else {
        throw XCTSkip("Local API must be ready")
      }
    } catch { throw XCTSkip("Run make up for the live UI test") }
    let app = XCUIApplication()
    app.launchArguments = [
      "-ui-testing-reset-session", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU",
    ]
    app.launch()
    XCTAssertTrue(app.buttons["Продолжить с почтой"].waitForExistence(timeout: 15))
    app.buttons["Продолжить с почтой"].tap()
    let email = "anna@example.com"
    app.textFields["emailField"].tap()
    app.textFields["emailField"].typeText(email)
    let requestedAt = Date()
    app.buttons["requestCodeButton"].tap()
    let otp = app.secureTextFields["otpField"]
    XCTAssertTrue(otp.waitForExistence(timeout: 15))
    let code = try await codeFor(email, after: requestedAt)
    otp.tap()
    otp.typeText(code)
    app.buttons["verifyButton"].tap()
    XCTAssertTrue(app.buttons["Создать дело"].waitForExistence(timeout: 15))
    screenshot(app, "08-seeded-feed")
    app.buttons["Активность"].tap()
    app.buttons["Чаты"].tap()
    let chat = app.staticTexts["Дело #1001"]
    XCTAssertTrue(chat.waitForExistence(timeout: 12))
    chat.tap()
    let field = app.textFields["Сообщение"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    field.tap()
    let message = "Спасибо за помощь, все получилось."
    field.typeText(message)
    app.buttons["Отправить сообщение"].tap()
    XCTAssertTrue(app.staticTexts[message].firstMatch.waitForExistence(timeout: 8))
    let sent = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "exists == false"), object: app.staticTexts["Отправляется"])
    XCTAssertEqual(XCTWaiter.wait(for: [sent], timeout: 10), .completed)
    XCTAssertFalse(app.buttons["Повторить отправку"].exists)
    screenshot(app, "09-live-chat")
    app.terminate()
    app.launchArguments = [
      "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU", "-UIPreferredContentSizeCategoryName",
      "UICTContentSizeCategoryAccessibilityXXXL",
    ]
    app.launch()
    XCTAssertTrue(app.buttons["Создать дело"].waitForExistence(timeout: 15))
    screenshot(app, "10-large-text-feed")
    app.buttons["Профиль"].tap()
    screenshot(app, "11-large-text-profile")
  }
  private func input(_ app: XCUIApplication, _ id: String, text: String) {
    let element = app.textFields[id]
    reveal(app, element)
    XCTAssertTrue(element.exists)
    element.tap()
    element.typeText(text)
    if app.buttons["Готово"].exists { app.buttons["Готово"].tap() }
  }
  private func toggle(_ app: XCUIApplication, _ id: String) {
    let element = app.switches[id]
    reveal(app, element)
    XCTAssertTrue(element.exists)
    if element.value as? String != "1" {
      let control = element.switches.firstMatch
      if control.exists { control.tap() } else { element.tap() }
    }
    XCTAssertEqual(element.value as? String, "1")
  }
  private func reveal(_ app: XCUIApplication, _ element: XCUIElement) {
    for _ in 0..<12 {
      if element.exists && element.isHittable { return }
      let view = app
      if element.exists && element.frame.midY < 100 {
        view.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).press(
          forDuration: 0.05,
          thenDragTo: view.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)))
      } else {
        view.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)).press(
          forDuration: 0.05,
          thenDragTo: view.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)))
      }
    }
  }
  private func screenshot(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
