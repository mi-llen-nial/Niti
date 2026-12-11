import CoreLocation
import XCTest

/// Uses the real local API and Mailpit. No production auth bypass or fixed OTP.
@MainActor final class LiveFlowTests: XCTestCase {
  private let api = URL(
    string:
      ProcessInfo.processInfo.environment["NITI_TEST_API_URL"]
      ?? Bundle(for: LiveFlowTests.self).object(forInfoDictionaryKey: "NITI_TEST_API_URL") as? String
      ?? "http://127.0.0.1:8000")!
  private let mail = URL(string: "http://127.0.0.1:8025")!

  private func register(_ app: XCUIApplication, checkGuide: Bool, allowLocation: Bool? = nil, cityName: String? = nil) async throws -> String {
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
    if allowLocation != nil {
      app.resetAuthorizationStatus(for: .location)
      app.launchArguments += ["-onboardingLocationPromptRequested", "NO"]
    }
    app.launch()
    XCTAssertTrue(app.buttons["Продолжить с почтой"].waitForExistence(timeout: 15))
    XCTAssertFalse(app.alerts.firstMatch.exists, "A clean launch must not show a storage error")
    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "Niti").firstMatch.exists)
    if checkGuide {
      app.buttons["Карта района"].tap()
      XCTAssertTrue(app.staticTexts["Посмотрите, что ищут рядом с домом или в другом районе."].exists)
      app.buttons["Подсказки автору"].tap()
      XCTAssertTrue(app.staticTexts["Подсказку видит автор. Чат откроется, когда вы оба согласитесь."].exists)
      app.buttons["Объявления"].tap()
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
    let permission = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
    if permission.waitForExistence(timeout: allowLocation == nil ? 2 : 8) {
      let allow = permission.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@",
        "while using", "использован")).firstMatch
      let deny = permission.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@ OR label CONTAINS[c] %@ OR label CONTAINS[c] %@",
        "don’t allow", "don't allow", "не разрешать")).firstMatch
      let choice = allowLocation == false ? deny : allow
      if allowLocation != nil { XCTAssertTrue(choice.exists, permission.debugDescription) }
      if choice.exists { choice.tap() }
    } else if allowLocation != nil {
      XCTFail("Expected the system location permission on the new profile screen")
    }
    username.tap()
    username.typeText("ui_\(suffix)")
    if let cityName {
      app.buttons["onboardingCity"].tap()
      app.buttons[cityName].tap()
    } else {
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
    }
    toggle(app, "adultToggle")
    toggle(app, "termsToggle")
    app.buttons["finishOnboardingButton"].tap()
    XCTAssertTrue(app.buttons["Создать объявление"].waitForExistence(timeout: 15))
    app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    return suffix
  }

  func testEmptyCollectionsCenterTheirContent() async throws {
    let app = XCUIApplication()
    _ = try await register(app, checkGuide: false)
    func checkNotice(_ text: String, screenshot name: String, below header: XCUIElement? = nil) {
      let label = app.staticTexts[text].firstMatch
      XCTAssertTrue(label.waitForExistence(timeout: 10))
      let upper = (header ?? app.navigationBars.firstMatch).frame.maxY
      let lower = app.tabBars.firstMatch.exists ? app.tabBars.firstMatch.frame.minY : app.frame.maxY
      XCTAssertEqual(label.frame.midX, app.frame.midX, accuracy: 6)
      XCTAssertEqual(label.frame.midY, (upper + lower) / 2, accuracy: 78)
      screenshot(app, name)
    }

    app.buttons["feedSearch"].tap()
    let search = app.textFields["feedSearchField"]
    search.typeText("несуществующее-объявление-\(UUID().uuidString.prefix(6))\n")
    checkNotice("Объявления не найдены", screenshot: "empty-feed-search", below: search)
    app.buttons["Сбросить поиск и фильтры"].tap()
    XCTAssertTrue(app.staticTexts["Объявления не найдены"].waitForNonExistence(timeout: 6))
    app.tabBars.buttons["Входящие"].tap()
    checkNotice("Уведомлений пока нет", screenshot: "empty-notifications", below: app.buttons["Уведомления"])
    app.buttons["Чаты"].tap()
    checkNotice("Чатов пока нет", screenshot: "empty-chats", below: app.textFields["Поиск по чатам"])
    app.tabBars.buttons["Профиль"].tap()
    let permission = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
    if permission.waitForExistence(timeout: 2) {
      let allow = permission.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "Разрешить"])).firstMatch
      if allow.exists { allow.tap() }
    }
    if app.alerts["Включить уведомления?"].exists { app.alerts.buttons["Не сейчас"].tap() }
    checkNotice("Объявлений пока нет", screenshot: "empty-my-listings", below: app.buttons["Мои объявления"])
    app.buttons["Сохраненные"].tap()
    checkNotice("Нет сохраненных объявлений", screenshot: "empty-saved", below: app.buttons["Сохраненные"])
    app.buttons["openSavedComments"].tap()
    checkNotice("Нет сохраненных комментариев", screenshot: "empty-saved-comments")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.buttons["Настройки"].tap()
    let moderation = app.buttons["Мои жалобы и решения"]
    reveal(app, moderation)
    moderation.tap()
    checkNotice("Жалоб и решений пока нет", screenshot: "empty-moderation")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.buttons["Мои подсказки"].tap()
    checkNotice("Подсказок пока нет", screenshot: "empty-hints")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.buttons["Мои объявления"].tap()
    app.buttons["Добавить первое объявление"].tap()
    XCTAssertTrue(app.buttons["publishCaseButton"].waitForExistence(timeout: 5))
  }

  func testDeniedNotificationsOfferSettingsOnNextProfileVisit() async throws {
    #if targetEnvironment(simulator)
    guard ["127.0.0.1", "localhost"].contains(api.host ?? ""),
          ProcessInfo.processInfo.environment["NITI_TEST_FRESH_PERMISSIONS"] == "1" else {
      throw XCTSkip("Requires a clean simulator without a notification permission decision")
    }
    continueAfterFailure = false
    let app = try await signInSeededUser("miras@example.com")
    let profile = app.tabBars.buttons["Профиль"]
    let feed = app.tabBars.buttons["Лента"]
    profile.tap()
    let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
    XCTAssertTrue(alert.waitForExistence(timeout: 8))
    let deny = alert.buttons.matching(NSPredicate(format: "label IN %@", ["Don’t Allow", "Don't Allow", "Не разрешать"])).firstMatch
    XCTAssertTrue(deny.exists)
    deny.tap()
    let reminder = app.alerts["Включить уведомления?"]
    XCTAssertFalse(reminder.waitForExistence(timeout: 1))
    feed.tap()
    profile.tap()
    XCTAssertTrue(reminder.waitForExistence(timeout: 8))
    XCTAssertTrue(reminder.buttons["Открыть настройки"].exists)
    reminder.buttons["Не сейчас"].tap()
    feed.tap()
    profile.tap()
    XCTAssertFalse(reminder.waitForExistence(timeout: 1))
    #endif
  }

  func testColdLaunchFromSystemNotification() async throws {
    #if targetEnvironment(simulator)
    guard ["127.0.0.1", "localhost"].contains(api.host ?? ""),
          let trigger = ProcessInfo.processInfo.environment["NITI_TEST_PUSH_TRIGGER_URL"].flatMap(URL.init(string:)),
          trigger.host == "127.0.0.1" else {
      throw XCTSkip("Run the native notification test with scripts/test-ios-cold-push.py and a seeded local API")
    }
    continueAfterFailure = false
    let app = try await signInSeededUser("timur@example.com")
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    app.tabBars.buttons["Профиль"].tap()
    let prompt = springboard.alerts.firstMatch
    if prompt.waitForExistence(timeout: 5) {
      let allow = prompt.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "Разрешить"])).firstMatch
      XCTAssertTrue(allow.exists)
      allow.tap()
    }
    app.terminate()
    let (_, response) = try await URLSession.shared.data(from: trigger)
    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
    let banner = springboard.descendants(matching: .any)["NotificationShortLookView"].firstMatch
    XCTAssertTrue(banner.waitForExistence(timeout: 12))
    banner.tap()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    XCTAssertTrue(app.navigationBars["Уведомление"].waitForExistence(timeout: 20))
    XCTAssertTrue(app.staticTexts["Проверка уведомлений"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 2))
    app.buttons["Закрыть"].tap()
    XCTAssertTrue(app.tabBars.buttons["Входящие"].isSelected)
    #endif
  }

  func testInboxNotificationInteractiveBack() async throws {
    guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else {
      throw XCTSkip("Requires the seeded local backend")
    }
    continueAfterFailure = false
    let app = try await signInSeededUser("timur@example.com")
    verifyInboxPages(in: app)
    try verifyNotificationSwipes(in: app, requireFixture: true)
  }

  func testOnboardingLocationAllowedAndMapRecenters() async throws {
    let app = XCUIApplication()
    XCUIDevice.shared.location = XCUILocation(location: CLLocation(latitude: 43.2589, longitude: 76.9497))
    _ = try await register(app, checkGuide: false, allowLocation: true)
    app.tabBars.buttons["Рядом"].tap()
    let locate = app.buttons["Использовать мою геопозицию"]
    func waitForFix() {
      let centered = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Карта у вашей геопозиции"), object: locate)
      XCTAssertEqual(XCTWaiter.wait(for: [centered], timeout: 15), .completed)
    }
    waitForFix()
    let map = app.maps.firstMatch
    let point = map.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.27))
    point.press(forDuration: 0.1, thenDragTo: point.withOffset(CGVector(dx: -110, dy: 40)))
    XCTAssertTrue(app.buttons["Искать в этой области"].waitForExistence(timeout: 5))
    locate.tap()
    waitForFix()
  }

  func testOnboardingLocationDeniedStillOpensMap() async throws {
    let app = XCUIApplication()
    _ = try await register(app, checkGuide: false, allowLocation: false)
    app.tabBars.buttons["Рядом"].tap()
    let locate = app.buttons["Использовать мою геопозицию"]
    XCTAssertTrue(locate.waitForExistence(timeout: 8))
    XCTAssertNotEqual(locate.value as? String, "Карта у вашей геопозиции")
    locate.tap()
    XCTAssertTrue(app.alerts.buttons["Открыть настройки"].waitForExistence(timeout: 5))
    app.alerts.buttons["Отмена"].tap()
    XCTAssertTrue(app.buttons["nearbyDrawer"].exists)
  }

  func testRealEmailOnboardingFeedAndComposer() async throws {
    let app = XCUIApplication()
    let suffix = try await register(app, checkGuide: true)
    screenshot(app, "01-live-feed")
    app.buttons["Рядом"].tap()
    XCTAssertTrue(app.buttons["Использовать мою геопозицию"].waitForExistence(timeout: 8))
    let drawer = app.buttons["nearbyDrawer"]
    XCTAssertEqual(drawer.value as? String, "Краткий список")
    let previewY = drawer.frame.midY
    app.buttons["nearbyFullList"].tap()
    XCTAssertEqual(drawer.value as? String, "Полный список")
    let expanded = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in drawer.frame.midY < previewY - 60 }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [expanded], timeout: 4), .completed)
    drawer.tap()
    let collapsed = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in drawer.frame.midY > previewY + 60 }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [collapsed], timeout: 4), .completed)
    XCTAssertEqual(drawer.label, "Развернуть список")
    XCTAssertFalse(app.buttons["5 км"].exists)
    screenshot(app, "02a-nearby-map")
    drawer.tap()
    XCTAssertTrue(app.buttons["5 км"].waitForExistence(timeout: 3))
    app.buttons["5 км"].tap()
    screenshot(app, "02-live-nearby")
    let pins = app.descendants(matching: .any).matching(
      NSPredicate(format: "identifier BEGINSWITH %@", "nearbyMapPin-"))
    XCTAssertTrue(pins.firstMatch.waitForExistence(timeout: 8))
    let pin = try XCTUnwrap(pins.allElementsBoundByIndex.first(where: { $0.isHittable }))
    let rowID = pin.identifier.replacingOccurrences(of: "nearbyMapPin-", with: "nearbyResult-")
    pin.tap()
    let row = app.buttons[rowID]
    XCTAssertTrue(row.waitForExistence(timeout: 8))
    XCTAssertTrue(row.isHittable)
    let rowY = row.frame.midY
    row.tap()
    XCTAssertTrue(app.navigationBars.buttons["Закрыть"].waitForExistence(timeout: 8))
    app.navigationBars.buttons["Закрыть"].tap()
    XCTAssertTrue(app.buttons[rowID].waitForExistence(timeout: 5))
    XCTAssertEqual(app.buttons[rowID].frame.midY, rowY, accuracy: 2)
    XCTAssertEqual(drawer.value as? String, "Краткий список")
    screenshot(app, "02b-nearby-selection")
    app.buttons["1 км"].tap()
    XCTAssertTrue(app.buttons["1 км"].isSelected)
    XCTAssertEqual(drawer.value as? String, "Краткий список")
    app.buttons["Создать объявление"].tap()
    let story =
      "Встретились на открытой лекции о городе. Хочу вернуть забытую закладку и продолжить разговор."
    input(app, "caseStoryField", text: story)
    let next = app.buttons["publishCaseButton"]
    XCTAssertEqual(next.label, "Далее")
    next.tap()
    chooseMapPin(app, label: "Городская библиотека")
    reveal(app, app.buttons["composerTimeDetails"])
    app.buttons["composerTimeDetails"].tap()
    input(app, "caseWhenField", text: "Вчера вечером")
    next.tap()
    input(app, "caseQuestionField", text: "Какого цвета была обложка книги?")
    let answer = app.textFields["caseAnswerField"]
    reveal(app, answer)
    answer.tap()
    answer.typeText("бирюзовая")
    dismissComposerKeyboard(app, beside: answer)
    next.tap()
    toggle(app, "searchAllowedToggle")
    app.buttons["composerOptionsDone"].tap()
    XCTAssertEqual(next.label, "Опубликовать")
    let preview = app.buttons["composerPreview"]
    reveal(app, preview)
    preview.tap()
    XCTAssertTrue(app.navigationBars["Предпросмотр"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts[story].exists)
    XCTAssertFalse(app.staticTexts["бирюзовая"].exists)
    screenshot(app, "03a-live-preview")
    app.navigationBars.buttons["Закрыть"].tap()
    screenshot(app, "03-live-composer")
    let publish = app.buttons["publishCaseButton"]
    XCTAssertTrue(publish.isEnabled)
    publish.tap()
    XCTAssertTrue(app.buttons["ownerClaims"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.staticTexts[story].exists)
    screenshot(app, "04-live-case")
    app.buttons["Закрыть"].tap()
    app.buttons["Входящие"].tap()
    screenshot(app, "05-live-activity")
    app.buttons["Профиль"].tap()
    XCTAssertTrue(app.staticTexts["ui_\(suffix)"].waitForExistence(timeout: 8))
    screenshot(app, "06-live-profile")
    let settings = app.buttons["Настройки"]
    reveal(app, settings)
    settings.tap()
    XCTAssertTrue(app.textFields["settingsUsername"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Сохранить профиль"].exists)
    screenshot(app, "07-live-settings")
    app.terminate()
    app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
    XCTAssertTrue(app.buttons["Создать объявление"].waitForExistence(timeout: 20))
    app.buttons["Профиль"].tap()
    XCTAssertTrue(app.staticTexts["ui_\(suffix)"].waitForExistence(timeout: 8))
    screenshot(app, "08-niti-restored-session")
  }

  func testCityOnboardingAndPlaceSearchCanBeCancelled() async throws {
    let app = XCUIApplication()
    _ = try await register(app, checkGuide: false, allowLocation: false, cityName: "Бишкек")
    app.buttons["Создать объявление"].tap()
    app.buttons["composerPlaceDetails"].tap()
    let city = app.buttons["caseCityPicker"]
    XCTAssertTrue(city.waitForExistence(timeout: 8))
    XCTAssertTrue(city.label.contains("Бишкек") || (city.value as? String)?.contains("Бишкек") == true)
    XCTAssertFalse(app.buttons["Выбрать точку"].isEnabled)
    app.buttons["placeSearch"].tap()
    let search = app.textFields["placeSearchField"]
    XCTAssertTrue(search.waitForExistence(timeout: 6))
    search.typeText("Площадь Ала-Тоо")
    let result = app.buttons.matching(identifier: "placeSearchResult").firstMatch
    if result.waitForExistence(timeout: 8) {
      result.tap()
      XCTAssertTrue(search.waitForNonExistence(timeout: 6))
      XCTAssertTrue(app.textFields["casePlaceField"].waitForExistence(timeout: 5))
      XCTAssertTrue(app.buttons["Выбрать точку"].isEnabled)
    } else {
      app.buttons["Закрыть поиск"].tap()
      let map = app.maps.firstMatch
      map.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.54)).tap()
      XCTAssertTrue(app.buttons["Выбрать точку"].isEnabled)
    }
    app.navigationBars["Место события"].buttons["Отмена"].tap()
    app.buttons["composerPlaceDetails"].tap()
    XCTAssertTrue(city.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Выбрать точку"].isEnabled)
  }

  func testPublishAndEditLocationOutsideProfileCity() async throws {
    guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else { throw XCTSkip("Нужен локальный каталог") }
    continueAfterFailure = false
    let app = try await signInSeededUser("miras@example.com")
    app.buttons["Создать объявление"].tap()
    app.buttons["composerCategory-witnesses"].tap()
    input(app, "caseStoryField", text: "В сквере нашел синюю записную книжку с закладкой.")
    app.buttons["composerPlaceDetails"].tap()
    let cityPicker = app.buttons["caseCityPicker"]
    XCTAssertTrue(cityPicker.waitForExistence(timeout: 6))
    cityPicker.tap()
    app.buttons["Бишкек"].tap()
    XCTAssertFalse(app.buttons["Выбрать точку"].isEnabled)
    chooseMapPin(app, label: "У сквера в Бишкеке")
    app.buttons["composerTimeDetails"].tap()
    app.buttons["Сегодня"].tap()
    app.buttons["publishCaseButton"].tap()
    XCTAssertTrue(app.buttons["listingMenu"].waitForExistence(timeout: 15))
    XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "У сквера в Бишкеке")).firstMatch.exists)
    app.buttons["listingMenu"].tap()
    app.buttons["Редактировать"].tap()
    app.buttons["composerPlaceDetails"].tap()
    XCTAssertTrue(cityPicker.waitForExistence(timeout: 6))
    XCTAssertTrue(cityPicker.label.contains("Бишкек") || (cityPicker.value as? String)?.contains("Бишкек") == true)
    cityPicker.tap()
    app.buttons["Астана"].tap()
    chooseMapPin(app, label: "Возле остановки в Астане")
    app.buttons["publishCaseButton"].tap()
    XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Возле остановки в Астане")).firstMatch.waitForExistence(timeout: 12))
  }

  func testFivePhotosInFeedAndEditor() async throws {
    #if targetEnvironment(simulator)
      guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else { throw XCTSkip("Требуется локальная база") }
      continueAfterFailure = false
      let app = try await signInSeededUser("miras@example.com")
      let story = "Ищу очевидцев субботней прогулки у библиотеки. " + UUID().uuidString.prefix(6).lowercased()
      app.buttons["Создать объявление"].tap()
      let picker = app.buttons["addCasePhotos"]
      for category in ["meeting", "old_friends", "lost", "witnesses"] {
        app.buttons["composerCategory-\(category)"].tap()
        XCTAssertTrue(picker.isHittable)
      }
      picker.tap()
      let pictures = app.images.matching(NSPredicate(format:
        "label BEGINSWITH[c] %@ OR label BEGINSWITH[c] %@", "Фотография,", "Photo,"))
      let fifth = pictures.element(boundBy: 4)
      XCTAssertTrue(fifth.waitForExistence(timeout: 16), "Импортируйте пять тестовых фото в медиатеку симулятора")
      for n in 0..<5 { pictures.element(boundBy: n).tap() }
      let confirm = app.navigationBars["Фото"].buttons["Готово"]
      XCTAssertTrue(confirm.waitForExistence(timeout: 5))
      confirm.tap()
      let full = NSPredicate(format: "value == %@", "5 из 5")
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: full, object: picker)], timeout: 12), .completed)
      XCTAssertFalse(picker.isEnabled)
      input(app, "caseStoryField", text: story)
      app.buttons["composerPlaceDetails"].tap()
      chooseMapPin(app, label: "У библиотеки")
      app.buttons["composerTimeDetails"].tap()
      app.buttons["Вчера"].tap()
      let publish = app.buttons["publishCaseButton"]
      XCTAssertTrue(publish.isEnabled)
      publish.tap()
      XCTAssertTrue(app.buttons["Открыть фотографии, 5"].waitForExistence(timeout: 15))
      let current = app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH %@", "casePhotoCarousel-"))
      let stripID = try XCTUnwrap(current.allElementsBoundByIndex.first(where: { $0.isHittable })?.identifier)
      app.navigationBars.buttons["Закрыть"].tap()

      let strip = app.scrollViews[stripID]
      reveal(app, strip)
      XCTAssertTrue(strip.isHittable)
      let first = strip.buttons["Открыть фотографии, 5"]
      XCTAssertTrue(first.exists)
      XCTAssertEqual(strip.frame.minX, app.frame.minX, accuracy: 1)
      XCTAssertEqual(strip.frame.maxX, app.frame.maxX, accuracy: 1)
      XCTAssertGreaterThan(first.frame.minX, strip.frame.minX + 32)
      XCTAssertLessThan(first.frame.maxX, strip.frame.maxX - 8)
      XCTAssertEqual(first.frame.width / first.frame.height, 4.0 / 3.0, accuracy: 0.02)
      screenshot(app, "feed-inset-4x3")
      let initialY = strip.frame.midY
      let origin = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.7))
      origin.press(forDuration: 0.08, thenDragTo: origin.withOffset(CGVector(dx: 0, dy: -78)),
                   withVelocity: .slow, thenHoldForDuration: 0.3)
      XCTAssertLessThan(strip.frame.midY, initialY - 20, "Вертикальный жест на фото прокручивает ленту")
      screenshot(app, "five-photo-feed")
      let second = strip.buttons["Открыть фото 2"]
      let firstX = first.frame.minX
      strip.swipeLeft()
      XCTAssertEqual(second.frame.minX, firstX, accuracy: 3)
      if first.exists { XCTAssertLessThan(first.frame.minX, app.frame.minX) }
      screenshot(app, "feed-swiped-4x3")
      second.tap()
      XCTAssertTrue(app.navigationBars["2 из 5"].waitForExistence(timeout: 6))
      XCTAssertTrue(app.images["casePhotoPixels"].firstMatch.waitForExistence(timeout: 6))
      app.swipeLeft()
      XCTAssertTrue(app.navigationBars["3 из 5"].waitForExistence(timeout: 5))
      screenshot(app, "five-photo-fullscreen")
      app.navigationBars.buttons["Закрыть"].tap()

      let listing = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", story)).firstMatch
      // After dragging the strip upward, the post text can sit behind the translucent feed toolbar.
      let toolbar = app.buttons["feedSearch"]
      for _ in 0..<4 {
        if listing.isHittable && listing.frame.minY >= toolbar.frame.maxY { break }
        app.swipeDown()
      }
      XCTAssertTrue(listing.isHittable)
      listing.tap()
      let menu = app.buttons["listingMenu"]
      XCTAssertTrue(menu.waitForExistence(timeout: 6))
      menu.tap()
      app.buttons["Редактировать"].tap()
      app.buttons["Изменить фотографии"].tap()
      let remove = app.buttons["Удалить фото 1"]
      XCTAssertTrue(remove.waitForExistence(timeout: 10))
      remove.tap()
      XCTAssertTrue(picker.isEnabled)
      app.buttons["publishCaseButton"].tap()
      XCTAssertTrue(app.buttons["Открыть фотографии, 4"].waitForExistence(timeout: 8))
      app.navigationBars.buttons.firstMatch.tap()
      XCTAssertTrue(app.tabBars.buttons["Лента"].waitForExistence(timeout: 5))
      XCTAssertTrue(strip.buttons["Открыть фотографии, 4"].firstMatch
        .waitForExistence(timeout: 5))

      // A single remaining photo should keep its inset and proportions in this same feed row.
      for _ in 0..<4 {
        if listing.isHittable && listing.frame.minY >= toolbar.frame.maxY { break }
        app.swipeDown()
      }
      listing.tap()
      menu.tap()
      app.buttons["Редактировать"].tap()
      app.buttons["Изменить фотографии"].tap()
      XCTAssertTrue(remove.waitForExistence(timeout: 10))
      for _ in 0..<3 { remove.tap() }
      app.buttons["publishCaseButton"].tap()
      XCTAssertTrue(app.buttons["Открыть фотографии, 1"].waitForExistence(timeout: 8))
      app.navigationBars.buttons.firstMatch.tap()
      let single = strip.buttons["Открыть фотографии, 1"]
      XCTAssertTrue(single.waitForExistence(timeout: 5))
      XCTAssertEqual(single.frame.minX, firstX, accuracy: 2)
      XCTAssertLessThan(single.frame.maxX, app.frame.maxX - 8)
      XCTAssertEqual(single.frame.width / single.frame.height, 4.0 / 3.0, accuracy: 0.02)
    #else
      throw XCTSkip("Тест публикует данные только в локальной среде симулятора")
    #endif
  }

  func testSavedSessionLostPhoto() async throws {
    let app = XCUIApplication()
    _ = try await register(app, checkGuide: false)
    app.buttons["Создать объявление"].tap()
    app.buttons["composerCategory-lost"].tap()
    app.buttons["Нашел"].tap()
    app.buttons["addCasePhotos"].tap()
    let assets = app.images.matching(NSPredicate(format: "label BEGINSWITH %@", "Фотография,"))
    XCTAssertTrue(assets.element(boundBy: 1).waitForExistence(timeout: 10))
    assets.element(boundBy: 1).tap()
    assets.element(boundBy: 0).tap()
    app.navigationBars["Фото"].buttons["Готово"].tap()
    XCTAssertTrue(app.buttons["Удалить фото 2"].waitForExistence(timeout: 10), app.debugDescription)
    app.navigationBars.buttons["Отмена"].tap()
    app.buttons["Сохранить черновик"].tap()
    XCTAssertTrue(app.navigationBars["Объявление"].waitForNonExistence(timeout: 5))
    app.terminate()
    app.launch()
    XCTAssertTrue(app.buttons["Создать объявление"].waitForExistence(timeout: 12))
    app.buttons["Создать объявление"].tap()
    XCTAssertTrue(app.buttons["Удалить фото 2"].waitForExistence(timeout: 8))
    app.buttons["Посмотреть фото 2"].tap()
    XCTAssertTrue(app.navigationBars["2 из 2"].waitForExistence(timeout: 5))
    app.navigationBars.buttons["Закрыть"].tap()
    XCTAssertTrue(app.navigationBars["2 из 2"].waitForNonExistence(timeout: 5))
    screenshot(app, "photo-composer")
    input(app, "caseStoryField", text: "Нашли связку ключей у входа в библиотеку.")
    app.buttons["composerPlaceDetails"].tap()
    app.buttons["placeSearch"].tap()
    let search = app.textFields["placeSearchField"]
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.typeText("Гоголя")
    let result = app.buttons.matching(identifier: "placeSearchResult").firstMatch
    if result.waitForExistence(timeout: 8) && result.isHittable {
      result.tap()
    }
    if app.buttons["Закрыть поиск"].exists && app.buttons["Закрыть поиск"].isHittable {
      app.buttons["Закрыть поиск"].tap()
    }
    chooseMapPin(app, label: "Возле библиотеки")
    reveal(app, app.buttons["composerTimeDetails"])
    app.buttons["composerTimeDetails"].tap()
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

  func testPrivateHintClaimAndReturnSheet() async throws {
    guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else {
      throw XCTSkip("Requires development seed and Mailpit")
    }
    let app = XCUIApplication()
    let suffix = try await register(app, checkGuide: false)
    let filters = app.buttons["feedFilters"]
    filters.tap()
    app.buttons["Ищут больше месяца"].tap()
    app.navigationBars.buttons["Готово"].tap()
    XCTAssertTrue(app.buttons["Ищут больше месяца"].waitForExistence(timeout: 5))
    filters.tap()
    app.buttons["Сбросить фильтры"].tap()
    app.navigationBars.buttons["Готово"].tap()
    let searchButton = app.buttons["feedSearch"]
    searchButton.tap()
    let search = app.textFields["feedSearchField"]
    XCTAssertTrue(search.waitForExistence(timeout: 4))
    search.tap()
    search.typeText("Потерял связку")
    let result = app.buttons.matching(
      NSPredicate(format: "label CONTAINS %@", "Потерял связку ключей")
    ).firstMatch
    XCTAssertTrue(result.waitForExistence(timeout: 8))
    screenshot(app, "helper-feed-search")
    searchButton.tap()
    // The development seed creates this open lost-item listing for daniyar.
    let link = URL(string: "niti://case/3847ef81-f3d1-5dd9-981c-b5e7d9f52602")!
    app.open(link)
    let hint = app.buttons["hintAction"]
    XCTAssertTrue(hint.waitForExistence(timeout: 15))
    XCTAssertFalse(app.buttons["ownerClaims"].exists)
    screenshot(app, "helper-reader-listing")
    hint.tap()
    let hintText = app.textFields["hintTextField"]
    XCTAssertTrue(hintText.waitForExistence(timeout: 5))
    hintText.tap()
    hintText.typeText("В бюро находок передали ключи. Проверка \(suffix).")
    app.buttons["sendHint"].tap()
    XCTAssertTrue(hint.waitForExistence(timeout: 10))
    XCTAssertFalse(
      app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", suffix)).firstMatch.exists)
    app.buttons["claimAction"].tap()
    XCTAssertTrue(app.buttons["sendClaim"].waitForExistence(timeout: 5))
    screenshot(app, "helper-private-claim")
    app.buttons["sendClaim"].tap()
    XCTAssertTrue(hint.waitForExistence(timeout: 10))

    app.terminate()
    app.launchArguments = [
      "-ui-testing-reset-session", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU",
    ]
    app.launch()
    app.buttons["Продолжить с почтой"].tap()
    let ownerEmail = "daniyar@example.com"
    app.textFields["emailField"].tap()
    app.textFields["emailField"].typeText(ownerEmail)
    let requestedAt = Date()
    app.buttons["requestCodeButton"].tap()
    let otp = app.secureTextFields["otpField"]
    XCTAssertTrue(otp.waitForExistence(timeout: 12))
    let code = try await codeFor(ownerEmail, after: requestedAt)
    otp.tap()
    otp.typeText(code)
    app.buttons["verifyButton"].tap()
    XCTAssertTrue(app.buttons["Создать объявление"].waitForExistence(timeout: 15))
    app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.open(link)
    let ownerHints = app.buttons["ownerHints"]
    XCTAssertTrue(ownerHints.waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["hintAction"].exists)
    ownerHints.tap()
    let privateText = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", suffix))
      .firstMatch
    XCTAssertTrue(privateText.waitForExistence(timeout: 8))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    let finishAction = app.buttons["finishListing"]
    reveal(app, finishAction)
    finishAction.tap()
    XCTAssertTrue(app.staticTexts["Возврат находки"].waitForExistence(timeout: 8))
    let finish = app.buttons["submitResolution"]
    XCTAssertFalse(finish.isEnabled)
    toggle(app, "externalResult")
    XCTAssertTrue(finish.isEnabled)
    let device = XCUIDevice.shared
    let previousAppearance = device.appearance
    defer { device.appearance = previousAppearance }
    device.appearance = .light
    screenshot(app, "owner-return-sheet-light")
    // Leave the shared development seed open for subsequent runs.
    app.navigationBars.buttons["Отмена"].tap()
    XCTAssertTrue(ownerHints.waitForExistence(timeout: 6))
  }


  func testConfirmedReturnAndPublicationOfThanks() async throws {
    guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else { throw XCTSkip("Требуется локальная база") }
    continueAfterFailure = false
    let ownerEmail = "aigerim@example.com"
    let finderEmail = "dina@example.com"

    func request(_ path: String, token: String? = nil, body: [String: Any]? = nil) async throws -> [String: Any] {
      var request = URLRequest(url: api.appendingPathComponent("v1/" + path))
      if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
      if let body {
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(UUID().uuidString, forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
      }
      let (data, response) = try await URLSession.shared.data(for: request)
      let status = try XCTUnwrap((response as? HTTPURLResponse)?.statusCode)
      XCTAssertTrue((200..<300).contains(status), "\(path) вернул HTTP \(status)")
      return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    var nextLogin: [String: Date] = [:]
    var resendInterval: [String: TimeInterval] = [:]
    func token(_ email: String) async throws -> String {
      let since = Date()
      let challenge = try await request("auth/email/request", body: ["email": email])
      let id = try XCTUnwrap(challenge["challenge_id"] as? String)
      let dateParser = ISO8601DateFormatter()
      dateParser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      let retryAt = try XCTUnwrap(challenge["resend_available_at"] as? String)
      let allowed = try XCTUnwrap(dateParser.date(from: retryAt) ?? ISO8601DateFormatter().date(from: retryAt))
      nextLogin[email] = allowed
      resendInterval[email] = max(1, allowed.timeIntervalSince(since).rounded(.up))
      let code = try await codeFor(email, after: since)
      let session = try await request("auth/email/verify", body: ["challenge_id": id, "code": code])
      return try XCTUnwrap(session["access_token"] as? String)
    }

    func signIn(_ email: String) async throws -> XCUIApplication {
      if let remaining = nextLogin[email]?.timeIntervalSinceNow, remaining >= 0 {
        try await Task.sleep(for: .seconds(remaining + 1))
      }
      let app = try await signInSeededUser(email)
      nextLogin[email] = Date().addingTimeInterval(resendInterval[email] ?? 60)
      return app
    }
    let ownerToken = try await token(ownerEmail)
    let finderToken = try await token(finderEmail)
    let account = try await request("me", token: ownerToken)
    let district = try XCTUnwrap(account["district_id"] as? String)
    let city = try XCTUnwrap(account["city_id"] as? String)
    let listing = try await request("cases", token: ownerToken, body: [
      "category": "lost", "lost_kind": "item", "lost_direction": "lost", "city_id": city,
      "district_id": district, "place_label": "Сквер", "occurred_label": "Вчера",
      "story": "В сквере потеряли ключи в синем чехле, помогите вернуть их владельцу.",
      "latitude": 43.25, "longitude": 76.92, "adult_search_confirmed": true, "respects_refusal": true,
    ])
    let caseID = try XCTUnwrap(listing["id"] as? String)
    let claim = try await request("cases/\(caseID)/claims", token: finderToken,
      body: ["desired_contact": true, "context": "Я вернула эти ключи."])
    let claimID = try XCTUnwrap(claim["id"] as? String)
    _ = try await request("claims/\(claimID)/accept", token: ownerToken,
      body: ["expected_version": try XCTUnwrap(claim["version"] as? Int), "grant_contact": true])

    let link = try XCTUnwrap(URL(string: "niti://case/\(caseID)"))
    let owner = try await signIn(ownerEmail)
    owner.open(link)
    let finishAction = owner.buttons["finishListing"]
    reveal(owner, finishAction)
    finishAction.tap()
    let submit = owner.buttons["submitResolution"]
    XCTAssertTrue(submit.waitForExistence(timeout: 8))
    let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: submit)
    XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 8), .completed)
    submit.tap()
    XCTAssertTrue(owner.staticTexts["Ожидаем подтверждение возврата"].waitForExistence(timeout: 8))

    let finder = try await signIn(finderEmail)
    finder.open(link)
    let confirm = finder.buttons["Подтверждаю возврат"]
    reveal(finder, confirm)
    confirm.tap()
    XCTAssertTrue(finder.staticTexts["Завершено"].waitForExistence(timeout: 8)
      || !confirm.isHittable)
    let author = try await signIn(ownerEmail)
    author.open(link)
    let thank = author.buttons["Поблагодарить"]
    reveal(author, thank)
    thank.tap()
    let field = author.descendants(matching: .any).matching(identifier: "thanksText").firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 8))
    let message = "Спасибо за возврат ключей " + String(UUID().uuidString.prefix(6))
    field.tap()
    field.typeText(message)
    let keyboard = author.keyboards.firstMatch
    if keyboard.exists {
      let gap = (field.frame.maxY + keyboard.frame.minY) / 2
      author.coordinate(withNormalizedOffset: .zero)
        .withOffset(CGVector(dx: author.frame.midX, dy: gap)).tap()
      let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: keyboard)
      XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 4), .completed)
    }
    let send = author.buttons["Отправить помощнику"]
    XCTAssertTrue(send.isEnabled && send.isHittable)
    send.tap()
    let sent = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: field)
    XCTAssertEqual(XCTWaiter.wait(for: [sent], timeout: 8), .completed)

    let recipient = try await signIn(finderEmail)
    recipient.tabBars.buttons["Профиль"].tap()
    let permissions = recipient.alerts.buttons["Не сейчас"]
    if permissions.exists { permissions.tap() }
    recipient.buttons["Репутация"].tap()
    let inbox = recipient.buttons["Благодарности"]
    reveal(recipient, inbox)
    inbox.tap()
    let row = recipient.cells.containing(.staticText, identifier: message).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 8))
    row.buttons["Опубликовать"].tap()
    XCTAssertTrue(row.buttons["Снять с публикации"].waitForExistence(timeout: 8))
  }

  func testReturnSheetInDarkAppearance() async throws {
    guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else {
      throw XCTSkip("Requires the local development seed and Mailpit")
    }
    let app = XCUIApplication()
    let device = XCUIDevice.shared
    let previousAppearance = device.appearance
    defer { device.appearance = previousAppearance }
    device.appearance = .dark
    app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU", "-AppleInterfaceStyle", "Dark"]
    let link = URL(string: "niti://case/3847ef81-f3d1-5dd9-981c-b5e7d9f52602")!
    app.open(link)
    if !app.buttons["ownerHints"].waitForExistence(timeout: 5) {
      app.terminate()
      let arguments = app.launchArguments
      app.launchArguments += ["-ui-testing-reset-session"]
      app.launch()
      app.buttons["Продолжить с почтой"].tap()
      let email = "daniyar@example.com"
      app.textFields["emailField"].tap()
      app.textFields["emailField"].typeText(email)
      let requestedAt = Date()
      app.buttons["requestCodeButton"].tap()
      let otp = app.secureTextFields["otpField"]
      XCTAssertTrue(otp.waitForExistence(timeout: 12))
      let code = try await codeFor(email, after: requestedAt)
      otp.tap()
      otp.typeText(code)
      app.buttons["verifyButton"].tap()
      XCTAssertTrue(app.buttons["Создать объявление"].waitForExistence(timeout: 15))
      app.launchArguments = arguments
      app.open(link)
    }
    XCTAssertTrue(app.buttons["ownerHints"].waitForExistence(timeout: 10))
    app.buttons["Закрыть"].tap()
    app.tabBars.buttons["Профиль"].tap()
    app.buttons["Настройки"].tap()
    let theme = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Тема")).firstMatch
    reveal(app, theme)
    theme.tap()
    app.buttons["Темная"].tap()
    XCTAssertTrue(theme.waitForExistence(timeout: 5))
    app.open(link)
    XCTAssertTrue(app.buttons["ownerHints"].waitForExistence(timeout: 10))
    let finishAction = app.buttons["finishListing"]
    reveal(app, finishAction)
    finishAction.tap()
    XCTAssertTrue(app.staticTexts["Возврат находки"].waitForExistence(timeout: 8))
    toggle(app, "externalResult")
    var frame = app.screenshot()
    for _ in 0..<12 where !backgroundIsDark(frame) {
      try await Task.sleep(for: .milliseconds(250))
      frame = app.screenshot()
    }
    let attachment = XCTAttachment(screenshot: frame)
    attachment.name = "owner-return-sheet-dark"
    attachment.lifetime = .keepAlways
    add(attachment)
    XCTAssertTrue(backgroundIsDark(frame))
    app.navigationBars.buttons["Отмена"].tap()
    app.buttons["Закрыть"].tap()
    app.tabBars.buttons["Профиль"].tap()
    app.buttons["Настройки"].tap()
    reveal(app, theme)
    theme.tap()
    app.buttons["Системная"].tap()

  }

  private func backgroundIsDark(_ screenshot: XCUIScreenshot) -> Bool {
    guard let image = screenshot.image.cgImage,
      let sample = image.cropping(to: CGRect(x: image.width * 9 / 10, y: image.height * 7 / 10, width: 1, height: 1))
    else { return false }
    var rgba = [UInt8](repeating: 0, count: 4)
    let bitmap = CGContext(data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    bitmap?.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return bitmap != nil && rgba[3] > 0 && rgba[0] < 100 && rgba[1] < 100 && rgba[2] < 100
  }


  func codeFor(_ email: String, after requestedAt: Date) async throws -> String {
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

  func signInSeededUser(_ email: String = "anna@example.com") async throws -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-ui-testing-reset-session", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
    XCTAssertTrue(app.buttons["Продолжить с почтой"].waitForExistence(timeout: 15))
    app.buttons["Продолжить с почтой"].tap()
    let address = app.textFields["emailField"]
    address.tap()
    address.typeText(email)
    let requestedAt = Date()
    app.buttons["requestCodeButton"].tap()
    let otp = app.secureTextFields["otpField"]
    XCTAssertTrue(otp.waitForExistence(timeout: 15))
    let code = try await codeFor(email, after: requestedAt)
    otp.tap()
    otp.typeText(code)
    app.buttons["verifyButton"].tap()
    XCTAssertTrue(app.buttons["Создать объявление"].waitForExistence(timeout: 15))
    app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    return app
  }

  func testColdLaunchRestoresSessionAndLoadsFeed() async throws {
    guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else { throw XCTSkip("Требуется локальная база") }
    continueAfterFailure = false
    let app = try await signInSeededUser("serik@example.com")
    let listings = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "listing-"))
    XCTAssertTrue(listings.firstMatch.waitForExistence(timeout: 10))
    XCUIDevice.shared.press(.home)
    app.terminate()
    app.launch()
    let ready = app.buttons["feedSearch"]
    let retry = app.buttons["startupRetry"]
    let startupFinished = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in ready.exists || retry.exists }, object: nil)
    await fulfillment(of: [startupFinished], timeout: 20)
    if retry.exists {
      XCTAssertFalse(listings.firstMatch.exists)
      screenshot(app, "cold-launch-no-stale-listings")
      retry.tap()
    }
    XCTAssertTrue(ready.waitForExistence(timeout: 15))
    XCTAssertFalse(app.buttons["Продолжить с почтой"].exists)
    XCTAssertFalse(retry.exists)
    XCTAssertTrue(listings.firstMatch.waitForExistence(timeout: 10))
  }

  func testSubmittedReportShowsReasonAndOwnText() async throws {
    guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else { throw XCTSkip("Requires the local seed") }
    continueAfterFailure = false
    let app = try await signInSeededUser("daniyar@example.com")
    let listing = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Обсуждали любимые книги")).firstMatch
    reveal(app, listing)
    XCTAssertTrue(listing.isHittable)
    listing.tap()
    app.buttons["listingMenu"].tap()
    app.buttons["Пожаловаться"].tap()
    let details = app.textFields["Подробности"]
    XCTAssertTrue(details.waitForExistence(timeout: 8))
    details.tap()
    let text = "Тестовое обращение " + UUID().uuidString.prefix(5)
    details.typeText(String(text))
    app.buttons["Отправить жалобу"].tap()
    let done = app.buttons["Готово"]
    XCTAssertTrue(done.waitForExistence(timeout: 8))
    done.tap()
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.tabBars.buttons["Профиль"].tap()
    let permission = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
    if permission.waitForExistence(timeout: 3) {
      let allow = permission.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "Разрешить"])).firstMatch
      if allow.exists { allow.tap() }
    }
    if app.alerts["Включить уведомления?"].exists { app.alerts.buttons["Не сейчас"].tap() }
    app.buttons["Настройки"].tap()
    let inbox = app.buttons["Мои жалобы и решения"]
    reveal(app, inbox)
    inbox.tap()
    XCTAssertTrue(app.staticTexts[String(text)].waitForExistence(timeout: 8))
    XCTAssertTrue(app.staticTexts["Жалоба на объявление"].firstMatch.exists)
    XCTAssertTrue(app.staticTexts["На рассмотрении"].firstMatch.exists)
    XCTAssertTrue(app.staticTexts["Личные данные"].firstMatch.exists)
    screenshot(app, "own-report-inbox")
  }

  func testMyClaimShowsListingAndOpensConversation() async throws {
    guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else { throw XCTSkip("Requires the local seed") }
    continueAfterFailure = false
    let app = try await signInSeededUser("alina@example.com")
    app.tabBars.buttons["Профиль"].tap()
    let permission = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
    if permission.waitForExistence(timeout: 3) {
      let allow = permission.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "Разрешить"])).firstMatch
      if allow.exists { allow.tap() }
    }
    if app.alerts["Включить уведомления?"].exists { app.alerts.buttons["Не сейчас"].tap() }
    app.buttons["Мои отклики"].tap()
    let listing = app.buttons["responseListing"].firstMatch
    XCTAssertTrue(listing.waitForExistence(timeout: 10))
    XCTAssertTrue(listing.label.contains("Обсуждали любимые книги"), listing.label)
    XCTAssertTrue(app.staticTexts["Аноним"].exists)
    let chat = app.buttons["responseChat"].firstMatch
    XCTAssertTrue(chat.isHittable)
    screenshot(app, "claims-outgoing-card")
    listing.tap()
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Обсуждали любимые книги"))
      .firstMatch.waitForExistence(timeout: 8))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(chat.waitForExistence(timeout: 8))
    chat.tap()
    XCTAssertTrue(app.staticTexts["Привет! Я тоже помню эту встречу."].waitForExistence(timeout: 10))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.tabBars.buttons["Входящие"].tap()
    app.buttons["Уведомления"].tap()
    let notice = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
      "Новая подсказка", "Ищу очевидцев")).firstMatch
    XCTAssertTrue(notice.waitForExistence(timeout: 10))
    notice.tap()
    let hintListing = app.buttons["responseListing"]
    XCTAssertTrue(hintListing.waitForExistence(timeout: 8))
    XCTAssertTrue(hintListing.label.contains("Ищу очевидцев"))
    XCTAssertTrue(app.staticTexts["Вспомнил похожее событие, но оказалось, что это был другой день."].exists)
    screenshot(app, "received-hint-card")

  }

  func testBookmarkPersistsAndSynchronizesFeedDetailAndSaved() async throws {
    guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else { throw XCTSkip("Требуется локальная база") }
    continueAfterFailure = false
    let app = try await signInSeededUser()
    let unsaved = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label == %@",
                                                   "bookmark-", "Сохранить объявление")).firstMatch
    XCTAssertTrue(unsaved.waitForExistence(timeout: 10))
    let id = String(unsaved.identifier.dropFirst("bookmark-".count))
    let button = app.buttons["bookmark-" + id]
    let post = app.buttons["listing-" + id]
    let selected = NSPredicate(format: "label == %@", "Убрать из сохраненных")
    button.tap()
    if ProcessInfo.processInfo.environment["NITI_TEST_FAIL_FIRST_BOOKMARK"] == "1" {
      let error = app.staticTexts["Сервер временно недоступен. Попробуйте еще раз"]
      XCTAssertTrue(error.waitForExistence(timeout: 8))
      XCTAssertEqual(button.label, "Сохранить объявление")
      XCTAssertTrue(button.isEnabled)
      button.tap()
      XCTAssertTrue(error.waitForNonExistence(timeout: 8))
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: selected, object: button)], timeout: 6), .completed)

    func openSaved() {
      app.tabBars.buttons["Профиль"].tap()
      let permissions = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
      if permissions.waitForExistence(timeout: 1) {
        let allow = permissions.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "Разрешить"])).firstMatch
        if allow.exists { allow.tap() }
      }
      if app.alerts["Включить уведомления?"].exists { app.alerts.buttons["Не сейчас"].tap() }
      app.buttons["Сохраненные"].tap()
      XCTAssertTrue(post.waitForExistence(timeout: 8))
    }

    openSaved()
    app.terminate()
    app.launch()
    XCTAssertTrue(app.tabBars.buttons["Профиль"].waitForExistence(timeout: 15))
    openSaved()
    post.tap()
    XCTAssertTrue(app.buttons["listingMenu"].waitForExistence(timeout: 5))
    app.buttons["listingMenu"].tap()
    app.buttons["Убрать из сохраненных"].tap()
    app.buttons["listingMenu"].tap()
    XCTAssertTrue(app.buttons["Сохранить объявление"].waitForExistence(timeout: 5))
    // Close the menu by selecting the action, and verify both paths through the actual saved list.
    app.buttons["Сохранить объявление"].tap()
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(button.waitForExistence(timeout: 8))
    button.tap()
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: button)], timeout: 8), .completed)
    app.tabBars.buttons["Лента"].tap()
    XCTAssertTrue(button.waitForExistence(timeout: 8))
    XCTAssertEqual(button.label, "Сохранить объявление")
  }

  func testOwnerListingLayoutAndDestinations() async throws {
    guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else { throw XCTSkip("Требуется локальная база") }
    continueAfterFailure = false
    let app = try await signInSeededUser("daniyar@example.com")
    let claims = app.buttons["ownerClaims"]
    let hints = app.buttons["ownerHints"]
    let comment = app.descendants(matching: .any).matching(identifier: "publicCommentField").firstMatch
    let languageArguments = app.launchArguments
    for theme in ["light", "dark"] {
      app.terminate()
      app.launchArguments = languageArguments + ["-theme", theme]
      app.launch()
      let searchButton = app.buttons["feedSearch"]
      XCTAssertTrue(searchButton.waitForExistence(timeout: 10))
      searchButton.tap()
      let search = app.textFields["feedSearchField"]
      search.tap()
      search.typeText("Потерял связку")
      let listing = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Потерял связку ключей")).firstMatch
      XCTAssertTrue(listing.waitForExistence(timeout: 10))
      listing.tap()
      XCTAssertTrue(claims.waitForExistence(timeout: 10))
      app.swipeUp()
      XCTAssertTrue(comment.isHittable)
      XCTAssertTrue(claims.isHittable)
      XCTAssertTrue(hints.isHittable)
      XCTAssertEqual(claims.frame.minX - app.frame.minX, 16, accuracy: 1)
      XCTAssertEqual(app.frame.maxX - hints.frame.maxX, 16, accuracy: 1)
      XCTAssertEqual(claims.frame.midY, hints.frame.midY, accuracy: 1)
      XCTAssertEqual(hints.frame.minX - claims.frame.maxX, 8, accuracy: 1)
      XCTAssertEqual(claims.frame.width, hints.frame.width, accuracy: 1)
      XCTAssertGreaterThanOrEqual(claims.frame.height, 44)
      XCTAssertEqual(claims.frame.height, hints.frame.height, accuracy: 1)
      let finish = app.buttons["finishListing"]
      XCTAssertTrue(finish.isHittable)
      XCTAssertGreaterThanOrEqual(finish.frame.minY, hints.frame.maxY)
      XCTAssertGreaterThanOrEqual(finish.frame.height, 48)
      XCTAssertEqual(finish.frame.minX, claims.frame.minX, accuracy: 1)
      XCTAssertEqual(finish.frame.maxX, hints.frame.maxX, accuracy: 1)
      screenshot(app, "owner-listing-layout-\(theme)")
      finish.tap()
      XCTAssertTrue(app.buttons["submitResolution"].waitForExistence(timeout: 6))
      let close = app.buttons["Отмена"].firstMatch
      XCTAssertTrue(close.isHittable)
      close.tap()
      XCTAssertTrue(finish.waitForExistence(timeout: 6))
    }

    for (row, title) in [(claims, "Отклики"), (hints, "Подсказки")] {
      row.tap()
      let navigation = app.navigationBars[title]
      XCTAssertTrue(navigation.waitForExistence(timeout: 6))
      navigation.buttons.firstMatch.tap()
      XCTAssertTrue(row.waitForExistence(timeout: 6))
    }
  }

  func testTwoRespondersToOneLostListingHavePrivateChats() async throws {
    guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else { throw XCTSkip("Требуются локальные данные") }
    continueAfterFailure = false
    let app = try await signInSeededUser("daniyar@example.com")
    let link = try XCTUnwrap(URL(string: "niti://case/3847ef81-f3d1-5dd9-981c-b5e7d9f52602"))
    app.open(link)
    let claims = app.buttons["ownerClaims"]
    XCTAssertTrue(claims.waitForExistence(timeout: 12))
    reveal(app, claims)
    claims.tap()

    let names = ["timur_demo", "serik_demo"]
    let suffix = UUID().uuidString.prefix(5)
    func ownerText(_ name: String) -> String { "Уточнение для \(name) \(suffix)" }
    func response(_ name: String) -> String { "Ответ от \(name) \(suffix)" }
    func send(_ value: String, in app: XCUIApplication) {
      let field = app.textFields["Сообщение"]
      XCTAssertTrue(field.waitForExistence(timeout: 10))
      field.tap()
      field.typeText(value)
      app.buttons["Отправить сообщение"].tap()
      let sent = app.descendants(matching: .any)
        .matching(NSPredicate(format: "identifier BEGINSWITH %@", "editableChatMessage-"))
        .containing(.staticText, identifier: value).firstMatch
      XCTAssertTrue(sent.waitForExistence(timeout: 12))
    }
    func openChat(_ name: String, in app: XCUIApplication) {
      app.tabBars.buttons["Входящие"].tap()
      app.buttons["Чаты"].tap()
      let rows = app.buttons.matching(identifier: "inboxChatRow")
        .matching(NSPredicate(format: "label CONTAINS %@", name))
      XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 12))
      XCTAssertEqual(rows.count, 1)
      rows.firstMatch.tap()
      XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 8))
    }
    var opened = Set<String>()
    for _ in names {
      let accept = app.buttons["Принять и открыть чат"].firstMatch
      reveal(app, accept)
      XCTAssertTrue(accept.isHittable, "Используйте свежие демоданные с двумя ожидающими откликами")
      accept.tap()
      XCTAssertTrue(app.textFields["Сообщение"].waitForExistence(timeout: 10))
      let name = try XCTUnwrap(names.first { app.navigationBars[$0].exists })
      XCTAssertTrue(opened.insert(name).inserted)
      send(ownerText(name), in: app)
      app.navigationBars.buttons.element(boundBy: 0).tap()
    }
    XCTAssertEqual(opened, Set(names))

    for name in names {
      let recipient = try await signInSeededUser(name.replacingOccurrences(of: "_demo", with: "") + "@example.com")
      openChat("daniyar_demo", in: recipient)
      XCTAssertTrue(recipient.staticTexts[ownerText(name)].waitForExistence(timeout: 8))
      let other = try XCTUnwrap(names.first { $0 != name })
      XCTAssertFalse(recipient.staticTexts[ownerText(other)].exists)
      send(response(name), in: recipient)
    }

    let owner = try await signInSeededUser("daniyar@example.com")
    owner.tabBars.buttons["Входящие"].tap()
    owner.buttons["Чаты"].tap()
    let threads = owner.buttons.matching(identifier: "inboxChatRow")
    for name in names {
      let row = threads.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
      XCTAssertTrue(row.waitForExistence(timeout: 10))
      XCTAssertTrue(row.label.contains(response(name)), row.label)
    }
    screenshot(owner, "inbox-two-private-chats")
    for name in names {
      let row = threads.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
      row.tap()
      XCTAssertTrue(owner.staticTexts[response(name)].waitForExistence(timeout: 8))
      let other = try XCTUnwrap(names.first { $0 != name })
      XCTAssertFalse(owner.staticTexts[response(other)].exists)
      XCTAssertTrue(owner.buttons["chatListing"].exists)
      owner.navigationBars.buttons.element(boundBy: 0).tap()
    }
  }

  func testTwoListingsInOneConversation() async throws {
    #if targetEnvironment(simulator)
      guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else {
        throw XCTSkip("Требуются локальная тестовая база и Mailpit")
      }
      continueAfterFailure = false
      let app = try await signInSeededUser("dina@example.com")
      app.tabBars.buttons["Входящие"].tap()
      app.buttons["Чаты"].tap()
      let chats = app.buttons.matching(identifier: "inboxChatRow")
      XCTAssertTrue(chats.firstMatch.waitForExistence(timeout: 12))
      XCTAssertEqual(chats.count, 1)
      XCTAssertTrue(chats.firstMatch.label.contains("serik_demo"), chats.firstMatch.debugDescription)
      chats.firstMatch.tap()
      let cards = app.buttons.matching(identifier: "chatListing")
      XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 10))
      XCTAssertGreaterThanOrEqual(cards.count, 2)
      let caseCard = cards.matching(NSPredicate(format: "label CONTAINS %@", "футляр")).firstMatch
      let catCard = cards.matching(NSPredicate(format: "label CONTAINS %@", "рыжего кота")).firstMatch
      XCTAssertTrue(caseCard.exists && catCard.exists, app.debugDescription)
      XCTAssertTrue(app.staticTexts["Футляр передали на остановке."].exists)
      XCTAssertTrue(app.staticTexts["У кота белые передние лапы."].exists)
      screenshot(app, "two-listings-one-conversation")
      caseCard.tap()
      XCTAssertTrue(app.buttons["listingMenu"].waitForExistence(timeout: 8))
      app.navigationBars.buttons.element(boundBy: 0).tap()
      XCTAssertTrue(catCard.waitForExistence(timeout: 5))
      catCard.tap()
      XCTAssertTrue(app.buttons["listingMenu"].waitForExistence(timeout: 8))
      app.navigationBars.buttons.element(boundBy: 0).tap()
      app.buttons["Выбрать объявление для сообщения"].tap()
      let option = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "футляр")).firstMatch
      XCTAssertTrue(option.waitForExistence(timeout: 5))
      option.tap()
      let text = "Про футляр " + UUID().uuidString.prefix(5).lowercased()
      let composer = app.textFields["Сообщение"]
      composer.tap()
      composer.typeText(text)
      app.buttons["Отправить сообщение"].tap()
      XCTAssertTrue(app.staticTexts[text].firstMatch.waitForExistence(timeout: 10))
      let delivered = app.descendants(matching: .any)
        .matching(NSPredicate(format: "identifier BEGINSWITH %@", "editableChatMessage-"))
        .containing(.staticText, identifier: text).firstMatch
      XCTAssertTrue(delivered.descendants(matching: .any).matching(identifier: "chatReceiptSent").firstMatch
        .waitForExistence(timeout: 8))
    #else
      throw XCTSkip("Сценарий создает сообщения только в локальной тестовой базе")
    #endif
  }

  func testComposerKeyboardBackgrounds() async throws {
    #if targetEnvironment(simulator)
      guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else {
        throw XCTSkip("Требуются локальная тестовая база и Mailpit")
      }
      continueAfterFailure = false
      let app = try await signInSeededUser()
      let link = try XCTUnwrap(URL(string: "niti://case/9a83ce33-36e2-5c5e-9d43-9e352494c0c1"))
      for theme in ["light", "dark"] {
        app.terminate()
        app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU", "-theme", theme]
        app.open(link)
        let comment = app.descendants(matching: .any).matching(identifier: "publicCommentField").firstMatch
        XCTAssertTrue(comment.waitForExistence(timeout: 12))
        verifyComposerKeyboardBackground(in: app, field: comment, name: "comment-" + theme)
        if theme == "light" {
          app.navigationBars.buttons["Закрыть"].tap()
          let searchButton = app.buttons["feedSearch"]
          XCTAssertTrue(searchButton.waitForExistence(timeout: 6))
          searchButton.tap()
          let search = app.textFields["feedSearchField"]
          XCTAssertTrue(search.waitForExistence(timeout: 5))
          search.typeText("Ищу взрослого друга")
          let listing = app.buttons["listing-9a83ce33-36e2-5c5e-9d43-9e352494c0c1"]
          XCTAssertTrue(listing.waitForExistence(timeout: 10))
          search.typeText("\n")
          listing.tap()
          XCTAssertTrue(comment.waitForExistence(timeout: 6))
          verifyComposerKeyboardBackground(in: app, field: comment, name: "comment-push-light")
          XCTAssertTrue(app.tabBars.buttons["Лента"].isHittable)
          XCTAssertTrue(app.tabBars.buttons["Профиль"].isHittable)
        }

        app.terminate()
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Входящие"].waitForExistence(timeout: 15))
        app.tabBars.buttons["Входящие"].tap()
        app.buttons["Чаты"].tap()
        let chat = app.buttons.matching(identifier: "inboxChatRow")
          .matching(NSPredicate(format: "label CONTAINS %@", "alina")).firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 12))
        chat.tap()
        let message = app.textFields["Сообщение"]
        XCTAssertTrue(message.waitForExistence(timeout: 10))
        verifyComposerKeyboardBackground(in: app, field: message, name: "chat-" + theme)
      }
    #else
      throw XCTSkip("Проверка использует только локальные данные симулятора")
    #endif
  }

  private func verifyComposerKeyboardBackground(in app: XCUIApplication, field: XCUIElement, name: String) {
    field.tap()
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.waitForExistence(timeout: 6))
    XCTAssertLessThanOrEqual(field.frame.maxY, keyboard.frame.minY + 2)
    screenshot(app, "keyboard-" + name)
    let before = keyboard.frame
    let origin = app.coordinate(withNormalizedOffset: .zero)
    let startY = max(180, field.frame.minY - 36)
    origin.withOffset(CGVector(dx: 40, dy: startY))
      .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: 40, dy: startY - 120)))
    XCTAssertTrue(keyboard.exists)
    XCTAssertEqual(keyboard.frame.minY, before.minY, accuracy: 2)
    screenshot(app, "keyboard-scrolled-" + name)
    origin.withOffset(CGVector(dx: 200, dy: field.frame.minY - 60))
      .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: 200, dy: app.frame.maxY - 12)))
    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
    screenshot(app, "keyboard-interactively-dismissed-" + name)
    field.tap()
    XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
    origin.withOffset(CGVector(dx: 5, dy: field.frame.minY - 14)).tap()
    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
    XCTAssertTrue(field.isHittable)
    screenshot(app, "keyboard-dismissed-" + name)
  }

  func testOwnMessageEditAndPersistence() async throws {
    #if targetEnvironment(simulator)
      guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else {
        throw XCTSkip("Требуются локальная тестовая база и Mailpit")
      }
      continueAfterFailure = false
      let app = try await signInSeededUser()
      app.tabBars.buttons["Входящие"].tap()
      app.buttons["Чаты"].tap()
      let chat = app.buttons.matching(identifier: "inboxChatRow")
        .matching(NSPredicate(format: "label CONTAINS %@", "alina")).firstMatch
      XCTAssertTrue(chat.waitForExistence(timeout: 12))
      chat.tap()
      verifyChatKeyboardDismissal(in: app)
      let composer = app.textFields["Сообщение"]
      XCTAssertTrue(composer.waitForExistence(timeout: 10))
      let read = app.descendants(matching: .any).matching(identifier: "chatReceiptRead").firstMatch
      XCTAssertTrue(read.waitForExistence(timeout: 8))
      XCTAssertEqual(read.label, "Прочитано")
      let original = "Встреча " + UUID().uuidString.prefix(6).lowercased()
      composer.tap()
      composer.typeText(original)
      app.buttons["Отправить сообщение"].tap()
      let bubble = app.descendants(matching: .any)
        .matching(NSPredicate(format: "identifier BEGINSWITH %@", "editableChatMessage-"))
        .containing(.staticText, identifier: original).firstMatch
      XCTAssertTrue(bubble.waitForExistence(timeout: 10))
      let id = bubble.identifier
      let sent = bubble.descendants(matching: .any).matching(identifier: "chatReceiptSent").firstMatch
      XCTAssertTrue(sent.exists)
      XCTAssertEqual(sent.label, "Отправлено")
      XCTAssertFalse(bubble.descendants(matching: .any).matching(identifier: "chatMessageTime").firstMatch.label.isEmpty)
      let sentLabel = app.staticTexts[original].firstMatch
      sentLabel.press(forDuration: 1.0)
      let edit = app.buttons["Изменить"]
      XCTAssertTrue(edit.waitForExistence(timeout: 4))
      edit.tap()
      let field = app.descendants(matching: .any).matching(identifier: "messageEditText").firstMatch
      XCTAssertTrue(field.waitForExistence(timeout: 5))
      XCTAssertEqual(field.value as? String, original)
      XCTAssertFalse(app.buttons["Сохранить изменения"].isEnabled)
      let updated = original + " у парка."
      field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
      field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: original.count))
      field.typeText(updated)
      XCTAssertEqual(field.value as? String, updated)
      app.buttons["Сохранить изменения"].tap()
      XCTAssertTrue(field.waitForNonExistence(timeout: 10))
      let persisted = app.descendants(matching: .any).matching(identifier: id)
        .containing(.staticText, identifier: updated).firstMatch
      XCTAssertTrue(persisted.waitForExistence(timeout: 6))
      screenshot(app, "local-chat-message-edited")

      app.terminate()
      app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
      app.launch()
      app.tabBars.buttons["Входящие"].tap()
      app.buttons["Чаты"].tap()
      XCTAssertTrue(chat.waitForExistence(timeout: 12))
      chat.tap()
      XCTAssertTrue(persisted.waitForExistence(timeout: 12))
      let edited = persisted.descendants(matching: .any).matching(identifier: "chatEditedIndicator").firstMatch
      XCTAssertEqual(edited.label, "Изменено")
      XCTAssertFalse(app.staticTexts[original].exists)
    #else
      throw XCTSkip("Сценарий редактирует только собственную тестовую запись в локальной базе симулятора")
    #endif
  }

  func testLocalProfilePhotoPickerCropAndRemoval() async throws {
    #if targetEnvironment(simulator)
      guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else {
        throw XCTSkip("Требуются локальная тестовая база и Mailpit")
      }
      continueAfterFailure = false
      let app = XCUIApplication()
      _ = try await register(app, checkGuide: false)
      func openPhotoSettings() {
        let profile = app.tabBars.buttons["Профиль"]
        XCTAssertTrue(profile.waitForExistence(timeout: 12))
        profile.tap()
        app.buttons["Настройки"].tap()
      }
      openPhotoSettings()
      let action = app.buttons["editProfilePhoto"]
      XCTAssertTrue(action.waitForExistence(timeout: 5))
      XCTAssertTrue(action.label.contains("Добавить фото"))
      action.tap()
      let assets = app.images.matching(NSPredicate(
        format: "label BEGINSWITH[c] %@ OR label BEGINSWITH[c] %@", "Фотография,", "Photo,"))
      let newest = assets.firstMatch
      XCTAssertTrue(newest.waitForExistence(timeout: 10),
                    "Добавьте тестовое JPEG-изображение в фотобиблиотеку выбранного симулятора")
      newest.tap()
      let save = app.buttons["Сохранить фото"]
      XCTAssertTrue(save.waitForExistence(timeout: 8))
      let scale = app.sliders["Масштаб фото"]
      XCTAssertTrue(scale.isHittable)
      scale.adjust(toNormalizedSliderPosition: 0.35)
      let picture = scale.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
        .withOffset(CGVector(dx: 0, dy: -125))
      picture.press(forDuration: 0.1, thenDragTo: picture.withOffset(CGVector(dx: 25, dy: -15)))
      screenshot(app, "profile-avatar-cropping")
      save.tap()
      let saved = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                                    "editProfilePhoto", "Изменить фото")).firstMatch
      XCTAssertTrue(saved.waitForExistence(timeout: 10))
      app.terminate()
      app.launch()
      openPhotoSettings()
      XCTAssertTrue(saved.waitForExistence(timeout: 8))
      screenshot(app, "profile-avatar-persisted")
      saved.tap()
      app.buttons["Удалить фото"].tap()
      let alert = app.alerts["Удалить фото профиля?"]
      XCTAssertTrue(alert.waitForExistence(timeout: 5))
      let confirm = alert.buttons["Удалить"]
      XCTAssertTrue(confirm.wait(for: \.isHittable, toEqual: true, timeout: 5))
      // UIKit exposes alert controls during the handoff from its confirmation menu.
      // Wait for the previous menu to disappear before tapping the destructive action.
      XCTAssertTrue(app.buttons["Удалить фото"].waitForNonExistence(timeout: 5))
      screenshot(app, "profile-avatar-confirm-removal")
      confirm.tap()
      XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
      let removed = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                                      "editProfilePhoto", "Добавить фото")).firstMatch
      XCTAssertTrue(removed.waitForExistence(timeout: 10))
      app.terminate()
      app.launch()
      openPhotoSettings()
      XCTAssertTrue(removed.waitForExistence(timeout: 8))
    #else
      throw XCTSkip("Фото профиля меняется только на локальном тестовом аккаунте в симуляторе")
    #endif
  }

  func testCommentOpensNativeShareSheet() async throws {
    #if targetEnvironment(simulator)
      guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else { throw XCTSkip("Требуется локальная база") }
      continueAfterFailure = false
      let app = try await signInSeededUser("alina@example.com")
      let id = "608ab69e-0c50-5060-8015-9dee0c882f2b"
      let url = try XCTUnwrap(URL(string: "niti://case/9a83ce33-36e2-5c5e-9d43-9e352494c0c1?comment=\(id)"))
      app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU", "-AppleInterfaceStyle", "Dark"]
      app.open(url)
      let parent = app.descendants(matching: .any).matching(identifier: "replyableCommentRow-\(id)").firstMatch
      let share = parent.buttons["Поделиться комментарием"]
      XCTAssertTrue(share.waitForExistence(timeout: 12))
      screenshot(app, "thread-native-discussion-dark")
      share.tap()
      let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["Копировать", "Copy", "Скопировать"])).firstMatch
      XCTAssertTrue(copy.waitForExistence(timeout: 10), app.debugDescription)
      screenshot(app, "thread-native-share")
    #else
      throw XCTSkip("Проверка использует локальный симулятор")
    #endif
  }

  func testThreadReactionsBookmarksAndPhotoReplies() async throws {
    #if targetEnvironment(simulator)
      guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else { throw XCTSkip("Требуется локальная база") }
      continueAfterFailure = false
      let app = try await signInSeededUser("alina@example.com")
      let caseID = "9a83ce33-36e2-5c5e-9d43-9e352494c0c1"
      let id = "608ab69e-0c50-5060-8015-9dee0c882f2b"
      let link = try XCTUnwrap(URL(string: "niti://case/\(caseID)?comment=\(id)"))
      app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
      app.open(link)
      let like = app.buttons["likeComment-\(id)"]
      let bookmark = app.buttons["bookmarkComment-\(id)"]
      func selected(_ button: XCUIElement, _ value: Bool) {
        let check = NSPredicate(format: "isSelected == %@", NSNumber(value: value))
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: check, object: button)],
                                      timeout: 10), .completed)
      }
      XCTAssertTrue(like.waitForExistence(timeout: 15))
      let comment = app.descendants(matching: .any).matching(identifier: "replyableCommentRow-\(id)").firstMatch
      let body = comment.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@",
        "У нашей смены осталась общая фотография")).firstMatch
      XCTAssertTrue(body.exists)
      XCTAssertEqual(like.frame.minX, body.frame.minX, accuracy: 1)
      XCTAssertGreaterThanOrEqual(like.frame.width, 44)
      XCTAssertGreaterThanOrEqual(like.frame.height, 44)
      if like.isSelected { like.tap(); selected(like, false) }
      like.tap()
      selected(like, true)
      XCTAssertFalse(app.buttons["dislikeComment-\(id)"].exists)
      like.tap()
      selected(like, false)
      if bookmark.isSelected { bookmark.tap(); selected(bookmark, false) }
      bookmark.tap()
      selected(bookmark, true)
      app.terminate()
      app.open(link)
      XCTAssertTrue(bookmark.waitForExistence(timeout: 12))
      selected(bookmark, true)
      app.buttons["Закрыть"].firstMatch.tap()
      app.tabBars.buttons["Профиль"].tap()
      let sys = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
      let allow = sys.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "Разрешить"])).firstMatch
      if allow.waitForExistence(timeout: 2) { allow.tap() }
      app.buttons["Сохраненные"].firstMatch.tap()
      app.buttons["openSavedComments"].tap()
      let saved = app.buttons["savedComment-\(id)"]
      XCTAssertTrue(saved.waitForExistence(timeout: 10))
      saved.tap()
      XCTAssertTrue(bookmark.waitForExistence(timeout: 12))
      bookmark.tap(); selected(bookmark, false)
      screenshot(app, "thread-comment-actions")

      let galleries = app.scrollViews.matching(NSPredicate(format: "identifier BEGINSWITH %@", "commentPhotos-"))
      let existingPhotoReplies = galleries.allElementsBoundByIndex.map(\.identifier)
      app.buttons["replyToComment-\(id)"].tap()
      XCTAssertTrue(app.buttons["Отменить ответ"].waitForExistence(timeout: 5))
      let picker = app.buttons["addCommentPhotos"]
      picker.tap()
      let pictures = app.images.matching(NSPredicate(format:
        "label BEGINSWITH[c] %@ OR label BEGINSWITH[c] %@", "Фотография,", "Photo,"))
      XCTAssertTrue(pictures.element(boundBy: 1).waitForExistence(timeout: 16))
      pictures.element(boundBy: 0).tap()
      pictures.element(boundBy: 1).tap()
      app.navigationBars["Фото"].buttons["Готово"].tap()
      let send = app.buttons["Отправить комментарий"]
      XCTAssertTrue(app.buttons["Удалить фото 2"].waitForExistence(timeout: 10))
      XCTAssertTrue(send.isEnabled)
      send.tap()
      XCTAssertTrue(app.buttons["Отменить ответ"].waitForNonExistence(timeout: 15))
      let carousel = galleries.matching(NSPredicate(format: "NOT (identifier IN %@)", existingPhotoReplies)).firstMatch
      XCTAssertTrue(carousel.waitForExistence(timeout: 12))
      let first = carousel.buttons["Открыть фотографии, 2"].firstMatch
      let field = app.descendants(matching: .any).matching(identifier: "publicCommentField").firstMatch
      for _ in 0..<10 where !first.isHittable || first.frame.midY > field.frame.minY - 40 {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.65))
          .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.34)))
      }
      XCTAssertTrue(first.isHittable)
      XCTAssertLessThan(first.frame.midY, field.frame.minY)
      first.tap()
      let pages = app.navigationBars["1 из 2"]
      XCTAssertTrue(pages.waitForExistence(timeout: 6))
      pages.buttons["Закрыть"].tap()
      screenshot(app, "thread-child-photos")
    #else
      throw XCTSkip("Проверка изменяет только данные локального симулятора")
    #endif
  }

  func testCommentReplyTypographyScalesWithDynamicType() async throws {
    #if targetEnvironment(simulator)
      guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else { throw XCTSkip("Требуется локальная база") }
      continueAfterFailure = false
      let app = try await signInSeededUser("alina@example.com")
      app.terminate()
      app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU",
        "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
      let id = "608ab69e-0c50-5060-8015-9dee0c882f2b"
      let link = try XCTUnwrap(URL(string: "niti://case/9a83ce33-36e2-5c5e-9d43-9e352494c0c1?comment=\(id)"))
      app.open(link)
      let reply = app.buttons["replyToComment-\(id)"]
      XCTAssertTrue(reply.waitForExistence(timeout: 15))
      for _ in 0..<4 where !reply.isHittable { app.scrollViews.firstMatch.swipeUp() }
      XCTAssertTrue(reply.isHittable)
      reply.tap()
      let quotation = app.descendants(matching: .any).matching(identifier: "commentQuotation").firstMatch
      XCTAssertTrue(quotation.waitForExistence(timeout: 5))
      XCTAssertGreaterThan(quotation.frame.height, 100)
      XCTAssertLessThanOrEqual(quotation.frame.maxX, app.frame.maxX - 12)
      let field = app.descendants(matching: .any).matching(identifier: "publicCommentField").firstMatch
      XCTAssertTrue(field.isHittable)
      field.typeText("Спасибо")
      let send = app.buttons["sendComment"]
      XCTAssertTrue(send.isEnabled)
      XCTAssertTrue(send.isHittable)
      XCTAssertLessThanOrEqual(send.frame.maxX, app.frame.maxX)
      screenshot(app, "comment-reply-accessibility-type")
      app.buttons["Отменить ответ"].tap()
    #else
      throw XCTSkip("Проверка типографики в локальном симуляторе")
    #endif
  }

  func testSeededSwipeReplyAndPersistence() async throws {
    #if targetEnvironment(simulator)
      guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else {
        throw XCTSkip("Требуются локальная тестовая база и Mailpit")
      }
      continueAfterFailure = false
      let app = try await signInSeededUser("alina@example.com")

      // The development seed gives this open listing a stable comment from aigerim_demo.
      let link = try XCTUnwrap(URL(string: "niti://case/9a83ce33-36e2-5c5e-9d43-9e352494c0c1"))
      app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
      app.open(link)
      let parent = app.descendants(matching: .any)
        .matching(identifier: "replyableCommentRow-608ab69e-0c50-5060-8015-9dee0c882f2b").firstMatch
      XCTAssertTrue(parent.waitForExistence(timeout: 12))
      for _ in 0..<3 where !parent.isHittable { app.scrollViews.firstMatch.swipeUp() }
      XCTAssertTrue(parent.isHittable)

      let start = parent.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.5))
      let end = parent.coordinate(withNormalizedOffset: CGVector(dx: 0.77, dy: 0.5))
      start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
      let cancel = app.buttons["Отменить ответ"]
      XCTAssertTrue(cancel.waitForExistence(timeout: 5))
      let quote = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                              "aigerim_demo", "У нашей смены осталась общая фотография")
      XCTAssertTrue(app.descendants(matching: .any).matching(quote).firstMatch.exists)
      let quotation = app.descendants(matching: .any).matching(identifier: "commentQuotation").firstMatch
      XCTAssertTrue(quotation.exists)
      XCTAssertGreaterThanOrEqual(quotation.frame.height, 60, "The quoted author and body use readable text sizes")
      let send = app.buttons["sendComment"]
      XCTAssertGreaterThanOrEqual(send.frame.width, 44)
      XCTAssertGreaterThanOrEqual(send.frame.height, 44)
      XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
      screenshot(app, "local-comment-swipe-quote")
      let response = "Спасибо за подсказку. Проверю общий альбом. " + UUID().uuidString.prefix(6).lowercased()
      let field = app.descendants(matching: .any).matching(identifier: "publicCommentField").firstMatch
      field.typeText(response)
      app.buttons["Отправить комментарий"].tap()
      XCTAssertTrue(cancel.waitForNonExistence(timeout: 8))
      XCTAssertTrue(app.staticTexts[response].waitForExistence(timeout: 6))

      app.terminate()
      app.open(link)
      let persisted = app.descendants(matching: .any)
        .matching(NSPredicate(format: "identifier BEGINSWITH %@", "commentRow-"))
        .containing(.staticText, identifier: response).firstMatch
      XCTAssertTrue(persisted.waitForExistence(timeout: 12))
      let childBody = persisted.staticTexts[response]
      let parentText = parent.descendants(matching: .staticText)
        .matching(NSPredicate(format: "label BEGINSWITH %@", "У нашей смены осталась общая фотография")).firstMatch
      XCTAssertTrue(parentText.exists)
      XCTAssertGreaterThan(childBody.frame.minX, parentText.frame.minX + 8)
      XCTAssertGreaterThan(childBody.frame.minY, parentText.frame.minY)
      screenshot(app, "local-comment-reply-persisted")
    #else
      throw XCTSkip("Сценарий отправляет ответ только в локальной тестовой среде симулятора")
    #endif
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
    XCTAssertTrue(app.buttons["Создать объявление"].waitForExistence(timeout: 15))
    screenshot(app, "08-seeded-feed")
    app.buttons["Входящие"].tap()
    app.buttons["Чаты"].tap()
    let chat = app.buttons.matching(identifier: "inboxChatRow").firstMatch
    XCTAssertTrue(chat.waitForExistence(timeout: 12))
    chat.tap()
    let listing = app.buttons["chatListing"]
    XCTAssertTrue(listing.waitForExistence(timeout: 10))
    XCTAssertTrue(listing.label.contains("Объявление"))
    listing.tap()
    XCTAssertTrue(app.buttons["listingMenu"].waitForExistence(timeout: 10))
    screenshot(app, "chat-linked-listing")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(listing.waitForExistence(timeout: 5))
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
    XCTAssertTrue(app.buttons["Создать объявление"].waitForExistence(timeout: 15))
    screenshot(app, "10-large-text-feed")
    app.buttons["Профиль"].tap()
    XCTAssertTrue(app.buttons["Мои объявления"].waitForExistence(timeout: 10))
    screenshot(app, "11-large-text-profile")
    let saved = app.buttons["Сохраненные"]
    reveal(app, saved)
    saved.tap()
    if saved.frame.midY > app.frame.height * 0.6 {
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.64)).press(
        forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30)))
    }
    screenshot(app, "profile-sections-large-text")
    XCTAssertTrue(app.buttons["Сохраненные"].isSelected)
    app.buttons["Настройки"].tap()
    XCTAssertTrue(app.textFields["settingsUsername"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["Сохранить профиль"].exists)
    screenshot(app, "profile-settings-large-text")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(app.buttons["Мои объявления"].waitForExistence(timeout: 5))
    app.tabBars.buttons["Входящие"].tap()
    XCTAssertTrue(app.buttons["Уведомления"].waitForExistence(timeout: 5))
    screenshot(app, "inbox-sections-large-text")
  }
  private func chooseMapPin(_ app: XCUIApplication, label: String) {
    let map = app.maps.firstMatch
    XCTAssertTrue(map.waitForExistence(timeout: 8))
    map.coordinate(withNormalizedOffset: CGVector(dx: 0.56, dy: 0.48)).tap()
    let field = app.textFields["casePlaceField"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    let district = app.buttons["caseDistrictPicker"]
    if district.exists && !app.buttons["Выбрать точку"].isEnabled {
      district.tap()
      app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Алатауский")).firstMatch.tap()
    }
    field.tap()
    field.typeText(label)
    let save = app.buttons["Выбрать точку"]
    XCTAssertTrue(save.isEnabled)
    save.tap()
    XCTAssertTrue(save.waitForNonExistence(timeout: 5))
  }

  private func input(_ app: XCUIApplication, _ id: String, text: String) {
    let element = app.textFields[id]
    reveal(app, element)
    XCTAssertTrue(element.exists)
    element.tap()
    element.typeText(text)
    if app.buttons["publishCaseButton"].exists {
      dismissComposerKeyboard(app, beside: element)
    } else if app.buttons["Готово"].exists {
      app.buttons["Готово"].tap()
    }
  }
  private func dismissComposerKeyboard(_ app: XCUIApplication, beside field: XCUIElement) {
    guard app.keyboards.firstMatch.exists else { return }
    app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: app.frame.width - 3, dy: field.frame.midY - app.frame.minY)).tap()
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
