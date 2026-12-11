import CoreLocation
import Observation
import SwiftUI
import UserNotifications

struct NearbyAlertLink: Equatable, Sendable {
  let account: String
  let listing: String
  static let prefix = "niti.local.lost."
  var identifier: String { Self.prefix + account + "." + listing }

  init(account: String, listing: String) {
    self.account = account.lowercased()
    self.listing = listing.lowercased()
  }

  init?(identifier: String) {
    guard identifier.hasPrefix(Self.prefix) else { return nil }
    let parts = identifier.dropFirst(Self.prefix.count).split(separator: ".")
    guard parts.count == 2, parts.allSatisfy({ UUID(uuidString: String($0)) != nil }) else { return nil }
    self.init(account: String(parts[0]), listing: String(parts[1]))
  }
}

struct NearbyLoss {
  static let radius: Double = 350
  static let capacity = 10
  static let lifetime: TimeInterval = 14 * 86400
  let id: String
  let center: CLLocationCoordinate2D
  let expiry: Date

  init?(_ item: CaseItem, now: Date) {
    guard item.category == "lost", item.lostDirection == "lost", !item.isMine, item.canInteract,
          UUID(uuidString: item.id) != nil,
          let date = DateText.date(item.publishedAt ?? item.createdAt), date <= now,
          date.addingTimeInterval(Self.lifetime) > now,
          let lat = item.latitude, let lon = item.longitude else { return nil }
    let point = CLLocationCoordinate2D(latitude: lat, longitude: lon)
    guard CLLocationCoordinate2DIsValid(point) else { return nil }
    id = item.id.lowercased()
    center = point
    expiry = date.addingTimeInterval(Self.lifetime)
  }

  func distance(from position: CLLocationCoordinate2D) -> Double {
    CLLocation(latitude: center.latitude, longitude: center.longitude).distance(
      from: CLLocation(latitude: position.latitude, longitude: position.longitude))
  }

  func request(account: String, arrived: Bool) -> UNNotificationRequest {
    let key = NearbyAlertLink(account: account, listing: id).identifier
    let content = UNMutableNotificationContent()
    content.title = "Поблизости сообщили о пропаже"
    content.body = "Откройте объявление. Возможно, вы что-то заметили."
    content.sound = .default
    content.threadIdentifier = "niti.nearby"
    content.userInfo = ["expires_at": expiry.timeIntervalSince1970]
    let region = CLCircularRegion(center: center, radius: Self.radius, identifier: key)
    region.notifyOnEntry = true
    region.notifyOnExit = false
    return UNNotificationRequest(identifier: key, content: content,
      trigger: arrived ? nil : UNLocationNotificationTrigger(region: region, repeats: false))
  }
}

// Records only identifiers and their expiry. A delivered or dismissed listing is never rearmed.
struct NearbyAlertHistory {
  private(set) var issued: [String: Double]

  init(issued: [String: Double], now: Date) {
    self.issued = issued.filter { $0.value > now.timeIntervalSince1970 }
  }

  func canMonitor(_ id: String, pending: Set<String>) -> Bool { pending.contains(id) || issued[id] == nil }
  mutating func record(_ loss: NearbyLoss) { issued[loss.id] = loss.expiry.timeIntervalSince1970 }
  mutating func cancelPending(_ ids: Set<String>) { for id in ids { issued[id] = nil } }
}

@MainActor @Observable
final class NearbyRecommendations {
  static let shared = NearbyRecommendations()
  let location = LocationStore()
  private(set) var account: String?
  private(set) var enabled = false
  private(set) var permission: UNAuthorizationStatus = .notDetermined
  private(set) var issue: String?
  private(set) var pending: NearbyAlertLink?
  private let center = UNUserNotificationCenter.current()
  private let defaults = UserDefaults.standard
  @ObservationIgnored private var work: Task<Void, Never>?
  private func setting(_ account: String) -> String { "niti.nearby.enabled." + account }
  private func history(_ account: String) -> String { "niti.nearby.issued." + account }

  func selectAccount(_ id: String?) {
    account = id?.lowercased()
    enabled = account.map { defaults.bool(forKey: setting($0)) } ?? false
    if let pending, pending.account != account { self.pending = nil }
    issue = nil
    enqueue { [weak self] in await self?.prune() }
  }

  func setEnabled(_ value: Bool, account id: String) {
    guard id.lowercased() == account, let account else { return }
    defaults.set(value, forKey: setting(account))
    enabled = value
    issue = nil
    if !value { pending = nil }
    enqueue { [weak self] in
      guard let self else { return }
      await self.prune()
      guard value, self.accepts(account) else { return }
      do {
        self.permission = try await self.center.requestAuthorization(options: [.alert, .sound, .badge])
          ? (await self.center.notificationSettings()).authorizationStatus : .denied
        guard !Task.isCancelled, self.accepts(account), self.canNotify else { return }
        self.location.requestCoordinate(allowPrompt: true)
      } catch { self.issue = "Не удалось запросить разрешение на уведомления." }
    }
  }

  private var canNotify: Bool { [.authorized, .provisional, .ephemeral].contains(permission) }
  func accepts(_ id: String) -> Bool { enabled && id.lowercased() == account }

  func receive(_ link: NearbyAlertLink) { pending = link }
  func consume(_ link: NearbyAlertLink) { if pending == link { pending = nil } }

  // Serialize changes across setting toggles, account switches and pending system requests.
  private func enqueue(_ action: @escaping @MainActor () async -> Void) {
    let previous = work
    previous?.cancel()
    work = Task {
      await previous?.value
      guard !Task.isCancelled else { return }
      await action()
    }
  }

  func refreshPermissionsAndLocation() async {
    permission = (await center.notificationSettings()).authorizationStatus
    guard !Task.isCancelled, enabled else { return }
    if canNotify && location.authorized && location.fullAccuracy {
      enqueue { [weak self] in await self?.prune() }
      location.requestCoordinate(allowPrompt: false)
    } else if permission == .denied || location.denied || (location.authorized && !location.fullAccuracy) {
      enqueue { [weak self] in await self?.prune(removeCurrent: true) }
    }
  }

  // Always expire outdated requests, including when offline or unable to obtain a location.
  private func prune(removeCurrent: Bool = false) async {
    let scheduled = await center.pendingNotificationRequests()
    let delivered = await center.deliveredNotifications()
    guard !Task.isCancelled else { return }
    let now = Date.now.timeIntervalSince1970
    func obsolete(_ request: UNNotificationRequest) -> Bool {
      guard let link = NearbyAlertLink(identifier: request.identifier) else { return false }
      let expiry = request.content.userInfo["expires_at"] as? Double ?? 0
      return removeCurrent || !accepts(link.account) || expiry <= now
    }
    let expired = scheduled.filter { obsolete($0) }
    for (owner, requests) in Dictionary(grouping: expired, by: { NearbyAlertLink(identifier: $0.identifier)!.account }) {
      var values = defaults.dictionary(forKey: history(owner)) as? [String: Double] ?? [:]
      for request in requests {
        if let link = NearbyAlertLink(identifier: request.identifier) { values[link.listing] = nil }
      }
      defaults.set(values, forKey: history(owner))
    }
    center.removePendingNotificationRequests(withIdentifiers: expired.map(\.identifier))
    center.removeDeliveredNotifications(withIdentifiers: delivered.filter { obsolete($0.request) }.map(\.request.identifier))
  }

  func update(at position: CLLocationCoordinate2D, api: APIClient) {
    guard let account, accepts(account), canNotify, location.authorized, location.fullAccuracy else { return }
    enqueue { [weak self] in
      guard let self else { return }
      await self.prune()
      guard !Task.isCancelled, self.accepts(account) else { return }
      do {
        try await self.schedule(account: account, position: position, api: api)
        if !Task.isCancelled { self.issue = nil }
      } catch {
        if !Task.isCancelled && self.accepts(account) { self.issue = "Не удалось обновить места пропаж." }
      }
    }
  }

  private func schedule(account: String, position: CLLocationCoordinate2D, api: APIClient) async throws {
    let now = Date.now
    let requests = await center.pendingNotificationRequests()
    let own = requests.compactMap { request -> NearbyAlertLink? in
      guard let link = NearbyAlertLink(identifier: request.identifier), link.account == account else { return nil }
      return link
    }
    let outstanding = Set(own.map(\.listing))
    let existing = Dictionary(uniqueKeysWithValues: requests.map { ($0.identifier, $0) })
    var log = NearbyAlertHistory(issued: defaults.dictionary(forKey: history(account)) as? [String: Double] ?? [:], now: now)
    // Only the approximate area leaves this device. Exact distance to the public map pin is computed locally.
    func coarse(_ value: Double) -> String { String((value * 100).rounded() / 100) }
    var query = ["lat": coarse(position.latitude), "lon": coarse(position.longitude),
                 "radius_m": "5000", "category": "lost", "lost_alerts": "true", "limit": "50"]
    var matches = [NearbyLoss]()
    var seen = Set<String>()
    var pages = 0
    repeat {
      try Task.checkCancellation()
      let page = try await ProductRepository(api: api).cases(query: query, collection: "/cases/nearby")
      for item in page.items {
        guard let loss = NearbyLoss(item, now: now), log.canMonitor(loss.id, pending: outstanding),
              loss.distance(from: position) <= 5000, seen.insert(loss.id).inserted else { continue }
        matches.append(loss)
      }
      query["cursor"] = page.hasMore ? page.nextCursor : nil
      pages += 1
    } while matches.count < NearbyLoss.capacity && query["cursor"] != nil && pages < 4

    try Task.checkCancellation()
    guard accepts(account) else { return }
    let nearest = matches.sorted { $0.distance(from: position) < $1.distance(from: position) }.prefix(NearbyLoss.capacity)
    let remove = outstanding.subtracting(nearest.map(\.id))
    center.removePendingNotificationRequests(withIdentifiers: own.filter { remove.contains($0.listing) }.map(\.identifier))
    log.cancelPending(remove)
    defaults.set(log.issued, forKey: history(account))
    var immediate = false
    for loss in nearest {
      try Task.checkCancellation()
      let key = NearbyAlertLink(account: account, listing: loss.id).identifier
      if let request = existing[key] {
        guard let trigger = request.trigger as? UNLocationNotificationTrigger,
              let region = trigger.region as? CLCircularRegion else { continue }
        let samePin = region.center.latitude == loss.center.latitude && region.center.longitude == loss.center.longitude
        if samePin && request.content.userInfo["expires_at"] as? Double == loss.expiry.timeIntervalSince1970 { continue }
      }
      let arrived = !immediate && loss.distance(from: position) <= NearbyLoss.radius
      let request = loss.request(account: account, arrived: arrived)
      try await center.add(request)
      log.record(loss)
      defaults.set(log.issued, forKey: history(account))
      immediate = immediate || arrived
    }
  }
}

struct NearbyRecommendationSettings: View {
  let account: String?
  private let nearby = NearbyRecommendations.shared
  @Environment(\.openURL) private var openURL

  var body: some View {
    if let account {
      Toggle("Пропажи рядом", isOn: Binding(get: { nearby.accepts(account) }, set: {
        nearby.setEnabled($0, account: account)
      }))
      if nearby.accepts(account) {
        if nearby.permission == .denied {
          Button("Открыть настройки уведомлений") {
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
          }
        } else if nearby.location.denied || (nearby.location.authorized && !nearby.location.fullAccuracy) {
          Button("Включить точную геопозицию в Настройках") {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
          }
        } else if nearby.location.authorization == .notDetermined && nearby.permission != .notDetermined {
          Button("Разрешить геопозицию") { nearby.location.requestCoordinate(allowPrompt: true) }
        } else if nearby.location.unavailable {
          Text("Не удалось определить ваше местоположение.").font(.footnote).foregroundStyle(.secondary)
        } else if let issue = nearby.issue {
          Text(issue).font(.footnote).foregroundStyle(.secondary)
        }
      }
    }
  }
}

struct NearbyRecommendationEvents: ViewModifier {
  let state: AppState
  private let nearby = NearbyRecommendations.shared
  @Environment(\.scenePhase) private var phase
  private var sessionReady: Bool { !state.restoring && !state.awaitingSession }
  private var account: String? {
    guard sessionReady, !state.needsTerms, state.scope == "product", state.user?.status == "active" else { return nil }
    return state.user?.id.lowercased()
  }

  func body(content: Content) -> some View {
    content
      .onChange(of: "\(sessionReady)/\(account ?? "")", initial: true) {
        if sessionReady { nearby.selectAccount(account) }
      }
      .task(id: "\(phase == .active)/\(account ?? "")/\(nearby.enabled)/\(nearby.location.authorization.rawValue)/\(nearby.location.fullAccuracy)") {
        guard phase == .active, account != nil, nearby.enabled else { return }
        repeat {
          await nearby.refreshPermissionsAndLocation()
          do { try await Task.sleep(for: .seconds(600)) } catch { return }
        } while !Task.isCancelled
      }
      .onChange(of: nearby.location.updates) {
        if phase == .active, let pos = nearby.location.coordinate { nearby.update(at: pos, api: state.api) }
      }
      .task(id: "\(phase == .active)/\(sessionReady)/\(account ?? "")/\(nearby.pending?.identifier ?? "")/\(state.composerPresented)/\(state.linkedCase != nil)") {
        guard sessionReady, phase == .active, let link = nearby.pending else { return }
        guard link.account == account, nearby.accepts(link.account) else { nearby.consume(link); return }
        guard !state.composerPresented, state.linkedCase == nil else { return }
        do {
          let item = try await ProductRepository(api: state.api).caseDetail(link.listing)
          guard !Task.isCancelled, nearby.pending == link, nearby.accepts(link.account) else { return }
          nearby.consume(link)
          if NearbyLoss(item, now: .now) != nil { state.linkedCase = CaseRoute(id: item.id) }
          else { state.error = "Это объявление больше не актуально." }
        } catch {
          guard !Task.isCancelled, nearby.pending == link, nearby.accepts(link.account) else { return }
          nearby.consume(link)
          state.error = userMessage(error)
        }
      }
  }
}
