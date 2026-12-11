import XCTest

extension LiveFlowTests {
  /// Anna uses the actual app while Alina sends/reads through the same authenticated API.
  /// No refresh gesture or navigation is used to expose a change in the open conversation.
  func testRealtimeConversationWithTwoParticipants() async throws {
    let api = URL(string: ProcessInfo.processInfo.environment["NITI_TEST_API_URL"]
      ?? Bundle(for: LiveFlowTests.self).object(forInfoDictionaryKey: "NITI_TEST_API_URL") as? String
      ?? "http://127.0.0.1:8000")!
    guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else {
      throw XCTSkip("This scenario only creates local fixture messages")
    }
    continueAfterFailure = false
    func request(_ path: String, token: String? = nil, method: String = "GET",
                 body: [String: Any]? = nil) async throws -> [String: Any] {
      var request = URLRequest(url: api.appendingPathComponent("v1/" + path))
      request.httpMethod = method
      if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
      if let body {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(UUID().uuidString, forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
      }
      let (data, response) = try await URLSession.shared.data(for: request)
      let status = try XCTUnwrap((response as? HTTPURLResponse)?.statusCode)
      XCTAssertTrue((200..<300).contains(status), "\(path): HTTP \(status)")
      if data.isEmpty { return [:] }
      return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    let requestedAt = Date()
    let challenge = try await request("auth/email/request", method: "POST", body: ["email": "alina@example.com"])
    let code = try await codeFor("alina@example.com", after: requestedAt)
    let login = try await request("auth/email/verify", method: "POST", body: [
      "challenge_id": try XCTUnwrap(challenge["challenge_id"] as? String), "code": code])
    let token = try XCTUnwrap(login["access_token"] as? String)
    let list = try await request("conversations", token: token)
    let conversations = try XCTUnwrap(list["items"] as? [[String: Any]])
    let conversation = try XCTUnwrap(conversations.first {
      ($0["counterparty"] as? [String: Any])?["username"] as? String == "anna_demo"
    })
    let conversationID = try XCTUnwrap(conversation["id"] as? String)
    let detail = try await request("conversations/" + conversationID, token: token)
    let contextID = try XCTUnwrap(detail["compose_chat_id"] as? String)
    let suffix = UUID().uuidString.prefix(6).lowercased()
    func send(_ body: String) async throws -> [String: Any] {
      try await request("chats/\(contextID)/messages", token: token, method: "POST", body: [
        "body": body, "client_message_id": UUID().uuidString, "own_contact_confirmed": false])
    }
    func peerRead() async throws -> Int {
      let value = try await request("conversations/" + conversationID, token: token)
      let contexts = try XCTUnwrap(value["contexts"] as? [[String: Any]])
      return try XCTUnwrap(contexts.first { $0["id"] as? String == contextID }?["counterparty_read_seq"] as? Int)
    }
    var observedApp: XCUIApplication?
    func waitForRead(_ sequence: Int) async throws {
      for _ in 0..<30 {
        if try await peerRead() >= sequence { return }
        try await Task.sleep(for: .milliseconds(100))
      }
      if let app = observedApp {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "unacknowledged-chat-message"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "unacknowledged-chat-tree"
        tree.lifetime = .keepAlways
        add(tree)
      }
      XCTFail("The sender did not receive the visible read boundary")
    }

    let app = try await signInSeededUser("anna@example.com")
    observedApp = app
    app.tabBars.buttons["Входящие"].tap()
    app.buttons["Чаты"].tap()
    let row = app.buttons.matching(identifier: "inboxChatRow")
      .matching(NSPredicate(format: "label CONTAINS %@", "alina")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    row.tap()
    let composer = app.textFields["Сообщение"]
    XCTAssertTrue(composer.waitForExistence(timeout: 10))
    let outgoing = "Ответ в реальном времени " + suffix
    composer.tap()
    composer.typeText(outgoing)
    app.buttons["Отправить сообщение"].tap()
    let bubble = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier BEGINSWITH %@", "editableChatMessage-"))
      .containing(.staticText, identifier: outgoing).firstMatch
    XCTAssertTrue(bubble.waitForExistence(timeout: 5))
    XCTAssertTrue(bubble.descendants(matching: .any).matching(identifier: "chatReceiptSent").firstMatch
      .waitForExistence(timeout: 4))
    let history = try await request("conversations/\(conversationID)/messages", token: token)
    let messages = try XCTUnwrap(history["items"] as? [[String: Any]])
    let sent = try XCTUnwrap(messages.first { $0["body"] as? String == outgoing })
    _ = try await request("chats/\(contextID)/read", token: token, method: "PUT",
      body: ["last_read_seq": try XCTUnwrap(sent["seq"] as? Int)])
    XCTAssertTrue(bubble.descendants(matching: .any).matching(identifier: "chatReceiptRead").firstMatch
      .waitForExistence(timeout: 4), "Read receipt must arrive without a refresh")

    let incomingText = "Входящее сообщение " + suffix
    let incoming = try await send(incomingText)
    XCTAssertTrue(app.staticTexts[incomingText].firstMatch.waitForExistence(timeout: 4),
      "The open chat must show the peer's message without polling")
    let incomingRow = app.staticTexts[incomingText].firstMatch
    let aboveKeyboard = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      incomingRow.isHittable && incomingRow.frame.maxY < composer.frame.minY
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [aboveKeyboard], timeout: 3), .completed,
      "Following the conversation must bring new content above the input field")
    try await waitForRead(try XCTUnwrap(incoming["seq"] as? Int))

    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
    let inactive = try await send("Сообщение в фоне " + suffix)
    let inactiveSeq = try XCTUnwrap(inactive["seq"] as? Int)
    try await Task.sleep(for: .milliseconds(500))
    let inactiveRead = try await peerRead()
    XCTAssertLessThan(inactiveRead, inactiveSeq, "A background chat must not mark new messages seen")
    app.activate()
    XCTAssertTrue(app.staticTexts["Сообщение в фоне " + suffix].firstMatch.waitForExistence(timeout: 5))
    try await waitForRead(inactiveSeq)

    // Reconnect with a scrollable history, then read older messages while a new one arrives.
    XCUIDevice.shared.press(.home)
    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
    var historyBodies: [String] = []
    for index in 0..<14 {
      let body = "История \(index) \(suffix). Обсуждаем место встречи и уточняем время передачи найденной вещи."
      historyBodies.append(body)
      _ = try await send(body)
    }
    app.activate()
    XCTAssertTrue(app.staticTexts[try XCTUnwrap(historyBodies.last)].firstMatch.waitForExistence(timeout: 6))
    let timeline = app.scrollViews.firstMatch
    timeline.swipeDown()
    timeline.swipeDown()
    let anchor = try XCTUnwrap(historyBodies.map { app.staticTexts[$0].firstMatch }.first { $0.isHittable })
    let anchorY = anchor.frame.minY
    let unseen = try await send("Пока вы читаете историю " + suffix)
    let unseenSeq = try XCTUnwrap(unseen["seq"] as? Int)
    try await Task.sleep(for: .milliseconds(700))
    XCTAssertTrue(anchor.isHittable, "Incoming content must not jump away from the message being read")
    XCTAssertEqual(anchor.frame.minY, anchorY, accuracy: 5)
    let historyRead = try await peerRead()
    XCTAssertLessThan(historyRead, unseenSeq, "An offscreen incoming message is not read")
    let newest = app.staticTexts["Пока вы читаете историю " + suffix].firstMatch
    for _ in 0..<6 {
      if newest.isHittable && newest.frame.maxY + 16 < composer.frame.minY { break }
      timeline.swipeUp()
    }
    XCTAssertTrue(newest.isHittable)
    XCTAssertLessThan(newest.frame.maxY, composer.frame.minY)
    let visible = XCTAttachment(screenshot: app.screenshot())
    visible.name = "chat-realtime-visible-incoming"
    visible.lifetime = .keepAlways
    add(visible)
    try await waitForRead(unseenSeq)

    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "chat-realtime-two-participants"
    shot.lifetime = .keepAlways
    add(shot)
  }
}
