import Foundation

enum JSONValue: Codable, Sendable, Equatable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case array([JSONValue])
  case object([String: JSONValue])
  case null
  init(from decoder: Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() {
      self = .null
    } else if let b = try? c.decode(Bool.self) {
      self = .bool(b)
    } else if let n = try? c.decode(Double.self) {
      self = .number(n)
    } else if let s = try? c.decode(String.self) {
      self = .string(s)
    } else if let a = try? c.decode([JSONValue].self) {
      self = .array(a)
    } else {
      self = .object(try c.decode([String: JSONValue].self))
    }
  }
  func encode(to encoder: Encoder) throws {
    var c = encoder.singleValueContainer()
    switch self {
    case .string(let v): try c.encode(v)
    case .number(let v): try c.encode(v)
    case .bool(let v): try c.encode(v)
    case .array(let v): try c.encode(v)
    case .object(let v): try c.encode(v)
    case .null: try c.encodeNil()
    }
  }
  var string: String? { if case .string(let v) = self { v } else { nil } }
  var int: Int? { if case .number(let v) = self { Int(v) } else { nil } }
  var bool: Bool? { if case .bool(let v) = self { v } else { nil } }
  var object: [String: JSONValue]? { if case .object(let v) = self { v } else { nil } }
  var array: [JSONValue]? { if case .array(let v) = self { v } else { nil } }
}

extension Dictionary where Key == String, Value == JSONValue {
  func string(_ key: String, default fallback: String = "") -> String {
    self[key]?.string ?? fallback
  }
  func int(_ key: String, default fallback: Int = 0) -> Int { self[key]?.int ?? fallback }
  func bool(_ key: String) -> Bool { self[key]?.bool ?? false }
}

struct Page<T: Codable & Sendable>: Codable, Sendable {
  let items: [T]
  let nextCursor: String?
  let hasMore: Bool
}

extension Page where T: Identifiable {
  /// Read whole pages until the caller has enough items, keeping the next page resumable.
  static func collect(
    isolation: isolated (any Actor)? = #isolation,
    after startingCursor: String? = nil,
    while shouldContinue: (Int, Self) -> Bool = { _, _ in true },
    _ load: (String?) async throws -> Self
  ) async throws -> Self {
    var items: [T] = []
    var itemIDs = Set<T.ID>()
    var cursors = Set<String>()
    if let startingCursor { cursors.insert(startingCursor) }
    var cursor = startingCursor
    repeat {
      try Task.checkCancellation()
      let page = try await load(cursor)
      for item in page.items where itemIDs.insert(item.id).inserted {
        items.append(item)
      }
      guard page.hasMore else { return Self(items: items, nextCursor: nil, hasMore: false) }
      guard let next = page.nextCursor, !next.isEmpty, cursors.insert(next).inserted else {
        throw APIError(code: "invalid_response", message: "Не удалось загрузить данные. Обновите экран")
      }
      guard shouldContinue(items.count, page) else {
        return Self(items: items, nextCursor: next, hasMore: true)
      }
      cursor = next
    } while true
  }
}

struct EmptyResponse: Decodable, Sendable {}
struct CatalogItem: Codable, Identifiable, Sendable, Hashable {
  let id: String
  let name: String
  var cityId: String?
  var latitude: Double?
  var longitude: Double?
}
extension Array where Element == CatalogItem {
  func districtID(in cityID: String, keeping current: String?) -> String {
    let choices = filter { $0.cityId == cityID }
    if let current, choices.contains(where: { $0.id == current }) { return current }
    if choices.contains(where: { $0.id == cityID }) { return cityID }
    return choices.count == 1 ? choices[0].id : ""
  }
}

struct User: Codable, Identifiable, Sendable {
  let id: String
  var avatarVersion: String?
  var username: String?
  var cityId: String?
  var districtId: String?
  var onboardingCompleted: Bool
  var role: String
  var status: String
  var settings: [String: JSONValue]?
  var termsVersion: String?
  var hasPassword: Bool?
}
struct SessionSnapshot: Codable, Sendable {
  let scope: String
  let user: User
  let termsVersion: String
}
struct AuthTokens: Codable, Sendable {
  let accessToken: String
  let refreshToken: String
  let expiresIn: Int
  let scope: String
  let user: User
}
struct Challenge: Codable, Sendable {
  let challengeId: String
  let expiresAt: String
  let resendAvailableAt: String
  let deliveryState: String
}
struct Author: Codable, Identifiable, Sendable, Hashable {
  let id: String
  var avatarVersion: String?
  let username: String
  var rank: String?
}
struct CaseItem: Codable, Identifiable, Sendable, Hashable {
  let id: String
  let publicNumber: Int
  let category: String
  var story: String
  var signs: String?
  var placeLabel: String
  var occurredLabel: String
  var districtId: String
  var cityId: String?
  var lifecycle: String
  var moderationStatus: String
  var isAnonymous: Bool?
  var isMine: Bool
  var author: Author?
  var authorDisplayName: String
  var createdAt: String
  var publishedAt: String?
  var version: Int
  var commentCount: Int?
  var hintCount: Int?
  var isFollowed: Bool?
  var question: String?
  var questionVersion: Int?
  static let photoLimit = 5
  var photoCount: Int?
  var visiblePhotoCount: Int { min(Self.photoLimit, max(0, photoCount ?? 0)) }
  var lostDirection: String?
  var lostKind: String?
  var latitude: Double?
  var longitude: Double?
  var distanceM: Double?
  var verificationKind: String?
  var isComplex: Bool?
  var bookmarkActionTitle: String {
    isFollowed == true ? "Убрать из сохраненных" : "Сохранить объявление"
  }
  var canInteract: Bool { lifecycle == "open" && moderationStatus == "published" }
  var title: String { "Объявление №\(publicNumber)" }
  var statusText: String {
    if moderationStatus == "pending_review" { return "На проверке" }
    if moderationStatus == "rejected" { return "Нужно исправить" }
    if moderationStatus == "removed" { return "Недоступно" }
    if verificationKind == "author_reported" { return "Завершено автором" }
    switch lifecycle {
    case "open": return "Открыто"
    case "solved": return "Завершено"
    case "closed": return "Закрыто"
    default: return "Недоступно"
    }
  }
}
struct ThanksRecipient: Decodable, Identifiable, Sendable {
  let id: String
  let name: String
  let isReturnClaim: Bool
}

struct CommentBody: Sendable {
  static let limit = 1000
  let value: String

  init?(_ draft: String, photoCount: Int = 0) {
    let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (0...CaseItem.photoLimit).contains(photoCount), !trimmed.isEmpty || photoCount > 0,
          trimmed.unicodeScalars.count <= Self.limit else { return nil }
    value = trimmed
  }
}

struct CommentQuote: Codable, Sendable {
  let id: String
  let authorDisplayName: String
  let body: String
}

enum CommentReaction: String, Codable, Sendable {
  case like
  // Decode reactions saved by older builds without breaking an existing discussion.
  case dislike
}

struct CommentItem: Codable, Identifiable, Sendable {
  var likeCount: Int?
  var dislikeCount: Int?
  var replyCount: Int?
  var canReact: Bool?
  var viewerReaction: CommentReaction?
  var viewerSaved: Bool?
  var isCaseAuthor: Bool?
  var photoCount: Int?
  var visiblePhotoCount: Int { min(CaseItem.photoLimit, max(0, photoCount ?? 0)) }
  var replyTo: CommentQuote?
  var isReply: Bool?
  var canReply: Bool?
  let id: String
  let body: String
  let createdAt: String
  var author: Author?
  var authorDisplayName: String?
  var isMine: Bool?
  var helpful: Bool?
  var helpfulAt: String?
  var version: Int?
}
struct ListingPreview: Codable, Identifiable, Sendable {
  let id: String
  let publicNumber: Int
  let category: String
  let lostDirection: String?
  let lostKind: String?
  let story: String
  let placeLabel: String
  let authorDisplayName: String

  var kind: String {
    if category == "lost" { return lostDirection == "found" ? "Находка" : "Пропажа" }
    return CaseCategory(rawValue: category)?.title ?? "Объявление"
  }
  var symbol: String {
    if category == "lost" { return lostKind == "pet" ? "pawprint" : "bag" }
    return CaseCategory(rawValue: category)?.symbol ?? "doc.text"
  }
}

struct HintItem: Codable, Identifiable, Sendable {
  var listingUnavailable: Bool?
  var listing: ListingPreview?
  var caseNumber: Int?
  let id: String
  let caseId: String
  let body: String
  let source: String
  var status: String?
  var reviewStatus: String?
  var deliveryState: String?
  let createdAt: String
  var helper: Author?
  var helperId: String?
  var version: Int
  var awardedPoints: Int?
  var isMine: Bool?
  var displayStatus: String {
    switch status ?? (reviewStatus == "unreviewed" ? deliveryState : reviewStatus) ?? "sent" {
    case "helpful": "Полезная"
    case "not_helpful", "confirmed_abuse", "rejected": "Не помогла"
    case "viewed": "Просмотрена"
    case "removed": "Удалена"
    default: "Отправлена"
    }
  }
}
struct ClaimItem: Codable, Identifiable, Sendable {
  var listingUnavailable: Bool?
  var listing: ListingPreview?
  var caseNumber: Int?
  let id: String
  let caseId: String
  let status: String
  var context: String?
  var checkStatus: String?
  var desiredContact: Bool?
  var claimantConsent: String?
  var ownerConsent: String?
  var claimant: Author?
  var chatId: String?
  var isMine: Bool?
  var version: Int
  var createdAt: String?
  var invalidationReason: String?
}
struct ChatContext: Codable, Identifiable, Sendable {
  let id: String
  let claimId: String
  let caseId: String
  let caseNumber: Int
  let openedAt: String
  let status: String
  let listing: ListingPreview?
  let lastReadSeq: Int
  let counterpartyReadSeq: Int
  let lastEditSeq: Int
}

struct ChatItem: Codable, Identifiable, Sendable {
  var contexts: [ChatContext]?
  var composeChatId: String?
  let id: String
  let caseId: String
  var caseNumber: Int?
  var publicNumber: Int?
  var title: String?
  var status: String
  var unreadCount: Int?
  var lastMessage: MessageItem?
  var lastReadSeq: Int?
  var counterpartyReadSeq: Int?
  var lastEditSeq: Int?
  var counterparty: Author?
  var claimId: String?
  var updatedAt: String?
  var version: Int
  var displayTitle: String {
    if let title, !title.isEmpty {
      let prefix = "Дело #"
      if title.hasPrefix(prefix), let number = Int(title.dropFirst(prefix.count)) {
        return "Объявление №\(number)"
      }
      return title
    }
    if let number = caseNumber ?? publicNumber { return "Объявление №\(number)" }
    return "Объявление"
  }
}
struct MessageItem: Codable, Identifiable, Sendable {
  let id: String
  let chatId: String
  let senderId: String?
  let clientMessageId: String
  var editSeq: Int?
  var editedAt: String?
  let seq: Int
  let body: String?
  let createdAt: String
  var isMine: Bool?
}
struct NotificationItem: Codable, Identifiable, Sendable {
  var messageId: String?
  var listing: ListingPreview?
  let id: String
  let type: String
  var title: String?
  var body: String?
  var payload: [String: JSONValue]?
  var caseId: String?
  var entityId: String?
  let createdAt: String
  var readAt: String?
  var displayTitle: String {
    if let title { return title }
    return switch type {
    case "hint_received", "new_hint": "Новая подсказка"
    case "hint_reviewed": "Подсказка оценена"
    case "claim_received", "new_claim": "Новый отклик"
    case "chat_opened": "Чат открыт"
    case "chat_message": "Новое сообщение"
    case "points_awarded", "reward": "Начислены баллы"
    case "case_resolved": "Объявление завершено"
    case "thanks_requested": "Новая благодарность"
    default: "Обновление объявления"
    }
  }
}
struct Record: Codable, Identifiable, Sendable {
  let values: [String: JSONValue]
  init(from decoder: Decoder) throws {
    values = try decoder.singleValueContainer().decode([String: JSONValue].self)
  }
  func encode(to encoder: Encoder) throws { try values.encode(to: encoder) }
  var id: String {
    values.string(
      "id",
      default: values.string(
        "districtId",
        default: values.string(
          "district_id",
          default: values.string("user_id", default: values.string("userId", default: "record")))))
  }
  func text(_ key: String, fallback: String = "") -> String {
    values.string(key, default: fallback)
  }
  func number(_ key: String) -> Int { values.int(key) }
}

enum CaseCategory: String, CaseIterable, Identifiable {
  case meeting
  case oldFriends = "old_friends"
  case witnesses, lost
  var id: String { rawValue }
  var title: String {
    switch self {
    case .meeting: "Встреча"
    case .oldFriends: "Старые знакомые"
    case .witnesses: "Свидетели"
    case .lost: "Пропажи и находки"
    }
  }
  var symbol: String {
    switch self {
    case .meeting: "person.2"
    case .oldFriends: "clock.arrow.circlepath"
    case .witnesses: "eye"
    case .lost: "pawprint"
    }
  }
}

enum DateText {
  private static let fractionalSeconds = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
  private static let wholeSeconds = Date.ISO8601FormatStyle()

  static func date(_ value: String?) -> Date? {
    guard let value else { return nil }
    return (try? fractionalSeconds.parse(value)) ?? (try? wholeSeconds.parse(value))
  }
  static func relative(_ value: String?) -> String {
    guard let date = date(value) else { return "" }
    let seconds = max(0, Date.now.timeIntervalSince(date))
    if seconds < 60 { return "Сейчас" }
    if seconds < 3600 { return "\(Int(seconds / 60)) мин назад" }
    if seconds < 86400 { return "\(Int(seconds / 3600)) ч назад" }
    if seconds < 7 * 86400 { return "\(Int(seconds / 86400)) дн назад" }
    return date.formatted(.dateTime.day().month(.abbreviated).locale(Locale(identifier: "ru_RU")))
  }
}
