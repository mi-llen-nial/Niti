import SwiftUI

struct ActivityView: View {
  var active: Bool
  @Environment(AppState.self) private var state
  @Environment(\.scenePhase) private var scenePhase
  @State private var segment = 0
  @State private var notifications: [NotificationItem] = []
  @State private var chats: [ChatItem] = []
  @State private var notificationCursor: String?
  @State private var chatCursor: String?
  @State private var loadingMore = false
  @State private var achievement: Record?
  @State private var achievementPoints = 0
  @State private var error: String?
  @State private var loading = true
  private let repository = ProductRepository()
  private var polling: Bool { active && scenePhase == .active }
  var body: some View {
    VStack(spacing: 0) {
      Picker("Активность", selection: $segment) {
        Text("Уведомления").tag(0)
        Text("Чаты").tag(1)
      }.pickerStyle(.segmented).padding(.horizontal, 16).padding(.bottom, 10)
      List {
        if let error {
          ErrorNotice(message: error) { Task { await load() } }.listRowSeparator(.hidden)
        }
        if loading && notifications.isEmpty && chats.isEmpty {
          ProgressView().frame(maxWidth: .infinity).listRowSeparator(.hidden)
        }
        if segment == 0 {
          if let achievement {
            NavigationLink {
              CaseDetailView(caseID: achievement.text("case_id"))
            } label: {
              VStack(alignment: .leading, spacing: 8) {
                Label(
                  "Дело #\(achievement.number("case_number")) раскрыто",
                  systemImage: "checkmark.seal"
                )
                .font(.subheadline.weight(.semibold))
                Text("\(achievementPoints) баллов").font(.title3.bold()).foregroundStyle(
                  Palette.accent)
              }.padding(.vertical, 8)
            }
          }
          if !loading && notifications.isEmpty {
            EmptyNotice(title: "Уведомлений пока нет", symbol: "bell").listRowSeparator(.hidden)
          }
          ForEach(notifications) { event in
            NavigationLink {
              NotificationDestination(event: event)
            } label: {
              HStack(alignment: .top, spacing: 12) {
                Circle().fill(event.readAt == nil ? Palette.accent : .clear).frame(
                  width: 6, height: 6
                ).padding(.top, 7)
                VStack(alignment: .leading, spacing: 6) {
                  Text(event.displayTitle).font(
                    .subheadline.weight(event.readAt == nil ? .semibold : .regular))
                  if let body = event.body {
                    Text(body).font(.subheadline).foregroundStyle(.secondary)
                  }
                  Text(DateText.relative(event.createdAt)).font(.caption).foregroundStyle(
                    .secondary)
                }
              }.padding(.vertical, 8)
            }
          }
          if notificationCursor != nil {
            Button("Показать еще") { Task { await moreNotifications() } }.disabled(loadingMore)
          }
        } else {
          if !loading && chats.isEmpty {
            EmptyNotice(title: "Чатов пока нет", symbol: "bubble.left.and.bubble.right")
              .listRowSeparator(.hidden)
          }
          ForEach(chats) { chat in
            NavigationLink {
              ChatView(chatID: chat.id)
            } label: {
              HStack(spacing: 12) {
                Avatar(name: chat.counterparty?.username ?? "Чат")
                VStack(alignment: .leading, spacing: 5) {
                  Text(chat.displayTitle).font(.subheadline.weight(.semibold))
                  Text(
                    chat.lastMessage?.body
                      ?? (chat.status == "closed"
                        ? "Общение прекращено" : chat.counterparty?.username ?? "")
                  ).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                if (chat.unreadCount ?? 0) > 0 {
                  Text("\(chat.unreadCount ?? 0)").font(.caption.bold()).foregroundStyle(.white)
                    .padding(6).background(Palette.accent, in: Circle())
                }
              }.padding(.vertical, 7)
            }
          }
          if chatCursor != nil {
            Button("Показать еще") { Task { await moreChats() } }.disabled(loadingMore)
          }
        }
      }.listStyle(.plain).refreshable { await load() }
    }.navigationTitle("Активность").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if segment == 0 && notifications.contains(where: { $0.readAt == nil }) {
          ToolbarItem(placement: .topBarTrailing) {
            Button {
              Task {
                do {
                  try await repository.readNotification(nil)
                  await state.refreshUnreadCount()
                  await load()
                } catch { self.error = userMessage(error) }
              }
            } label: {
              Image(systemName: "checkmark.circle").frame(width: 44, height: 44)
            }.accessibilityLabel("Прочитать все")
          }
        }
      }
      .task(id: polling) {
        guard polling else { return }
        while !Task.isCancelled {
          await load()
          do { try await Task.sleep(for: .seconds(error == nil ? 25 : 45)) } catch { return }
        }
      }
  }
  @MainActor private func load() async {
    do {
      async let noticePage = refreshedNotifications(minimum: notifications.count)
      async let chatPage = refreshedChats(minimum: chats.count)
      async let ledgerEntries = recentLedger()
      let notices = try await noticePage
      let threads = try await chatPage
      notifications = notices.items
      notificationCursor = notices.nextCursor
      chats = threads.items
      chatCursor = threads.nextCursor
      let ledger = try await ledgerEntries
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
    } catch { if !Task.isCancelled { self.error = userMessage(error) } }
    loading = false
  }
  private func recentLedger() async throws -> [Record] {
    let cutoff = Date.now.addingTimeInterval(-7 * 24 * 60 * 60)
    var page = try await repository.records("/me/points-ledger", query: ["limit": "50"])
    var entries = page.items
    while let cursor = page.nextCursor,
      (DateText.date(page.items.last?.text("created_at")) ?? .distantPast) >= cutoff
    {
      try Task.checkCancellation()
      page = try await repository.records(
        "/me/points-ledger", query: ["cursor": cursor, "limit": "50"])
      entries += page.items.filter { new in !entries.contains(where: { $0.id == new.id }) }
    }
    return entries
  }
  private func refreshedNotifications(minimum: Int) async throws -> Page<NotificationItem> {
    var page = try await repository.notifications()
    var values = page.items
    while values.count < minimum, let cursor = page.nextCursor {
      try Task.checkCancellation()
      page = try await repository.notifications(cursor: cursor)
      values += page.items.filter { new in !values.contains(where: { $0.id == new.id }) }
    }
    return Page(items: values, nextCursor: page.nextCursor, hasMore: page.hasMore)
  }
  private func refreshedChats(minimum: Int) async throws -> Page<ChatItem> {
    var page = try await repository.chats()
    var values = page.items
    while values.count < minimum, let cursor = page.nextCursor {
      try Task.checkCancellation()
      page = try await repository.chats(cursor: cursor)
      values += page.items.filter { new in !values.contains(where: { $0.id == new.id }) }
    }
    return Page(items: values, nextCursor: page.nextCursor, hasMore: page.hasMore)
  }
  @MainActor private func moreNotifications() async {
    guard !loadingMore, let cursor = notificationCursor else { return }
    loadingMore = true
    defer { loadingMore = false }
    do {
      let page = try await repository.notifications(cursor: cursor)
      notifications += page.items.filter { new in
        !notifications.contains(where: { $0.id == new.id })
      }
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
      chats += page.items.filter { new in !chats.contains(where: { $0.id == new.id }) }
      chatCursor = page.nextCursor
      error = nil
    } catch { self.error = userMessage(error) }
  }
}

struct NotificationDestination: View {
  let event: NotificationItem
  @Environment(AppState.self) private var state
  var body: some View {
    Group {
      if event.type.contains("thanks") {
        ThanksListView()
      } else if event.type == "claim_invalidated" {
        ClaimsView()
      } else if let id = event.caseId ?? event.payload?["case_id"]?.string {
        CaseDetailView(caseID: id)
      } else if event.type.contains("moderation") {
        ModerationInboxView()
      } else {
        VStack(spacing: 16) {
          Text(event.displayTitle).font(.title3)
          if let body = event.body { Text(body) }
        }.padding().navigationTitle("Уведомление")
      }
    }.task {
      try? await ProductRepository().readNotification(event.id)
      await state.refreshUnreadCount()
    }
  }
}

struct PendingMessage: Identifiable {
  let id: String
  let body: String
  var failed = false
  var ownContact = false
}

struct ChatView: View {
  let chatID: String
  @Environment(AppState.self) private var state
  @Environment(\.scenePhase) private var scenePhase
  @State private var chat: ChatItem?
  @State private var messages: [MessageItem] = []
  @State private var pending: [PendingMessage] = []
  @State private var text = ""
  @State private var error: String?
  @State private var initialLoading = true
  @State private var hasOlder = true
  @State private var loadingOlder = false
  @State private var followsLatest = true
  @State private var report: ItemTarget?
  @State private var stopConfirm = false
  @State private var contactConfirm: PendingMessage?
  private let repository = ProductRepository()
  private var canSend: Bool { ["open", "active"].contains(chat?.status ?? "") }
  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 12) {
          if hasOlder && !messages.isEmpty {
            Button {
              Task { await older() }
            } label: {
              if loadingOlder { ProgressView() } else { Text("Ранние сообщения") }
            }.font(.caption).padding(8)
          }
          if initialLoading { ProgressView().padding(30) }
          if let error {
            ErrorNotice(message: error) { Task { await poll() } }.padding(.horizontal)
          }
          if !initialLoading && messages.isEmpty && pending.isEmpty {
            EmptyNotice(title: "Сообщений пока нет", symbol: "bubble")
          }
          ForEach(messages) { message in
            messageBubble(message.body ?? "Сообщение удалено", mine: message.isMine == true)
              .id(message.id).contextMenu {
                if message.isMine != true {
                  Button("Пожаловаться") { report = ItemTarget(id: message.id, type: "message") }
                }
              }
          }
          ForEach(pending) { message in
            VStack(alignment: .trailing, spacing: 4) {
              messageBubble(message.body, mine: true)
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
          Color.clear.frame(height: 1).id("bottom").onAppear { followsLatest = true }.onDisappear {
            followsLatest = false
          }
        }.padding(.vertical, 16)
      }
      .onChange(of: messages.count) { old, new in
        if old == 0 || (new > old && followsLatest && !loadingOlder) {
          proxy.scrollTo("bottom", anchor: .bottom)
        }
      }
      .onChange(of: pending.count) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
    }
    .navigationTitle(chat?.displayTitle ?? "Чат").navigationBarTitleDisplayMode(.inline)
    .toolbar(.hidden, for: .tabBar)
    .onAppear { state.hidesTabBar = true }
    .onDisappear { state.hidesTabBar = false }
    .safeAreaInset(edge: .bottom) {
      if canSend {
        HStack(alignment: .bottom) {
          TextField("Сообщение", text: $text, axis: .vertical).lineLimit(1...5).inputStyle()
          Button {
            let row = PendingMessage(id: UUID().uuidString, body: text)
            pending.append(row)
            text = ""
            Task { await send(row) }
          } label: {
            Image(systemName: "arrow.up.circle.fill").font(.system(size: 32)).frame(
              width: 44, height: 44)
          }.disabled(
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.count > 4000
          ).accessibilityLabel("Отправить сообщение")
        }.padding(12).background(Palette.background)
      } else if chat != nil {
        Text("Общение прекращено").font(.subheadline).foregroundStyle(.secondary).frame(
          maxWidth: .infinity
        ).padding(16).background(Palette.surface)
      }
    }
    .toolbar {
      if let chat {
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            NavigationLink("Открыть дело") { CaseDetailView(caseID: chat.caseId) }
            if canSend { Button("Прекратить общение", role: .destructive) { stopConfirm = true } }
            if let claim = chat.claimId {
              Button("Заблокировать", role: .destructive) {
                Task {
                  do {
                    try await repository.blockClaim(claim)
                    await poll()
                  } catch { self.error = userMessage(error) }
                }
              }
            }
            if let user = chat.counterparty {
              Button("Заблокировать участника", role: .destructive) {
                Task {
                  do {
                    try await repository.blockUser(user.id)
                    await poll()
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
              await poll()
            } catch { self.error = userMessage(error) }
          }
        }
      }
      Button("Отмена", role: .cancel) {}
    } message: {
      Text("Открыть этот чат заново не получится.")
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
    .task(id: scenePhase) {
      guard scenePhase == .active else { return }
      while !Task.isCancelled {
        await poll()
        do { try await Task.sleep(for: .seconds(error == nil ? 4 : 12)) } catch { return }
      }
    }
  }
  private func messageBubble(_ body: String, mine: Bool) -> some View {
    HStack {
      if mine { Spacer(minLength: 40) }
      Text(body).font(.body).textSelection(.enabled).padding(.horizontal, 14).padding(.vertical, 10)
        .background(
          mine ? Palette.accent.opacity(0.1) : Palette.surface,
          in: RoundedRectangle(cornerRadius: 16))
      if !mine { Spacer(minLength: 40) }
    }.padding(.horizontal, 16)
  }
  @MainActor private func poll() async {
    do {
      chat = try await repository.chat(chatID)
      let page = try await repository.messages(chatID, after: messages.last?.seq)
      if messages.isEmpty {
        messages = page.items.sorted { $0.seq < $1.seq }
        hasOlder = page.hasMore
      } else {
        let ids = Set(messages.map(\.id))
        messages += page.items.filter { !ids.contains($0.id) }.sorted { $0.seq < $1.seq }
      }
      pending.removeAll { row in messages.contains { $0.clientMessageId == row.id } }
      if let seq = messages.last?.seq { try await repository.readChat(chatID, seq: seq) }
      error = nil
    } catch { if !Task.isCancelled { self.error = userMessage(error) } }
    initialLoading = false
  }
  @MainActor private func older() async {
    guard let seq = messages.first?.seq else { return }
    loadingOlder = true
    defer { loadingOlder = false }
    do {
      let page = try await repository.messages(chatID, before: seq)
      let ids = Set(messages.map(\.id))
      messages.insert(
        contentsOf: page.items.filter { !ids.contains($0.id) }.sorted { $0.seq < $1.seq }, at: 0)
      hasOlder = page.hasMore
    } catch { self.error = userMessage(error) }
  }
  @MainActor private func send(_ row: PendingMessage) async {
    if let index = pending.firstIndex(where: { $0.id == row.id }) { pending[index].failed = false }
    do {
      let message = try await repository.message(
        chatID: chatID, text: row.body, clientID: row.id, ownContact: row.ownContact)
      if !messages.contains(where: { $0.id == message.id }) { messages.append(message) }
      pending.removeAll { $0.id == row.id }
      error = nil
    } catch {
      if let index = pending.firstIndex(where: { $0.id == row.id }) { pending[index].failed = true }
      if (error as? APIError)?.code == "contact_confirmation_required" { contactConfirm = row }
      self.error = userMessage(error)
    }
  }
}
