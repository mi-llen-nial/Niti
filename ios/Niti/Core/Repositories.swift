import Foundation

struct AuthRepository: Sendable {
  let api: APIClient
  init(api: APIClient = .shared) { self.api = api }
  func requestCode(email: String, key: String = UUID().uuidString) async throws -> Challenge {
    try await api.request(
      "/auth/email/request", method: "POST", body: ["email": .string(email)],
      key: key, authenticated: false)
  }
  func delivery(_ id: String) async throws -> Record {
    try await api.request("/auth/email/challenges/\(id)/delivery", authenticated: false)
  }
  func verify(challenge: String, code: String, key: String) async throws -> AuthTokens {
    let tokens: AuthTokens = try await api.request(
      "/auth/email/verify", method: "POST",
      body: ["challenge_id": .string(challenge), "code": .string(code)], key: key,
      authenticated: false)
    try await api.install(tokens)
    return tokens
  }
  func passwordLogin(email: String, password: String, key: String) async throws -> AuthTokens {
    let tokens: AuthTokens = try await api.request(
      "/auth/password/login", method: "POST",
      body: [
        "email": .string(email), "password": .string(password), "device_label": .string("iPhone"),
      ],
      key: key, authenticated: false)
    try await api.install(tokens)
    return tokens
  }
  func me() async throws -> User { try await api.request("/me") }
  func session() async throws -> SessionSnapshot { try await api.request("/auth/session") }
  func cities() async throws -> Page<CatalogItem> {
    try await api.request("/cities", authenticated: false)
  }
  func districts(city: String) async throws -> Page<CatalogItem> {
    try await api.request("/cities/\(city)/districts", authenticated: false)
  }
  func usernameAvailable(_ name: String) async throws -> Record {
    try await api.request("/usernames/\(name)/availability")
  }
  func onboard(
    username: String, city: String, district: String, termsVersion: String = "2026-11-18"
  ) async throws -> User {
    try await api.request(
      "/me/onboarding", method: "POST",
      body: [
        "username": .string(username), "city_id": .string(city), "district_id": .string(district),
        "adult_confirmed": .bool(true), "terms_accepted": .bool(true),
        "terms_version": .string(termsVersion),
      ], key: UUID().uuidString)
  }
  func updateProfile(_ values: [String: JSONValue]) async throws -> User {
    try await api.request("/me", method: "PATCH", body: values)
  }
  func updateSettings(_ values: [String: JSONValue]) async throws {
    let _: EmptyResponse = try await api.request("/me/settings", method: "PATCH", body: values)
  }
  func logout(all: Bool) async throws {
    let _: EmptyResponse = try await api.request(
      all ? "/auth/logout-all" : "/auth/logout", method: "POST", body: [:], key: UUID().uuidString)
  }
  func reauthRequest(operation: String = "delete_account", key: String = UUID().uuidString)
    async throws -> Challenge
  {
    try await api.request(
      "/auth/reauth/request", method: "POST", body: ["operation": .string(operation)],
      key: key)
  }
  func reauthVerify(challenge: String, code: String, key: String) async throws -> Record {
    try await api.request(
      "/auth/reauth/verify", method: "POST",
      body: ["challenge_id": .string(challenge), "code": .string(code)], key: key)
  }
  func reauthPassword(_ password: String, operation: String = "delete_account", key: String)
    async throws -> Record
  {
    try await api.request(
      "/auth/reauth/password", method: "POST",
      body: ["password": .string(password), "operation": .string(operation)], key: key)
  }
  func setPassword(_ password: String, proof: String, key: String) async throws -> User {
    try await api.request(
      "/me/password", method: "POST",
      body: ["password": .string(password), "reauth_proof": .string(proof)], key: key)
  }
  func deleteAccount(proof: String) async throws -> Record {
    try await api.request(
      "/me", method: "DELETE", body: ["reauth_proof": .string(proof)], key: UUID().uuidString)
  }
  func deletionStatus(receipt: String) async throws -> Record {
    try await api.request("/me/deletion-status", query: ["receipt": receipt], authenticated: false)
  }

}

struct ProductRepository: Sendable {
  let api: APIClient
  init(api: APIClient = .shared) { self.api = api }
  func cases(query: [String: String] = [:], collection: String = "/cases") async throws -> Page<
    CaseItem
  > { try await api.request(collection, query: query) }
  func caseDetail(_ id: String) async throws -> CaseItem { try await api.request("/cases/\(id)") }
  func photo(_ caseID: String, index: Int) async throws -> CasePhotoResponse {
    try await api.request("/cases/\(caseID)/photos/\(index)")
  }
  func createCase(_ values: [String: JSONValue], key: String) async throws -> CaseItem {
    try await api.request("/cases", method: "POST", body: values, key: key)
  }
  func editCase(_ id: String, values: [String: JSONValue]) async throws -> CaseItem {
    try await api.request("/cases/\(id)", method: "PATCH", body: values)
  }
  func caseAction(_ item: CaseItem, action: String) async throws {
    let _: EmptyResponse = try await api.request(
      "/cases/\(item.id)/\(action)", method: "POST",
      body: ["expected_version": .number(Double(item.version))], key: UUID().uuidString)
  }
  func follow(_ id: String, enabled: Bool) async throws {
    let _: EmptyResponse = try await api.request(
      "/cases/\(id)/follow", method: enabled ? "PUT" : "DELETE")
  }
  func comments(_ id: String, cursor: String? = nil) async throws -> Page<CommentItem> {
    try await api.request("/cases/\(id)/comments", query: ["cursor": cursor ?? ""])
  }
  func comment(_ id: String, text: String, key: String) async throws -> CommentItem {
    try await api.request(
      "/cases/\(id)/comments", method: "POST", body: ["body": .string(text)], key: key)
  }
  func helpfulComment(_ comment: CommentItem) async throws {
    let _: EmptyResponse = try await api.request(
      "/comments/\(comment.id)/helpful", method: "PUT",
      body: ["expected_version": .number(Double(comment.version ?? 1))])
  }
  func deleteComment(_ id: String) async throws {
    let _: EmptyResponse = try await api.request("/comments/\(id)", method: "DELETE")
  }
  func hints(caseID: String? = nil, cursor: String? = nil) async throws -> Page<HintItem> {
    try await api.request(
      caseID.map { "/cases/\($0)/hints" } ?? "/me/hints", query: ["cursor": cursor ?? ""])
  }
  func allHints(caseID: String) async throws -> [HintItem] {
    var page = try await hints(caseID: caseID)
    var items = page.items
    while let cursor = page.nextCursor {
      try Task.checkCancellation()
      page = try await hints(caseID: caseID, cursor: cursor)
      items += page.items.filter { new in !items.contains(where: { $0.id == new.id }) }
    }
    return items
  }
  func hint(caseID: String, source: String, text: String, ownContact: Bool, key: String)
    async throws -> HintItem
  {
    try await api.request(
      "/cases/\(caseID)/hints", method: "POST",
      body: [
        "body": .string(text), "source": .string(source),
        "own_contact_confirmed": .bool(ownContact),
      ], key: key)
  }
  func reviewHint(_ hint: HintItem, helpful: Bool) async throws {
    let _: EmptyResponse = try await api.request(
      "/hints/\(hint.id)/review", method: "PUT",
      body: [
        "expected_version": .number(Double(hint.version)),
        "review": .string(helpful ? "helpful" : "not_helpful"),
      ])
  }
  func editHint(_ hint: HintItem, text: String, ownContact: Bool) async throws {
    let _: HintItem = try await api.request(
      "/hints/\(hint.id)", method: "PATCH",
      body: [
        "expected_version": .number(Double(hint.version)), "body": .string(text),
        "own_contact_confirmed": .bool(ownContact),
      ])
  }
  func invitation(hint: String) async throws -> Record {
    try await api.request(
      "/hints/\(hint)/invitation", method: "POST", body: [:], key: UUID().uuidString)
  }
  func resolveInvitation(_ token: String) async throws -> Record {
    try await api.request(
      "/invitations/resolve", method: "POST", body: ["token": .string(token)],
      key: UUID().uuidString)
  }
  func checkAnswer(caseID: String, answer: String) async throws -> Record {
    try await api.request(
      "/cases/\(caseID)/check-answer", method: "POST", body: ["answer": .string(answer)],
      key: UUID().uuidString)
  }
  func createClaim(
    caseID: String, proof: String?, contact: Bool, context: String, invitation: String?, key: String
  ) async throws -> ClaimItem {
    try await api.request(
      "/cases/\(caseID)/claims", method: "POST",
      body: [
        "proof": proof.map(JSONValue.string) ?? .null, "desired_contact": .bool(contact),
        "context": .string(context), "invitation_token": invitation.map(JSONValue.string) ?? .null,
      ], key: key)
  }
  func claims(caseID: String? = nil, cursor: String? = nil) async throws -> Page<ClaimItem> {
    try await api.request(
      caseID.map { "/cases/\($0)/claims" } ?? "/me/claims", query: ["cursor": cursor ?? ""])
  }
  func allClaims(caseID: String) async throws -> [ClaimItem] {
    var page = try await claims(caseID: caseID)
    var items = page.items
    while let cursor = page.nextCursor {
      try Task.checkCancellation()
      page = try await claims(caseID: caseID, cursor: cursor)
      items += page.items.filter { new in !items.contains(where: { $0.id == new.id }) }
    }
    return items
  }
  func claimAction(_ item: ClaimItem, action: String, grant: Bool = false) async throws {
    var body: [String: JSONValue] = ["expected_version": .number(Double(item.version))]
    if action == "accept" { body["grant_contact"] = .bool(grant) }
    let _: EmptyResponse = try await api.request(
      "/claims/\(item.id)/\(action)", method: "POST",
      body: body,
      key: UUID().uuidString)
  }
  func consent(_ item: ClaimItem, status: String) async throws {
    let _: EmptyResponse = try await api.request(
      "/claims/\(item.id)/consent", method: "PUT",
      body: ["expected_version": .number(Double(item.version)), "status": .string(status)])
  }
  func resolve(caseID: String, values: [String: JSONValue], key: String) async throws -> Record {
    try await api.request("/cases/\(caseID)/resolution", method: "POST", body: values, key: key)
  }
  func resolution(caseID: String) async throws -> Record {
    try await api.request("/cases/\(caseID)/resolution")
  }
  func resolutionAction(_ record: Record, action: String) async throws {
    let _: EmptyResponse = try await api.request(
      "/resolutions/\(record.id)/\(action)", method: "POST",
      body: ["expected_version": .number(Double(record.number("version")))], key: UUID().uuidString)
  }
  func chats(cursor: String? = nil) async throws -> Page<ChatItem> {
    try await api.request("/chats", query: ["cursor": cursor ?? ""])
  }
  func chat(_ id: String) async throws -> ChatItem { try await api.request("/chats/\(id)") }
  func messages(_ id: String, after: Int? = nil, before: Int? = nil) async throws -> Page<
    MessageItem
  > {
    try await api.request(
      "/chats/\(id)/messages",
      query: [
        "after_seq": after.map(String.init) ?? "", "before_seq": before.map(String.init) ?? "",
      ])
  }
  func message(chatID: String, text: String, clientID: String, ownContact: Bool = false)
    async throws -> MessageItem
  {
    try await api.request(
      "/chats/\(chatID)/messages", method: "POST",
      body: [
        "body": .string(text), "client_message_id": .string(clientID),
        "own_contact_confirmed": .bool(ownContact),
      ], key: clientID)
  }
  func readChat(_ id: String, seq: Int) async throws {
    let _: EmptyResponse = try await api.request(
      "/chats/\(id)/read", method: "PUT", body: ["last_read_seq": .number(Double(seq))])
  }
  func revokeChat(_ chat: ChatItem) async throws {
    let _: EmptyResponse = try await api.request(
      "/chats/\(chat.id)/revoke-consent", method: "POST",
      body: ["expected_version": .number(Double(chat.version))], key: UUID().uuidString)
  }
  func notifications(cursor: String? = nil) async throws -> Page<NotificationItem> {
    try await api.request("/notifications", query: ["cursor": cursor ?? ""])
  }
  func readNotification(_ id: String?) async throws {
    let _: EmptyResponse = try await api.request(
      id.map { "/notifications/\($0)/read" } ?? "/notifications/read-all", method: "PUT")
  }
  func progression() async throws -> Record { try await api.request("/me/progression") }
  func records(_ collection: String, query: [String: String] = [:]) async throws -> Page<Record> {
    try await api.request(collection, query: query)
  }
  func report(target: String, id: String, reason: String, details: String) async throws {
    let _: EmptyResponse = try await api.request(
      "/reports", method: "POST",
      body: [
        "target_type": .string(target), "target_id": .string(id), "reason": .string(reason),
        "details": .string(details),
      ], key: UUID().uuidString)
  }
  func block(caseID: String) async throws {
    let _: EmptyResponse = try await api.request(
      "/cases/\(caseID)/block-author", method: "POST", body: [:], key: UUID().uuidString)
  }
  func blockUser(_ id: String) async throws {
    let _: EmptyResponse = try await api.request("/blocks/\(id)", method: "PUT")
  }
  func profile(_ id: String) async throws -> Record {
    try await api.request("/users/\(id)/profile")
  }
  func blockClaim(_ id: String) async throws {
    let _: EmptyResponse = try await api.request(
      "/claims/\(id)/block-counterparty", method: "POST", body: [:], key: UUID().uuidString)
  }
  func unblock(_ id: String) async throws {
    let _: EmptyResponse = try await api.request("/me/blocks/\(id)", method: "DELETE")
  }
  func thank(caseID: String, to: String, text: String) async throws {
    let _: EmptyResponse = try await api.request(
      "/cases/\(caseID)/thanks", method: "POST",
      body: ["to_user_id": .string(to), "body": .string(text)], key: UUID().uuidString)
  }
  func thanksConsent(_ id: String, status: String, version: Int) async throws {
    let _: EmptyResponse = try await api.request(
      "/thanks/\(id)/publication-consent", method: "PUT",
      body: ["status": .string(status), "expected_version": .number(Double(version))])
  }
  func deleteThanks(_ id: String) async throws {
    let _: EmptyResponse = try await api.request("/thanks/\(id)", method: "DELETE")
  }
  func advisoryVote(_ id: String, vote: String) async throws {
    let _: EmptyResponse = try await api.request(
      "/community-reviews/\(id)/vote", method: "PUT", body: ["vote": .string(vote)])
  }
  func appeal(_ id: String, text: String) async throws {
    let _: EmptyResponse = try await api.request(
      "/moderation-actions/\(id)/appeals", method: "POST", body: ["body": .string(text)],
      key: UUID().uuidString)
  }
}
