import Observation
import SwiftUI
import UserNotifications

@MainActor @Observable final class AppState {
  var user: User?
  var scope = ""
  var currentTermsVersion = "2026-11-18"
  var needsTerms: Bool {
    user?.onboardingCompleted == true && user?.termsVersion != currentTermsVersion
      && scope == "product"
  }
  var restoring = true
  var awaitingSession = false
  var startupLoading = false
  var startupError: String?
  var error: String?
  var cities: [CatalogItem] = []
  var districts: [CatalogItem] = []
  var selectedTab = AppTab.feed
  var unreadCount = 0
  var composerPresented = false
  var createdCaseID: String?
  var deletionReceipt: String?
  var pendingURL: URL?
  var linkedCase: CaseRoute?
  var theme = UserDefaults.standard.string(forKey: "theme") ?? "system"
  private var epoch = 0
  let api: APIClient
  let auth: AuthRepository
  let live: RealtimeStore
  private let accountCacheKey: String
  private let deletionReceiptKey: String
  private let startupWait: Duration
  @ObservationIgnored private var restoreTask: Task<Void, Never>?
  @ObservationIgnored private var restoredTokens: AuthTokens?
  @ObservationIgnored private var startupDeadline: Task<Void, Never>?
  @ObservationIgnored private var sessionDetailsTask: Task<Void, Never>?
  init(
    api: APIClient = .shared, accountCacheKey: String = "account",
    deletionReceiptKey: String = "deletion-receipt", startupWait: Duration = .seconds(6)
  ) {
    self.api = api
    self.auth = AuthRepository(api: api)
    self.live = RealtimeStore(api: api)
    self.accountCacheKey = accountCacheKey
    self.deletionReceiptKey = deletionReceiptKey
    self.startupWait = startupWait
  }
  var colorScheme: ColorScheme? { theme == "dark" ? .dark : theme == "light" ? .light : nil }
  func restore() async {
    #if DEBUG
      if restoring && ProcessInfo.processInfo.arguments.contains("-ui-testing-reset-session") {
        try? await clearLocal()
      }
    #endif
    if !restoring && !awaitingSession && user != nil { return }
    if restoreTask != nil {
      showStartupProgress()
      return
    }
    let start = epoch
    deletionReceipt = try? KeychainStore.read(account: deletionReceiptKey)
    if deletionReceipt != nil {
      restoring = false
      return
    }
    do {
      let saved = try await api.prepareRestore()
      guard start == epoch else { return }
      if restoreTask != nil { return }
      guard saved else {
        restoring = false
        awaitingSession = false
        return
      }
      // A saved identity does not grant access until the session is verified.
      if user == nil { user = CacheStore.load(User.self, key: accountCacheKey) }
      awaitingSession = true
      restoring = false
      showStartupProgress()
      restoreTask = Task { [weak self] in await self?.completeRestore(epoch: start) }
    } catch {
      guard start == epoch else { return }
      restoring = false
      awaitingSession = true
      startupLoading = false
      startupError = userMessage(error)
    }
  }
  private func showStartupProgress() {
    startupDeadline?.cancel()
    startupLoading = true
    startupError = nil
    let start = epoch
    startupDeadline = Task { [weak self, startupWait] in
      do { try await Task.sleep(for: startupWait) } catch { return }
      guard let self, start == self.epoch, self.awaitingSession else { return }
      self.startupLoading = false
    }
  }
  private func completeRestore(epoch start: Int) async {
    do {
      let restored: AuthTokens?
      if let restoredTokens {
        restored = restoredTokens
      } else {
        restored = try await api.restore()
      }
      guard start == epoch else { return }
      guard let tokens = restored else {
        resetLocalState()
        return
      }
      restoredTokens = tokens
      user = tokens.user
      scope = tokens.scope
      CacheStore.save(tokens.user, key: accountCacheKey)
      // The refresh response has the accepted terms version; /session supplies
      // the current policy. Only these two auth calls gate writable product UI.
      let snapshot = try await auth.session()
      guard start == epoch else { return }
      applySession(snapshot)
      awaitingSession = false
      startupLoading = false
      startupError = nil
      startupDeadline?.cancel()
      restoreTask = nil
      loadSessionDetails()
    } catch {
      guard start == epoch else { return }
      restoreTask = nil
      startupDeadline?.cancel()
      startupLoading = false
      if (error as? APIError)?.status == 401 {
        // APIClient already invalidated the matching generation. Do not clear a
        // newer token installed by a concurrent sign-in.
        resetLocalState()
        self.error = "Войдите снова"
      } else if (error as? APIError)?.code != "cancelled" && !(error is CancellationError) {
        startupError = userMessage(error)
      }
    }
  }
  func signedIn(_ tokens: AuthTokens) async {
    epoch += 1
    restoreTask?.cancel()
    restoreTask = nil
    startupDeadline?.cancel()
    user = tokens.user
    scope = tokens.scope
    restoring = false
    awaitingSession = true
    startupError = nil
    error = nil
    restoredTokens = tokens
    CacheStore.save(tokens.user, key: accountCacheKey)
    showStartupProgress()
    let start = epoch
    restoreTask = Task { [weak self] in await self?.completeRestore(epoch: start) }
  }
  private func loadSessionDetails() {
    sessionDetailsTask?.cancel()
    sessionDetailsTask = Task { [weak self] in
      guard let self else { return }
      async let catalog: Void = self.loadCatalog()
      if !Task.isCancelled { await self.consumeLink() }
      _ = await catalog
    }
  }
  func saveAvatar(_ photo: Data?) async throws {
    let start = epoch
    let updated: User
    if let photo { updated = try await auth.setAvatar(photo) } else { updated = try await auth.removeAvatar() }
    guard start == epoch, updated.id == user?.id, var current = user else { return }
    current.avatarVersion = updated.avatarVersion
    user = current
    CacheStore.save(current, key: accountCacheKey)
  }

  func saveProfileDetails(_ changes: [String: JSONValue]) async throws {
    let start = epoch
    let updated = try await auth.updateProfile(changes)
    guard start == epoch, updated.id == user?.id, var current = user else { return }
    current.username = updated.username
    current.districtId = updated.districtId
    user = current
    CacheStore.save(current, key: accountCacheKey)
  }

  func refreshUser() async {
    let start = epoch
    do {
      let updated = try await auth.me()
      guard start == epoch else { return }
      user = updated
      CacheStore.save(updated, key: accountCacheKey)
      if user?.onboardingCompleted == true && user?.status == "active" { scope = "product" }
      await consumeLink()
    } catch {
      guard start == epoch, !Task.isCancelled else { return }
      self.error = userMessage(error)
    }
  }
  func refreshSession(ifCurrentGeneration expected: Int? = nil) async {
    let start = epoch
    if let expected {
      guard await api.isCurrent(generation: expected), start == epoch else { return }
    }
    do {
      let snapshot = try await auth.session()
      guard start == epoch else { return }
      applySession(snapshot)
      await consumeLink()
    } catch {
      guard start == epoch, !Task.isCancelled else { return }
      self.error = userMessage(error)
    }
  }
  private func applySession(_ snapshot: SessionSnapshot) {
    user = snapshot.user
    scope = snapshot.scope
    currentTermsVersion = snapshot.termsVersion
    if scope != "product" || needsTerms {
      linkedCase = nil
      composerPresented = false
    }
    if let savedTheme = snapshot.user.settings?["theme"]?.string,
      ["system", "light", "dark"].contains(savedTheme)
    {
      UserDefaults.standard.set(savedTheme, forKey: "theme")
      theme = UserDefaults.standard.string(forKey: "theme") ?? savedTheme
    }
    CacheStore.save(snapshot.user, key: accountCacheKey)
  }
  @discardableResult
  func refreshUnreadCount(preview: Bool = false, since: String? = nil) async -> String? {
    let start = epoch
    var query = preview ? ["preview": "true"] : [:]
    if let since { query["since"] = since }
    guard let poll: UnreadNotificationPoll = try? await api.request("/notifications/unread-count", query: query),
          start == epoch, !Task.isCancelled else { return nil }
    unreadCount = poll.count
    if preview, let latest = poll.latest { PushNotifications.shared.receivePreview(latest) }
    return poll.snapshotAt
  }
  func loadCatalog() async {
    let start = epoch
    do {
      let loadedCities = try await auth.cities().items
      guard start == epoch, !Task.isCancelled else { return }
      cities = loadedCities
      let city = user?.cityId ?? cities.first?.id
      if let city {
        let loadedDistricts = try await auth.districts(city: city).items
        guard start == epoch, !Task.isCancelled else { return }
        districts = loadedDistricts
      }
    } catch {
      guard start == epoch, !Task.isCancelled else { return }
      self.error = userMessage(error)
    }
  }
  func signOut(all: Bool = false) async {
    let start = epoch
    do {
      let result = try await api.signOut(all: all)
      guard start == epoch, result != .superseded else { return }
      resetLocalState()
      if result == .localOnly {
        error =
          all
          ? "Вы вышли на этом устройстве. Не удалось завершить другие сессии."
          : "Вы вышли на этом устройстве. Сервер не подтвердил завершение сессии."
      }
    } catch {
      guard start == epoch else { return }
      self.error = userMessage(error)
    }
  }
  func clearLocal() async throws {
    epoch += 1
    let start = epoch
    try await api.clear()
    guard start == epoch else { return }
    resetLocalState()
  }
  func handleSessionExpired(generation: Int) async {
    let start = epoch
    guard await api.isSignedOut(generation: generation), start == epoch else { return }
    resetLocalState()
    error = "Войдите снова"
  }
  private func resetLocalState() {
    live.configure(account: nil, city: nil, active: false)
    epoch += 1
    restoreTask?.cancel()
    restoreTask = nil
    restoredTokens = nil
    startupDeadline?.cancel()
    sessionDetailsTask?.cancel()
    if let id = user?.id { DraftStore.remove(userID: id) }
    CacheStore.clear()
    user = nil
    scope = ""
    restoring = false
    awaitingSession = false
    startupLoading = false
    startupError = nil
    cities = []
    districts = []
    pendingURL = nil
    linkedCase = nil
    selectedTab = .feed
    unreadCount = 0
    createdCaseID = nil
    composerPresented = false
  }
  func handleURL(_ url: URL) async {
    guard ProductLink(url) != nil else { return }
    pendingURL = url
    await consumeLink()
  }
  private var canOpenProductLink: Bool {
    !restoring && !awaitingSession && scope == "product" && !needsTerms
      && deletionReceipt == nil && user?.onboardingCompleted == true
  }
  func consumeLink() async {
    guard canOpenProductLink, let url = pendingURL, let link = ProductLink(url) else { return }
    let start = epoch
    do {
      let route: CaseRoute
      switch link {
      case .invitation(let token):
        let result = try await ProductRepository(api: api).resolveInvitation(token)
        route = CaseRoute(id: result.text("case_id"), invitation: token)
      case .publicNumber(let number):
        let item: CaseItem = try await api.request("/cases/by-number/\(number)")
        route = CaseRoute(id: item.id)
      case .publicComment(let number, let commentID):
        let item: CaseItem = try await api.request("/cases/by-number/\(number)")
        route = CaseRoute(id: item.id, commentID: commentID)
      case .listingComment(let id, let commentID):
        route = CaseRoute(id: id, commentID: commentID)
      case .listing(let id):
        route = CaseRoute(id: id)
      }
      guard start == epoch, pendingURL == url, canOpenProductLink else { return }
      linkedCase = route
      pendingURL = nil
    } catch {
      guard start == epoch, pendingURL == url, canOpenProductLink else { return }
      self.error = userMessage(error)
      pendingURL = nil
    }
  }

}

@main struct NitiApp: App {
  @UIApplicationDelegateAdaptor(PushDelegate.self) private var pushDelegate
  @State private var state = AppState()
  var body: some Scene {
    WindowGroup {
      AppUpdateGate(api: state.api) { RootView() }
        .background { KeyboardDismissObserver().frame(width: 0, height: 0) }
        .task { await state.restore() }
        .modifier(PushEvents(state: state))
        .modifier(NearbyRecommendationEvents(state: state))
        // The notification modifier presents its own sheet; inject shared state above it.
        .environment(state).preferredColorScheme(state.colorScheme).tint(Palette.accent)
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didEnterBackgroundNotification)) { _ in
          UIApplication.shared.ignoreSnapshotOnNextApplicationLaunch()
        }
        .onOpenURL { url in Task { await state.handleURL(url) } }
        .onReceive(NotificationCenter.default.publisher(for: .sessionExpired)) { notification in
          guard notification.object as? APIClient === state.api,
            let generation = notification.userInfo?["generation"] as? Int
          else { return }
          Task { await state.handleSessionExpired(generation: generation) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .termsRequired)) { notification in
          guard notification.object as? APIClient === state.api,
                let generation = notification.userInfo?["generation"] as? Int else { return }
          Task { await state.refreshSession(ifCurrentGeneration: generation) }
        }
    }
  }
}

struct RootView: View {
  @Environment(AppState.self) private var state
  @Environment(\.scenePhase) private var scenePhase
  private var liveActive: Bool {
    scenePhase == .active && !state.restoring && !state.awaitingSession && !state.needsTerms
      && state.user?.onboardingCompleted == true && state.scope == "product"
  }
  var body: some View {
    @Bindable var state = state
    Group {
      if state.restoring {
        Brand(size: 68)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Palette.background).ignoresSafeArea()
          .accessibilityIdentifier("launchLogo")
      } else if state.deletionReceipt != nil {
        NavigationStack { DeletionStatusView() }
      } else if state.awaitingSession {
        SessionRestoreView()
      } else if state.user == nil {
        AuthView()
      } else if state.scope == "account_limited" {
        NavigationStack { LimitedAccountView() }
      } else if state.needsTerms {
        NavigationStack { UpdatedTermsView() }
      } else if state.user?.onboardingCompleted != true || state.scope == "onboarding" {
        OnboardingProfileView()
      } else {
        MainTabs()
      }
    }
    .background(Palette.background)
    .onChange(of: "\(state.user?.id ?? "")/\(state.user?.cityId ?? "")/\(liveActive)", initial: true) {
      state.live.configure(account: state.user?.id, city: state.user?.cityId, active: liveActive)
    }
    .sheet(item: $state.linkedCase, onDismiss: { PushNotifications.shared.presentationDismissed() }) { route in
      NavigationStack {
        CaseDetailView(caseID: route.caseID, invitation: route.invitation, focusedCommentID: route.commentID).toolbar {
          RoundToolbarItem(placement: .cancellationAction) {
            ToolbarIconButton(label: "Закрыть") { state.linkedCase = nil }
          }
        }
      }
    }
    .alert(
      "Не удалось выполнить действие",
      isPresented: Binding(get: { state.error != nil }, set: { if !$0 { state.error = nil } })
    ) {
      Button("Закрыть", role: .cancel) { state.error = nil }
    } message: {
      Text(state.error ?? "")
    }
  }
}

private struct SessionRestoreView: View {
  @Environment(AppState.self) private var state

  var body: some View {
    NavigationStack {
      Group {
        if state.startupLoading {
          FeedSkeleton()
        } else {
          FeedLoadFailure(message: state.startupError ?? "Сервер пока не ответил") {
            Task { await state.restore() }
          }
        }
      }
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .principal) { Brand(size: 26).fixedSize() } }
    }
  }
}

struct MainTabs: View {
  @Environment(AppState.self) private var state
  private var selection: Binding<AppTab> {
    Binding(
      get: { state.selectedTab },
      set: { value in
        if value == .compose {
          state.composerPresented = true
        } else {
          state.selectedTab = value
        }
      })
  }
  var body: some View {
    @Bindable var state = state
    nativeTabs
      .task(id: state.user?.id) {
        PushNotifications.shared.beginActiveSession()
        var baseline: String?
        for await event in state.live.events() {
          guard !Task.isCancelled else { return }
          switch event {
          case .reset:
            baseline = await state.refreshUnreadCount()
          case .change(let change):
            if change.kind == "notification" || (change.kind == "chat" && change.operation == "read") {
              let snapshot = await state.refreshUnreadCount(preview: change.operation != "read", since: baseline)
              if let snapshot { baseline = snapshot }
            }
            if change.kind == "profile" { await state.refreshUser() }
          }
        }
      }
      .sheet(
        isPresented: $state.composerPresented,
        onDismiss: {
          PushNotifications.shared.presentationDismissed()
          if let id = state.createdCaseID {
            state.createdCaseID = nil
            state.linkedCase = CaseRoute(id: id)
          }
        },
        content: {
          NavigationStack { ComposerView() }
            .presentationDetents([.large])
            .presentationDragIndicator(.hidden)
        })
  }
  @ViewBuilder private var nativeTabs: some View {
    if #available(iOS 27.0, *) {
      TabView(selection: selection) {
        ForEach(AppTab.sections, id: \.self) { tab in
          Tab(tab.title, systemImage: tab.symbol, value: tab) { stack(tab) }
            .badge(tab == .inbox ? state.unreadCount : 0)
        }
        Tab(value: AppTab.compose, role: .prominent) {
          Color.clear
        } label: {
          Label(AppTab.compose.title, systemImage: AppTab.compose.symbol)
            .accessibilityIdentifier("createCaseAction")
        }
      }
    } else {
      TabView(selection: selection) {
        ForEach(AppTab.sections, id: \.self) { tab in
          stack(tab).tabItem { Label(tab.title, systemImage: tab.symbol) }.tag(tab)
            .badge(tab == .inbox ? state.unreadCount : 0)
        }
      }
    }
  }
  private func stack(_ tab: AppTab) -> some View {
    NavigationStack {
      Group {
        switch tab {
        case .feed: FeedView()
        case .nearby: NearbyView()
        case .inbox: ActivityView(active: state.selectedTab == .inbox)
        case .profile: ProfileView()
        case .compose: EmptyView()
        }
      }
      .toolbar {
        if #unavailable(iOS 27.0) {
          RoundToolbarItem(placement: .topBarTrailing) {
            ToolbarIconButton(label: "Создать объявление", symbol: "plus") {
              state.composerPresented = true
            }
            .accessibilityIdentifier("createCaseAction")
          }
        }
      }
    }
  }
}
