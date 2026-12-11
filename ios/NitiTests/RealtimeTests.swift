import Foundation
import XCTest
@testable import Niti

final class RealtimeTests: XCTestCase {
  func testFramesKeepSnakeCaseIdentifiersAndIgnoreHeartbeats() throws {
    var decoder = RealtimeEventDecoder()
    XCTAssertNil(try decoder.accept(": keepalive"))
    XCTAssertNil(try decoder.accept(""))
    XCTAssertNil(try decoder.accept("event: change"))
    XCTAssertNil(try decoder.accept(#"data: {"kind":"chat","id":"c","case_id":"listing","chat_id":"context","conversation_id":"conversation","operation":"read","last_message_seq":7,"owner_read_seq":7,"claimant_read_seq":6}"#))
    guard case .change(let value) = try decoder.accept("") else { return XCTFail("Missing event") }
    XCTAssertEqual(value.caseID, "listing")
    XCTAssertEqual(value.chatID, "context")
    XCTAssertEqual(value.conversationID, "conversation")
    XCTAssertEqual(value.ownerReadSeq, 7)
    XCTAssertEqual(value.claimantReadSeq, 6)
    XCTAssertNil(try decoder.accept(""))
  }

  func testByteFramingPreservesBlankLinesAndCRLFAcrossChunks() throws {
    let wire = "\u{FEFF}event: reset\r\ndata: {}\r\n\r\n: heartbeat\n\n"
      + "event: change\rdata: {\"kind\":\"comment\",\"id\":\"id\",\"operation\":\"upsert\"}\r\r"
    var decoder = RealtimeEventDecoder()
    var received: [RealtimeEvent] = []
    for byte in wire.utf8 {
      if let event = try decoder.accept(byte: byte) { received.append(event) }
    }
    XCTAssertEqual(received.count, 2)
    XCTAssertEqual(received.first, .reset)
    guard case .change(let change) = received.last else { return XCTFail("Missing change") }
    XCTAssertEqual(change.kind, "comment")
    XCTAssertEqual(change.id, "id")
  }

  func testResetAndSessionRevocationAreSeparateFromData() throws {
    var decoder = RealtimeEventDecoder()
    _ = try decoder.accept("event: reset")
    _ = try decoder.accept(#"data: {"reason":"overflow"}"#)
    XCTAssertEqual(try decoder.accept(""), .reset)
    _ = try decoder.accept("event: auth")
    _ = try decoder.accept(#"data: {"code":"session_expired"}"#)
    XCTAssertThrowsError(try decoder.accept("")) { error in
      XCTAssertEqual((error as? APIError)?.status, 401)
    }
    _ = try decoder.accept("event: future-event")
    _ = try decoder.accept("data: hello")
    XCTAssertNil(try decoder.accept(""))
  }

  func testOversizedFrameIsRejected() throws {
    var decoder = RealtimeEventDecoder()
    XCTAssertThrowsError(try decoder.accept("data: " + String(repeating: "x", count: 65_536)))
  }

  @MainActor func testCommittedCommentIsImmediatelyInsertedAndUpdatedWithoutDuplicates() {
    let model = CaseDetailModel()
    let first = CommentItem(id: "new", body: "Мой комментарий", createdAt: "2026-12-11T07:00:00Z")
    model.acceptCommitted(first)
    XCTAssertEqual(model.comments.map(\.id), ["new"])
    let edited = CommentItem(id: first.id, body: "Исправленный комментарий", createdAt: first.createdAt)
    model.acceptCommitted(edited)
    XCTAssertEqual(model.comments.count, 1)
    XCTAssertEqual(model.comments.first?.body, "Исправленный комментарий")
    let reply = CommentItem(replyTo: CommentQuote(id: "new", authorDisplayName: "А", body: first.body),
      isReply: true, id: "reply", body: "Ответ", createdAt: "2026-12-11T07:01:00Z")
    model.acceptCommitted(reply)
    XCTAssertEqual(model.thread.map(\.id), ["new", "reply"])
    XCTAssertEqual(model.thread.map(\.depth), [0, 1])
  }

  @MainActor func testSubscriberSurvivesInitialAccountSetupButEndsOnLogout() async {
    let store = RealtimeStore(api: APIClient())
    var events = store.events().makeAsyncIterator()
    let initial = await events.next()
    XCTAssertEqual(initial, .reset)
    store.configure(account: "account", city: nil, active: false)
    store.publish(RealtimeChange(kind: "case", id: "case", operation: "upsert"))
    let next = await events.next()
    guard case .change(let change) = next else { return XCTFail("Initial setup finished the observer") }
    XCTAssertEqual(change.id, "case")
    store.configure(account: nil, city: nil, active: false)
    let end = await events.next()
    XCTAssertNil(end)
  }
}
