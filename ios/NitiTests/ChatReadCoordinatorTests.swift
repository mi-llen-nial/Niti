import XCTest
@testable import Niti

@MainActor final class ChatReadCoordinatorTests: XCTestCase {
  func testVisibleBoundaryAdvancesWhilePreviousRequestIsInFlight() async throws {
    var requests: [(String, Int)] = []
    var releaseFirst: CheckedContinuation<Void, Never>?
    let firstStarted = expectation(description: "First visible boundary sent")
    let drained = expectation(description: "Latest visible boundary confirmed")
    let tracker = ChatReadCoordinator(settleDelay: .zero) { id, seq in
      requests.append((id, seq))
      if seq == 3 {
        firstStarted.fulfill()
        await withCheckedContinuation { releaseFirst = $0 }
      }
    }
    tracker.didAdvance = { drained.fulfill() }
    tracker.update(visible: ["context": 3], active: true)
    await fulfillment(of: [firstStarted], timeout: 2)
    tracker.update(visible: ["context": 7], active: true)
    releaseFirst?.resume()
    await fulfillment(of: [drained], timeout: 2)
    XCTAssertEqual(requests.map(\.1), [3, 7])
    XCTAssertEqual(tracker.confirmed["context"], 7)
    tracker.update(visible: ["context": 7], active: true)
    await Task.yield()
    XCTAssertEqual(requests.count, 2)
  }

  func testVisibleBoundaryAdvancingDuringMetadataRefreshIsNotLost() async throws {
    var requests: [Int] = []
    var releaseRefresh: CheckedContinuation<Void, Never>?
    let refreshing = expectation(description: "Metadata refresh began")
    let drained = expectation(description: "Latest viewport was acknowledged")
    let tracker = ChatReadCoordinator(settleDelay: .zero) { _, seq in requests.append(seq) }
    tracker.didAdvance = {
      if requests.count == 1 {
        refreshing.fulfill()
        await withCheckedContinuation { releaseRefresh = $0 }
      } else { drained.fulfill() }
    }
    tracker.update(visible: ["context": 2], active: true)
    await fulfillment(of: [refreshing], timeout: 2)
    tracker.update(visible: ["context": 5], active: true)
    releaseRefresh?.resume()
    await fulfillment(of: [drained], timeout: 2)
    XCTAssertEqual(requests, [2, 5])
  }

  func testBackgroundAndCoveredChatNeverAcknowledgeVisibleRows() async throws {
    var calls = 0
    let tracker = ChatReadCoordinator(settleDelay: .milliseconds(40)) { _, _ in calls += 1 }
    tracker.update(visible: ["context": 4], active: true)
    tracker.update(visible: ["context": 4], active: false)
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(calls, 0)
    XCTAssertTrue(tracker.confirmed.isEmpty)
    let read = expectation(description: "Foreground view sends receipt")
    tracker.didAdvance = { read.fulfill() }
    tracker.update(visible: ["context": 4], active: true)
    await fulfillment(of: [read], timeout: 2)
    XCTAssertEqual(calls, 1)
  }

  func testReconciledServerBoundariesStayMonotonicAcrossContexts() async throws {
    var requests: [(String, Int)] = []
    let read = expectation(description: "Only unseen context acknowledged")
    let tracker = ChatReadCoordinator(settleDelay: .zero) { id, seq in requests.append((id, seq)) }
    tracker.reconcile(["first": 9, "second": 1])
    tracker.reconcile(["first": 2])
    tracker.didAdvance = { read.fulfill() }
    tracker.update(visible: ["first": 7, "second": 5], active: true)
    await fulfillment(of: [read], timeout: 2)
    XCTAssertEqual(requests.map(\.0), ["second"])
    XCTAssertEqual(requests.map(\.1), [5])
    XCTAssertEqual(tracker.confirmed, ["first": 9, "second": 5])
  }

  func testFailedReceiptRetriesOnNextEntityInvalidation() async throws {
    enum Failure: Error { case offline }
    var attempts = 0
    let failed = expectation(description: "First request failed")
    let read = expectation(description: "Retry accepted")
    let tracker = ChatReadCoordinator(settleDelay: .zero) { _, _ in
      attempts += 1
      if attempts == 1 { failed.fulfill(); throw Failure.offline }
    }
    tracker.didAdvance = { read.fulfill() }
    tracker.update(visible: ["context": 2], active: true)
    await fulfillment(of: [failed], timeout: 2)
    await Task.yield()
    tracker.update(visible: ["context": 2], active: true)
    await fulfillment(of: [read], timeout: 2)
    XCTAssertEqual(attempts, 2)
    XCTAssertEqual(tracker.confirmed["context"], 2)
  }
}
