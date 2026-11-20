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
  var startupFeed: [CaseItem] = []
  var error: String?
  var cities: [CatalogItem] = []
  var districts: [CatalogItem] = []
  var selectedTab = 0
  var unreadCount = 0
  var hidesTabBar = false
  var composerPresented = false
  var createdCaseID: String?
  var deletionReceipt: String?
  var pendingURL: URL?
  var linkedCase: CaseRoute?
  var theme = UserDefaults.standard.string(forKey: "theme") ?? "system"
  private var epoch = 0
  let api: APIClient
  let auth: AuthRepository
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
      // Cached identity is only used for a static preview. It never grants product access.
      if user == nil { user = CacheStore.load(User.self, key: accountCacheKey) }
      if let cached = user, cached.status == "active" {
        startupFeed = CacheStore.load([CaseItem].self, key: "feed-" + cached.id) ?? []
      }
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
      startupFeed = []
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
    startupFeed = []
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
  func refreshUser() async {
    do {
      let start = epoch
      let updated = try await auth.me()
      guard start == epoch else { return }
      user = updated
      CacheStore.save(updated, key: accountCacheKey)
      if user?.onboardingCompleted == true && user?.status == "active" { scope = "product" }
      await consumeLink()
    } catch { self.error = userMessage(error) }
  }
  func refreshSession() async {
    let start = epoch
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
      theme = savedTheme
      UserDefaults.standard.set(savedTheme, forKey: "theme")
    }
    CacheStore.save(snapshot.user, key: accountCacheKey)
  }
  func refreshUnreadCount() async {
    let start = epoch
    if let count: Record = try? await api.request("/notifications/unread-count"),
      start == epoch
    {
      unreadCount = count.number("count")
    }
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
    var remoteFailed = false
    do { try await auth.logout(all: all) } catch { remoteFailed = true }
    do {
      try await clearLocal()
      if remoteFailed {
        error =
          all
          ? "Вы вышли на этом устройстве. Не удалось завершить другие сессии."
          : "Вы вышли на этом устройстве. Сервер не подтвердил завершение сессии."
      }
    } catch { self.error = userMessage(error) }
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
    startupFeed = []
    cities = []
    districts = []
    linkedCase = nil
    selectedTab = 0
    unreadCount = 0
    hidesTabBar = false
    createdCaseID = nil
    composerPresented = false
  }
  func handleURL(_ url: URL) async {
    pendingURL = url
    await consumeLink()
  }
  private var canOpenProductLink: Bool {
    !restoring && !awaitingSession && scope == "product" && !needsTerms
      && deletionReceipt == nil && user?.onboardingCompleted == true
  }
  func consumeLink() async {
    guard canOpenProductLink, let url = pendingURL else { return }
    let start = epoch
    let pieces = url.pathComponents.filter { $0 != "/" }
    do {
      var route: CaseRoute?
      let nativeScheme = ["findudu", "niti"].contains(url.scheme?.lowercased() ?? "")
      if (pieces.first == "i" || (nativeScheme && url.host == "invite")),
        let token = pieces.last
      {
        let result = try await ProductRepository(api: api).resolveInvitation(token)
        route = CaseRoute(id: result.text("case_id"), invitation: token)
      } else if pieces.first == "c", let number = pieces.last {
        let item: CaseItem = try await api.request("/cases/by-number/\(number)")
        route = CaseRoute(id: item.id)
      } else if nativeScheme, url.host == "case", let id = pieces.last {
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

struct CaseRoute: Identifiable {
  let id: String
  var invitation: String?
}

@main struct NitiApp: App {
  @UIApplicationDelegateAdaptor(PushDelegate.self) private var pushDelegate
  @State private var state = AppState()
  var body: some Scene {
    WindowGroup {
      RootView().environment(state).preferredColorScheme(state.colorScheme).tint(Palette.accent)
        .task { await state.restore() }
        .onReceive(
          NotificationCenter.default.publisher(for: Notification.Name("findudu.pushEvent"))
        ) { _ in state.selectedTab = 2 }
        .onOpenURL { url in Task { await state.handleURL(url) } }
        .onReceive(NotificationCenter.default.publisher(for: .sessionExpired)) { notification in
          guard notification.object as? APIClient === state.api,
            let generation = notification.userInfo?["generation"] as? Int
          else { return }
          Task { await state.handleSessionExpired(generation: generation) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .termsRequired)) { _ in
          Task { await state.refreshSession() }
        }
    }
  }
}

struct RootView: View {
  @Environment(AppState.self) private var state
  var body: some View {
    @Bindable var state = state
    Group {
      if state.restoring {
        VStack(spacing: 24) {
          Brand(size: 44)
          ProgressView()
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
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
    .sheet(item: $state.linkedCase) { route in
      NavigationStack {
        CaseDetailView(caseID: route.id, invitation: route.invitation).toolbar {
          ToolbarItem(placement: .cancellationAction) {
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

/// Only public, cached rows are visible until a fresh refresh response verifies the session.
private struct SessionRestoreView: View {
  @Environment(AppState.self) private var state
  var body: some View {
    VStack(spacing: 24) {
      Brand(size: 44).padding(.top, 32)
      if state.startupLoading {
        ProgressView().accessibilityLabel("Восстановление входа")
      } else {
        VStack(spacing: 12) {
          Text(state.startupError ?? "Подключение занимает больше времени")
            .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
          Button("Повторить") { Task { await state.restore() } }
            .frame(minHeight: 44).accessibilityIdentifier("startupRetry")
        }.padding(.horizontal, 24)
      }
      if !state.startupFeed.isEmpty {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(state.startupFeed) { item in
              CaseRow(item: item)
              Divider()
            }
          }
        }
      } else {
        Spacer()
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

struct MainTabs: View {
  @Environment(AppState.self) private var state
  @Environment(\.scenePhase) private var scenePhase
  private var selection: Binding<Int> {
    Binding(
      get: { state.selectedTab },
      set: { value in
        if value == 4 {
          state.composerPresented = true
        } else {
          state.selectedTab = value
        }
      })
  }
  var body: some View {
    @Bindable var state = state
    nativeTabs
      .task(id: scenePhase) {
        guard scenePhase == .active else { return }
        while !Task.isCancelled {
          await state.refreshUnreadCount()
          do { try await Task.sleep(for: .seconds(30)) } catch { break }
        }
      }
      .fullScreenCover(
        isPresented: $state.composerPresented,
        onDismiss: {
          if let id = state.createdCaseID {
            state.createdCaseID = nil
            state.linkedCase = CaseRoute(id: id)
          }
        },
        content: { NavigationStack { ComposerView() } })
  }
  @ViewBuilder private var nativeTabs: some View {
    if #available(iOS 27.0, *) {
      TabView(selection: selection) {
        Tab("Лента", systemImage: "house", value: 0) { stack(0) }
        Tab("Рядом", systemImage: "map", value: 1) { stack(1) }
        Tab("Активность", systemImage: "bell", value: 2) { stack(2) }.badge(state.unreadCount)
        Tab("Профиль", systemImage: "person.crop.circle", value: 3) { stack(3) }
        // The prominent role is a native detached action. Its selection is intercepted,
        // so presenting or dismissing the composer never replaces the active section.
        Tab(value: 4, role: .prominent) {
          Color.clear
        } label: {
          Label("Создать дело", systemImage: "plus").accessibilityIdentifier("createCaseAction")
        }
      }
    } else {
      TabView(selection: selection) {
        stack(0).tabItem { Label("Лента", systemImage: "house") }.tag(0)
        stack(1).tabItem { Label("Рядом", systemImage: "map") }.tag(1)
        stack(2).tabItem { Label("Активность", systemImage: "bell") }.badge(state.unreadCount).tag(
          2)
        stack(3).tabItem { Label("Профиль", systemImage: "person.crop.circle") }.tag(3)
      }
    }
  }
  private func stack(_ index: Int) -> some View {
    NavigationStack {
      Group {
        switch index {
        case 0: FeedView()
        case 1: NearbyView()
        case 2: ActivityView(active: state.selectedTab == 2)
        default: ProfileView()
        }
      }
      .toolbar(state.hidesTabBar ? .hidden : .visible, for: .tabBar)
      .toolbar {
        if #unavailable(iOS 27.0) {
          ToolbarItem(placement: .topBarTrailing) {
            ToolbarIconButton(label: "Создать дело", symbol: "plus") {
              state.composerPresented = true
            }
            .accessibilityIdentifier("createCaseAction")
          }
        }
      }
    }
  }
}
