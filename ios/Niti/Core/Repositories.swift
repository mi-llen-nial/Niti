import Foundation

struct AuthRepository: Sendable {
  let api: APIClient
  init(api: APIClient = .shared) { self.api = api }
  func setAvatar(_ photo: Data) async throws -> User {
    try await api.request("/me/avatar", method: "PUT", body: ["image": .string(photo.base64EncodedString())])
  }
  func removeAvatar() async throws -> User { try await api.request("/me/avatar", method: "DELETE") }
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
  func avatar(_ userID: String, version: String) async throws -> Data {
    let photo: CasePhotoResponse = try await api.request("/users/\(userID)/avatar", query: ["version": version])
    return photo.image
  }
  func photo(_ caseID: String, index: Int, thumbnail: Bool = false) async throws -> CasePhotoResponse {
    try await api.request("/cases/\(caseID)/photos/\(index)", query: thumbnail ? ["thumbnail": "true"] : [:])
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
  func comments(_ id: String, cursor: String? = nil, parentID: String? = nil) async throws -> Page<CommentItem> {
    var query: [String: String] = [:]
    if let cursor { query["cursor"] = cursor }
    if let parentID { query["reply_to_id"] = parentID }
    return try await api.request("/cases/\(id)/comments", query: query)
  }

  func commentDetail(_ caseID: String, id: String) async throws -> CommentItem {
    try await api.request("/cases/\(caseID)/comments/\(id)")
  }

  func setCommentReaction(_ id: String, reaction: CommentReaction?) async throws -> CommentItem {
    try await api.request("/comments/\(id)/reaction", method: "PUT",
                          body: ["reaction": reaction.map { .string($0.rawValue) } ?? .null])
  }

  func setCommentBookmark(_ id: String, saved: Bool) async throws -> CommentItem {
    try await api.request("/comments/\(id)/bookmark", method: saved ? "PUT" : "DELETE")
  }

  func commentPhoto(_ caseID: String, commentID: String, index: Int, thumbnail: Bool) async throws -> CasePhotoResponse {
    try await api.request("/cases/\(caseID)/comments/\(commentID)/photos/\(index)",
                          query: thumbnail ? ["thumbnail": "true"] : [:])
  }
  func comment(_ id: String, body comment: CommentBody, replyTo: String? = nil,
               photos: [Data] = [], key: String) async throws -> CommentItem {
    var body: [String: JSONValue] = ["body": .string(comment.value)]
    if !photos.isEmpty { body["photos"] = .array(photos.map { .string($0.base64EncodedString()) }) }
    if let replyTo { body["reply_to_id"] = .string(replyTo) }
    return try await api.request("/cases/\(id)/comments", method: "POST", body: body, key: key)
  }
  func helpfulComment(_ comment: CommentItem) async throws {
    let _: EmptyResponse = try await api.request(
      "/comments/\(comment.id)/helpful", method: "PUT",
      body: ["expected_version": .number(Double(comment.version ?? 1))])
  }
  func deleteComment(_ id: String) async throws {
    let _: EmptyResponse = try await api.request("/comments/\(id)", method: "DELETE")
  }
  func hints(caseID: String? = nil, cursor: String? = nil, focusID: String? = nil) async throws -> Page<HintItem> {
    if let focusID {
      let item: HintItem = try await api.request("/hints/\(focusID)")
      return Page(items: [item], nextCursor: nil, hasMore: false)
    }
    return try await api.request(
      caseID.map { "/cases/\($0)/hints" } ?? "/me/hints", query: ["cursor": cursor ?? ""])
  }
  func allHints(caseID: String) async throws -> [HintItem] {
    try await Page.collect { cursor in
      try await hints(caseID: caseID, cursor: cursor)
    }.items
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
  func claims(caseID: String? = nil, cursor: String? = nil, focusID: String? = nil) async throws -> Page<ClaimItem> {
    if let focusID {
      let item: ClaimItem = try await api.request("/claims/\(focusID)")
      return Page(items: [item], nextCursor: nil, hasMore: false)
    }
    return try await api.request(
      caseID.map { "/cases/\($0)/claims" } ?? "/me/claims", query: ["cursor": cursor ?? ""])
  }
  func allClaims(caseID: String) async throws -> [ClaimItem] {
    try await Page.collect { cursor in
      try await claims(caseID: caseID, cursor: cursor)
    }.items
  }
  func claimAction(_ item: ClaimItem, action: String, grant: Bool = false) async throws -> ClaimItem {
    var body: [String: JSONValue] = ["expected_version": .number(Double(item.version))]
    if action == "accept" { body["grant_contact"] = .bool(grant) }
    return try await api.request(
      "/claims/\(item.id)/\(action)", method: "POST",
      body: body,
      key: UUID().uuidString)
  }
  func consent(_ item: ClaimItem, status: String) async throws -> ClaimItem {
    return try await api.request(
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
    try await api.request("/conversations", query: ["cursor": cursor ?? ""])
  }
  func chat(_ id: String) async throws -> ChatItem { try await api.request("/conversations/\(id)") }
  func messages(_ id: String, after: String? = nil, before: String? = nil, around: String? = nil) async throws -> Page<MessageItem> {
    try await api.request("/conversations/\(id)/messages",
      query: ["after": after ?? "", "before": before ?? "", "around": around ?? ""])
  }

  func messageEdits(contextID: String, after: Int) async throws -> Page<MessageItem> {
    try await api.request("/chats/\(contextID)/messages", query: ["edits_after": String(after)])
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
  func chatMessage(chatID: String, id: String) async throws -> MessageItem {
    try await api.request("/chats/\(chatID)/messages/\(id)")
  }

  func editMessage(_ message: MessageItem, text: String, expected: Int, ownContact: Bool, key: String)
    async throws -> MessageItem
  {
    try await api.request("/chats/\(message.chatId)/messages/\(message.id)", method: "PATCH",
      body: ["body": .string(text), "expected_edit_seq": .number(Double(expected)),
             "own_contact_confirmed": .bool(ownContact)], key: key)
  }

  func readChat(_ id: String, seq: Int) async throws {
    let _: EmptyResponse = try await api.request(
      "/chats/\(id)/read", method: "PUT", body: ["last_read_seq": .number(Double(seq))])
  }
  func revokeChat(_ chat: ChatItem) async throws {
    let _: EmptyResponse = try await api.request(
      "/conversations/\(chat.id)/revoke-consent", method: "POST",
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
  func thanksRecipients(caseID: String) async throws -> [ThanksRecipient] {
    try await api.request("/cases/\(caseID)/thanks/recipients")
  }
  func thank(caseID: String, recipient: ThanksRecipient, text: String, key: String) async throws {
    let recipientField = recipient.isReturnClaim ? "return_claim_id" : "to_user_id"
    let _: EmptyResponse = try await api.request(
      "/cases/\(caseID)/thanks", method: "POST",
      body: [recipientField: .string(recipient.id), "body": .string(text)], key: key)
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
