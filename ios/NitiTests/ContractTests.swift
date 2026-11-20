import Security
import SwiftUI
import XCTest

@testable import Niti

final class ContractTests: XCTestCase {
  /// Opt-in network smoke: build with the public preview URL, never sends an OTP.
  func testConfiguredPreviewCatalog() async throws {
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
    let chat = try APIClient.decoder().decode(ChatItem.self, from: Data(json.utf8))
    XCTAssertEqual(chat.lastMessage?.seq, 3)
    XCTAssertEqual(chat.displayTitle, "Дело #12")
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
  func testSlowRestoreShowsRetryWithoutCancellingOrDuplicatingRefresh() async throws {
    let context = try await makeContext(mode: .slow)
    defer { try? KeychainStore.delete(account: context.account) }
    let state = context.state
    await state.restore()
    XCTAssertFalse(state.restoring)
    XCTAssertTrue(state.awaitingSession)
    XCTAssertEqual(state.user?.id, "cached-user")
    try await eventually { !state.startupLoading }
    XCTAssertNil(state.startupError, "A pending request is not a completed network failure")
    XCTAssertTrue(state.awaitingSession, "Unverified cache must not open authenticated product UI")
    try await capture(state, name: "startup-slow-readonly")
    await state.restore()
    XCTAssertTrue(state.startupLoading)
    try await eventually { !state.startupLoading }
    try await capture(state, name: "startup-retry-waits-for-same-request")
    try await eventually { !state.awaitingSession }
    XCTAssertEqual(state.user?.id, "server-user")
    XCTAssertEqual(state.scope, "product")
    try await Task.sleep(for: .milliseconds(30))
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
    XCTAssertNil(context.state.linkedCase)
    XCTAssertNil(context.state.user)
    XCTAssertNil(context.state.error)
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
    try await capture(context.state, name: "startup-offline-readonly-retry")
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
    CacheStore.save([StartupFixtures.caseItem], key: "feed-cached-user")
    let state = AppState(
      api: api, accountCacheKey: cacheKey, deletionReceiptKey: "receipt-" + id,
      startupWait: .milliseconds(35))
    return Context(state: state, api: api, account: account, cacheKey: cacheKey, host: host)
  }
  private func eventually(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<200 {
      if condition() { return }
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
  static var caseItem: CaseItem {
    let data = Data(
      #"{"id":"case-test","public_number":42,"category":"lost","story":"Потерян синий рюкзак возле парка. Внутри блокнот и зонт.","place_label":"Парк","occurred_label":"Вчера","district_id":"test-district","lifecycle":"open","moderation_status":"published","is_mine":false,"author":null,"author_display_name":"Участник","created_at":"2026-11-18T12:00:00Z","version":1}"#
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
      sessionUnavailable, staggeredUnauthorized, offline
  }
  struct Call: Sendable {
    let path: String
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
  func response(host: String, path: String, refreshID: String, authorization: String) -> Response {
    records[host, default: []].append(
      Call(path: path, refreshID: refreshID, authorization: authorization))
    let mode = modes[host] ?? .unavailable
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
    if path == "/v1/cases/by-number/42" {
      return Response(
        status: 200, body: StartupFixtures.data(StartupFixtures.caseItem), delay: .milliseconds(180)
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
      let response = await StartupNetwork.shared.response(
        host: url.host ?? "", path: url.path, refreshID: refreshID,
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
