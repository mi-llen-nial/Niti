import SwiftUI

enum AppTab: Hashable {
  case feed, nearby, inbox, profile, compose

  static let sections: [Self] = [.feed, .nearby, .inbox, .profile]

  var title: LocalizedStringKey {
    switch self {
    case .feed: "Лента"
    case .nearby: "Рядом"
    case .inbox: "Входящие"
    case .profile: "Профиль"
    case .compose: "Создать объявление"
    }
  }

  var symbol: String {
    switch self {
    case .feed: "house"
    case .nearby: "map"
    case .inbox: "tray"
    case .profile: "person.crop.circle"
    case .compose: "plus"
    }
  }
}

struct CaseRoute: Identifiable {
  let caseID: String
  var invitation: String?
  var commentID: String?
  var id: String { commentID.map { caseID + "/" + $0 } ?? caseID }

  init(id: String, invitation: String? = nil, commentID: String? = nil) {
    caseID = id
    self.invitation = invitation
    self.commentID = commentID
  }
}

enum ProductLink: Equatable {
  case listing(String)
  case publicNumber(String)
  case listingComment(String, String)
  case publicComment(String, String)
  case invitation(String)

  static func commentURL(number: Int, id: String) -> URL {
    AppConfiguration.webURL.appendingPathComponent("c/\(number)")
      .appending(queryItems: [URLQueryItem(name: "comment", value: id)])
  }

  init?(_ url: URL) {
    let parts = url.pathComponents.filter { $0 != "/" }
    let commentID = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
      .first { $0.name == "comment" }?.value.flatMap { UUID(uuidString: $0)?.uuidString.lowercased() }
    switch url.scheme?.lowercased() {
    case "niti", "findudu":
      guard parts.count == 1, let value = parts.first else { return nil }
      switch url.host?.lowercased() {
      case "case": self = commentID.map { .listingComment(value, $0) } ?? .listing(value)
      case "invite": self = .invitation(value)
      default: return nil
      }
    case "https", "http":
      guard url.host != nil, parts.count == 2 else { return nil }
      switch parts[0] {
      case "c": self = commentID.map { .publicComment(parts[1], $0) } ?? .publicNumber(parts[1])
      case "i": self = .invitation(parts[1])
      default: return nil
      }
    default: return nil
    }
  }
}

// Push and inbox taps share the same dispatch rules, including older event names.
enum NotificationTarget: Equatable {
  case chat(String), listing(String), comment(caseID: String, commentID: String), claims(String?), hints(String?)
  case thanks, moderation, ledger, announcement

  init(_ event: NotificationItem) {
    func identifier(_ value: String?) -> String? {
      guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
      return value
    }
    let listing = identifier(event.caseId) ?? identifier(event.payload?["case_id"]?.string)
    let entity = identifier(event.entityId)
    let fallback = listing.map(Self.listing) ?? .announcement
    self = switch event.type {
    case "chat_opened", "chat_message":
      (entity ?? identifier(event.payload?["chat_id"]?.string)).map(Self.chat) ?? fallback
    case "comment", "new_comment", "comment_reply", "comment_received":
      if let listing, let comment = entity ?? identifier(event.payload?["comment_id"]?.string) {
        .comment(caseID: listing, commentID: comment)
      } else { fallback }
    case "claim_invalidated", "claim_accepted", "claim_changed", "claim_expired": .claims(nil)
    case "claim", "new_claim", "claim_received": listing.map { .claims($0) } ?? fallback
    case "hint", "new_hint", "hint_received": listing.map { .hints($0) } ?? fallback
    case "hint_reviewed": .hints(nil)
    case "points", "points_awarded", "reward": .ledger
    case let type where type.contains("thanks"): .thanks
    case let type where type.contains("moderation"): .moderation
    default: fallback
    }
  }
}
