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

struct EmptyResponse: Decodable, Sendable {}
struct CatalogItem: Codable, Identifiable, Sendable, Hashable {
  let id: String
  let name: String
  var cityId: String?
  var latitude: Double?
  var longitude: Double?
}
struct User: Codable, Identifiable, Sendable {
  let id: String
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
struct Author: Codable, Identifiable, Sendable {
  let id: String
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
  var photoCount: Int?
  var lostDirection: String?
  var lostKind: String?
  var latitude: Double?
  var longitude: Double?
  var distanceM: Double?
  var verificationKind: String?
  var isComplex: Bool?
  static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.version == rhs.version }
  func hash(into hasher: inout Hasher) {
    hasher.combine(id)
    hasher.combine(version)
  }
  var canInteract: Bool { lifecycle == "open" && moderationStatus == "published" }
  var title: String { "Дело #\(publicNumber)" }
  var statusText: String {
    if moderationStatus == "pending_review" { return "На проверке" }
    if moderationStatus == "rejected" { return "Нужно исправить" }
    if moderationStatus == "removed" { return "Недоступно" }
    if verificationKind == "author_reported" { return "Завершено автором" }
    switch lifecycle {
    case "open": return "Открыто"
    case "solved": return "Раскрыто"
    case "closed": return "Закрыто"
    default: return "Недоступно"
    }
  }
}
struct CommentItem: Codable, Identifiable, Sendable {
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
struct HintItem: Codable, Identifiable, Sendable {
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
    switch reviewStatus ?? status ?? deliveryState ?? "sent" {
    case "helpful": "Полезная"
    case "not_helpful", "rejected": "Не помогла"
    case "viewed": "Просмотрена"
    case "removed": "Удалена"
    default: "Отправлена"
    }
  }
}
struct ClaimItem: Codable, Identifiable, Sendable {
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
struct ChatItem: Codable, Identifiable, Sendable {
  let id: String
  let caseId: String
  var caseNumber: Int?
  var publicNumber: Int?
  var title: String?
  var status: String
  var unreadCount: Int?
  var lastMessage: MessageItem?
  var counterparty: Author?
  var claimId: String?
  var updatedAt: String?
  var version: Int
  var displayTitle: String { title ?? "Дело #\(caseNumber ?? publicNumber ?? 0)" }
}
struct MessageItem: Codable, Identifiable, Sendable {
  let id: String
  let chatId: String
  let senderId: String?
  let clientMessageId: String
  let seq: Int
  let body: String?
  let createdAt: String
  var isMine: Bool?
}
struct NotificationItem: Codable, Identifiable, Sendable {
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
    case "points_awarded", "reward": "Начислены баллы"
    case "case_resolved": "Дело завершено"
    case "thanks_requested": "Новая благодарность"
    default: "Обновление по делу"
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
  static func date(_ value: String?) -> Date? {
    guard let value else { return nil }
    let format = ISO8601DateFormatter()
    format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return format.date(from: value) ?? ISO8601DateFormatter().date(from: value)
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
