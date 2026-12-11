import XCTest

@testable import Niti

final class AppUpdateTests: XCTestCase {
  @MainActor func testOptionalAndRequiredUpdateLifecycle() throws {
    let suite = "niti.update.test.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = AppUpdateState(defaults: defaults)
    let url = try XCTUnwrap(URL(string: "https://testflight.apple.com/join/Test1234"))
    let now = Date.now
    func policy(_ mode: IOSUpdatePolicy.Mode, _ build: Int = 8) -> IOSUpdatePolicy {
      .init(mode: mode, version: "1.0.0", build: build, url: url)
    }
    state.accept(policy(.optional), channel: .testflight)
    XCTAssertEqual(state.prompt?.build, 8)
    state.postpone()
    XCTAssertNil(state.prompt)
    let relaunched = AppUpdateState(defaults: defaults)
    relaunched.accept(policy(.optional), channel: .testflight)
    XCTAssertNil(relaunched.prompt)
    relaunched.accept(policy(.optional, 9), channel: .testflight)
    XCTAssertEqual(relaunched.prompt?.build, 9)
    state.accept(policy(.required), channel: .testflight, now: now)
    state.postpone()
    XCTAssertEqual(state.prompt?.required, true)
    state.expireIfOffline(now: now.addingTimeInterval(599))
    XCTAssertNotNil(state.prompt)
    state.expireIfOffline(now: now.addingTimeInterval(600))
    XCTAssertNil(state.prompt)
    state.accept(policy(.required), channel: .testflight)
    state.accept(policy(.off), channel: .testflight)
    XCTAssertNil(state.prompt)
  }

  func testInstallLinksAreRestrictedToTheReleaseChannel() throws {
    let store = try XCTUnwrap(URL(string: "https://apps.apple.com/app/id6836439668"))
    XCTAssertTrue(ReleaseChannel.appStore.allows(store))
    XCTAssertFalse(ReleaseChannel.testflight.allows(store))
    for link in ["https://testflight.apple.com/join/Test1234?external=1",
                 "https://testflight.apple.com.example.org/join/Test1234",
                 "https://apps.apple.com/app/id42"] {
      let url = try XCTUnwrap(URL(string: link))
      XCTAssertFalse(ReleaseChannel.appStore.allows(url))
      XCTAssertFalse(ReleaseChannel.testflight.allows(url))
    }
  }
}

