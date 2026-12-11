import Observation
import SwiftUI
import UIKit
import UserNotifications

struct PushEventLink: Identifiable, Equatable {
  // Each tap owns a fresh navigation stack, including a repeated tap on one event.
  let id = UUID()
  let eventID: UUID
}

enum PushPresentationAction: Equatable {
  case wait, dismissCurrent, present(PushEventLink)
}

struct UnreadNotificationPoll: Decodable, Sendable {
  let count: Int
  let snapshotAt: String?
  let latest: NotificationItem?
}

struct ForegroundNoticeCursor {
  private var latestDate: Date?
  private var latestID = ""

  mutating func advance(to event: NotificationItem) -> Bool {
    guard let date = DateText.date(event.createdAt) else { return false }
    if let latestDate, date < latestDate || (date == latestDate && event.id <= latestID) { return false }
    latestDate = date
    latestID = event.id
    return true
  }
}

@Observable @MainActor
final class PushNotifications {
  static let shared = PushNotifications()
  var pending: PushEventLink?
  private(set) var waitingForPresentationDismissal = false
  private(set) var presentationRevision = 0

  func routePending(ready: Bool, active: Bool, blocked: Bool) -> PushPresentationAction {
    guard ready, active, let event = pending else { return .wait }
    if blocked {
      waitingForPresentationDismissal = true
      return .dismissCurrent
    }
    guard !waitingForPresentationDismissal else { return .wait }
    pending = nil
    return .present(event)
  }

  func presentationDismissed() {
    waitingForPresentationDismissal = false
    presentationRevision += 1
  }
  private(set) var permission: UNAuthorizationStatus = .notDetermined
  private(set) var serverAvailable: Bool?
  private(set) var error: String?
  private(set) var registered = false
  private(set) var banner: NotificationItem?
  private var previewCursor = ForegroundNoticeCursor()
  var quietScreen = false {
    didSet { if quietScreen { banner = nil } }
  }
  var openChats: Set<String> = [] {
    didSet { if !openChats.isEmpty { banner = nil } }
  }
  private var accountID: String?
  private var bindingTask: Task<Void, Never>?
  private let center = UNUserNotificationCenter.current()
  private let environment =
    Bundle.main.object(forInfoDictionaryKey: "APNS_ENVIRONMENT") as? String == "production"
    ? "production" : "sandbox"

  private var deviceID: String {
    if let stored = UserDefaults.standard.string(forKey: "deviceID") { return stored }
    let id = UUID().uuidString
    UserDefaults.standard.set(id, forKey: "deviceID")
    return id
  }

  func beginActiveSession() {
    previewCursor = ForegroundNoticeCursor()
    banner = nil
  }

  func receivePreview(_ event: NotificationItem) {
    guard previewCursor.advance(to: event), accountID != nil, !quietScreen, openChats.isEmpty else { return }
    // Once permission is granted, iOS owns foreground presentation as well.
    if AppConfiguration.pushEnabled && serverAvailable == true && registered
      && [.authorized, .provisional, .ephemeral].contains(permission) { return }
    banner = event
  }

  var acceptsSystemBanner: Bool { accountID != nil && !quietScreen && openChats.isEmpty }

  func dismissBanner() { banner = nil }

  func synchronize(account: String?) async {
    if account != accountID {
      if accountID != nil {
        bindingTask?.cancel()
        UIApplication.shared.unregisterForRemoteNotifications()
        center.removeAllDeliveredNotifications()
        pending = nil
        waitingForPresentationDismissal = false
      }
      beginActiveSession()
      accountID = account
      serverAvailable = nil
      registered = false
      error = nil
    }
    guard let account, AppConfiguration.pushEnabled else { return }
    let settings = await center.notificationSettings()
    guard account == accountID, !Task.isCancelled else { return }
    permission = settings.authorizationStatus
    do {
      let status: Record = try await APIClient.shared.request(
        "/me/devices/status", query: ["environment": environment])
      guard account == accountID, !Task.isCancelled else { return }
      serverAvailable = status.values.bool("available")
      error = nil
      if permission == .denied, UserDefaults.standard.bool(forKey: "pushDeviceRegistered") {
        let _: EmptyResponse = try await APIClient.shared.request("/me/devices/\(deviceID)", method: "DELETE")
        guard account == accountID else { return }
        UserDefaults.standard.removeObject(forKey: "pushDeviceRegistered")
        registered = false
      } else if serverAvailable == true && [.authorized, .provisional, .ephemeral].contains(permission) {
        UIApplication.shared.registerForRemoteNotifications()
      }
    } catch {
      guard account == accountID, !Task.isCancelled else { return }
      serverAvailable = nil
      self.error = userMessage(error)
    }
  }

  func authorizationStatus() async -> UNAuthorizationStatus {
    let status = await center.notificationSettings().authorizationStatus
    permission = status
    return status
  }

  func requestPermission() async {
    do {
      _ = try await center.requestAuthorization(options: [.alert, .sound, .badge])
      _ = await authorizationStatus()
      if let accountID { await synchronize(account: accountID) }
    } catch { self.error = userMessage(error) }
  }

  func bind(_ data: Data) {
    guard AppConfiguration.pushEnabled, let accountID, serverAvailable == true else { return }
    let token = data.map { String(format: "%02x", $0) }.joined()
    bindingTask?.cancel()
    bindingTask = Task {
      do {
        let _: EmptyResponse = try await APIClient.shared.request(
          "/me/devices/\(deviceID)", method: "PUT",
          body: ["token": .string(token), "environment": .string(environment)])
        guard self.accountID == accountID, !Task.isCancelled else { return }
        registered = true
        error = nil
        UserDefaults.standard.set(true, forKey: "pushDeviceRegistered")
      } catch {
        guard self.accountID == accountID, !Task.isCancelled else { return }
        registered = false
        self.error = userMessage(error)
      }
    }
  }

  func registrationFailed() {
    registered = false
    error = "Не удалось подключить этот iPhone к уведомлениям."
  }
}

private enum SystemNotificationRoute: Sendable {
  case local(NearbyAlertLink), remote(UUID)

  init?(_ notification: UNNotification) {
    let request = notification.request
    if !(request.trigger is UNPushNotificationTrigger), let link = NearbyAlertLink(identifier: request.identifier) {
      self = .local(link)
    } else if let raw = request.content.userInfo["event_id"] as? String, let id = UUID(uuidString: raw) {
      self = .remote(id)
    } else {
      return nil
    }
  }
}

@MainActor
final class PushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    return true
  }

  func application(
    _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    PushNotifications.shared.bind(deviceToken)
  }

  func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    PushNotifications.shared.registrationFailed()
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completion: @escaping @Sendable (UNNotificationPresentationOptions) -> Void
  ) {
    let route = SystemNotificationRoute(notification)
    Task { @MainActor in
      let show = switch route {
      case .local(let link): NearbyRecommendations.shared.accepts(link.account)
      case .remote: PushNotifications.shared.acceptsSystemBanner
      case nil: false
      }
      completion(show ? [.banner, .list, .sound] : [])
    }
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completion: @escaping @Sendable () -> Void
  ) {
    let route = response.actionIdentifier == UNNotificationDefaultActionIdentifier
      ? SystemNotificationRoute(response.notification) : nil
    // A cold-launch completion can synchronously enter UIKit state restoration.
    Task { @MainActor in
      defer { completion() }
      switch route {
      case .local(let link): NearbyRecommendations.shared.receive(link)
      case .remote(let id): PushNotifications.shared.pending = PushEventLink(eventID: id)
      case nil: break
      }
    }
  }
}

struct PushEvents: ViewModifier {
  let state: AppState
  @Environment(\.scenePhase) private var phase
  @State private var presented: PushEventLink?
  private let push = PushNotifications.shared
  private var account: String? {
    guard !state.restoring, !state.awaitingSession, state.scope == "product",
          !state.needsTerms, state.user?.status == "active" else { return nil }
    return state.user?.id
  }

  func body(content: Content) -> some View {
    content
      .task(id: "\(account ?? "")/\(phase == .active)/\(state.restoring)/\(state.awaitingSession)/\(state.user?.id ?? "")") {
        guard phase == .active, !state.restoring, !state.awaitingSession else { return }
        // Terms/onboarding can temporarily block navigation without signing out.
        if account != nil || state.user == nil { await push.synchronize(account: account) }
      }
      .onChange(of: "\(phase == .active)/\(account ?? "")/\(push.pending?.id.uuidString ?? "")/\(state.composerPresented)/\(state.linkedCase != nil)/\(push.presentationRevision)", initial: true) {
        guard account != nil else { presented = nil; return }
        switch push.routePending(ready: account != nil, active: phase == .active,
                                 blocked: state.composerPresented || state.linkedCase != nil) {
        case .wait: break
        case .dismissCurrent:
          state.composerPresented = false
          state.linkedCase = nil
        case .present(let event):
          state.selectedTab = .inbox
          presented = event
        }
      }
      .onChange(of: state.selectedTab == .inbox || state.composerPresented || state.linkedCase != nil || presented != nil, initial: true) {
        push.quietScreen = state.selectedTab == .inbox || state.composerPresented || state.linkedCase != nil || presented != nil
      }
      .overlay(alignment: .top) {
        if let banner = push.banner, account != nil, phase == .active {
          Button {
            if let id = UUID(uuidString: banner.id) { push.pending = PushEventLink(eventID: id) }
            push.dismissBanner()
          } label: {
            HStack(spacing: 12) {
              Image(systemName: "bell.fill").foregroundStyle(.tint)
              Text(banner.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(2)
              Spacer()
              Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16).frame(minHeight: 48)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
          }
          .buttonStyle(.plain).padding(.horizontal, 12)
          .accessibilityHint("Открыть уведомление")
          .task(id: banner.id) {
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            push.dismissBanner()
          }
        }
      }
      .sheet(item: $presented) { link in
        NavigationStack {
          PushDestination(link: link).toolbar {
            RoundToolbarItem(placement: .cancellationAction) {
              ToolbarIconButton(label: "Закрыть") { presented = nil }
            }
          }
        }.id(link.id)
      }
  }
}

private struct PushDestination: View {
  let link: PushEventLink
  @State private var event: NotificationItem?
  @State private var error: String?
  @Environment(AppState.self) private var state

  var body: some View {
    Group {
      if let event { NotificationDestination(event: event) }
      else if let error { ErrorNotice(message: error) { Task { await load() } }.padding() }
      else { ProgressView() }
    }.task(id: link.id) { await load() }
  }

  private func load() async {
    event = nil
    error = nil
    do {
      let value: NotificationItem = try await state.api.request("/notifications/\(link.eventID.uuidString)")
      try Task.checkCancellation()
      event = value
    } catch { if !Task.isCancelled { self.error = userMessage(error) } }
  }
}
