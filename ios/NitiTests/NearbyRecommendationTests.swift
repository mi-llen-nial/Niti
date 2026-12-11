import CoreLocation
import UserNotifications
import XCTest
@testable import Niti

final class NearbyRecommendationTests: XCTestCase {
  let owner = "48a73766-e650-44dd-af93-57c8b82b31c0"
  let now = Date(timeIntervalSince1970: 1_790_000_000)

  private func listing() throws -> CaseItem {
    let values: [String: Any] = [
      "id": "f37c6ff6-4f03-4529-afda-c71364a2e212", "publicNumber": 20,
      "category": "lost", "lostDirection": "lost", "story": "Ключи", "placeLabel": "У парка",
      "occurredLabel": "Утром", "districtId": "d", "lifecycle": "open",
      "moderationStatus": "published", "isMine": false, "authorDisplayName": "Тест",
      "createdAt": now.ISO8601Format(), "version": 1, "latitude": 43.25, "longitude": 76.9,
    ]
    return try JSONDecoder().decode(CaseItem.self, from: JSONSerialization.data(withJSONObject: values))
  }

  func testOnlyRecentOpenPublicLossesFromSomeoneElse() throws {
    var item = try listing()
    XCTAssertNotNil(NearbyLoss(item, now: now))
    XCTAssertNil(NearbyLoss(item, now: now.addingTimeInterval(NearbyLoss.lifetime)))
    XCTAssertNil(NearbyLoss(item, now: now.addingTimeInterval(-10)))
    item.isMine = true
    XCTAssertNil(NearbyLoss(item, now: now))
    item.isMine = false
    item.lostDirection = "found"
    XCTAssertNil(NearbyLoss(item, now: now))
    item.lostDirection = "lost"
    item.lifecycle = "solved"
    XCTAssertNil(NearbyLoss(item, now: now))
    item.lifecycle = "open"
    item.moderationStatus = "removed"
    XCTAssertNil(NearbyLoss(item, now: now))
    item.moderationStatus = "published"
    item.latitude = 91
    XCTAssertNil(NearbyLoss(item, now: now))
    item.latitude = nil
    XCTAssertNil(NearbyLoss(item, now: now))
  }

  func testOneShotEntryAndAccountSpecificDestination() throws {
    let loss = try XCTUnwrap(NearbyLoss(try listing(), now: now))
    let request = loss.request(account: owner, arrived: false)
    let location = try XCTUnwrap(request.trigger as? UNLocationNotificationTrigger)
    let region = try XCTUnwrap(location.region as? CLCircularRegion)
    XCTAssertFalse(location.repeats)
    XCTAssertTrue(region.notifyOnEntry)
    XCTAssertFalse(region.notifyOnExit)
    XCTAssertEqual(region.radius, NearbyLoss.radius)
    XCTAssertEqual(region.center.longitude, 76.9, accuracy: 0.001)
    XCTAssertEqual(NearbyAlertLink(identifier: request.identifier), NearbyAlertLink(account: owner, listing: loss.id))
    XCTAssertNil(NearbyAlertLink(identifier: loss.id))
    XCTAssertNil(NearbyAlertLink(identifier: "niti.local.lost.someone.case"))
    XCTAssertNil(loss.request(account: owner, arrived: true).trigger)
    XCTAssertEqual(request.content.userInfo["expires_at"] as? Double, loss.expiry.timeIntervalSince1970)
  }

  func testDeliveredListingIsSuppressedEvenAfterDismissalAndPendingCancellationCanRearm() throws {
    let loss = try XCTUnwrap(NearbyLoss(try listing(), now: now))
    var history = NearbyAlertHistory(issued: ["stale": now.timeIntervalSince1970], now: now)
    XCTAssertTrue(history.issued.isEmpty)
    history.record(loss)
    XCTAssertTrue(history.canMonitor(loss.id, pending: [loss.id]))
    let restored = NearbyAlertHistory(issued: history.issued, now: now)
    XCTAssertFalse(restored.canMonitor(loss.id, pending: []))
    history.cancelPending([loss.id])
    XCTAssertTrue(history.canMonitor(loss.id, pending: []))
  }
}
