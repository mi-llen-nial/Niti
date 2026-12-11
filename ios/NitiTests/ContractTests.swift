import CoreLocation
import Security
import SwiftUI
import XCTest

@testable import Niti

final class ContractTests: XCTestCase {
  func testDistrictSelectionPreservesLegacyIDsWithoutGuessingAnAdministrativeDistrict() {
    let north = CatalogItem(id: "north", name: "Северный", cityId: "city")
    let south = CatalogItem(id: "south", name: "Южный", cityId: "city")
    let whole = CatalogItem(id: "city", name: "Весь город", cityId: "city")
    XCTAssertEqual([north, south].districtID(in: "city", keeping: "south"), "south")
    XCTAssertEqual([north, south].districtID(in: "city", keeping: nil), "")
    XCTAssertEqual([north].districtID(in: "city", keeping: nil), "north")
    XCTAssertEqual([north, whole].districtID(in: "city", keeping: "old-id"), "city")
    XCTAssertEqual([whole].districtID(in: "other", keeping: "city"), "")
  }

  func testCommentBodyMatchesServerWhitespaceAndUnicodeLength() {
    XCTAssertNil(CommentBody("  \n"))
    XCTAssertEqual(CommentBody("  ответ \n")?.value, "ответ")
    let exactLimit = String(repeating: "🇰🇿", count: 500)
    XCTAssertEqual(CommentBody(" " + exactLimit + " ")?.value, exactLimit)
    XCTAssertNil(CommentBody(exactLimit + "я"))
  }

  func testPhotoOnlyCommentAndSharedLinkTarget() throws {
    XCTAssertEqual(CommentBody("  ", photoCount: 5)?.value, "")
    XCTAssertNil(CommentBody("", photoCount: 6))
    let id = UUID().uuidString.lowercased()
    XCTAssertEqual(ProductLink(ProductLink.commentURL(number: 72, id: id)), .publicComment("72", id))
    XCTAssertEqual(ProductLink(try XCTUnwrap(URL(string: "findudu://case/abc?comment=\(id)"))), .listingComment("abc", id))
  }

  func testCommentTreeKeepsParentsAndRegroupsAfterPagination() {
    func comment(_ id: String, _ parent: String? = nil) -> CommentItem {
      CommentItem(replyTo: parent.map { CommentQuote(id: $0, authorDisplayName: $0, body: $0) },
                  isReply: parent != nil, id: id, body: id, createdAt: "")
    }
    let first = [comment("new", "root"), comment("deep", "older"), comment("separate"), comment("older", "root")]
    let partial = CommentThreadRow.ordered(first)
    XCTAssertEqual(partial.map(\.id), ["older", "deep", "new", "separate"])
    XCTAssertEqual(partial.map(\.depth), [1, 2, 1, 0])
    XCTAssertFalse(partial[0].hasVisibleParent)
    let complete = CommentThreadRow.ordered(first + [comment("root")])
    XCTAssertEqual(complete.map(\.id), ["separate", "root", "older", "deep", "new"])
    XCTAssertEqual(complete.map(\.depth), [0, 0, 1, 2, 1])
    XCTAssertTrue(complete[2].hasVisibleParent)
    var unavailable = comment("orphan")
    unavailable.isReply = true
    XCTAssertEqual(CommentThreadRow.ordered([unavailable]).first?.depth, 1)
  }

  func testIncomingLinksAcceptBothSchemesAndRejectIncompletePaths() throws {
    for scheme in ["findudu", "niti"] {
      XCTAssertEqual(ProductLink(try XCTUnwrap(URL(string: "\(scheme)://case/case-id"))), .listing("case-id"))
      XCTAssertEqual(ProductLink(try XCTUnwrap(URL(string: "\(scheme)://invite/token"))), .invitation("token"))
    }
    XCTAssertEqual(ProductLink(try XCTUnwrap(URL(string: "https://example.test/c/42?share=1"))), .publicNumber("42"))
    XCTAssertEqual(ProductLink(try XCTUnwrap(URL(string: "https://example.test/i/token"))), .invitation("token"))
    for invalid in ["niti://case/", "findudu://case/id/extra", "https://example.test/i/", "file:///c/42"] {
      XCTAssertNil(ProductLink(try XCTUnwrap(URL(string: invalid))))
    }
  }

  func testPushAndInboxDestinationsPreserveEventSemantics() {
    func target(_ type: String, listing: String? = "listing", entity: String? = nil) -> NotificationTarget {
      NotificationTarget(NotificationItem(id: "notice", type: type, caseId: listing, entityId: entity, createdAt: ""))
    }
    XCTAssertEqual(target("chat_message", entity: "chat"), .chat("chat"))
    XCTAssertEqual(target("chat_opened"), .listing("listing"))
    XCTAssertEqual(target("new_claim"), .claims("listing"))
    XCTAssertEqual(target("claim_accepted"), .claims(nil))
    XCTAssertEqual(target("new_hint"), .hints("listing"))
    XCTAssertEqual(target("hint_reviewed"), .hints(nil))
    XCTAssertEqual(target("thanks_requested"), .thanks)
    XCTAssertEqual(target("moderation_action"), .moderation)
    XCTAssertEqual(target("points_awarded"), .ledger)
    XCTAssertEqual(target("announcement", listing: nil), .announcement)
    let oldEvent = NotificationItem(id: "legacy", type: "new_hint", payload: ["case_id": .string("legacy-id")], createdAt: "")
    XCTAssertEqual(NotificationTarget(oldEvent), .hints("legacy-id"))
  }

  @MainActor func testMapCentersOnlyOnValidRecentLocationFixes() throws {
    let now = Date.now
    let origin = CLLocationCoordinate2D(latitude: 43.2589, longitude: 76.9497)
    func fix(_ secondsAgo: Double, accuracy: Double, coordinate: CLLocationCoordinate2D = origin) -> CLLocation {
      CLLocation(coordinate: coordinate, altitude: 0, horizontalAccuracy: accuracy,
        verticalAccuracy: -1, timestamp: now.addingTimeInterval(-secondsAgo))
    }
    let fresh = fix(1, accuracy: 800) // approximate permission is valid
    XCTAssertEqual(LocationStore.recentFix(in: [fix(140, accuracy: 1), fresh], now: now), fresh)
    XCTAssertEqual(LocationStore.recentFix(in: [fresh, fix(0, accuracy: -1)], now: now), fresh)
    XCTAssertNil(LocationStore.recentFix(in: [fix(140, accuracy: 1), fix(-600, accuracy: 1),
      fix(0, accuracy: -1), fix(0, accuracy: 1, coordinate: .init(latitude: 93, longitude: 0))], now: now))
    XCTAssertNil(LocationStore.recentFix(in: [], now: now))
  }

  func testServerTimestampSupportsUTCOffsetsAndFractionalSeconds() throws {
    let base = try XCTUnwrap(DateText.date("2026-11-20T11:10:00Z"))
    XCTAssertEqual(DateText.date("2026-11-20T16:10:00+0500"), base)
    let fractional = try XCTUnwrap(DateText.date("2026-11-20T16:10:00.123456+05:00"))
    XCTAssertEqual(fractional.timeIntervalSince(base), 0.123456, accuracy: 0.001)
    XCTAssertNil(DateText.date("invalid"))
  }

  func testPageCollectionPreservesFirstSeenOrderAndRejectsRepeatingCursors() async throws {
    let first = CatalogItem(id: "1", name: "first")
    let next = CatalogItem(id: "2", name: "second")
    var cursors: [String?] = []
    let result = try await Page<CatalogItem>.collect { cursor in
      cursors.append(cursor)
      return cursor == nil
        ? Page(items: [first, first], nextCursor: "second-page", hasMore: true)
        : Page(items: [first, next], nextCursor: nil, hasMore: false)
    }
    XCTAssertEqual(result.items.map(\.id), ["1", "2"])
    XCTAssertFalse(result.hasMore)
    XCTAssertNil(result.nextCursor)
    XCTAssertEqual(cursors, [nil, "second-page"])

    var fetched = 0
    let prefix = try await Page<CatalogItem>.collect(while: { count, _ in count < 1 }) { _ in
      fetched += 1
      return Page(items: [first], nextCursor: "resume", hasMore: true)
    }
    XCTAssertEqual(fetched, 1)
    XCTAssertEqual(prefix.nextCursor, "resume")
    XCTAssertTrue(prefix.hasMore)

    var count = 0
    do {
      _ = try await Page<CatalogItem>.collect { _ in
        count += 1
        guard count <= 2 else { throw CancellationError() }
        return Page(items: [first], nextCursor: "stuck", hasMore: true)
      }
      XCTFail("An incomplete collection must not be returned as complete")
    } catch let error as APIError {
      XCTAssertEqual(error.code, "invalid_response")
    }
    XCTAssertEqual(count, 2)
  }

  func testAvatarFramingUsesTheSameCropForPreviewAndUpload() {
    for size in [CGSize(width: 1200, height: 800), CGSize(width: 600, height: 1600)] {
      var framing = PortraitFraming()
      framing.zoom = 2
      let diameter: CGFloat = 250
      let drag = CGSize(width: 93, height: -141)
      let preview = framing.crop(in: size, drag: drag, diameter: diameter)
      framing.finishDrag(drag, in: size, diameter: diameter)
      let saved = framing.crop(in: size, diameter: 1)
      XCTAssertEqual(preview.minX, saved.minX, accuracy: 0.0001)
      XCTAssertEqual(preview.minY, saved.minY, accuracy: 0.0001)
      XCTAssertEqual(preview.size, saved.size)
      XCTAssertEqual(saved.width, min(size.width, size.height) / 2)
      XCTAssertTrue(CGRect(origin: .zero, size: size).contains(saved))
    }
  }

  func testAvatarVersionsInOldAndCurrentProfilePayloads() throws {
    let decoder = APIClient.decoder()
    let oldUser = Data(#"{"id":"user","onboarding_completed":true,"role":"user","status":"active"}"#.utf8)
    XCTAssertNil(try decoder.decode(User.self, from: oldUser).avatarVersion)
    let newUser = Data(#"{"id":"user","onboarding_completed":true,"role":"user","status":"active","avatar_version":"rev2"}"#.utf8)
    XCTAssertEqual(try decoder.decode(User.self, from: newUser).avatarVersion, "rev2")
    let publicProfile = try decoder.decode(Record.self, from: newUser)
    XCTAssertEqual(publicProfile.values["avatar_version"]?.string, "rev2")
    let oldAuthor = Data(#"{"id":"user","username":"nika"}"#.utf8)
    XCTAssertNil(try decoder.decode(Author.self, from: oldAuthor).avatarVersion)
    let author = Data(#"{"id":"user","username":"nika","avatar_version":"rev1"}"#.utf8)
    XCTAssertEqual(try decoder.decode(Author.self, from: author).avatarVersion, "rev1")
  }

  func testForegroundNotificationsIgnoreRepeatedAndOlderEvents() throws {
    func event(_ id: String, _ time: String) -> NotificationItem {
      NotificationItem(id: id, type: "chat_message", createdAt: time)
    }
    var cursor = ForegroundNoticeCursor()
    let first = event("1", "2026-11-20T09:15:03.250Z")
    XCTAssertTrue(cursor.advance(to: first))
    XCTAssertFalse(cursor.advance(to: first))
    XCTAssertFalse(cursor.advance(to: event("2", "2026-11-20T09:15:02Z")))
    XCTAssertTrue(cursor.advance(to: event("3", "2026-11-20T09:15:03.250Z")))
    XCTAssertFalse(cursor.advance(to: first))
  }

  /// Opt-in network smoke: build with the public preview URL, never sends an OTP.
  @MainActor func testConfiguredPreviewCatalog() async throws {
    let base = AppConfiguration.apiURL
    guard base.host == "findudu-preview.onrender.com" else {
      throw XCTSkip("Requires the public preview build configuration")
    }
    XCTAssertEqual(base.scheme, "https")
    XCTAssertEqual(AppConfiguration.webURL, base)
    XCTAssertGreaterThanOrEqual(AppConfiguration.requestTimeout, 90)
    var healthRequest = URLRequest(url: base.appendingPathComponent("health/ready"))
    healthRequest.timeoutInterval = AppConfiguration.requestTimeout
    let (data, response) = try await URLSession.shared.data(for: healthRequest)
    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    XCTAssertEqual(try APIClient.decoder().decode(Record.self, from: data).text("status"), "ready")

    let client = APIClient()
    let cities: Page<CatalogItem> = try await client.request("/cities", authenticated: false)
    let city = try XCTUnwrap(cities.items.first)
    XCTAssertFalse(city.id.isEmpty)
    XCTAssertFalse(city.name.isEmpty)
    let districts: Page<CatalogItem> = try await client.request(
      "/cities/\(city.id)/districts", authenticated: false)
    XCTAssertFalse(districts.items.isEmpty)
    XCTAssertTrue(districts.items.allSatisfy { !$0.id.isEmpty && !$0.name.isEmpty })

    if ProcessInfo.processInfo.environment["NITI_TEST_DUAL_APNS"] == "1" {
      let client = APIClient.shared
      let signedIn = try await client.prepareRestore()
      XCTAssertTrue(signedIn, "Use an already signed-in test device")
      for environment in ["sandbox", "production"] {
        let result: Record = try await client.request("/me/devices/status", query: ["environment": environment])
        XCTAssertTrue(result.values.bool("available"), environment)
        XCTContext.runActivity(named: "Preview APNs availability — " + environment) { _ in }
      }
    }
  }

  func testNetworkMessagesDistinguishTimeoutOfflineAndTLS() {
    XCTAssertEqual(userMessage(URLError(.timedOut)), "Сервер не ответил. Попробуйте еще раз")
    XCTAssertEqual(userMessage(URLError(.notConnectedToInternet)), "Нет соединения с интернетом")
    XCTAssertEqual(
      userMessage(URLError(.networkConnectionLost)), "Соединение прервалось. Попробуйте еще раз")
    XCTAssertEqual(
      userMessage(URLError(.secureConnectionFailed)), "Не удалось установить защищенное соединение")
    XCTAssertEqual(userMessage(URLError(.cancelled)), "")
    XCTAssertNotEqual(
      userMessage(URLError(.cannotConnectToHost)), userMessage(URLError(.notConnectedToInternet)))
  }
  func testGatewayHTMLIsReportedAsServerFailureWithRequestID() async throws {
    do {
      let _: Record = try await networkClient().request("/test-gateway", authenticated: false)
      XCTFail("Expected the gateway failure")
    } catch let error as APIError {
      XCTAssertEqual(error.status, 503)
      XCTAssertEqual(error.requestID, "server-request-1")
      XCTAssertEqual(userMessage(error), "Сервер временно недоступен. Попробуйте еще раз")
    }
  }
  func testTransportTimeoutRetainsClientRequestID() async throws {
    do {
      let _: Record = try await networkClient().request("/test-timeout", authenticated: false)
      XCTFail("Expected timeout")
    } catch let error as APIError {
      XCTAssertNotNil(UUID(uuidString: try XCTUnwrap(error.requestID)))
      XCTAssertEqual(error.requestID, error.requestID?.lowercased())
      XCTAssertEqual(userMessage(error), "Сервер не ответил. Попробуйте еще раз")
    }
  }
  func testPasswordLoginPreservesExactPasswordAndUsesNormalError() async throws {
    do {
      _ = try await AuthRepository(api: networkClient()).passwordLogin(
        email: "network@example.test", password: "  test-password-15  ", key: "password-test-key")
      XCTFail("Expected invalid credentials")
    } catch let error as APIError {
      XCTAssertEqual(error.status, 401)
      XCTAssertEqual(error.code, "invalid_credentials")
      XCTAssertEqual(userMessage(error), "Неверная почта или пароль")
    }
  }
  func testPasswordReauthKeepsOperationAndProofContract() async throws {
    let result = try await AuthRepository(api: networkClient()).reauthPassword(
      "  test-password-15  ", operation: "change_password", key: "password-test-key")
    XCTAssertEqual(result.text("reauth_proof"), "test-proof")
    XCTAssertEqual(result.text("operation"), "change_password")
  }
  private func networkClient() -> APIClient {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [NetworkContractProtocol.self]
    return APIClient(
      baseURL: URL(string: "https://network.example.test")!,
      session: URLSession(configuration: config))
  }

  @MainActor func testResponseRefreshSupersedesPaginationAndKeepsVisibleRows() async {
    let model = ResponseListModel<CatalogItem>()
    func page(_ names: [String], next: String? = nil) -> Page<CatalogItem> {
      Page(items: names.map { CatalogItem(id: $0, name: $0) }, nextCursor: next, hasMore: next != nil)
    }
    await model.load(more: false) { _ in page(["one"], next: "old") }
    let started = AsyncStream<Void>.makeStream()
    let resume = AsyncStream<Void>.makeStream()
    let older = Task {
      await model.load(more: true) { cursor in
        XCTAssertEqual(cursor, "old")
        started.continuation.finish()
        for await _ in resume.stream {}
        return page(["stale"])
      }
    }
    for await _ in started.stream {}
    await model.load(more: true) { _ in XCTFail("Duplicate next-page request"); return page([]) }
    await model.load(more: false) { _ in page(["new"], next: "current") }
    resume.continuation.finish()
    await older.value
    XCTAssertEqual(model.items.map(\.id), ["new"])
    XCTAssertEqual(model.cursor, "current")

    await model.load(more: true) { cursor in
      XCTAssertEqual(cursor, "current")
      return page(["new", "two"])
    }
    XCTAssertEqual(model.items.map(\.id), ["new", "two"])
    await model.load(more: false) { cursor in
      cursor == nil ? page(["three"], next: "next") : page(["two"])
    }
    XCTAssertEqual(model.items.map(\.id), ["three", "two"])
    XCTAssertFalse(model.loading)
    XCTAssertNil(model.cursor)
  }

  @MainActor func testResponseListClearsPrivateContentAfterRevocation() async {
    let model = ResponseListModel<CatalogItem>()
    await model.load(more: false) { _ in
      Page(items: [CatalogItem(id: "private", name: "Private")], nextCursor: "next", hasMore: true)
    }
    await model.load(more: true) { _ in
      throw APIError(code: "forbidden", message: "Access revoked", status: 403)
    }
    XCTAssertTrue(model.items.isEmpty)
    XCTAssertNil(model.cursor)
    XCTAssertNotNil(model.error)
  }

  func testFlexibleRecordPreservesContractKeys() throws {
    let json =
      #"{"current_rank":"Очевидец","confirmed_solved_count":4,"rank_key":"witness","created_at":"2026-11-18T12:00:00Z","details":{"award_count":3,"has_more":true}}"#
    let record = try APIClient.decoder().decode(Record.self, from: Data(json.utf8))
    XCTAssertEqual(record.text("current_rank"), "Очевидец")
    XCTAssertEqual(record.number("confirmed_solved_count"), 4)
    XCTAssertEqual(record.text("rank_key"), "witness")
    XCTAssertEqual(record.values["details"]?.object?.int("award_count"), 3)
    XCTAssertEqual(record.values["details"]?.object?.bool("has_more"), true)
  }
  func testBookmarkChangeIsObservableWithoutChangingListingRevision() {
    let initial = StartupFixtures.caseItem()
    var saved = initial
    saved.isFollowed = true
    XCTAssertEqual(initial.id, saved.id)
    XCTAssertEqual(initial.version, saved.version)
    XCTAssertNotEqual(initial, saved)
  }

  func testUnknownCategoryAndStatusDoNotGrantActions() throws {
    let json =
      #"{"id":"case-1","public_number":7,"category":"future_category","story":"text","place_label":"Парк","occurred_label":"Вчера","district_id":"district-1","lifecycle":"future_status","moderation_status":"published","is_mine":false,"author":null,"author_display_name":"Аноним","created_at":"2026-11-18T12:00:00Z","version":1}"#
    let item = try APIClient.decoder().decode(CaseItem.self, from: Data(json.utf8))
    XCTAssertNil(item.author)
    XCTAssertFalse(item.canInteract)
    XCTAssertEqual(item.statusText, "Недоступно")
  }
  func testClaimDoesNotExposeProfileBeforeContact() throws {
    let json =
      #"{"id":"claim-1","case_id":"case-1","status":"pending","desired_contact":false,"claimant":null,"owner_consent":"unknown","claimant_consent":"declined","version":1}"#
    let claim = try APIClient.decoder().decode(ClaimItem.self, from: Data(json.utf8))
    XCTAssertNil(claim.claimant)
    XCTAssertEqual(claim.desiredContact, false)
    XCTAssertNil(claim.chatId)
  }
  func testChatDecodesActualMessageObject() throws {
    let json =
      #"{"id":"chat-1","case_id":"case-1","case_number":12,"status":"open","last_message":{"id":"message-1","chat_id":"chat-1","sender_id":"user-1","client_message_id":"client-1","seq":3,"body":"Спасибо","created_at":"2026-11-18T12:00:00.000000Z","is_mine":true},"version":1}"#
    var chat = try APIClient.decoder().decode(ChatItem.self, from: Data(json.utf8))
    XCTAssertEqual(chat.lastMessage?.seq, 3)
    XCTAssertEqual(chat.displayTitle, "Объявление №12")
    chat.title = "Дело #12"
    XCTAssertEqual(chat.displayTitle, "Объявление №12")
    chat.title = "Найдена сумка"
    XCTAssertEqual(chat.displayTitle, "Найдена сумка")
  }
  func testDraftIsIsolatedByUserAndCanBeRemoved() throws {
    let first = UUID().uuidString
    let second = UUID().uuidString
    defer {
      DraftStore.remove(userID: first)
      DraftStore.remove(userID: second)
    }
    var draft = CaseDraft()
    draft.story = "Локальный черновик первого участника"
    draft.answer = "Секрет"
    try DraftStore.save(draft, userID: first)
    XCTAssertEqual(DraftStore.load(userID: first)?.answer, "Секрет")
    XCTAssertNil(DraftStore.load(userID: second))
    DraftStore.remove(userID: first)
    XCTAssertNil(DraftStore.load(userID: first))
  }
  func testKeychainRoundTripUsesDeviceProtectedStorage() throws {
    let account = "test-" + UUID().uuidString
    defer { try? KeychainStore.delete(account: account) }
    try KeychainStore.save("non-secret-test-value", account: account)
    XCTAssertEqual(try KeychainStore.read(account: account), "non-secret-test-value")
    try KeychainStore.delete(account: account)
    XCTAssertNil(try KeychainStore.read(account: account))
  }
  func testNitiReadsExistingKeychainItemAndCacheWithoutMigration() throws {
    let account = "rename-test-" + UUID().uuidString
    let legacyItem: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "findudu.session",
      kSecAttrAccount as String: account,
      kSecValueData as String: Data("legacy-session-fixture".utf8),
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    XCTAssertEqual(SecItemAdd(legacyItem as CFDictionary, nil), errSecSuccess)
    defer {
      SecItemDelete([
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "findudu.session",
        kSecAttrAccount as String: account,
      ] as CFDictionary)
    }
    XCTAssertEqual(try KeychainStore.read(account: account), "legacy-session-fixture")
    let directory = try FileManager.default.url(
      for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
    ).appendingPathComponent("Findudu", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent(account + ".json")
    defer { try? FileManager.default.removeItem(at: file) }
    try JSONEncoder().encode(Cached(savedAt: .now, value: "legacy-feed-fixture")).write(to: file)
    XCTAssertEqual(CacheStore.load(String.self, key: account), "legacy-feed-fixture")
  }
  func testNitiBundleKeepsIdentityAndBothLinkSchemes() {
    XCTAssertEqual(Bundle.main.bundleIdentifier, "app.findudu.ios")
    XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, "Niti")
    let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
    let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
    XCTAssertTrue(schemes.contains("findudu"))
    XCTAssertTrue(schemes.contains("niti"))
  }
  func testDateSupportsUTCWithAndWithoutFractionalSeconds() {
    XCTAssertNotNil(DateText.date("2026-11-18T12:00:00Z"))
    XCTAssertNotNil(DateText.date("2026-11-18T12:00:00.123456+00:00"))
  }
}

private final class NetworkContractProtocol: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    guard let url = request.url else { return }
    if url.path == "/v1/test-timeout" {
      client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
      return
    }
    var status = 503
    var body = "<html>Gateway unavailable</html>"
    if url.path.hasPrefix("/v1/auth/") {
      var data = request.httpBody
      if data == nil, let stream = request.httpBodyStream {
        stream.open()
        defer { stream.close() }
        var bytes = [UInt8](repeating: 0, count: 1024)
        var value = Data()
        while stream.hasBytesAvailable {
          let count = stream.read(&bytes, maxLength: bytes.count)
          if count <= 0 { break }
          value.append(contentsOf: bytes.prefix(count))
        }
        data = value
      }
      let input =
        data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } ?? [:]
      let valid =
        request.httpMethod == "POST"
        && request.value(forHTTPHeaderField: "Idempotency-Key") == "password-test-key"
        && input["password"] == "  test-password-15  "
      if url.path == "/v1/auth/password/login", valid,
        input["email"] == "network@example.test", input["device_label"] == "iPhone"
      {
        status = 401
        body = #"{"error":{"code":"invalid_credentials","message":"Invalid credentials"}}"#
      } else if url.path == "/v1/auth/reauth/password", valid,
        input["operation"] == "change_password"
      {
        status = 200
        body =
          #"{"reauth_proof":"test-proof","expires_at":"2026-11-18T22:00:00Z","operation":"change_password"}"#
      } else {
        status = 422
        body = #"{"error":{"code":"invalid_form","message":"Request contract mismatch"}}"#
      }
    }
    let response = HTTPURLResponse(
      url: url, statusCode: status, httpVersion: nil,
      headerFields: ["X-Request-ID": "server-request-1"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

@MainActor final class StartupTests: XCTestCase {
  func testNativeLaunchScreenCentersTheNitiAssetInBothOrientations() throws {
    let name = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "UILaunchStoryboardName") as? String)
    let controller = try XCTUnwrap(UIStoryboard(name: name, bundle: .main).instantiateInitialViewController())
    let view = try XCTUnwrap(controller.view)
    let logo = try XCTUnwrap(view.subviews.compactMap { $0 as? UIImageView }.first)
    let actual = try XCTUnwrap(logo.image)
    let expected = try XCTUnwrap(UIImage(named: "NitiLogo"))
    let bounds = CGRect(x: 0, y: 0, width: 57, height: 68)
    let renderer = UIGraphicsImageRenderer(bounds: bounds)
    XCTAssertEqual(renderer.pngData { _ in actual.draw(in: bounds) },
                   renderer.pngData { _ in expected.draw(in: bounds) })
    for size in [CGSize(width: 393, height: 852), CGSize(width: 852, height: 393)] {
      view.frame = CGRect(origin: .zero, size: size)
      view.layoutIfNeeded()
      XCTAssertEqual(logo.center.x, size.width / 2, accuracy: 0.5)
      XCTAssertEqual(logo.center.y, size.height / 2, accuracy: 0.5)
      XCTAssertEqual(logo.bounds.height, 68, accuracy: 0.5)
    }
  }

  func testSlowRestoreShowsRetryWithoutCancellingOrDuplicatingRefresh() async throws {
    let context = try await makeContext(mode: .slow)
    defer { try? KeychainStore.delete(account: context.account) }
    let state = context.state
    try await capture(state, name: "startup-centered-logo")
    await state.restore()
    XCTAssertFalse(state.restoring)
    XCTAssertTrue(state.awaitingSession)
    XCTAssertEqual(state.user?.id, "cached-user")
    XCTAssertTrue(state.startupLoading)
    try await capture(state, name: "startup-feed-skeleton")
    try await eventually { !state.startupLoading }
    XCTAssertNil(state.startupError, "A pending request is not a completed network failure")
    XCTAssertTrue(state.awaitingSession, "Unverified cache must not open authenticated product UI")
    try await capture(state, name: "startup-slow-retry")
    await state.restore()
    XCTAssertTrue(state.startupLoading)
    try await eventually { !state.startupLoading }
    try await capture(state, name: "startup-retry-waits-for-same-request")
    try await eventually { !state.awaitingSession }
    XCTAssertEqual(state.user?.id, "server-user")
    XCTAssertEqual(state.scope, "product")
    try await eventually {
      await StartupNetwork.shared.calls(context.host).contains { $0.path == "/v1/cities" }
    }
    let calls = await StartupNetwork.shared.calls(context.host)
    XCTAssertEqual(calls.filter { $0.path == "/v1/auth/refresh" }.count, 1)
    XCTAssertTrue(calls.contains { $0.path == "/v1/auth/session" })
    XCTAssertTrue(calls.contains { $0.path == "/v1/cities" })
    XCTAssertTrue(
      try XCTUnwrap(KeychainStore.read(account: context.account)).contains("rotated-token"))
    try await state.clearLocal()
  }

  func testUnavailableServerKeepsCredentialsAndRetriesSameRefreshRequestID() async throws {
    let context = try await makeContext(mode: .unavailable)
    defer { try? KeychainStore.delete(account: context.account) }
    await context.state.restore()
    try await eventually { context.state.startupError != nil }
    XCTAssertFalse(context.state.restoring)
    XCTAssertTrue(context.state.awaitingSession)
    XCTAssertEqual(context.state.user?.id, "cached-user")
    XCTAssertNotNil(CacheStore.load(User.self, key: context.cacheKey))
    XCTAssertNotNil(try KeychainStore.read(account: context.account))
    try await capture(context.state, name: "startup-unavailable-retry")
    await context.state.restore()
    try await eventually { context.state.startupError != nil }
    let calls = await StartupNetwork.shared.calls(context.host).filter {
      $0.path == "/v1/auth/refresh"
    }
    XCTAssertEqual(calls.count, 2)
    XCTAssertEqual(calls[0].refreshID, calls[1].refreshID)
    XCTAssertFalse(calls[0].refreshID.isEmpty)
    try await context.state.clearLocal()
  }

  func testFirstFeedFailureKeepsLegacyRowsHiddenAndRetryLoadsFreshItems() async throws {
    let context = try await makeContext(mode: .feedRetry)
    defer { try? KeychainStore.delete(account: context.account) }
    try await context.api.install(StartupFixtures.tokens())
    let model = FeedModel(repository: ProductRepository(api: context.api))
    await model.load(query: [:])
    XCTAssertFalse(model.loaded)
    XCTAssertNotNil(model.error)
    XCTAssertTrue(model.items.isEmpty)
    await model.load(query: [:])
    XCTAssertTrue(model.loaded)
    XCTAssertNil(model.error)
    XCTAssertEqual(model.items.map(\.id), ["case-test"])
    let calls = await StartupNetwork.shared.calls(context.host)
    XCTAssertEqual(calls.filter { $0.path == "/v1/cases" }.count, 2)
    try await context.state.clearLocal()
  }

  func testExpiredRefreshClearsCredentialsAndNeverRestoresCachedProductAccess() async throws {
    let context = try await makeContext(mode: .expired)
    defer { try? KeychainStore.delete(account: context.account) }
    await context.state.restore()
    try await eventually { !context.state.awaitingSession }
    XCTAssertNil(context.state.user)
    XCTAssertEqual(context.state.scope, "")
    XCTAssertFalse(context.state.restoring)
    XCTAssertNil(try KeychainStore.read(account: context.account))
    XCTAssertNil(CacheStore.load(User.self, key: context.cacheKey))
  }

  func testFreshLimitedScopeReplacesPreviouslyActiveCache() async throws {
    let context = try await makeContext(mode: .limited)
    defer { try? KeychainStore.delete(account: context.account) }
    await context.state.restore()
    try await eventually { !context.state.awaitingSession }
    XCTAssertEqual(context.state.scope, "account_limited")
    XCTAssertEqual(context.state.user?.status, "banned")
    XCTAssertNotNil(try KeychainStore.read(account: context.account))
    try await context.state.clearLocal()
  }

  func testCacheWithoutStoredCredentialCannotRestoreAccount() async throws {
    let context = try await makeContext(mode: .slow)
    try KeychainStore.delete(account: context.account)
    await context.state.restore()
    XCTAssertFalse(context.state.restoring)
    XCTAssertFalse(context.state.awaitingSession)
    XCTAssertNil(context.state.user)
    let calls = await StartupNetwork.shared.calls(context.host)
    XCTAssertTrue(calls.isEmpty)
    try await context.state.clearLocal()
  }

  func testConcurrentRequestsWaitForOneInstalledRefreshToken() async throws {
    let context = try await makeContext(mode: .singleFlight)
    defer { try? KeychainStore.delete(account: context.account) }
    _ = try await context.api.prepareRestore()
    async let restored = context.api.restore()
    async let first: Record = context.api.request("/resource")
    async let second: Record = context.api.request("/resource")
    let (tokens, one, two) = try await (restored, first, second)
    XCTAssertEqual(tokens?.accessToken, "fresh-access")
    XCTAssertEqual(one.text("status"), "ok")
    XCTAssertEqual(two.text("status"), "ok")
    let calls = await StartupNetwork.shared.calls(context.host)
    XCTAssertEqual(calls.filter { $0.path == "/v1/auth/refresh" }.count, 1)
    XCTAssertTrue(
      calls.filter { $0.path == "/v1/resource" }.allSatisfy {
        $0.authorization == "Bearer fresh-access"
      })
    try await context.api.clear()
  }

  func testLateUnauthorizedResponseCannotRefreshOrClearNewSignIn() async throws {
    let context = try await makeContext(mode: .lateUnauthorized)
    defer { try? KeychainStore.delete(account: context.account) }
    try await context.api.install(
      StartupFixtures.tokens(access: "old-access", refresh: "old-refresh"))
    let old = Task { try await context.api.request("/resource") as Record }
    for _ in 0..<100 {
      if await StartupNetwork.shared.calls(context.host).contains(where: {
        $0.path == "/v1/resource"
      }) {
        break
      }
      try await Task.sleep(for: .milliseconds(5))
    }
    try await context.api.install(
      StartupFixtures.tokens(access: "new-access", refresh: "new-refresh"))
    do {
      _ = try await old.value
      XCTFail("The response belongs to the previous session")
    } catch let error as APIError {
      XCTAssertEqual(error.code, "cancelled")
    }
    let stored = try XCTUnwrap(KeychainStore.read(account: context.account))
    XCTAssertTrue(stored.contains("new-refresh"))
    let current: Record = try await context.api.request("/resource")
    XCTAssertEqual(current.text("status"), "ok")
    let calls = await StartupNetwork.shared.calls(context.host)
    XCTAssertFalse(calls.contains { $0.path == "/v1/auth/refresh" })
    try await context.api.clear()
  }

  func testPolicyReadRemainsReadOnlyAndCannotOpenDeepLinkBeforeCurrentTerms() async throws {
    let context = try await makeContext(mode: .slowPolicy)
    defer { try? KeychainStore.delete(account: context.account) }
    await context.state.restore()
    await context.state.handleURL(URL(string: "findudu://case/test-case")!)
    try await eventually { context.state.user?.id == "server-user" }
    XCTAssertTrue(context.state.awaitingSession)
    XCTAssertNil(context.state.linkedCase)
    try await eventually { !context.state.awaitingSession }
    XCTAssertTrue(context.state.needsTerms)
    XCTAssertNil(context.state.linkedCase)
    XCTAssertNotNil(context.state.pendingURL)
    await StartupNetwork.shared.acceptCurrentTerms(context.host)
    await context.state.refreshSession()
    XCTAssertFalse(context.state.needsTerms)
    XCTAssertEqual(context.state.linkedCase?.id, "test-case")
    XCTAssertNil(context.state.pendingURL)
    try await context.state.clearLocal()
  }

  func testLegacyAndNitiCaseAndInvitationLinksReachTheSameRoutes() async throws {
    let context = try await makeContext(mode: .singleFlight)
    defer { try? KeychainStore.delete(account: context.account) }
    try await context.api.install(StartupFixtures.tokens())
    context.state.user = StartupFixtures.user()
    context.state.scope = "product"
    context.state.restoring = false
    for scheme in ["findudu", "niti"] {
      await context.state.handleURL(URL(string: "\(scheme)://case/test-case")!)
      XCTAssertEqual(context.state.linkedCase?.id, "test-case")
      XCTAssertNil(context.state.linkedCase?.invitation)
      await context.state.handleURL(URL(string: "\(scheme)://invite/legacy-invite")!)
      XCTAssertEqual(context.state.linkedCase?.id, "invited-case")
      XCTAssertEqual(context.state.linkedCase?.invitation, "legacy-invite")
    }
    await context.state.handleURL(URL(string: "https://findudu-preview.onrender.com/i/legacy-invite")!)
    XCTAssertEqual(context.state.linkedCase?.id, "invited-case")
    await context.state.handleURL(URL(string: "https://findudu-preview.onrender.com/c/42")!)
    XCTAssertEqual(context.state.linkedCase?.id, "case-test")
    let calls = await StartupNetwork.shared.calls(context.host)
    XCTAssertEqual(calls.filter { $0.path == "/v1/invitations/resolve" }.count, 3)
    try await context.state.clearLocal()
  }

  func testSessionRetryKeepsAlreadyRotatedToken() async throws {
    let context = try await makeContext(mode: .sessionUnavailable)
    defer { try? KeychainStore.delete(account: context.account) }
    await context.state.restore()
    try await eventually { context.state.startupError != nil }
    XCTAssertTrue(context.state.awaitingSession)
    await context.state.restore()
    try await eventually { context.state.startupError != nil }
    let calls = await StartupNetwork.shared.calls(context.host)
    XCTAssertEqual(calls.filter { $0.path == "/v1/auth/refresh" }.count, 1)
    XCTAssertEqual(calls.filter { $0.path == "/v1/auth/session" }.count, 2)
    XCTAssertTrue(
      try XCTUnwrap(KeychainStore.read(account: context.account)).contains("rotated-token"))
    try await context.state.clearLocal()
  }

  func testLateUnauthorizedResponseReusesAlreadyRotatedAccessToken() async throws {
    let context = try await makeContext(mode: .staggeredUnauthorized)
    defer { try? KeychainStore.delete(account: context.account) }
    try await context.api.install(
      StartupFixtures.tokens(access: "old-access", refresh: "old-refresh"))
    async let first: Record = context.api.request("/resource-first")
    async let late: Record = context.api.request("/resource-late")
    let (one, two) = try await (first, late)
    XCTAssertEqual(one.text("status"), "ok")
    XCTAssertEqual(two.text("status"), "ok")
    let calls = await StartupNetwork.shared.calls(context.host)
    XCTAssertEqual(calls.filter { $0.path == "/v1/auth/refresh" }.count, 1)
    try await context.api.clear()
  }

  func testLateDeepLinkResponseCannotReopenDetailAfterSignOut() async throws {
    let context = try await makeContext(mode: .singleFlight)
    defer { try? KeychainStore.delete(account: context.account) }
    try await context.api.install(StartupFixtures.tokens())
    context.state.user = StartupFixtures.user()
    context.state.scope = "product"
    context.state.restoring = false
    let route = Task {
      await context.state.handleURL(URL(string: "https://findudu.example.test/c/42")!)
    }
    for _ in 0..<100 {
      if await StartupNetwork.shared.calls(context.host).contains(where: {
        $0.path == "/v1/cases/by-number/42"
      }) {
        break
      }
      try await Task.sleep(for: .milliseconds(5))
    }
    try await context.state.clearLocal()
    await route.value
    XCTAssertNil(context.state.pendingURL)
    try await context.api.install(StartupFixtures.tokens())
    await context.state.signedIn(StartupFixtures.tokens())
    try await eventually { !context.state.awaitingSession }
    await context.state.consumeLink()
    XCTAssertNil(context.state.linkedCase)
    try await context.state.clearLocal()
    XCTAssertNil(context.state.user)
    XCTAssertNil(context.state.error)
  }

  func testNonLostListingLoadsDiscussionWithoutRequestingReturnConfirmation() async throws {
    let context = try await makeContext(mode: .witnessDiscussion)
    defer { try? KeychainStore.delete(account: context.account) }
    try await context.api.install(StartupFixtures.tokens())
    let model = CaseDetailModel(repository: ProductRepository(api: context.api))
    await model.load("case-test")
    XCTAssertEqual(model.comments.map(\.id), ["current"])
    XCTAssertNil(model.error)
    let calls = await StartupNetwork.shared.calls(context.host)
    XCTAssertFalse(calls.contains { $0.path.hasSuffix("/resolution") })
  }

  func testReconnectDuringInflightFeedLoadRunsOneCatchup() async throws {
    let context = try await makeContext(mode: .feedCatchup)
    defer { try? KeychainStore.delete(account: context.account) }
    try await context.api.install(StartupFixtures.tokens())
    let model = FeedModel(repository: ProductRepository(api: context.api))
    let initial = Task { await model.load(query: [:]) }
    try await eventually {
      await StartupNetwork.shared.calls(context.host).contains { $0.path == "/v1/cases" }
    }
    await model.receive(.reset, query: [:])
    await model.receive(.reset, query: [:])
    await initial.value
    try await eventually { model.items.first?.version == 2 }
    let calls = await StartupNetwork.shared.calls(context.host)
    XCTAssertEqual(calls.filter { $0.path == "/v1/cases" }.count, 2)
    XCTAssertNil(model.error)
  }

  func testSuccessfulCommentAndReactionSurviveStaleSnapshot() async throws {
    let context = try await makeContext(mode: .commentMutationRace)
    defer { try? KeychainStore.delete(account: context.account) }
    try await context.api.install(StartupFixtures.tokens())
    let model = CaseDetailModel(repository: ProductRepository(api: context.api))
    let loading = Task { await model.load("case-test") }
    try await eventually {
      await StartupNetwork.shared.calls(context.host).contains { $0.path.hasSuffix("/comments") }
    }
    let own = CommentItem(id: "created", body: "Новый комментарий", createdAt: "2026-12-11T07:00:00Z")
    let updated = CommentItem(id: "current", body: "Актуальный текст", createdAt: "2026-11-20T12:00:00Z")
    model.acceptCommitted(own)
    model.acceptCommitted(updated)
    XCTAssertEqual(model.comments.map(\.id), ["created", "current"])
    await loading.value
    XCTAssertEqual(model.comments.map(\.id), ["created", "current"])
    XCTAssertEqual(model.comments.last?.body, "Актуальный текст")
    XCTAssertNil(model.error)
  }

  func testCommentReloadSupersedesAnInflightPageAndPreventsDoubleAppend() async throws {
    let context = try await makeContext(mode: .commentPages)
    defer { try? KeychainStore.delete(account: context.account) }
    try await context.api.install(StartupFixtures.tokens())
    let model = CaseDetailModel(repository: ProductRepository(api: context.api))
    let id = "case-test"
    await model.load(id)
    XCTAssertEqual(model.comments.map(\.id), ["current"])
    XCTAssertEqual(model.commentCursor, "old-page")
    let oldPage = Task { await model.loadMoreComments(id) }
    try await eventually {
      await StartupNetwork.shared.calls(context.host).contains { $0.cursor == "old-page" }
    }
    await model.loadMoreComments(id)
    await model.load(id)
    await oldPage.value
    XCTAssertEqual(model.comments.map(\.id), ["current"])
    XCTAssertEqual(model.commentCursor, "new-page")
    await model.loadMoreComments(id)
    XCTAssertEqual(model.comments.map(\.id), ["current", "next"])
    XCTAssertNil(model.commentCursor)
    // A subsequent refresh should also retain the number of already visible comments.
    await model.load(id)
    XCTAssertEqual(model.comments.map(\.id), ["current", "next"])
    let calls = await StartupNetwork.shared.calls(context.host)
    XCTAssertEqual(calls.filter { $0.cursor == "old-page" }.count, 1)
    XCTAssertNil(model.error)
    try await context.api.clear()
  }

  func testConfirmedAndOfflineLogoutBothRemoveOnlyLocalSession() async throws {
    for offline in [false, true] {
      let context = try await makeContext(mode: offline ? .offline : .singleFlight)
      defer { try? KeychainStore.delete(account: context.account) }
      try await context.api.install(StartupFixtures.tokens())
      await context.state.signOut(all: true)
      XCTAssertNil(context.state.user)
      XCTAssertNil(try KeychainStore.read(account: context.account))
      XCTAssertEqual(context.state.error != nil, offline)
    }
  }

  func testLogoutReturningAfterSignInPreservesReplacementSession() async throws {
    let context = try await makeContext(mode: .singleFlight)
    defer { try? KeychainStore.delete(account: context.account) }
    try await context.api.install(StartupFixtures.tokens(access: "old-access", refresh: "old-refresh"))
    let logout = Task { await context.state.signOut(all: true) }
    try await eventually {
      await StartupNetwork.shared.calls(context.host).contains { $0.path == "/v1/auth/logout-all" }
    }
    let replacement = StartupFixtures.tokens(access: "new-access", refresh: "new-refresh")
    try await context.api.install(replacement)
    await context.state.signedIn(replacement)
    await logout.value
    XCTAssertEqual(context.state.user?.id, replacement.user.id)
    XCTAssertNil(context.state.error)
    XCTAssertTrue(try XCTUnwrap(KeychainStore.read(account: context.account)).contains("new-refresh"))
    try await context.state.clearLocal()
  }

  func testStaleRestrictedResponseDoesNotAnnouncePolicyChange() async throws {
    let context = try await makeContext(mode: .singleFlight)
    defer { try? KeychainStore.delete(account: context.account) }
    try await context.api.install(StartupFixtures.tokens())
    let stale = expectation(description: "No policy notification from an older session")
    stale.isInverted = true
    let observer = NotificationCenter.default.addObserver(forName: .termsRequired, object: nil, queue: nil) { _ in
      stale.fulfill()
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    let pending = Task { try? await context.api.request("/restricted") as Record }
    try await eventually {
      await StartupNetwork.shared.calls(context.host).contains { $0.path == "/v1/restricted" }
    }
    try await context.api.install(StartupFixtures.tokens(access: "new-access", refresh: "new-refresh"))
    _ = await pending.value
    await fulfillment(of: [stale], timeout: 0.05)
    try await context.state.clearLocal()
  }

  func testExpiredNotificationFromOldGenerationCannotClearNewSignIn() async throws {
    let context = try await makeContext(mode: .singleFlight)
    defer { try? KeychainStore.delete(account: context.account) }
    try await context.api.install(
      StartupFixtures.tokens(access: "old-access", refresh: "old-refresh"))
    try await context.api.clear()
    let newTokens = StartupFixtures.tokens(access: "new-access", refresh: "new-refresh")
    try await context.api.install(newTokens)
    await context.state.signedIn(newTokens)
    await context.state.handleSessionExpired(generation: 2)
    XCTAssertEqual(context.state.user?.id, "server-user")
    XCTAssertTrue(
      try XCTUnwrap(KeychainStore.read(account: context.account)).contains("new-refresh"))
    try await context.state.clearLocal()
  }

  func testOfflineFailureRetainsSessionAndOffersRetry() async throws {
    let context = try await makeContext(mode: .offline)
    defer { try? KeychainStore.delete(account: context.account) }
    await context.state.restore()
    try await eventually { context.state.startupError != nil }
    XCTAssertEqual(context.state.startupError, "Нет соединения с интернетом")
    XCTAssertTrue(context.state.awaitingSession)
    XCTAssertNotNil(try KeychainStore.read(account: context.account))
    try await capture(context.state, name: "startup-offline-retry")
    try await context.state.clearLocal()
  }

  private struct Context {
    let state: AppState
    let api: APIClient
    let account: String
    let cacheKey: String
    let host: String
  }
  private func makeContext(mode: StartupNetwork.Mode) async throws -> Context {
    let id = UUID().uuidString.lowercased()
    let host = id + ".startup.example.test"
    let account = "startup-test-" + id
    let cacheKey = "startup-account-" + id
    await StartupNetwork.shared.configure(host, mode: mode)
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StartupProtocol.self]
    let api = APIClient(
      baseURL: URL(string: "https://" + host)!, session: URLSession(configuration: config),
      keychainAccount: account)
    try KeychainStore.save("original-refresh", account: account)
    CacheStore.save(StartupFixtures.user(id: "cached-user"), key: cacheKey)
    CacheStore.save([StartupFixtures.caseItem()], key: "feed-cached-user")
    let state = AppState(
      api: api, accountCacheKey: cacheKey, deletionReceiptKey: "receipt-" + id,
      startupWait: .milliseconds(220))
    return Context(state: state, api: api, account: account, cacheKey: cacheKey, host: host)
  }
  private func eventually(_ condition: @MainActor () async -> Bool) async throws {
    for _ in 0..<200 {
      if await condition() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Expected startup transition within the test deadline")
  }
  private func capture(_ state: AppState, name: String) async throws {
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
    let window = UIWindow(windowScene: scene)
    let controller = UIHostingController(
      rootView: RootView().environment(state).preferredColorScheme(state.colorScheme).tint(
        Palette.accent))
    window.rootViewController = controller
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    try await Task.sleep(for: .milliseconds(60))
    controller.view.layoutIfNeeded()
    let renderer = UIGraphicsImageRenderer(bounds: controller.view.bounds)
    let image = renderer.image { _ in
      controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
    }
    let attachment = XCTAttachment(image: image)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}

private enum StartupFixtures {
  static func caseItem(category: String = "lost") -> CaseItem {
    let data = Data(
      #"{"id":"case-test","public_number":42,"category":"\#(category)","story":"Потерян синий рюкзак возле парка. Внутри блокнот и зонт.","place_label":"Парк","occurred_label":"Вчера","district_id":"test-district","lifecycle":"open","moderation_status":"published","is_mine":false,"author":null,"author_display_name":"Участник","created_at":"2026-11-18T12:00:00Z","version":1}"#
        .utf8)
    return try! APIClient.decoder().decode(CaseItem.self, from: data)
  }
  static func user(id: String = "server-user", status: String = "active") -> User {
    User(
      id: id, username: "testparticipant", cityId: "test-city", districtId: "test-district",
      onboardingCompleted: true, role: "user", status: status, settings: nil,
      termsVersion: "2026-11-18", hasPassword: false)
  }
  static func tokens(
    access: String = "fresh-access", refresh: String = "rotated-token", limited: Bool = false
  ) -> AuthTokens {
    AuthTokens(
      accessToken: access, refreshToken: refresh, expiresIn: 900,
      scope: limited ? "account_limited" : "product",
      user: user(status: limited ? "banned" : "active"))
  }
  static func data<T: Encodable>(_ value: T) -> Data {
    let encoder = JSONEncoder()
    encoder.keyEncodingStrategy = .convertToSnakeCase
    return try! encoder.encode(value)
  }
}

private actor StartupNetwork {
  static let shared = StartupNetwork()
  enum Mode: Sendable {
    case slow, unavailable, expired, limited, singleFlight, lateUnauthorized, slowPolicy,
      sessionUnavailable, staggeredUnauthorized, offline, commentPages, commentMutationRace, witnessDiscussion, feedRetry, feedCatchup
  }
  struct Call: Sendable {
    let path: String
    let cursor: String?
    let refreshID: String
    let authorization: String
  }
  struct Response: Sendable {
    let status: Int
    let body: Data
    let delay: Duration
    var transportError: URLError.Code? = nil
  }
  private var modes: [String: Mode] = [:]
  private var acceptedTerms: Set<String> = []
  func acceptCurrentTerms(_ host: String) { acceptedTerms.insert(host) }
  private var records: [String: [Call]] = [:]
  func configure(_ host: String, mode: Mode) {
    modes[host] = mode
    records[host] = []
  }
  func calls(_ host: String) -> [Call] { records[host] ?? [] }
  func response(host: String, path: String, cursor: String?, refreshID: String, authorization: String) -> Response {
    records[host, default: []].append(
      Call(path: path, cursor: cursor, refreshID: refreshID, authorization: authorization))
    let mode = modes[host] ?? .unavailable
    if mode == .feedCatchup && path == "/v1/cases" {
      var item = StartupFixtures.caseItem()
      item.version = records[host, default: []].filter { $0.path == path }.count
      return Response(status: 200,
        body: StartupFixtures.data(Page(items: [item], nextCursor: nil, hasMore: false)),
        delay: .milliseconds(200))
    }
    if mode == .feedRetry && path == "/v1/cases" {
      let attempts = records[host, default: []].filter { $0.path == path }.count
      if attempts == 1 { return Response(status: 503, body: Data(), delay: .zero) }
      let page = Page(items: [StartupFixtures.caseItem()], nextCursor: nil, hasMore: false)
      return Response(status: 200, body: StartupFixtures.data(page), delay: .zero)
    }
    if mode == .commentPages || mode == .commentMutationRace || mode == .witnessDiscussion {
      if path == "/v1/cases/case-test" {
        let item = StartupFixtures.caseItem(category: mode == .witnessDiscussion ? "witnesses" : "lost")
        return Response(status: 200, body: StartupFixtures.data(item), delay: .zero)
      }
      if path == "/v1/cases/case-test/resolution" {
        return Response(status: 404, body: Data(), delay: .zero)
      }
      if path == "/v1/cases/case-test/comments" {
        let indexes = records[host, default: []].filter { $0.path == path && $0.cursor == nil }.count
        let next = cursor == nil ? (indexes == 1 ? "old-page" : "new-page") : nil
        let ids = cursor == nil ? ["current"] : (cursor == "old-page" ? ["stale"] : ["current", "next", "next"])
        let page = Page(
          items: ids.map { CommentItem(id: $0, body: $0, createdAt: "2026-11-20T12:00:00Z") },
          nextCursor: next, hasMore: next != nil)
        return Response(status: 200, body: StartupFixtures.data(page), delay: cursor == "old-page" || mode == .commentMutationRace ? .milliseconds(300) : .zero)
      }
    }
    if path == "/v1/auth/refresh" {
      if mode == .offline {
        return Response(
          status: 0, body: Data(), delay: .zero, transportError: .notConnectedToInternet)
      }
      if mode == .unavailable { return Response(status: 503, body: Data(), delay: .zero) }
      if mode == .expired {
        return Response(
          status: 401, body: Data(#"{"error":{"code":"session_expired"}}"#.utf8), delay: .zero)
      }
      return Response(
        status: 200, body: StartupFixtures.data(StartupFixtures.tokens(limited: mode == .limited)),
        delay: mode == .slow ? .milliseconds(900) : .milliseconds(80))
    }
    if path.hasPrefix("/v1/resource") {
      let valid = authorization == "Bearer fresh-access" || authorization == "Bearer new-access"
      return Response(
        status: valid ? 200 : 401,
        body: Data((valid ? #"{"status":"ok"}"# : #"{"error":{"code":"session_expired"}}"#).utf8),
        delay: !valid && (mode == .lateUnauthorized || path.hasSuffix("-late"))
          ? .milliseconds(220) : .zero)
    }
    if path == "/v1/auth/session" {
      if mode == .sessionUnavailable { return Response(status: 503, body: Data(), delay: .zero) }
      var sessionUser = StartupFixtures.user(status: mode == .limited ? "banned" : "active")
      if acceptedTerms.contains(host) { sessionUser.termsVersion = "2027-01-01" }
      return Response(
        status: 200,
        body: StartupFixtures.data(
          SessionSnapshot(
            scope: mode == .limited ? "account_limited" : "product",
            user: sessionUser,
            termsVersion: mode == .slowPolicy ? "2027-01-01" : "2026-11-18")),
        delay: mode == .slowPolicy ? .milliseconds(500) : .milliseconds(80))
    }
    if path == "/v1/auth/logout-all" {
      if mode == .offline {
        return Response(status: 0, body: Data(), delay: .zero, transportError: .notConnectedToInternet)
      }
      return Response(status: 204, body: Data(), delay: .milliseconds(220))
    }
    if path == "/v1/restricted" {
      return Response(status: 403, body: Data(#"{"error":{"code":"terms_required"}}"#.utf8), delay: .milliseconds(220))
    }
    if path == "/v1/cases/by-number/42" {
      return Response(
        status: 200, body: StartupFixtures.data(StartupFixtures.caseItem()), delay: .milliseconds(180)
      )
    }
    if path == "/v1/invitations/resolve" {
      return Response(
        status: 200, body: Data(#"{"case_id":"invited-case"}"#.utf8), delay: .zero)
    }
    // Catalogs deliberately remain slow; they cannot hold startup.
    return Response(
      status: 200, body: Data(#"{"items":[],"next_cursor":null,"has_more":false}"#.utf8),
      delay: .seconds(10))
  }
}

private final class StartupProtocol: URLProtocol, @unchecked Sendable {
  private var work: Task<Void, Never>?
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    guard let url = request.url else { return }
    var data = request.httpBody
    if data == nil, let stream = request.httpBodyStream {
      stream.open()
      defer { stream.close() }
      var bytes = [UInt8](repeating: 0, count: 1024)
      var buffer = Data()
      while stream.hasBytesAvailable {
        let count = stream.read(&bytes, maxLength: bytes.count)
        if count <= 0 { break }
        buffer.append(contentsOf: bytes.prefix(count))
      }
      data = buffer
    }
    let input =
      data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } ?? [:]
    let authorization = request.value(forHTTPHeaderField: "Authorization") ?? ""
    let refreshID = input["refresh_request_id"] ?? ""
    work = Task { @Sendable [self, url, authorization, refreshID] in
      let cursor = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "cursor" }?.value
      let response = await StartupNetwork.shared.response(
        host: url.host ?? "", path: url.path, cursor: cursor, refreshID: refreshID,
        authorization: authorization)
      do { try await Task.sleep(for: response.delay) } catch { return }
      guard !Task.isCancelled else { return }
      if let code = response.transportError {
        client?.urlProtocol(self, didFailWithError: URLError(code))
        return
      }
      let http = HTTPURLResponse(
        url: url, statusCode: response.status, httpVersion: nil,
        headerFields: ["Content-Type": "application/json"])!
      client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: response.body)
      client?.urlProtocolDidFinishLoading(self)
    }
  }
  override func stopLoading() { work?.cancel() }
}
