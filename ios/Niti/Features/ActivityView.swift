import SwiftUI

struct ActivityView: View {
  var active: Bool
  @Environment(AppState.self) private var state
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var segment: InboxSection = .notifications
  @State private var search = ""
  @FocusState private var searchFocused: Bool
  @State private var notifications: [NotificationItem] = []
  @State private var chats: [ChatItem] = []
  @State private var notificationCursor: String?
  @State private var chatCursor: String?
  @State private var loadingMore = false
  @State private var refreshRevision = 0
  @State private var achievement: Record?
  @State private var achievementPoints = 0
  @State private var error: String?
  @State private var loading = true
  private let repository = ProductRepository()
  private var synchronizing: Bool { active && scenePhase == .active }
  private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var searching: Bool { segment == .chats && !query.isEmpty }
  private var visibleChats: [ChatItem] {
    guard searching else { return chats }
    return chats.filter { item in
      [item.counterparty?.username, item.displayTitle, item.lastMessage?.body]
        .compactMap { $0 }.contains { $0.localizedStandardContains(query) }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ViewThatFits(in: .horizontal) {
        inboxFilters
        ScrollView(.horizontal) { inboxFilters }.scrollIndicators(.hidden)
      }
      .padding(.horizontal, NitiMetrics.gutter).padding(.bottom, 6)

      TabView(selection: $segment) {
        inboxPage(.notifications).tag(InboxSection.notifications)
        inboxPage(.chats).tag(InboxSection.chats)
      }
      .tabViewStyle(.page(indexDisplayMode: .never))
    }
    .background(Palette.background)
    .onChange(of: segment) { _, _ in searchFocused = false }
      .navigationTitle("Входящие").navigationBarTitleDisplayMode(.large)
      .navigationDestination(for: InboxRoute.self, destination: destination)
      .toolbar {
        if segment == .notifications && notifications.contains(where: { $0.readAt == nil }) {
          RoundToolbarItem(placement: .topBarTrailing) {
            Button {
              Task {
                do {
                  try await repository.readNotification(nil)
                  await state.refreshUnreadCount()
                  await load()
                } catch { self.error = userMessage(error) }
              }
            } label: {
              Image(systemName: "checkmark.circle").foregroundStyle(.primary)
            }.accessibilityLabel("Прочитать все")
          }
        }
      }
      .task(id: synchronizing) {
        guard synchronizing else { return }
        let events = state.live.events()
        for await event in events {
          guard !Task.isCancelled else { return }
          switch event {
          case .reset: await load()
          case .change(let change): await apply(change)
          }
        }
      }
      .task(id: searching) {
        guard searching, synchronizing else { return }
        while chatCursor != nil && !Task.isCancelled { await moreChats(); if error != nil { break } }
      }
  }

  private func inboxPage(_ section: InboxSection) -> some View {
    VStack(spacing: 0) {
      if section == .chats {
        chatSearch.padding(.horizontal, NitiMetrics.gutter).padding(.vertical, 6)
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          if let error {
            ErrorNotice(message: error) { Task { await load() } }.padding(.horizontal, 16)
          }
          if loading && notifications.isEmpty && chats.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 22)
          }
          if section == .notifications { notificationList } else { chatList }
        }
      }
      .overlay {
        if !loading && error == nil {
          if section == .notifications && notifications.isEmpty && achievement == nil {
            EmptyNotice(title: "Уведомлений пока нет", symbol: "bell").allowsHitTesting(false)
          } else if section == .chats && visibleChats.isEmpty && (!searching || chatCursor == nil) {
            EmptyNotice(title: searching ? "Чаты не найдены" : "Чатов пока нет",
                        symbol: searching ? "magnifyingglass" : "bubble.left.and.bubble.right")
              .allowsHitTesting(false)
          }
        }
      }
      .scrollDismissesKeyboard(.interactively)
      .refreshable { await load() }
    }
    .accessibilityHidden(section != segment)
  }

  private var inboxFilters: some View {
    HStack(spacing: 6) {
      inboxFilter("Уведомления", section: .notifications)
      inboxFilter("Чаты", section: .chats)
    }.fixedSize(horizontal: true, vertical: false)
  }

  private func inboxFilter(_ title: LocalizedStringKey, section: InboxSection) -> some View {
    let selected = segment == section
    return Button {
      searchFocused = false
      withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { segment = section }
    } label: {
      Text(title).font(.subheadline.weight(.semibold))
        .padding(.horizontal, 15).padding(.vertical, 7)
        .foregroundStyle(selected ? Palette.onActionInk : Color.primary)
        .background(selected ? Palette.actionInk : Palette.surface, in: Capsule())
        .frame(minHeight: 44).contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
  }

  private var chatSearch: some View {
    HStack(spacing: 9) {
      Image(systemName: "magnifyingglass").font(.system(size: NitiMetrics.secondaryIcon))
        .foregroundStyle(.secondary).accessibilityHidden(true)
      TextField("Поиск по чатам", text: $search)
        .focused($searchFocused).textInputAutocapitalization(.never).autocorrectionDisabled()
        .submitLabel(.search).onSubmit { searchFocused = false }
      if !search.isEmpty {
        Button { search = "" } label: {
          Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            .frame(width: 44, height: 44)
        }.buttonStyle(.plain).accessibilityLabel("Очистить поиск")
      }
    }.font(.body).padding(.leading, 13).padding(.trailing, 4)
      .frame(minHeight: 44).background(Palette.surface, in: RoundedRectangle(cornerRadius: 16))
  }

  @ViewBuilder private var notificationList: some View {
    if let achievement {
      NavigationLink(value: InboxRoute.listing(achievement.text("case_id"))) {
        HStack(alignment: .top, spacing: 12) {
          Image(systemName: "checkmark.seal").font(.system(size: NitiMetrics.actionIcon, weight: .medium)).foregroundStyle(Palette.accent)
            .frame(width: InboxRowLayout.avatar, height: InboxRowLayout.avatar).background(Palette.surface, in: Circle())
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 3) {
            Text("Объявление №\(String(achievement.number("case_number"))) закрыто").font(.subheadline.bold())
            Text("+\(achievementPoints) баллов").font(.subheadline).foregroundStyle(.secondary)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
          .padding(.horizontal, 16).contentShape(Rectangle())
      }.buttonStyle(.plain)
    }
    let grouped = Dictionary(grouping: notifications) { ActivityPeriod(date: $0.createdAt) }
    ForEach(ActivityPeriod.allCases, id: \.self) { period in
      if let events = grouped[period] {
        Text(period.title).font(.headline).accessibilityAddTraits(.isHeader)
          .padding(.horizontal, NitiMetrics.gutter).padding(.top, 14).padding(.bottom, 4)
        ForEach(events) { event in
          NavigationLink(value: InboxRoute.notice(InboxNotice(event: event))) {
            ActivityEventRow(event: event)
          }.buttonStyle(.plain)
          InsetDivider(leading: InboxRowLayout.textInset)
        }
      }
    }
    if notificationCursor != nil {
      LoadMoreButton(loading: loadingMore) { await moreNotifications() }
    }
  }

  @ViewBuilder private var chatList: some View {
    let matches = visibleChats
    ForEach(matches) { chat in
      NavigationLink(value: InboxRoute.chat(chat.id)) {
        InboxChatRow(chat: chat)
      }.buttonStyle(.plain).accessibilityIdentifier("inboxChatRow")
        .accessibilityValue(chatAccessibilityValue(chat))
      InsetDivider(leading: InboxRowLayout.textInset)
    }
    if chatCursor != nil {
      if searching {
        if error == nil { ProgressView().frame(maxWidth: .infinity).padding() }
      } else {
        LoadMoreButton(loading: loadingMore) { await moreChats() }
      }
    }
  }

  @ViewBuilder private func destination(_ route: InboxRoute) -> some View {
    switch route {
    case .listing(let id):
      CaseDetailView(caseID: id)
    case .chat(let id):
      ChatView(chatID: id) { remaining in
        if let index = chats.firstIndex(where: { $0.id == id }) {
          chats[index].unreadCount = remaining
        }
      }
    case .notice(let notice):
      NotificationDestination(event: notice.event) {
        if let index = notifications.firstIndex(where: { $0.id == notice.event.id }),
           notifications[index].readAt == nil {
          notifications[index].readAt = Date.now.ISO8601Format()
        }
      }
    }
  }

  private func chatAccessibilityValue(_ chat: ChatItem) -> Text {
    if chat.status == "closed" { return Text("Общение прекращено") }
    guard let count = chat.unreadCount else { return Text("") }
    if count == 0 { return Text("Нет непрочитанных входящих") }
    return Text("Непрочитанных: \(count)")
  }

  @MainActor private func load() async {
    refreshRevision += 1
    let revision = refreshRevision
    let initialNoticeCursor = notificationCursor
    let initialChatCursor = chatCursor
    let noticeCount = notifications.count
    let chatCount = searching ? Int.max : chats.count
    do {
      async let noticePage = Page<NotificationItem>.collect(
        while: { count, _ in count < noticeCount }, repository.notifications(cursor:))
      async let chatPage = Page<ChatItem>.collect(
        while: { count, _ in count < chatCount }, repository.chats(cursor:))
      async let ledgerEntries = try? recentLedger()
      let notices = try await noticePage
      let threads = try await chatPage
      try Task.checkCancellation()
      guard revision == refreshRevision else { return }
      // A manually appended page can finish while this poll still reads the first pages.
      if notificationCursor == initialNoticeCursor {
        notifications = notices.items
        notificationCursor = notices.nextCursor
      }
      if chatCursor == initialChatCursor {
        chats = threads.items
        chatCursor = threads.nextCursor
      }
      let ledger = await ledgerEntries ?? []
      guard !Task.isCancelled, revision == refreshRevision else { return }
      let cutoff = Date.now.addingTimeInterval(-7 * 24 * 60 * 60)
      if let latest = ledger.first(where: {
        $0.text("reason") == "solve" && $0.number("amount") > 0
          && (DateText.date($0.text("created_at")) ?? .distantPast) >= cutoff
      }) {
        let total = ledger.filter {
          $0.text("case_id") == latest.text("case_id")
            && ["solve", "contact"].contains($0.text("reason"))
        }.reduce(0) { $0 + $1.number("amount") }
        achievement = total > 0 ? latest : nil
        achievementPoints = total
      } else {
        achievement = nil
      }
      error = nil
    } catch {
      guard !Task.isCancelled, revision == refreshRevision else { return }
      self.error = userMessage(error)
    }
    loading = false
  }
  @MainActor private func apply(_ change: RealtimeChange) async {
    switch change.kind {
    case "chat":
      guard let id = change.conversationID ?? change.chatID ?? (change.kind == "chat" ? change.id : nil) else { return }
      do {
        let updated = try await repository.chat(id)
        try Task.checkCancellation()
        let matches: (ChatItem) -> Bool = { item in
          item.id == updated.id || item.id == id || (item.contexts ?? []).contains { $0.id == id }
        }
        var current = chats.filter { !matches($0) }
        current.append(updated)
        current.sort {
          let lhs = DateText.date($0.updatedAt ?? $0.lastMessage?.createdAt) ?? .distantPast
          let rhs = DateText.date($1.updatedAt ?? $1.lastMessage?.createdAt) ?? .distantPast
          return lhs == rhs ? $0.id < $1.id : lhs > rhs
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { chats = current }
      } catch {
        if let failure = error as? APIError, [403, 404].contains(failure.status) {
          chats.removeAll { $0.id == id || ($0.contexts ?? []).contains { $0.id == id } }
        }
      }
    case "notification":
      do {
        let count = notifications.count
        let page = try await Page<NotificationItem>.collect(while: { loaded, _ in loaded < count },
          repository.notifications(cursor:))
        try Task.checkCancellation()
        notifications = page.items
        notificationCursor = page.nextCursor
      } catch { if !Task.isCancelled { self.error = userMessage(error) } }
    default: break
    }
  }

  private func recentLedger() async throws -> [Record] {
    let cutoff = Date.now.addingTimeInterval(-7 * 24 * 60 * 60)
    return try await Page<Record>.collect(while: { _, page in
      (DateText.date(page.items.last?.text("created_at")) ?? .distantPast) >= cutoff
    }) { cursor in
      try await repository.records("/me/points-ledger", query: ["cursor": cursor ?? "", "limit": "50"])
    }.items
  }
  @MainActor private func moreNotifications() async {
    guard !loadingMore, let cursor = notificationCursor else { return }
    loadingMore = true
    defer { loadingMore = false }
    do {
      let page = try await repository.notifications(cursor: cursor)
      guard !Task.isCancelled, cursor == notificationCursor else { return }
      var ids = Set(notifications.map(\.id))
      notifications.append(contentsOf: page.items.filter { ids.insert($0.id).inserted })
      notificationCursor = page.nextCursor
      error = nil
    } catch { self.error = userMessage(error) }
  }
  @MainActor private func moreChats() async {
    guard !loadingMore, let cursor = chatCursor else { return }
    loadingMore = true
    defer { loadingMore = false }
    do {
      let page = try await repository.chats(cursor: cursor)
      guard !Task.isCancelled, cursor == chatCursor else { return }
      var ids = Set(chats.map(\.id))
      chats.append(contentsOf: page.items.filter { ids.insert($0.id).inserted })
      chatCursor = page.nextCursor
      error = nil
    } catch { self.error = userMessage(error) }
  }
}

private enum InboxSection: Hashable { case notifications, chats }

private enum InboxRoute: Hashable {
  case notice(InboxNotice), chat(String), listing(String)
}

// The inbox refreshes while the detail is open. Its route owns the tapped snapshot
// and keeps its identity when the server marks that notification as read.
private struct InboxNotice: Hashable {
  let event: NotificationItem

  static func == (lhs: Self, rhs: Self) -> Bool { lhs.event.id == rhs.event.id }
  func hash(into hasher: inout Hasher) { hasher.combine(event.id) }
}

private enum ActivityPeriod: CaseIterable {
  case today, week, earlier

  init(date: String) {
    let calendar = Calendar.current
    guard let event = DateText.date(date) else { self = .earlier; return }
    if calendar.isDateInToday(event) { self = .today; return }
    let today = calendar.startOfDay(for: Date.now)
    let cutoff = calendar.date(byAdding: .day, value: -6, to: today) ?? today
    self = event >= cutoff ? .week : .earlier
  }

  var title: LocalizedStringKey {
    switch self {
    case .today: "Сегодня"
    case .week: "За последние 7 дней"
    case .earlier: "Ранее"
    }
  }
}

private enum InboxRowLayout {
  static let avatar: CGFloat = 48
  static let spacing: CGFloat = 12
  static let textInset = NitiMetrics.gutter + avatar + spacing
}

private struct InboxHeadline: View {
  let title: String
  let date: String?
  let unread: Bool
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
      : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
    layout {
      Text(title).font(.body.weight(unread ? .bold : .semibold))
        .frame(maxWidth: .infinity, alignment: .leading)
      if let date {
        Text(DateText.relative(date)).font(.footnote).foregroundStyle(.secondary)
          .fixedSize(horizontal: true, vertical: false)
      }
    }
  }
}

private struct ActivityEventRow: View {
  let event: NotificationItem

  var body: some View {
    HStack(alignment: .top, spacing: InboxRowLayout.spacing) {
      Image(systemName: event.inboxIcon).font(.system(size: NitiMetrics.actionIcon, weight: .medium))
        .foregroundStyle(Color.primary)
        .frame(width: InboxRowLayout.avatar, height: InboxRowLayout.avatar)
        .background(Palette.surface, in: Circle())
        .overlay(alignment: .bottomTrailing) {
          if event.readAt == nil {
            Circle().fill(Palette.accent).frame(width: 10, height: 10)
              .overlay { Circle().stroke(Palette.background, lineWidth: 2) }
          }
        }.accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 5) {
        InboxHeadline(title: event.inboxTitle, date: event.createdAt, unread: event.readAt == nil)
        if let listing = event.listing {
          Label(listing.story, systemImage: listing.symbol)
            .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
        }
        if let body = event.body, !body.isEmpty {
          Text(body).font(.subheadline).lineLimit(3)
        }
      }.frame(minHeight: InboxRowLayout.avatar, alignment: .center)
    }.padding(.horizontal, NitiMetrics.gutter).padding(.vertical, 11).contentShape(Rectangle())
      .accessibilityElement(children: .combine)
      .accessibilityValue(event.readAt == nil ? Text("Не прочитано") : Text(""))
  }
}

private struct InboxChatRow: View {
  let chat: ChatItem
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let unread = chat.unreadCount ?? 0
    HStack(alignment: typeSize.isAccessibilitySize ? .top : .center, spacing: InboxRowLayout.spacing) {
      Avatar(name: chat.counterparty?.username ?? "", anonymous: chat.counterparty == nil,
             size: InboxRowLayout.avatar, userID: chat.counterparty?.id, avatarVersion: chat.counterparty?.avatarVersion)
      VStack(alignment: .leading, spacing: 5) {
        InboxHeadline(title: chat.counterparty?.username ?? "Чат",
                      date: chat.lastMessage?.createdAt ?? chat.updatedAt, unread: unread > 0)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(chat.lastMessage?.body ?? chat.displayTitle)
            .font(.subheadline).foregroundStyle(unread > 0 ? Color.primary : .secondary)
            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            .frame(maxWidth: .infinity, alignment: .leading)
          if unread > 0 {
            Text(String(unread)).font(.caption.bold()).monospacedDigit()
              .padding(.horizontal, 6).padding(.vertical, 2)
              .frame(minWidth: 22, minHeight: 22)
              .foregroundStyle(Palette.onActionInk).background(Palette.actionInk, in: Capsule())
              .accessibilityHidden(true)
          }
        }
        if chat.status == "closed" {
          Text("Общение прекращено").font(.footnote).foregroundStyle(.secondary)
        }
      }
    }.padding(.horizontal, NitiMetrics.gutter).padding(.vertical, 12).contentShape(Rectangle())
      .accessibilityElement(children: .combine)
  }
}

extension NotificationItem {
  fileprivate var inboxTitle: String {
    switch type {
    case "chat_opened": return "Открыт чат по объявлению"
    case "hint", "new_hint", "hint_received": return "Новая подсказка"
    default: return displayTitle
    }
  }
  fileprivate var inboxIcon: String {
    if type.contains("chat") || type.contains("message") { return "bubble.left.and.bubble.right" }
    if type.contains("hint") { return "lightbulb" }
    if type.contains("claim") { return "person.crop.circle.badge.checkmark" }
    if type.contains("thanks") { return "heart" }
    if type.contains("points") || type.contains("badge") { return "seal" }
    if type.contains("moderation") { return "shield" }
    if type.contains("comment") { return "bubble.left" }
    return "bell"
  }
}

struct NotificationDestination: View {
  let event: NotificationItem
  var didRead: (() -> Void)? = nil
  @Environment(AppState.self) private var state
  var body: some View {
    Group {
      switch NotificationTarget(event) {
      case .chat(let id): ChatView(chatID: id, contextID: id, focusedMessageID: event.messageId)
      case .thanks: ThanksListView()
      case .claims(let id): ClaimsView(caseID: id, focusID: event.entityId)
      case .hints(let id): HintsView(caseID: id, focusID: event.entityId)
      case .moderation: ModerationInboxView()
      case .ledger: LedgerView()
      case .listing(let id): CaseDetailView(caseID: id)
      case .comment(let caseID, let commentID): CaseDetailView(caseID: caseID, focusedCommentID: commentID)
      case .announcement:
        VStack(spacing: 12) {
          Image(systemName: event.inboxIcon).font(.system(size: 26, weight: .medium))
            .frame(width: 56, height: 56).background(Palette.surface, in: Circle()).accessibilityHidden(true)
          Text(event.inboxTitle).font(.title3.weight(.semibold))
          if let body = event.body { Text(body) }
          Text(DateText.relative(event.createdAt)).font(.caption).foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
        .navigationTitle("Уведомление")
        .navigationBarTitleDisplayMode(.inline)
      }
    }.task {
      guard event.readAt == nil else { return }
      do {
        try await ProductRepository().readNotification(event.id)
        didRead?()
        await state.refreshUnreadCount()
      } catch { /* The event stays unread for the next refresh. */  }
    }
  }
}

struct PendingMessage: Identifiable {
  let contextID: String
  let id: String
  let body: String
  var failed = false
  var ownContact = false
}

private struct ChatScrollRequest: Equatable {
  let id: String
  let animated: Bool
  let revision = UUID()
}

private struct ChatBottomVisible: PreferenceKey {
  static let defaultValue = false
  static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

private struct VisibleIncomingSequence: PreferenceKey {
  static let defaultValue: [String: Int] = [:]
  static func reduce(value: inout [String: Int], nextValue: () -> [String: Int]) {
    value.merge(nextValue(), uniquingKeysWith: max)
  }
}

enum ConversationEvent: Identifiable {
  case listing(ChatContext, anchor: String, at: String)
  case message(MessageItem)

  var id: String {
    switch self {
    case .listing(_, let anchor, _): return "listing-" + anchor
    case .message(let message): return message.id
    }
  }

  var timestamp: String {
    switch self {
    case .listing(_, _, let date): return date
    case .message(let message): return message.createdAt
    }
  }

  static func history(messages: [MessageItem], contexts: [ChatContext], hasOlder: Bool) -> [Self] {
    // Both streams arrive in chronological order. A context change gets a card
    // immediately before its next message, including at a history-page boundary.
    let oldest = hasOlder ? messages.first.flatMap { DateText.date($0.createdAt) } : nil
    let byID = Dictionary(uniqueKeysWithValues: contexts.map { ($0.id, $0) })
    let openings = contexts.compactMap { context -> (ChatContext, Date)? in
      let date = DateText.date(context.openedAt) ?? .distantPast
      if let oldest, date < oldest { return nil }
      return (context, date)
    }
    var index = 0
    var current: String?
    var events: [Self] = []
    func appendOpenings(through time: Date) {
      while index < openings.count && openings[index].1 <= time {
        let context = openings[index].0
        events.append(.listing(context, anchor: context.id, at: context.openedAt))
        current = context.id
        index += 1
      }
    }
    for message in messages {
      appendOpenings(through: DateText.date(message.createdAt) ?? .distantPast)
      if current != message.chatId, let context = byID[message.chatId] {
        events.append(.listing(context, anchor: message.id, at: message.createdAt))
      }
      current = message.chatId
      events.append(.message(message))
    }
    appendOpenings(through: .distantFuture)
    return events
  }
}

struct ChatView: View {
  let chatID: String
  var contextID: String? = nil
  var focusedMessageID: String? = nil
  var didRead: ((Int) -> Void)? = nil
  @Environment(AppState.self) private var state
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var chat: ChatItem?
  @State private var messages: [MessageItem] = []
  @State private var selectedContext: String?
  @State private var pending: [PendingMessage] = []
  @State private var text = ""
  @State private var error: String?
  @State private var initialLoading = true
  @State private var newestFetchedID: String?
  @State private var fetchedEdits: [String: Int] = [:]
  @State private var editingMessage: MessageItem?
  @State private var visibleIncoming: [String: Int] = [:]
  @State private var receipt = ChatReadCoordinator()
  @State private var syncing = false
  @State private var syncRequested = false
  @State private var metadataRevision = 0
  @State private var focusResolved = false
  @State private var focusedWindow = false
  @State private var scrollRequest: ChatScrollRequest?
  @State private var highlightedMessageID: String?
  @State private var showingConversation = false
  @Namespace private var timeline
  @State private var hasOlder = true
  @State private var loadingOlder = false
  @State private var deferredEdits = false
  @State private var followsLatest = true
  @State private var report: ItemTarget?
  @State private var stopConfirm = false
  @State private var contactConfirm: PendingMessage?
  private let repository = ProductRepository()
  private var sendEnabled: Bool {
    !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= 4000
  }
  private var contexts: [ChatContext] { chat?.contexts ?? [] }
  private var writingContext: ChatContext? {
    contexts.first { $0.id == (selectedContext ?? contextID ?? chat?.composeChatId) }
  }
  private var canSend: Bool { writingContext?.status == "open" }
  private var canSynchronize: Bool { showingConversation && scenePhase == .active }
  private var canRead: Bool {
    canSynchronize && report == nil && editingMessage == nil && !stopConfirm && contactConfirm == nil
  }
  private var hasNewer: Bool { focusedWindow && chat?.lastMessage?.id != messages.last?.id }
  private var motion: Animation? { reduceMotion ? nil : .easeOut(duration: 0.24) }

  private func contextTitle(_ context: ChatContext) -> String {
    if let listing = context.listing {
      return "\(listing.kind) №\(context.caseNumber) · \(listing.story)"
    }
    return "Объявление №\(context.caseNumber)"
  }

  var body: some View {
    GeometryReader { viewport in
      ScrollViewReader { proxy in
        ScrollView {
        LazyVStack(spacing: 8) {
          if hasOlder && !messages.isEmpty {
            Button {
              Task { await older() }
            } label: {
              if loadingOlder { ProgressView() } else { Text("Ранние сообщения") }
            }.font(.caption).padding(8)
          }
          if initialLoading { ProgressView().padding(30) }
          if let error {
            ErrorNotice(message: error) { Task { await synchronize() } }.padding(.horizontal)
          }
          let history = ConversationEvent.history(messages: messages, contexts: contexts, hasOlder: hasOlder)
          ForEach(Array(history.enumerated()), id: \.element.id) { index, event in
            if let day = DateText.date(event.timestamp),
               index == 0 || DateText.date(history[index - 1].timestamp).map({
                 !Calendar.current.isDate($0, inSameDayAs: day)
               }) == true {
              Text(day, format: .dateTime.day().month(.wide).year()).font(.footnote.weight(.medium))
                .foregroundStyle(.secondary).padding(.vertical, 8).accessibilityAddTraits(.isHeader)
            }
            switch event {
            case .listing(let context, _, _):
              if let listing = context.listing {
                ListingPreviewLink(listing: listing)
                  .accessibilityLabel("Объявление №\(String(context.caseNumber)). \(listing.story)")
                  .accessibilityIdentifier("chatListing")
                  .padding(.horizontal, NitiMetrics.gutter).padding(.vertical, 3)
              } else {
                Label("Объявление №\(context.caseNumber) недоступно", systemImage: "doc.text")
                  .font(.caption).foregroundStyle(.secondary)
              }
            case .message(let message):
            let origin = contexts.first { $0.id == message.chatId }
            messageBubble(
              message.body ?? "Сообщение удалено", mine: message.isMine == true,
              createdAt: message.createdAt,
              edited: message.editedAt != nil,
              read: message.isMine == true ? message.seq <= (origin?.counterpartyReadSeq ?? 0) : nil
            )
            .background {
              if message.isMine != true && message.senderId != nil {
                GeometryReader { cell in
                  let frame = cell.frame(in: .global)
                  let visible = frame.intersection(viewport.frame(in: .global))
                  Color.clear.preference(key: VisibleIncomingSequence.self,
                    value: !visible.isNull && visible.height >= min(32, frame.height / 2)
                      ? [message.chatId: message.seq] : [:])
                }
              }
            }
            .background {
              if highlightedMessageID == message.id {
                RoundedRectangle(cornerRadius: 20).fill(Palette.accent.opacity(0.12))
                  .padding(.horizontal, 8)
              }
            }
            .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
            .id(message.id).contextMenu {
              if origin?.status == "open" && message.isMine == true && message.editSeq != nil {
                Button { editingMessage = message } label: { Label("Изменить", systemImage: "pencil") }
              }
              if message.senderId != nil, let body = message.body {
                Button { UIPasteboard.general.string = body } label: { Label("Скопировать", systemImage: "doc.on.doc") }
              }
              if message.isMine != true && message.senderId != nil {
                Button("Пожаловаться") { report = ItemTarget(id: message.id, type: "message") }
              }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(origin?.status == "open" && message.isMine == true && message.editSeq != nil
              ? "editableChatMessage-\(message.id)" : "chatMessage-\(message.id)")
            }
          }
          ForEach(pending) { message in
            VStack(alignment: .trailing, spacing: 4) {
              messageBubble(message.body, mine: true).textSelection(.enabled)
              HStack {
                Spacer()
                if message.failed {
                  Button("Повторить отправку") { Task { await send(message) } }.font(.caption)
                } else {
                  Text("Отправляется").font(.caption).foregroundStyle(.secondary)
                }
              }.padding(.horizontal, 16)
            }
          }
          Color.clear.frame(height: 1).id("bottom")
            .background {
              GeometryReader { marker in
                let edge = marker.frame(in: .named(timeline)).maxY
                Color.clear.preference(key: ChatBottomVisible.self,
                  value: edge <= viewport.size.height + 60 && edge >= 0)
              }
            }
        }.padding(.vertical, 12)
          .frame(minHeight: viewport.size.height, alignment: .bottom)
      }
      .emptyState(!initialLoading && error == nil && contexts.isEmpty && messages.isEmpty && pending.isEmpty,
                  title: "Сообщений пока нет", symbol: "bubble.left")
      .coordinateSpace(name: timeline)
      .onPreferenceChange(VisibleIncomingSequence.self) { seq in
        visibleIncoming = seq
        updateReadBoundary()
      }
      .onPreferenceChange(ChatBottomVisible.self) { followsLatest = $0 }
      .scrollDismissesKeyboard(.interactively)
      .onChange(of: scrollRequest) { _, request in
        guard let request else { return }
        withAnimation(request.animated ? motion : nil) {
          proxy.scrollTo(request.id, anchor: request.id == "bottom" ? .bottom : .center)
        }
      }
      .overlay(alignment: .bottomTrailing) {
        if hasNewer {
          Button { Task { await latest() } } label: {
            Image(systemName: "arrow.down").font(.headline)
              .frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
          }.buttonStyle(.plain).padding(12).accessibilityLabel("К новым сообщениям")
        }
      }
      }
    }
    .navigationTitle(chat?.counterparty?.username ?? "Чат").navigationBarTitleDisplayMode(.inline)
    .toolbar(.hidden, for: .tabBar)
    .onAppear {
      showingConversation = true
      receipt.didAdvance = { await refreshMetadata() }
      updateReadBoundary()
      PushNotifications.shared.openChats.insert(chatID)
    }
    .onDisappear {
      showingConversation = false
      receipt.update(visible: [:], active: false)
      PushNotifications.shared.openChats.remove(chatID)
    }
    .onChange(of: canRead) { _, _ in updateReadBoundary() }
    .task(id: highlightedMessageID) {
      guard highlightedMessageID != nil else { return }
      do { try await Task.sleep(for: .seconds(2)) } catch { return }
      withAnimation(motion) { highlightedMessageID = nil }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      VStack(alignment: .leading, spacing: 0) {
        if contexts.count > 1 && chat?.composeChatId != nil {
          Menu {
            ForEach(contexts.filter { $0.status == "open" }) { context in
              Button { selectedContext = context.id } label: {
                if context.id == writingContext?.id {
                  Label(contextTitle(context), systemImage: "checkmark")
                } else { Text(contextTitle(context)) }
              }
            }
          } label: {
            HStack(spacing: 8) {
              Image(systemName: writingContext?.listing?.symbol ?? "doc.text")
                .font(.system(size: NitiMetrics.secondaryIcon, weight: .medium))
              Text(writingContext.map(contextTitle) ?? "Выбрать объявление")
                .font(.footnote.weight(.semibold)).lineLimit(1)
              Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold))
            }
            .padding(.horizontal, NitiMetrics.gutter)
            .frame(minHeight: NitiMetrics.hit).contentShape(Rectangle())
          }
          .buttonStyle(.plain).tint(.primary)
          .accessibilityLabel("Выбрать объявление для сообщения")
        }
      if canSend {
        HStack(alignment: .bottom, spacing: 6) {
          TextField("Сообщение", text: $text, axis: .vertical)
            .lineLimit(1...5).padding(.leading, 16).padding(.vertical, 11)
          ComposerSendButton(label: "Отправить сообщение", enabled: sendEnabled) {
            guard let context = writingContext else { return }
            let row = PendingMessage(contextID: context.id, id: UUID().uuidString, body: text)
            if focusedWindow { Task { await latest() } }
            withAnimation(motion) { pending.append(row) }
            scrollRequest = ChatScrollRequest(id: "bottom", animated: true)
            text = ""
            Task { await send(row) }
          }
        }.background(Palette.surface, in: RoundedRectangle(cornerRadius: 23))
          .padding(.horizontal, NitiMetrics.gutter).padding(.vertical, 6).background(Palette.background)

      } else if chat != nil {
        Text("Общение прекращено").font(.subheadline).foregroundStyle(.secondary).frame(
          maxWidth: .infinity
        ).padding(16).background(Palette.surface)
      }
      }.background(Palette.background)
        .keyboardBackdrop()
    }
    .toolbar {
      if let person = chat?.counterparty {
        ToolbarItem(placement: .principal) {
          HStack(spacing: 8) {
            Avatar(name: person.username, size: 30, userID: person.id, avatarVersion: person.avatarVersion)
            Text(person.username).font(.headline).lineLimit(1)
          }.accessibilityElement(children: .combine)
        }
      }
      if let chat {
        RoundToolbarItem(placement: .topBarTrailing) {
          Menu {
            if chat.composeChatId != nil { Button("Прекратить общение", role: .destructive) { stopConfirm = true } }
            if let claim = writingContext?.claimId {
              Button("Заблокировать отклик", role: .destructive) {
                Task {
                  do {
                    try await repository.blockClaim(claim)
                    await synchronize()
                  } catch { self.error = userMessage(error) }
                }
              }
            }
            if let user = chat.counterparty {
              Button("Заблокировать участника", role: .destructive) {
                Task {
                  do {
                    try await repository.blockUser(user.id)
                    await synchronize()
                  } catch { self.error = userMessage(error) }
                }
              }
              Button("Пожаловаться на участника") { report = ItemTarget(id: user.id, type: "user") }
            }
          } label: {
            Image(systemName: "ellipsis").frame(width: 44, height: 44)
          }.accessibilityLabel("Действия с чатом")
        }
      }
    }
    .confirmationDialog("Прекратить общение?", isPresented: $stopConfirm, titleVisibility: .visible)
    {
      Button("Прекратить общение", role: .destructive) {
        if let chat {
          Task {
            do {
              try await repository.revokeChat(chat)
              await synchronize()
            } catch { self.error = userMessage(error) }
          }
        }
      }
      Button("Отмена", role: .cancel) {}
    } message: {
      Text("Общение по всем текущим объявлениям с этим участником будет прекращено.")
    }
    .alert(
      "Вы передаете свои контакты или материалы?",
      isPresented: Binding(get: { contactConfirm != nil }, set: { if !$0 { contactConfirm = nil } })
    ) {
      Button("Это мои данные") {
        if var row = contactConfirm {
          row.ownContact = true
          contactConfirm = nil
          Task { await send(row) }
        }
      }
      Button("Отмена", role: .cancel) { contactConfirm = nil }
    }
    .sheet(item: $report) { target in
      NavigationStack { ReportView(target: target.type, targetID: target.id) }
    }
    .sheet(item: $editingMessage) { message in
      MessageEditor(message: message) { updated in mergeEdit(updated) }
    }
    .task(id: canSynchronize) {
      guard canSynchronize else { return }
      let events = state.live.events()
      for await event in events {
        guard !Task.isCancelled else { return }
        switch event {
        case .reset: await synchronize()
        case .change(let change):
          guard matches(change) else { continue }
          if change.kind == "chat" { await refreshMetadata() }
          else { await synchronize() }
        }
      }
    }
  }
  private func messageBubble(
    _ body: String, mine: Bool, createdAt: String? = nil, edited: Bool = false, read: Bool? = nil
  ) -> some View {
    HStack {
      if mine { Spacer(minLength: 40) }
      VStack(alignment: .trailing, spacing: 3) {
        Text(body).font(.body).multilineTextAlignment(.leading)
        if let date = DateText.date(createdAt) {
          HStack(spacing: 5) {
            if edited {
              Image(systemName: "pencil").accessibilityLabel("Изменено")
                .accessibilityIdentifier("chatEditedIndicator")
            }
            Text(date, format: .dateTime.hour().minute()).accessibilityIdentifier("chatMessageTime")
            if let read {
              HStack(spacing: -6) {
                Image(systemName: "checkmark")
                if read { Image(systemName: "checkmark") }
              }.font(.caption2.weight(.semibold))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(read ? Text("Прочитано") : Text("Отправлено"))
                .accessibilityIdentifier(read ? "chatReceiptRead" : "chatReceiptSent")
            }
          }.font(.caption).foregroundStyle(.secondary)
        }
      }.padding(.horizontal, 14).padding(.vertical, 9)
        .background(
          mine ? Palette.accent.opacity(0.12) : Palette.surface,
          in: UnevenRoundedRectangle(
            topLeadingRadius: 18, bottomLeadingRadius: mine ? 18 : 5,
            bottomTrailingRadius: mine ? 5 : 18, topTrailingRadius: 18))
      if !mine { Spacer(minLength: 40) }
    }.padding(.horizontal, 16)
  }

  @MainActor private func updateReadBoundary() {
    receipt.update(visible: visibleIncoming, active: canRead)
  }

  private func matches(_ change: RealtimeChange) -> Bool {
    guard ["chat", "message"].contains(change.kind) else { return false }
    let ids = Set([chatID, chat?.id].compactMap { $0 } + contexts.map(\.id))
    return [change.conversationID, change.chatID, change.kind == "chat" ? change.id : nil]
      .compactMap { $0 }.contains { ids.contains($0) }
  }

  @MainActor private func acceptMetadata(_ item: ChatItem) {
    chat = item
    receipt.reconcile(Dictionary((item.contexts ?? []).map { ($0.id, $0.lastReadSeq) }, uniquingKeysWith: max))
    if let count = item.unreadCount { didRead?(count) }
    updateReadBoundary()
  }

  @MainActor private func readMetadata() async throws -> ChatItem {
    metadataRevision += 1
    let revision = metadataRevision
    let item = try await repository.chat(chatID)
    try Task.checkCancellation()
    if revision == metadataRevision { acceptMetadata(item) }
    return item
  }

  @MainActor private func refreshMetadata() async {
    do { _ = try await readMetadata() }
    catch { /* Reconnect or the next entity event retries metadata. */ }
  }

  @MainActor private func synchronize() async {
    guard canSynchronize else { return }
    guard !syncing else { syncRequested = true; return }
    syncing = true
    defer {
      syncing = false
      // A new foreground subscription may arrive while the previous request cancels.
      if syncRequested && canSynchronize {
        syncRequested = false
        Task { await synchronize() }
      }
    }
    repeat {
      syncRequested = false
      do {
        let metadata = try await readMetadata()
        if !focusResolved, let focusedMessageID {
          let page: Page<MessageItem>
          do { page = try await repository.messages(chatID, around: focusedMessageID) }
          catch let api as APIError where api.code == "message_unavailable" {
            // The conversation remains usable if the pushed message was removed.
            focusResolved = true
            syncRequested = true
            continue
          }
          try Task.checkCancellation()
          messages = page.items
          hasOlder = page.hasMore
          newestFetchedID = page.items.last?.id
          focusedWindow = metadata.lastMessage?.id != page.items.last?.id
          focusResolved = true
          highlightedMessageID = focusedMessageID
          scrollRequest = ChatScrollRequest(id: focusedMessageID, animated: false)
        } else if !focusedWindow {
          let after = newestFetchedID
          let page: Page<MessageItem>
          if let after {
            page = try await Page<MessageItem>.collect(after: after) { cursor in
              try await repository.messages(chatID, after: cursor)
            }
          } else { page = try await repository.messages(chatID) }
          try Task.checkCancellation()
          if after == nil { hasOlder = page.hasMore }
          let known = Set(messages.map(\.id))
          let incoming = page.items.filter { !known.contains($0.id) }
          let shouldFollow = after == nil || (followsLatest && !loadingOlder)
          if !incoming.isEmpty {
            withAnimation(initialLoading ? nil : motion) {
              messages += incoming
              messages.sort(by: Self.messagePrecedes)
              pending.removeAll { row in messages.contains { $0.clientMessageId == row.id } }
            }
            if shouldFollow { scrollRequest = ChatScrollRequest(id: "bottom", animated: !initialLoading) }
          }
          if let last = page.items.last { newestFetchedID = last.id }
          focusResolved = true
        }
        for context in metadata.contexts ?? [] {
          if let revision = fetchedEdits[context.id], revision < context.lastEditSeq {
            try await fetchEdits(contextID: context.id, after: revision)
          } else if fetchedEdits[context.id] == nil {
            fetchedEdits[context.id] = context.lastEditSeq
          }
        }
        updateReadBoundary()
        error = nil
      } catch {
        guard !Task.isCancelled else { return }
        if let api = error as? APIError, [401, 403, 404].contains(api.status) {
          chat = nil
          editingMessage = nil
          newestFetchedID = nil
          fetchedEdits = [:]
          messages.removeAll()
          pending.removeAll()
          text = ""
        }
        self.error = userMessage(error)
      }
      initialLoading = false
    } while syncRequested && !Task.isCancelled
  }

  @MainActor private func latest() async {
    focusedWindow = false
    newestFetchedID = nil
    messages = []
    followsLatest = true
    await synchronize()
    scrollRequest = ChatScrollRequest(id: "bottom", animated: false)
  }

  nonisolated private static func messagePrecedes(_ lhs: MessageItem, _ rhs: MessageItem) -> Bool {
    let a = DateText.date(lhs.createdAt) ?? .distantPast
    let b = DateText.date(rhs.createdAt) ?? .distantPast
    return a == b ? lhs.id < rhs.id : a < b
  }

  @MainActor private func fetchEdits(contextID: String, after cursor: Int) async throws {
    // An older page already in flight may still contain the previous version.
    guard !loadingOlder else { deferredEdits = true; return }
    let changes = try await Page<MessageItem>.collect(after: String(cursor)) { pageCursor in
      try await repository.messageEdits(contextID: contextID, after: Int(pageCursor ?? "") ?? cursor)
    }
    try Task.checkCancellation()
    guard !loadingOlder else { deferredEdits = true; return }
    for item in changes.items { mergeEdit(item) }
    if let newest = changes.items.compactMap(\.editSeq).max() { fetchedEdits[contextID] = newest }
  }

  @MainActor private func mergeEdit(_ item: MessageItem) {
    if let i = messages.firstIndex(where: { $0.id == item.id }),
       (messages[i].editSeq ?? 0) <= (item.editSeq ?? 0) {
      messages[i] = item
    }
  }

  @MainActor private func older() async {
    guard !loadingOlder, let first = messages.first?.id else { return }
    loadingOlder = true
    defer {
      loadingOlder = false
      if deferredEdits {
        deferredEdits = false
        if canSynchronize { Task { await synchronize() } }
      }
    }
    do {
      let page = try await repository.messages(chatID, before: first)
      let ids = Set(messages.map(\.id))
      messages.insert(
        contentsOf: page.items.filter { !ids.contains($0.id) }, at: 0)
      hasOlder = page.hasMore
    } catch { self.error = userMessage(error) }
  }
  @MainActor private func send(_ row: PendingMessage) async {
    if let index = pending.firstIndex(where: { $0.id == row.id }) { pending[index].failed = false }
    do {
      let message = try await repository.message(
        chatID: row.contextID, text: row.body, clientID: row.id, ownContact: row.ownContact)
      withAnimation(motion) {
        if !messages.contains(where: { $0.id == message.id }) {
          messages.append(message)
          messages.sort(by: Self.messagePrecedes)
        }
        pending.removeAll { $0.id == row.id }
      }
      scrollRequest = ChatScrollRequest(id: "bottom", animated: true)
      error = nil
    } catch {
      if let index = pending.firstIndex(where: { $0.id == row.id }) { pending[index].failed = true }
      if (error as? APIError)?.code == "contact_confirmation_required" { contactConfirm = row }
      self.error = userMessage(error)
    }
  }
}

private struct MessageEditor: View {
  let message: MessageItem
  let didSave: (MessageItem) -> Void
  @Environment(\.dismiss) private var dismiss
  @FocusState private var focused: Bool
  @State private var text: String
  @State private var base: MessageItem
  @State private var key = UUID().uuidString
  @State private var busy = false
  @State private var error: String?
  @State private var conflict = false
  @State private var unavailable = false
  @State private var confirmContact = false
  @State private var confirmedContact = false
  private let repository = ProductRepository()

  init(message: MessageItem, didSave: @escaping (MessageItem) -> Void) {
    self.message = message
    self.didSave = didSave
    _base = State(initialValue: message)
    _text = State(initialValue: message.body ?? "")
  }

  private var canSave: Bool {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return !busy && !unavailable && !conflict && !value.isEmpty && value.count <= 4000 && value != base.body
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          TextField("Сообщение", text: $text, axis: .vertical)
            .lineLimit(3...12).padding(14).background(Palette.surface, in: RoundedRectangle(cornerRadius: 16))
            .focused($focused).disabled(busy || unavailable)
            .accessibilityIdentifier("messageEditText")
          if let error {
            Text(error).font(.subheadline).foregroundStyle(.secondary)
          }
          if conflict {
            Button("Открыть последнюю версию") { Task { await reload() } }.disabled(busy)
          }
        }.padding(16)
      }.scrollDismissesKeyboard(.interactively)
        .navigationTitle("Изменить сообщение").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          RoundToolbarItem(placement: .cancellationAction) {
            Button { dismiss() } label: { Image(systemName: "xmark") }
              .accessibilityLabel("Отменить редактирование").disabled(busy)
          }
          RoundToolbarItem(placement: .confirmationAction) {
            Button { Task { await save() } } label: {
              if busy { ProgressView() } else { Image(systemName: "checkmark") }
            }.accessibilityLabel("Сохранить изменения").disabled(!canSave)
          }
        }
    }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
      .interactiveDismissDisabled(busy)
      .onAppear { focused = true }
      .onChange(of: text) { _, _ in
        key = UUID().uuidString
        confirmedContact = false
        if !conflict && !unavailable { error = nil }
      }
      .alert("Вы передаете свои контакты или материалы?", isPresented: $confirmContact) {
        Button("Это мои данные") {
          confirmedContact = true
          Task { await save() }
        }
        Button("Отмена", role: .cancel) {}
      }
  }

  @MainActor private func save() async {
    guard canSave, let revision = base.editSeq else { return }
    busy = true
    defer { busy = false }
    do {
      let result = try await repository.editMessage(base, text: text, expected: revision,
        ownContact: confirmedContact, key: key)
      didSave(result)
      dismiss()
    } catch {
      let api = error as? APIError
      if api?.code == "contact_confirmation_required" {
        confirmContact = true
      } else {
        conflict = api?.code == "message_edit_conflict"
        unavailable = api?.code == "contact_closed" || api?.code == "message_unavailable"
        self.error = userMessage(error)
      }
    }
  }

  @MainActor private func reload() async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do {
      let latest = try await repository.chatMessage(chatID: message.chatId, id: message.id)
      didSave(latest)
      guard latest.isMine == true, latest.senderId != nil else {
        unavailable = true
        conflict = false
        error = "Сообщение недоступно."
        return
      }
      base = latest
      text = latest.body ?? ""
      key = UUID().uuidString
      confirmedContact = false
      conflict = false
      error = nil
    } catch { self.error = userMessage(error) }
  }
}
