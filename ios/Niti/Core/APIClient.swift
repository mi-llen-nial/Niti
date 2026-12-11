import Foundation
import OSLog
import Security

enum AppConfiguration {
  static var requestTimeout: TimeInterval {
    let value = Bundle.main.object(forInfoDictionaryKey: "API_REQUEST_TIMEOUT") as? String
    return min(120, max(25, Double(value ?? "") ?? 25))
  }
  static var pushEnabled: Bool {
    (Bundle.main.object(forInfoDictionaryKey: "APNS_ENABLED") as? String) == "YES"
  }
  static var apiURL: URL {
    URL(
      string: Bundle.main.object(forInfoDictionaryKey: "API_BASE_URL") as? String
        ?? "http://127.0.0.1:8000")!
  }
  static var webURL: URL {
    URL(
      string: Bundle.main.object(forInfoDictionaryKey: "PUBLIC_WEB_URL") as? String
        ?? "http://127.0.0.1:8000")!
  }
}

struct APIError: Error, LocalizedError, Sendable {
  let code: String
  let message: String
  var fields: [String: String] = [:]
  var status: Int = 0
  var requestID: String?
  var errorDescription: String? { message }
  static let expired = APIError(code: "session_expired", message: "Войдите снова", status: 401)
  static let cancelled = APIError(code: "cancelled", message: "Запрос отменен")
  static func message(for code: String, fallback: String, status: Int = 0) -> String {
    switch code {
    case "invalid_code", "otp_invalid", "code_invalid": "Неверный код"
    case "invalid_credentials": "Неверная почта или пароль"
    case "otp_expired", "challenge_expired", "code_expired": "Срок действия кода истек"
    case "rate_limited", "too_many_requests", "answer_rate_limit":
      "Слишком много попыток. Попробуйте позже"
    case "version_conflict", "conflict", "ranking_changed", "resolution_state_changed":
      "Данные изменились. Обновите экран"
    case "not_found", "case_not_found", "chat_not_found", "claim_not_found", "hint_not_found",
      "hint_unavailable", "profile_not_found", "target_unavailable", "receipt_not_found":
      "Недоступно"
    case "session_expired", "refresh_reused", "authentication_required": "Войдите снова"
    case "account_limited", "account_unavailable": "Аккаунт ограничен"
    case "resend_too_soon": "Код уже запрошен"
    case "district_change_limited": "Район можно менять раз в 30 дней"
    case "district_invalid", "invalid_district": "Выберите район города"
    case "answer_incorrect": "Ответ не совпал"
    case "answer_exposed": "Ответ указан в публичном тексте"
    case "proof_expired": "Повторите проверку ответа"
    case "proof_required", "question_required": "Ответьте на проверочный вопрос"
    case "public_personal_data": "Уберите личные данные из публичного текста"
    case "unsafe_private_data": "Не передавайте чужой адрес или распорядок"
    case "contact_confirmation_required": "Подтвердите, что это ваши контакты или материалы"
    case "consent_required", "mutual_consent_required": "Нужно согласие обоих участников"
    case "contact_declined": "Участник не хочет контакта"
    case "case_not_editable": "Это объявление нельзя изменить"
    case "case_not_open": "Объявление уже завершено"
    case "case_open": "Сначала завершите или закройте объявление"
    case "claim_exists": "Вы уже откликнулись на это объявление"
    case "accepted_claim_exists": "В этом деле уже принят другой отклик"
    case "claim_final", "claim_unavailable": "Отклик больше не доступен для изменения"
    case "hint_reviewed": "Подсказка уже оценена"
    case "invitation_expired", "invitation_not_found": "Ссылка больше не действует"
    case "resolution_exists": "Результат уже предложен"
    case "resolution_final", "result_final": "Результат уже подтвержден"
    case "result_confirmed": "Результат подтвержден. Можно прекратить общение"
    case "result_required": "Благодарность доступна после результата"
    case "helper_required", "claim_required": "Выберите участника результата"
    case "terms_required": "Примите обновленные правила"
    case "reauth_required": "Подтвердите вход еще раз"
    case "invalid_form", "invalid_filter", "invalid_outcome": "Проверьте заполненные поля"
    case "idempotency_conflict": "Данные отправки изменились. Откройте форму заново"
    case "contact_closed", "chat_closed": "Общение прекращено"
    case "username_taken": "Этот ник занят"
    case "forbidden": "Действие недоступно"
    case "onboarding_required": "Завершите регистрацию"
    default:
      [502, 503, 504].contains(status)
        ? "Сервер временно недоступен. Попробуйте еще раз"
        : "Не удалось выполнить действие. Попробуйте еще раз"
    }
  }
  static func transportMessage(_ error: URLError) -> String {
    switch error.code {
    case .cancelled: ""
    case .notConnectedToInternet, .dataNotAllowed: "Нет соединения с интернетом"
    case .networkConnectionLost: "Соединение прервалось. Попробуйте еще раз"
    case .timedOut: "Сервер не ответил. Попробуйте еще раз"
    case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
      "Не удалось связаться с сервером. Попробуйте еще раз"
    case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
      .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
      "Не удалось установить защищенное соединение"
    default: "Не удалось выполнить запрос. Попробуйте еще раз"
    }
  }
}

enum KeychainStore {
  // Persisted Keychain identity: retain across the Niti rename.
  private static let service = "findudu.session"
  static func save(_ value: String, account: String = "refresh") throws {
    let data = Data(value.utf8)
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    let existing = SecItemUpdate(
      query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if existing == errSecSuccess { return }
    guard existing == errSecItemNotFound else {
      throw APIError(code: "keychain", message: "Не удалось сохранить вход")
    }
    var item = query
    item[kSecValueData as String] = data
    item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
      throw APIError(code: "keychain", message: "Не удалось сохранить вход")
    }
  }
  static func read(account: String = "refresh") throws -> String? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
      kSecAttrAccount as String: account, kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data else {
      throw APIError(code: "keychain_\(status)", message: "Не удалось восстановить вход")
    }
    return String(data: data, encoding: .utf8)
  }
  static func delete(account: String = "refresh") throws {
    let status = SecItemDelete(
      [
        kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
        kSecAttrAccount as String: account,
      ] as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw APIError(code: "keychain", message: "Не удалось удалить данные входа")
    }
  }
}

extension Notification.Name {
  static let sessionExpired = Notification.Name("findudu.sessionExpired")
  static let termsRequired = Notification.Name("findudu.termsRequired")
}

actor APIClient {
  static let shared = APIClient()
  private static let logger = Logger(subsystem: "app.findudu.ios", category: "network")
  private let session: URLSession
  private let baseURL: URL
  private let keychainAccount: String
  private var accessToken: String?
  private var refreshToken: String?
  private var refreshTask: Task<AuthTokens, Error>?
  private var pendingRefreshID: String?
  private struct StoredRefresh: Codable {
    let token: String
    let requestID: String?
  }
  private func storeRefresh(_ token: String, requestID: String?) throws {
    let data = try JSONEncoder().encode(StoredRefresh(token: token, requestID: requestID))
    try KeychainStore.save(String(decoding: data, as: UTF8.self), account: keychainAccount)
  }
  private var generation = 0
  init(
    baseURL: URL = AppConfiguration.apiURL, session: URLSession = .shared,
    keychainAccount: String = "refresh"
  ) {
    self.baseURL = baseURL
    self.session = session
    self.keychainAccount = keychainAccount
  }
  static func decoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return decoder
  }
  func install(_ tokens: AuthTokens, replacingSession: Bool = true) throws {
    try storeRefresh(tokens.refreshToken, requestID: nil)
    if replacingSession {
      generation += 1
      refreshTask?.cancel()
      refreshTask = nil
    }
    pendingRefreshID = nil
    accessToken = tokens.accessToken
    refreshToken = tokens.refreshToken
  }
  /// Loads only local credentials. No network request may delay startup here.
  func prepareRestore() throws -> Bool {
    if refreshToken != nil { return true }
    guard let token = try KeychainStore.read(account: keychainAccount) else { return false }
    if let stored = try? JSONDecoder().decode(StoredRefresh.self, from: Data(token.utf8)) {
      refreshToken = stored.token
      pendingRefreshID = stored.requestID
    } else {
      refreshToken = token
    }
    return true
  }
  func restore() async throws -> AuthTokens? {
    guard try prepareRestore() else { return nil }
    return try await refresh()
  }
  enum SignOutResult {
    case confirmed, localOnly, superseded
  }

  func signOut(all: Bool) async throws -> SignOutResult {
    let startingGeneration = generation
    let result: SignOutResult
    do {
      let _: EmptyResponse = try await request(
        all ? "/auth/logout-all" : "/auth/logout", method: "POST", body: [:], key: UUID().uuidString)
      result = .confirmed
    } catch {
      result = .localOnly
    }
    // The server can finish revocation after the user has signed in again.
    guard startingGeneration == generation else {
      return accessToken == nil && refreshToken == nil ? .localOnly : .superseded
    }
    try clear()
    return result
  }

  func isCurrent(generation expected: Int) -> Bool { generation == expected }

  func isSignedOut(generation expected: Int) -> Bool {
    generation == expected && refreshToken == nil && accessToken == nil
  }
  func clear() throws {
    generation += 1
    refreshTask?.cancel()
    refreshTask = nil
    accessToken = nil
    refreshToken = nil
    pendingRefreshID = nil
    try KeychainStore.delete(account: keychainAccount)
  }
  func request<T: Decodable & Sendable>(
    _ path: String, method: String = "GET", body: [String: JSONValue]? = nil,
    query: [String: String] = [:], key: String? = nil, authenticated: Bool = true
  ) async throws -> T {
    let start = generation
    if authenticated && accessToken == nil && refreshToken != nil {
      _ = try await refresh()
      guard generation == start else { throw APIError.cancelled }
    }
    let sentToken = authenticated ? accessToken : nil
    do {
      let result: T = try await perform(
        path, method: method, body: body, query: query, key: key,
        token: sentToken)
      guard generation == start else { throw APIError.cancelled }
      return result
    } catch {
      guard generation == start else { throw APIError.cancelled }
      guard (error as? APIError)?.status == 401, authenticated, refreshToken != nil else {
        throw error
      }
      // Another request may already have rotated this access token while this
      // unauthorized response was in flight. Reuse the installed token first.
      if accessToken == sentToken { _ = try await refresh() }
      guard generation == start else { throw APIError.cancelled }
      do {
        let result: T = try await perform(
          path, method: method, body: body, query: query, key: key, token: accessToken)
        guard generation == start else { throw APIError.cancelled }
        return result
      } catch {
        guard generation == start else { throw APIError.cancelled }
        if (error as? APIError)?.status == 401 { await expireSession(ifCurrent: start) }
        throw error
      }
    }
  }
  private func expireSession(ifCurrent expected: Int) async {
    guard generation == expected else { return }
    try? clear()
    let expiredGeneration = generation
    await MainActor.run {
      NotificationCenter.default.post(
        name: .sessionExpired, object: self, userInfo: ["generation": expiredGeneration])
    }
  }
  private func refresh() async throws -> AuthTokens {
    if let refreshTask { return try await refreshTask.value }
    guard let token = refreshToken else { throw APIError.expired }
    let start = generation
    let requestID = pendingRefreshID ?? UUID().uuidString
    pendingRefreshID = requestID
    try storeRefresh(token, requestID: requestID)
    // All waiters observe the installed token, not just the HTTP response. A late
    // failure from an old session must never clear a newer sign-in.
    let task = Task<AuthTokens, Error> {
      do {
        let tokens: AuthTokens = try await self.perform(
          "/auth/refresh", method: "POST",
          body: ["refresh_token": .string(token), "refresh_request_id": .string(requestID)],
          query: [:], key: requestID, token: nil)
        guard start == self.generation else { throw APIError.cancelled }
        try self.install(tokens, replacingSession: false)
        self.refreshTask = nil
        return tokens
      } catch {
        guard start == self.generation else { throw APIError.cancelled }
        self.refreshTask = nil
        if (error as? APIError)?.status == 401 { await self.expireSession(ifCurrent: start) }
        throw error
      }
    }
    refreshTask = task
    return try await task.value
  }
  /// Consumes one SSE connection with the same token rotation and account isolation as REST.
  func listen(query: [String: String], receive: @Sendable (RealtimeEvent) async -> Void) async throws {
    let start = generation
    if accessToken == nil, refreshToken != nil { _ = try await refresh() }
    for attempt in 0...1 {
      guard generation == start, !Task.isCancelled else { throw APIError.cancelled }
      let sentToken = accessToken
      var parts = URLComponents(url: baseURL.appendingPathComponent("v1/sync/events"), resolvingAgainstBaseURL: false)!
      parts.queryItems = query.filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }.map {
        URLQueryItem(name: $0.key, value: $0.value)
      }
      var request = URLRequest(url: parts.url!)
      request.timeoutInterval = 75
      request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
      request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
      if let sentToken { request.setValue("Bearer \(sentToken)", forHTTPHeaderField: "Authorization") }
      let (bytes, response) = try await session.bytes(for: request)
      defer { bytes.task.cancel() }
      guard generation == start else { throw APIError.cancelled }
      guard let http = response as? HTTPURLResponse else { throw APIError.cancelled }
      if http.statusCode == 401, attempt == 0, refreshToken != nil {
        if accessToken == sentToken { _ = try await refresh() }
        continue
      }
      guard http.statusCode == 200 else {
        if http.statusCode == 401 { await expireSession(ifCurrent: start) }
        if http.statusCode == 403 { await requestSessionCheck(generation: start) }
        throw APIError(code: "realtime_unavailable", message: "Не удалось обновить данные", status: http.statusCode)
      }
      guard http.mimeType == "text/event-stream" else {
        throw APIError(code: "invalid_response", message: "Не удалось обновить данные")
      }
      var decoder = RealtimeEventDecoder()
      do {
        for try await byte in bytes {
          guard generation == start, !Task.isCancelled else { throw APIError.cancelled }
          if let event = try decoder.accept(byte: byte) { await receive(event) }
        }
      } catch let error as APIError {
        if error.status == 401, attempt == 0, refreshToken != nil {
          if accessToken == sentToken { _ = try await refresh() }
          continue
        }
        if error.status == 401, accessToken == sentToken { await expireSession(ifCurrent: start) }
        if error.status == 403 { await requestSessionCheck(generation: start) }
        throw error
      }
      return
    }
  }

  private func requestSessionCheck(generation expected: Int) async {
    guard generation == expected else { return }
    await MainActor.run {
      NotificationCenter.default.post(name: .termsRequired, object: self, userInfo: ["generation": expected])
    }
  }

  private func perform<T: Decodable & Sendable>(
    _ path: String, method: String, body: [String: JSONValue]?, query: [String: String],
    key: String?, token: String?
  ) async throws -> T {
    let requestGeneration = generation
    var components = URLComponents(
      url: baseURL.appendingPathComponent("v1" + path), resolvingAgainstBaseURL: false)!
    components.queryItems = query.filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }.map {
      URLQueryItem(name: $0.key, value: $0.value)
    }
    var request = URLRequest(url: components.url!)
    let requestID = UUID().uuidString.lowercased()
    request.httpMethod = method
    request.timeoutInterval = AppConfiguration.requestTimeout
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue(requestID, forHTTPHeaderField: "X-Request-ID")
    if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    if let key { request.setValue(key, forHTTPHeaderField: "Idempotency-Key") }
    if let body {
      let encoder = JSONEncoder()
      encoder.outputFormatting = .withoutEscapingSlashes
      request.httpBody = try encoder.encode(body)
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await session.data(for: request)
    } catch let error as URLError {
      Self.logger.error(
        "Transport failure host=\(self.baseURL.host ?? "", privacy: .public) client_request_id=\(requestID, privacy: .public) url_error=\(error.code.rawValue, privacy: .public)"
      )
      throw APIError(
        code: error.code == .cancelled ? "cancelled" : "transport_\(error.code.rawValue)",
        message: APIError.transportMessage(error), requestID: requestID)
    }
    guard let http = response as? HTTPURLResponse else {
      throw APIError(code: "network", message: "Нет ответа сервера")
    }
    guard (200..<300).contains(http.statusCode) else {
      let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      let detail = json?["error"] as? [String: Any] ?? [:]
      let code = detail["code"] as? String ?? "unknown"
      let fallback = detail["message"] as? String ?? "Не удалось выполнить действие"
      let fields = detail["field_errors"] as? [String: String] ?? [:]
      let responseID =
        http.value(forHTTPHeaderField: "X-Request-ID")
        ?? detail["request_id"] as? String ?? requestID
      Self.logger.error(
        "HTTP failure host=\(self.baseURL.host ?? "", privacy: .public) client_request_id=\(requestID, privacy: .public) server_request_id=\(responseID, privacy: .public) status=\(http.statusCode, privacy: .public)"
      )
      if requestGeneration == generation, token != nil, path != "/auth/session",
         code == "terms_required" || code == "account_limited" {
        await MainActor.run {
          NotificationCenter.default.post(
            name: .termsRequired, object: self, userInfo: ["generation": requestGeneration])
        }
      }
      throw APIError(
        code: code,
        message: APIError.message(for: code, fallback: fallback, status: http.statusCode),
        fields: fields, status: http.statusCode, requestID: responseID)
    }
    if T.self == EmptyResponse.self { return EmptyResponse() as! T }
    do { return try Self.decoder().decode(T.self, from: data) } catch {
      throw APIError(
        code: "invalid_response", message: "Не удалось загрузить данные. Обновите экран")
    }
  }
}
