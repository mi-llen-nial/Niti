import XCTest

@testable import Niti

final class PushRoutingTests: XCTestCase {
  func testChatNotificationRetainsExactMessageAndLegacyChatTarget() throws {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let event = try decoder.decode(NotificationItem.self, from: Data(#"{"id":"event","type":"chat_message","case_id":"listing","entity_id":"chat","message_id":"message","created_at":"2026-12-11T07:00:00Z"}"#.utf8))
    XCTAssertEqual(NotificationTarget(event), .chat("chat"))
    XCTAssertEqual(event.messageId, "message")
    XCTAssertEqual(event.displayTitle, "Новое сообщение")
    let legacy = try decoder.decode(NotificationItem.self, from: Data(#"{"id":"event","type":"chat_message","payload":{"chat_id":"old-chat"},"created_at":"2026-12-11T07:00:00Z"}"#.utf8))
    XCTAssertEqual(NotificationTarget(legacy), .chat("old-chat"))
    XCTAssertNil(legacy.messageId)
  }

  func testCommentNotificationsOpenTheReplyWhileFollowerEventsOpenTheListing() {
    for type in ["comment", "new_comment", "comment_reply", "comment_received"] {
      let event = NotificationItem(id: "event", type: type, caseId: "listing", entityId: "reply", createdAt: "")
      XCTAssertEqual(NotificationTarget(event), .comment(caseID: "listing", commentID: "reply"))
    }
    let follower = NotificationItem(id: "event", type: "comment_followed", caseId: "listing", entityId: "listing", createdAt: "")
    XCTAssertEqual(NotificationTarget(follower), .listing("listing"))
    let missingEntity = NotificationItem(id: "event", type: "comment", caseId: "listing", createdAt: "")
    XCTAssertEqual(NotificationTarget(missingEntity), .listing("listing"))
    let noListing = NotificationItem(id: "event", type: "comment", entityId: "reply", createdAt: "")
    XCTAssertEqual(NotificationTarget(noListing), .announcement)
  }

  func testMalformedAndLegacyPayloadsCannotProduceEmptyRoutes() {
    let event = NotificationItem(id: "event", type: "chat_message", payload: ["case_id": .string("listing"), "chat_id": .string("  ")], entityId: "", createdAt: "")
    XCTAssertEqual(NotificationTarget(event), .listing("listing"))
    let legacy = NotificationItem(id: "event", type: "comment_reply", payload: ["case_id": .string("listing"), "comment_id": .string("reply")], createdAt: "")
    XCTAssertEqual(NotificationTarget(legacy), .comment(caseID: "listing", commentID: "reply"))
  }

  @MainActor func testColdLaunchWaitsForTheVerifiedActiveAccount() {
    let push = PushNotifications()
    let event = PushEventLink(eventID: UUID())
    push.pending = event
    XCTAssertEqual(push.routePending(ready: false, active: true, blocked: false), .wait)
    XCTAssertEqual(push.routePending(ready: true, active: false, blocked: false), .wait)
    XCTAssertEqual(push.pending, event)
    XCTAssertEqual(push.routePending(ready: true, active: true, blocked: false), .present(event))
    XCTAssertNil(push.pending)
    XCTAssertEqual(push.routePending(ready: true, active: true, blocked: false), .wait)
  }

  @MainActor func testPushWaitsForActualModalDismissalAndUsesTheMostRecentTap() {
    let push = PushNotifications()
    let first = PushEventLink(eventID: UUID())
    push.pending = first
    XCTAssertEqual(push.routePending(ready: true, active: true, blocked: true), .dismissCurrent)
    // A false presentation binding precedes the UIKit dismissal completion.
    XCTAssertEqual(push.routePending(ready: true, active: true, blocked: false), .wait)
    let newest = PushEventLink(eventID: UUID())
    push.pending = newest
    push.presentationDismissed()
    XCTAssertEqual(push.routePending(ready: true, active: true, blocked: false), .present(newest))
    XCTAssertNil(push.pending)
  }

  func testRepeatedTapsResetNavigationWithoutChangingTheEventLookup() {
    let eventID = UUID()
    let first = PushEventLink(eventID: eventID)
    let repeatTap = PushEventLink(eventID: eventID)
    XCTAssertEqual(first.eventID, repeatTap.eventID)
    XCTAssertNotEqual(first.id, repeatTap.id)
    XCTAssertNotEqual(first, repeatTap)
  }
}
