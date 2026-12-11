import XCTest

final class LaunchTests: XCTestCase {
  @MainActor func testLivePasswordLoginRestoresSessionAndOffersReauth() throws {
    guard let path = (ProcessInfo.processInfo.environment["NITI_PASSWORD_UI_CREDENTIALS"] ?? ProcessInfo.processInfo.environment["FINDUDU_PASSWORD_UI_CREDENTIALS"]) else {
      throw XCTSkip("Requires an ordinary password account in a private credentials file")
    }
    struct Credentials: Decodable {
      let email: String
      let password: String
    }
    let credentials = try JSONDecoder().decode(
      Credentials.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "-ui-testing-reset-session", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU",
    ]
    app.launch()
    XCTAssertTrue(app.buttons["Продолжить с почтой"].waitForExistence(timeout: 15))
    app.buttons["Продолжить с почтой"].tap()
    let email = app.textFields["emailField"]
    XCTAssertTrue(email.waitForExistence(timeout: 5))
    email.tap()
    email.typeText(credentials.email)
    app.buttons["authMethodSwitch"].tap()
    let password = app.secureTextFields["passwordField"]
    XCTAssertTrue(password.waitForExistence(timeout: 5))
    password.tap()
    selectLatinKeyboard(app)
    password.typeText(credentials.password)
    XCTAssertTrue((email.value as? String) == credentials.email, "Email input differs")
    let enteredLength = (password.value as? String)?.count
    XCTAssertEqual(enteredLength, credentials.password.count, "Secure field input length differs")
    app.buttons["passwordSignInButton"].tap()
    XCTAssertTrue(app.buttons["Создать объявление"].waitForExistence(timeout: 150))
    dismissPasswordPrompt(app)
    capture(app, "live-password-feed")
    app.terminate()
    app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
    XCTAssertTrue(app.buttons["Создать объявление"].waitForExistence(timeout: 150))
    app.buttons["Профиль"].tap()
    let settings = app.buttons["Настройки"]
    reveal(app, settings)
    settings.tap()
    XCTAssertTrue(app.buttons["Пароль"].waitForExistence(timeout: 5))
    app.buttons["Пароль"].tap()
    let current = app.secureTextFields["currentPasswordField"]
    XCTAssertTrue(current.waitForExistence(timeout: 5))
    current.tap()
    selectLatinKeyboard(app)
    current.typeText(credentials.password)
    XCTAssertEqual((current.value as? String)?.count, credentials.password.count)
    app.buttons["Продолжить"].tap()
    XCTAssertTrue(app.secureTextFields["newPasswordField"].waitForExistence(timeout: 130))
    dismissPasswordPrompt(app)
    XCTAssertFalse(app.buttons["Сохранить пароль"].isEnabled)
    capture(app, "live-password-settings")
    app.navigationBars.buttons.firstMatch.tap()
    openPasswordDeletionConfirmation(app)
    app.navigationBars.buttons["Отмена"].tap()
    let logout = app.buttons["Выйти"]
    reveal(app, logout)
    logout.tap()
    XCTAssertTrue(app.buttons["Продолжить с почтой"].waitForExistence(timeout: 130))
  }

  @MainActor func testPasswordDeletionConfirmationAndLogoutFromSavedSession() throws {
    guard (ProcessInfo.processInfo.environment["NITI_PASSWORD_UI_CREDENTIALS"] ?? ProcessInfo.processInfo.environment["FINDUDU_PASSWORD_UI_CREDENTIALS"]) != nil else {
      throw XCTSkip("Requires the authenticated ordinary password account from the live smoke test")
    }
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
    XCTAssertTrue(app.buttons["Создать объявление"].waitForExistence(timeout: 130))
    app.buttons["Профиль"].tap()
    let settings = app.buttons["Настройки"]
    reveal(app, settings)
    settings.tap()
    XCTAssertTrue(app.navigationBars["Настройки"].waitForExistence(timeout: 5))
    openPasswordDeletionConfirmation(app)
    app.navigationBars.buttons["Отмена"].tap()
    let logout = app.buttons["Выйти"]
    reveal(app, logout)
    logout.tap()
    XCTAssertTrue(app.buttons["Продолжить с почтой"].waitForExistence(timeout: 130))
    capture(app, "live-password-logged-out")
  }

  @MainActor private func openPasswordDeletionConfirmation(_ app: XCUIApplication) {
    let deletion = app.buttons["Удалить аккаунт"]
    reveal(app, deletion)
    Thread.sleep(forTimeInterval: 1)
    deletion.tap()
    let password = app.secureTextFields["deleteAccountPassword"]
    if !password.waitForExistence(timeout: 3), app.navigationBars["Настройки"].exists {
      deletion.tap()
    }
    XCTAssertTrue(password.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons.matching(identifier: "Удалить аккаунт")
      .matching(NSPredicate(format: "enabled == false")).firstMatch.exists)
    capture(app, "live-password-delete-confirmation")
  }

  @MainActor private func selectLatinKeyboard(_ app: XCUIApplication) {
    XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    let keyboard = app.keyboards.firstMatch
    for _ in 0..<4 {
      if keyboard.keys["q"].exists || keyboard.keys["Q"].exists { return }
      let next = app.buttons.matching(NSPredicate(format:
        "identifier == 'Next keyboard' OR label == 'Next keyboard' OR label == 'Следующая клавиатура'"
      )).firstMatch
      XCTAssertTrue(next.exists, "Keyboard language switch is available")
      next.tap()
    }
    XCTAssertTrue(keyboard.keys["q"].exists || keyboard.keys["Q"].exists, "Latin keyboard is active")
  }

  @MainActor private func dismissPasswordPrompt(_ app: XCUIApplication) {
    for container in [app, XCUIApplication(bundleIdentifier: "com.apple.springboard")] {
      let alert = container.alerts.firstMatch
      guard alert.exists else { continue }
      for title in ["Не сейчас", "Не сохранять", "Not Now"] {
        if alert.buttons[title].exists {
          alert.buttons[title].tap()
          return
        }
      }
    }
  }

  @MainActor private func reveal(_ app: XCUIApplication, _ element: XCUIElement) {
    for _ in 0..<8 {
      if element.exists && element.isHittable { return }
      app.swipeUp()
    }
  }
  @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @MainActor func testSecurePasswordInputPreservesLatinCharacters() throws {
    let app = XCUIApplication()
    app.launchArguments = ["-ui-testing-reset-session", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
    XCTAssertTrue(app.buttons["Продолжить с почтой"].waitForExistence(timeout: 15))
    app.buttons["Продолжить с почтой"].tap()
    let email = app.textFields["emailField"]
    email.tap()
    email.typeText("native-smoke@example.test")
    app.buttons["authMethodSwitch"].tap()
    let password = app.secureTextFields["passwordField"]
    XCTAssertTrue(password.waitForExistence(timeout: 5))
    password.tap()
    continueAfterFailure = false
    selectLatinKeyboard(app)
    for (index, character) in "abcDE123456_-AbCdEf123456789012345".enumerated() {
      password.typeText(String(character))
      Thread.sleep(forTimeInterval: 0.2)
      let value = (password.value as? String) ?? ""
      XCTAssertEqual(value.count, index + 1, "Input length after a single key")
    }
  }

  @MainActor func testPasswordModeUsesSecureFieldAndCanReturnToCode() throws {
    let app = XCUIApplication()
    #if targetEnvironment(simulator)
      app.launchArguments = ["-ui-testing-reset-session", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    #endif
    app.launch()
    guard app.buttons["Продолжить с почтой"].waitForExistence(timeout: 15) else {
      throw XCTSkip("Requires a signed-out simulator")
    }
    app.buttons["Продолжить с почтой"].tap()
    let email = app.textFields["emailField"]
    XCTAssertTrue(email.waitForExistence(timeout: 5))
    email.tap()
    email.typeText("native-smoke@example.test")
    app.buttons["authMethodSwitch"].tap()
    let password = app.secureTextFields["passwordField"]
    XCTAssertTrue(password.waitForExistence(timeout: 5))
    XCTAssertEqual(email.value as? String, "native-smoke@example.test")
    XCTAssertFalse(app.buttons["passwordSignInButton"].isEnabled)
    password.tap()
    password.typeText("not-submitted-password")
    XCTAssertTrue(app.buttons["passwordSignInButton"].isEnabled)
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "password-entry-no-request"
    screenshot.lifetime = .keepAlways
    add(screenshot)
    let method = app.buttons["authMethodSwitch"]
    if !method.isHittable { app.swipeUp() }
    method.tap()
    XCTAssertTrue(app.buttons["requestCodeButton"].waitForExistence(timeout: 5))
    XCTAssertFalse(password.exists)
    XCTAssertEqual(email.value as? String, "native-smoke@example.test")
  }

  @MainActor func testEmailEntryHasNativeKeyboardAndValidation() throws {
    let app = XCUIApplication()
    #if targetEnvironment(simulator)
      app.launchArguments = ["-ui-testing-reset-session", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    #endif
    app.launch()
    let continueButton = app.buttons["Продолжить с почтой"]
    guard continueButton.waitForExistence(timeout: 15) else {
      throw XCTSkip("Simulator already has an authenticated session")
    }
    continueButton.tap()
    let email = app.textFields["emailField"]
    XCTAssertTrue(email.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["requestCodeButton"].isEnabled)
    email.tap()
    email.typeText("native-smoke@example.test")
    XCTAssertTrue(app.buttons["requestCodeButton"].isEnabled)
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "email-entry-no-otp-request"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }
}
