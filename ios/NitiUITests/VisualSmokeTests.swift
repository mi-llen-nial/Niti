import UIKit
import XCTest

@MainActor final class VisualSmokeTests: XCTestCase {
  func testNotificationSettingsShowDeliveryOptions() throws {
    let app = try signedInApp()
    app.tabBars.buttons["Профиль"].tap()
    let settings = app.buttons["Настройки"]
    XCTAssertTrue(settings.waitForExistence(timeout: 8))
    let banner = XCUIApplication(bundleIdentifier: "com.apple.springboard")
      .descendants(matching: .any)["NotificationShortLookView"].firstMatch
    if banner.exists { XCTAssertTrue(banner.waitForNonExistence(timeout: 15)) }
    settings.tap()
    XCTAssertTrue(app.textFields["settingsUsername"].waitForExistence(timeout: 10))
    let link = app.buttons["Уведомления"]
    for _ in 0..<4 where !link.isHittable { app.swipeUp() }
    XCTAssertTrue(link.isHittable)
    link.tap()
    XCTAssertTrue(app.navigationBars["Уведомления"].waitForExistence(timeout: 8))
    for title in ["Пропажи рядом", "Комментарии и ответы", "Сообщения в чатах", "Новости Niti"] {
      let toggle = app.switches[title].firstMatch
      for _ in 0..<3 where !toggle.isHittable { app.swipeUp() }
      XCTAssertTrue(toggle.isHittable, title)
    }
  }

  func testInboxPagesKeepTheirFiltersInPlace() throws {
    let app = try signedInApp()
    verifyInboxPages(in: app)
  }

  func testExistingNotificationInteractiveBack() throws {
    continueAfterFailure = false
    let app = try signedInApp()
    try verifyNotificationSwipes(in: app)
  }

  func testExistingFeedPhotoReturnsToFeed() throws {
    let app = try signedInApp()
    let tile = app.buttons.matching(identifier: "Открыть фотографии, 1").firstMatch
    let feed = app.tabBars.buttons["Лента"]
    feed.tap()
    func visibleSinglePhoto() -> Bool {
      for _ in 0..<5 {
        if tile.exists && tile.isHittable { return true }
        app.swipeUp(velocity: .slow)
      }
      return tile.exists && tile.isHittable
    }
    var origin = feed
    if !visibleSinglePhoto() {
      origin = app.tabBars.buttons["Профиль"]
      origin.tap()
      guard visibleSinglePhoto() else { throw XCTSkip("В ленте и объявлениях профиля нет доступной фотографии") }
    }
    let y = tile.frame.midY
    tile.tap()
    XCTAssertTrue(app.navigationBars["1 из 1"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.images["casePhotoPixels"].firstMatch.waitForExistence(timeout: 12))
    capture(app, "existing-single-feed-photo")
    app.navigationBars.buttons["Закрыть"].tap()
    XCTAssertTrue(origin.waitForExistence(timeout: 5))
    XCTAssertTrue(origin.isSelected)
    XCTAssertTrue(tile.isHittable)
    XCTAssertEqual(tile.frame.midY, y, accuracy: 10)
  }

  func testExistingSessionScreens() async throws {
    let app = try signedInApp()
    capture(app, "visual-feed")
    app.buttons["feedSearch"].tap()
    XCTAssertTrue(app.textFields["feedSearchField"].waitForExistence(timeout: 5))
    app.buttons["feedSearch"].tap()
    XCTAssertFalse(app.textFields["feedSearchField"].exists)
    app.buttons["Рядом"].tap()
    XCTAssertTrue(app.buttons["Использовать мою геопозицию"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.navigationBars["Рядом"].exists)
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
    app.buttons["Входящие"].tap()
    XCTAssertTrue(app.buttons["Чаты"].waitForExistence(timeout: 10))
    capture(app, "visual-activity")
    app.buttons["Чаты"].tap()
    XCTAssertTrue(app.textFields["Поиск по чатам"].waitForExistence(timeout: 5))
    capture(app, "visual-chats")
    app.buttons["Уведомления"].tap()
    app.buttons["Профиль"].tap()
    XCTAssertTrue(app.buttons["Мои объявления"].waitForExistence(timeout: 10))
    capture(app, "visual-profile")
    app.buttons["Сохраненные"].tap()
    XCTAssertTrue(app.buttons["Сохраненные"].isSelected)
    app.buttons["Мои объявления"].tap()
    app.tabBars.buttons["Лента"].tap()
  }
  func testNativeTabsAndModalControls() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
    app.launch()
    guard app.buttons["Создать объявление"].waitForExistence(timeout: 20) else {
      throw XCTSkip("Requires an existing real local API session")
    }
    let tabs = app.tabBars.firstMatch
    XCTAssertTrue(tabs.waitForExistence(timeout: 5), "The navigation must use the native tab bar")
    let create = app.buttons["Создать объявление"]
    XCTAssertGreaterThan(create.frame.midX, tabs.buttons["Профиль"].frame.midX)
    for title in ["Лента", "Рядом", "Входящие", "Профиль"] {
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
      if title == "Лента" {
        capture(app, "native-composer")
        for type in ["meeting", "lost", "witnesses", "old_friends"] {
          XCTAssertTrue(app.buttons["composerCategory-\(type)"].isHittable)
        }
        let publish = app.buttons["publishCaseButton"]
        let bottomBefore = publish.frame.midY
        let story = app.descendants(matching: .any)["caseStoryField"].firstMatch
        story.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        capture(app, "native-composer-keyboard")
        XCTAssertEqual(publish.frame.midY, bottomBefore, accuracy: 2, "The publication action stays at the same screen coordinate")
        XCTAssertGreaterThan(publish.frame.midY, keyboard.frame.minY)
        XCTAssertFalse(publish.isHittable, "The system keyboard overlays the fixed publication action")
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: app.frame.width - 4, dy: story.frame.midY - app.frame.minY)).tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        XCTAssertEqual(publish.frame.midY, bottomBefore, accuracy: 2)
        app.buttons["composerPlaceDetails"].tap()
        XCTAssertTrue(app.buttons["placeSearch"].waitForExistence(timeout: 5))
        app.navigationBars["Место события"].buttons["Отмена"].tap()
        app.buttons["composerOptions"].tap()
        let optionsDone = app.buttons["composerOptionsDone"]
        XCTAssertTrue(optionsDone.waitForExistence(timeout: 5))
        optionsDone.tap()
      }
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
  func testDarkNearbyMapAndCollapsedDrawer() async throws {
    let app = try signedInApp(arguments: ["-theme", "dark", "-AppleInterfaceStyle", "Dark"])
    let tabs = app.tabBars.firstMatch
    tabs.buttons["Рядом"].tap()
    let drawer = app.buttons["nearbyDrawer"]
    let location = app.buttons["Использовать мою геопозицию"]
    XCTAssertTrue(drawer.waitForExistence(timeout: 8))
    XCTAssertTrue(location.isHittable)
    XCTAssertFalse(app.navigationBars["Рядом"].exists)
    let preview = drawer.frame
    // MapKit does not expose tile completion to XCUITest. Wait for rendered
    // cartography in the unobstructed portion of the screenshot before capturing.
    let sampledRegion = CGRect(x: app.frame.width * 0.12, y: location.frame.maxY + 10,
      width: app.frame.width * 0.76, height: preview.minY - location.frame.maxY - 24)
    let deadline = Date.now.addingTimeInterval(18)
    var rendered = false
    repeat {
      rendered = darkCartography(in: app.screenshot(), region: sampledRegion)
      if !rendered { try await Task.sleep(for: .milliseconds(500)) }
    } while !rendered && Date.now < deadline
    capture(app, "dark-nearby-map-preview")
    XCTAssertTrue(rendered, "Expected detailed dark map tiles above the drawer")
    let handle = drawer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    handle.press(forDuration: 0.1, thenDragTo: handle.withOffset(CGVector(dx: 0, dy: 135)))
    XCTAssertEqual(drawer.label, "Развернуть список")
    XCTAssertGreaterThan(drawer.frame.minY, preview.minY + 40)
    XCTAssertFalse(app.buttons["5 км"].isHittable)
    XCTAssertTrue(tabs.buttons["Рядом"].isHittable)
    capture(app, "dark-nearby-map-collapsed")
    drawer.tap()
    XCTAssertTrue(app.buttons["5 км"].waitForExistence(timeout: 5))
    XCTAssertEqual(drawer.frame.minY, preview.minY, accuracy: 2)
  }

  // A flat loading background is dark too. Count recurring colours so a single pin
  // on an empty map cannot satisfy the check.
  private func darkCartography(in screenshot: XCUIScreenshot, region: CGRect) -> Bool {
    let image = screenshot.image
    let scale = image.scale
    guard region.height > 20, let source = image.cgImage,
      let crop = source.cropping(to: region.applying(CGAffineTransform(scaleX: scale, y: scale)))
    else { return false }
    let size = 64
    var pixels = [UInt8](repeating: 0, count: size * size * 4)
    let drew = pixels.withUnsafeMutableBytes { bytes -> Bool in
      guard let context = CGContext(data: bytes.baseAddress, width: size, height: size,
        bitsPerComponent: 8, bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
      else { return false }
      context.interpolationQuality = .medium
      context.draw(crop, in: CGRect(x: 0, y: 0, width: size, height: size))
      return true
    }
    guard drew else { return false }
    var frequencies: [Int: Int] = [:]
    var dark = 0
    for index in stride(from: 0, to: pixels.count, by: 4) {
      let r = Int(pixels[index]), g = Int(pixels[index + 1]), b = Int(pixels[index + 2])
      if r + 2 * g + b < 4 * 128 { dark += 1 }
      let rgb = (r >> 3) << 10 | (g >> 3) << 5 | (b >> 3)
      frequencies[rgb, default: 0] += 1
    }
    return dark > size * size / 2 && frequencies.values.filter { $0 >= 14 }.count >= 6
  }

  func testCommentKeyboardCornersAndDismissal() throws {
    let app = try signedInApp(arguments: ["-theme", "dark"])
    let discussions = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Комментарии:"))
    guard discussions.firstMatch.waitForExistence(timeout: 8) else { throw XCTSkip("Нет доступных объявлений") }
    discussions.firstMatch.tap()
    let field = app.descendants(matching: .any)["publicCommentField"].firstMatch
    guard field.waitForExistence(timeout: 8) else { throw XCTSkip("Комментарии в данном объявлении закрыты") }
    field.tap()
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.waitForExistence(timeout: 7))
    XCTAssertLessThanOrEqual(field.frame.maxY, keyboard.frame.minY + 2)
    capture(app, "comment-keyboard")
    let blank = app.coordinate(withNormalizedOffset: .zero)
    blank.withOffset(CGVector(dx: 6, dy: field.frame.minY - 18)).tap()
    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
  }

  func testSettingsSaveAppearsAfterNicknameChanges() throws {
    let app = try signedInApp()
    app.tabBars.buttons["Профиль"].tap()
    app.buttons["Настройки"].tap()
    let field = app.textFields["settingsUsername"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    let save = app.navigationBars.buttons["Сохранить профиль"]
    XCTAssertFalse(save.exists)
    field.tap()
    field.typeText("x")
    XCTAssertTrue(save.waitForExistence(timeout: 5))
    XCTAssertTrue(save.isHittable)
    XCTAssertEqual(save.frame.width, save.frame.height, accuracy: 3)
    let blank = app.coordinate(withNormalizedOffset: .zero)
    blank.withOffset(CGVector(dx: 8, dy: app.buttons["editProfilePhoto"].frame.midY)).tap()
    capture(app, "account-settings-save")
    app.terminate()
  }

  func testAccountSettingsPhotoAndNickname() throws {
    let app = try signedInApp()
    app.tabBars.buttons["Профиль"].tap()
    app.buttons["Настройки"].tap()
    let photo = app.buttons["editProfilePhoto"]
    XCTAssertTrue(photo.waitForExistence(timeout: 6))
    let nickname = app.textFields["settingsUsername"]
    XCTAssertTrue(nickname.isHittable)
    capture(app, "account-settings")
    nickname.tap()
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
    let background = app.coordinate(withNormalizedOffset: .zero)
    background.withOffset(CGVector(dx: 8, dy: photo.frame.midY - app.frame.minY)).tap()
    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
    app.buttons["Уведомления"].tap()
    XCTAssertTrue(app.navigationBars["Уведомления"].waitForExistence(timeout: 6))
    let preference = app.switches.matching(identifier: "notificationPreference.comments").firstMatch
    XCTAssertTrue(preference.waitForExistence(timeout: 6))
  }

  func testExistingReadChatKeyboardDismissesOnBlankTap() throws {
    let app = try signedInApp()
    app.tabBars.buttons["Входящие"].tap()
    app.buttons["Чаты"].tap()
    let readChat = app.buttons.matching(NSPredicate(format:
      "identifier == %@ AND value == %@", "inboxChatRow", "Нет непрочитанных входящих")).firstMatch
    guard readChat.waitForExistence(timeout: 6), readChat.isHittable else {
      throw XCTSkip("На устройстве нет доступного открытого чата без непрочитанных входящих")
    }
    readChat.tap()
    verifyChatKeyboardDismissal(in: app)
  }

  func testSwipeToReplyToAnExistingComment() throws {
    let app = try signedInApp()
    let withComments = app.buttons.matching(NSPredicate(format: "label MATCHES %@", "Комментарии: [1-9][0-9]*"))
    guard withComments.firstMatch.waitForExistence(timeout: 7) else {
      throw XCTSkip("В ленте нет доступного объявления с комментариями")
    }
    let candidates = Array(withComments.allElementsBoundByIndex.filter(\.isHittable).prefix(3))
    for listing in candidates {
      listing.tap()
      XCTAssertTrue(app.navigationBars["Объявление"].waitForExistence(timeout: 8))
      let replyable = app.descendants(matching: .any)
        .matching(NSPredicate(format: "identifier BEGINSWITH %@", "replyableCommentRow-")).firstMatch
      if replyable.waitForExistence(timeout: 4), replyable.isHittable {
        let start = replyable.coordinate(withNormalizedOffset: CGVector(dx: 0.26, dy: 0.5))
        let end = replyable.coordinate(withNormalizedOffset: CGVector(dx: 0.77, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        let cancel = app.buttons["Отменить ответ"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 4))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Отправить комментарий"].isEnabled)
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 3))
        return
      }
      app.navigationBars.buttons.firstMatch.tap()
      XCTAssertTrue(app.tabBars.buttons["Лента"].waitForExistence(timeout: 5))
    }
    throw XCTSkip("В видимых объявлениях нет чужого комментария, на который можно ответить")
  }

  private func signedInApp(arguments: [String] = []) throws -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"] + arguments
    app.launch()
    let inbox = app.tabBars.buttons["Входящие"]
    if !inbox.waitForExistence(timeout: 8) {
      if app.buttons["Продолжить с почтой"].exists {
        throw XCTSkip("На выбранном устройстве открыт экран входа")
      }
      let retry = app.buttons["Повторить"].firstMatch
      if retry.isHittable { retry.tap() }
      XCTAssertTrue(inbox.waitForExistence(timeout: 120),
                    "Существующая сессия не открыла вкладки за таймаут сетевого запроса")
    }
    return app
  }

  private func capture(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}

extension XCTestCase {
  @MainActor func verifyChatKeyboardDismissal(in app: XCUIApplication) {
    let field = app.textFields["Сообщение"]
    XCTAssertTrue(field.waitForExistence(timeout: 8))
    field.tap()
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
    XCTAssertLessThanOrEqual(field.frame.maxY, keyboard.frame.minY + 2)
    let blank = app.coordinate(withNormalizedOffset: .zero)
    blank.withOffset(CGVector(dx: 8, dy: field.frame.minY - 14)).tap()
    XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Отправить сообщение"].isEnabled)
  }

  @MainActor func verifyInboxPages(in app: XCUIApplication) {
    app.tabBars.buttons["Входящие"].tap()
    let notices = app.buttons["Уведомления"]
    let chats = app.buttons["Чаты"]
    let search = app.textFields["Поиск по чатам"]
    XCTAssertTrue(notices.waitForExistence(timeout: 10))
    let noticesY = notices.frame.midY
    let chatsY = chats.frame.midY
    func expectPage(chatsSelected: Bool) {
      let chip = chatsSelected ? chats : notices
      let selected = NSPredicate(format: "selected == true")
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: selected, object: chip)], timeout: 5), .completed)
      XCTAssertEqual(notices.frame.midY, noticesY, accuracy: 1)
      XCTAssertEqual(chats.frame.midY, chatsY, accuracy: 1)
      XCTAssertEqual(notices.frame.midY, chats.frame.midY, accuracy: 1)
      XCTAssertEqual(search.isHittable, chatsSelected)
    }
    chats.tap()
    expectPage(chatsSelected: true)
    notices.tap()
    expectPage(chatsSelected: false)
    let left = app.coordinate(withNormalizedOffset: .init(dx: 0.22, dy: 0.56))
    let right = app.coordinate(withNormalizedOffset: .init(dx: 0.78, dy: 0.56))
    right.press(forDuration: 0.05, thenDragTo: left)
    expectPage(chatsSelected: true)
    left.press(forDuration: 0.05, thenDragTo: right)
    expectPage(chatsSelected: false)
  }

  @MainActor func verifyNotificationSwipes(in app: XCUIApplication, requireFixture: Bool = false) throws {
    let tabs = app.tabBars.firstMatch
    tabs.buttons["Входящие"].tap()
    let filters = app.buttons["Уведомления"]
    XCTAssertTrue(filters.waitForExistence(timeout: 8))
    filters.tap()
    let eventTitle = "Проверка уведомлений"
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", eventTitle)).firstMatch
    guard row.waitForExistence(timeout: 20) else {
      if requireFixture { return XCTFail("В локальных фикстурах отсутствует общее уведомление") }
      throw XCTSkip("Для этого сценария в учетной записи нужно общее уведомление «Проверка уведомлений»")
    }
    let listTitle = app.navigationBars["Входящие"]
    let detailTitle = app.navigationBars["Уведомление"]
    let detailBody = app.staticTexts[eventTitle]
    let originalY = row.frame.midY
    func captureState(_ name: String) {
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func dragBack(to fraction: CGFloat) {
      let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0.002, dy: 0.5))
      let end = app.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5))
      edge.press(forDuration: 0.10, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.35)
    }

    row.tap()
    XCTAssertTrue(detailTitle.waitForExistence(timeout: 8))
    XCTAssertTrue(detailBody.isHittable)
    dragBack(to: 0.16)
    XCTAssertTrue(detailTitle.waitForExistence(timeout: 5))
    XCTAssertTrue(detailBody.isHittable)
    let title = detailTitle.staticTexts["Уведомление"]
    let compactTitle = title.exists && abs(title.frame.midX - app.frame.midX) < 20
    captureState("notification-after-cancelled-back")
    dragBack(to: 0.83)
    XCTAssertTrue(listTitle.waitForExistence(timeout: 6))
    XCTAssertTrue(detailTitle.waitForNonExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["Уведомление"].exists)
    XCTAssertTrue(row.isHittable)
    XCTAssertEqual(row.frame.midY, originalY, accuracy: 8)
    captureState("inbox-after-completed-back")
    row.tap()
    XCTAssertTrue(detailBody.waitForExistence(timeout: 5))
    app.navigationBars.buttons.firstMatch.tap()
    XCTAssertTrue(listTitle.waitForExistence(timeout: 5))
    tabs.buttons["Лента"].tap()
    XCTAssertTrue(tabs.buttons["Лента"].isSelected)
    XCTAssertTrue(compactTitle, "После отмены свайпа заголовок должен вернуться в центр панели уведомления")
  }
}
