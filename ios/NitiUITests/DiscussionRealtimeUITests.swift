import XCTest

extension LiveFlowTests {
  /// Dina watches the native UI; Serik changes the real API. No refresh gesture or polling of UI data.
  func testRealtimeCommentsReactionsAndFilteredFeed() async throws {
    let api = URL(string: ProcessInfo.processInfo.environment["NITI_TEST_API_URL"]
      ?? Bundle(for: LiveFlowTests.self).object(forInfoDictionaryKey: "NITI_TEST_API_URL") as? String
      ?? "http://127.0.0.1:8000")!
    guard ["127.0.0.1", "localhost"].contains(api.host ?? "") else {
      throw XCTSkip("This scenario writes only to the isolated local test API")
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
    let challenge = try await request("auth/email/request", method: "POST", body: ["email": "serik@example.com"])
    let code = try await codeFor("serik@example.com", after: requestedAt)
    let login = try await request("auth/email/verify", method: "POST", body: [
      "challenge_id": try XCTUnwrap(challenge["challenge_id"] as? String), "code": code])
    let token = try XCTUnwrap(login["access_token"] as? String)
    let account = try await request("me", token: token)
    let suffix = UUID().uuidString.prefix(6).lowercased()
    let caseID = "f34c1c95-c6df-5bbc-8fe2-e129599079fd"
    let app = try await signInSeededUser("dina@example.com")
    app.open(try XCTUnwrap(URL(string: "niti://case/\(caseID)")))
    let field = app.descendants(matching: .any).matching(identifier: "publicCommentField").firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 12))
    let incoming = "Уточнил место передачи футляра " + suffix
    _ = try await request("cases/\(caseID)/comments", token: token, method: "POST", body: ["body": incoming])
    XCTAssertTrue(app.staticTexts[incoming].firstMatch.waitForExistence(timeout: 5),
      "The open announcement must receive a new comment without refresh")

    let outgoing = "Спасибо за уточнение места " + suffix
    field.tap()
    field.typeText(outgoing)
    app.buttons["sendComment"].tap()
    XCTAssertTrue(app.staticTexts[outgoing].firstMatch.waitForExistence(timeout: 4),
      "A successful comment must appear immediately in the sending app")
    let comments = try await request("cases/\(caseID)/comments", token: token)
    let own = try XCTUnwrap((comments["items"] as? [[String: Any]])?.first { $0["body"] as? String == outgoing })
    let commentID = try XCTUnwrap(own["id"] as? String)
    _ = try await request("comments/\(commentID)/reaction", token: token, method: "PUT", body: ["reaction": "like"])
    let reacted = app.buttons.matching(NSPredicate(format: "identifier == %@ AND value == %@", "likeComment-" + commentID, "1")).firstMatch
    XCTAssertTrue(reacted.waitForExistence(timeout: 5), "Another participant's like must update the visible count")
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "live-discussion-two-participants"
    shot.lifetime = .keepAlways
    add(shot)
    app.buttons["Закрыть"].tap()
    app.tabBars.buttons["Лента"].tap()
    app.buttons["feedSearch"].tap()
    let search = app.textFields["feedSearchField"]
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.typeText(suffix + "\n")
    XCTAssertTrue(app.staticTexts["Объявления не найдены"].waitForExistence(timeout: 8))

    let listing = try await request("cases", token: token, method: "POST", body: [
      "category": "lost", "lost_kind": "item", "lost_direction": "lost",
      "city_id": try XCTUnwrap(account["city_id"] as? String),
      "district_id": try XCTUnwrap(account["district_id"] as? String),
      "place_label": "У библиотеки", "occurred_label": "Сегодня",
      "story": "Возле библиотеки потерялись ключи в синем чехле. Помогите найти их. " + suffix,
      "latitude": 43.25, "longitude": 76.92, "is_anonymous": false,
    ])
    XCTAssertEqual(listing["moderation_status"] as? String, "published")
    let listingID = try XCTUnwrap(listing["id"] as? String)
    XCTAssertTrue(app.buttons["listing-" + listingID].waitForExistence(timeout: 5),
      "A new matching post must enter the open filtered feed without refresh")
    XCTAssertTrue(app.buttons["Комментарии: 0"].exists)
    _ = try await request("cases/\(listingID)/comments", token: token, method: "POST", body: ["body": "Ключи пока ищем " + suffix])
    XCTAssertTrue(app.buttons["Комментарии: 1"].waitForExistence(timeout: 5),
      "Only the affected feed card must receive its new comment count")
    let feedShot = XCTAttachment(screenshot: app.screenshot())
    feedShot.name = "live-filtered-feed-new-post-and-count"
    feedShot.lifetime = .keepAlways
    add(feedShot)
  }
}
