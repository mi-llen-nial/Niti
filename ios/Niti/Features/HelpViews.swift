import SwiftUI

struct HintComposerView: View {
  let item: CaseItem
  @Environment(\.dismiss) private var dismiss
  @State private var source = "firsthand"
  @State private var text = ""
  @State private var ownContact = false
  @State private var busy = false
  @State private var error: String?
  @State private var key = UUID().uuidString
  @State private var sent: HintItem?
  @State private var share: SharedURL?

  private var canSend: Bool {
    let count = text.trimmingCharacters(in: .whitespacesAndNewlines).count
    return count >= 5 && text.count <= 1500 && !busy
  }
  var body: some View {
    List {
      Section { HelpContext(item: item).listRowSeparator(.hidden) }
      Section {
        TextField("Что вы знаете?", text: $text, axis: .vertical).lineLimit(4...10)
          .accessibilityIdentifier("hintTextField")
        Picker("Откуда вы знаете?", selection: $source) {
          Text("Видел лично").tag("firsthand")
          Text("Живу или работаю рядом").tag("nearby")
          Text(
            ["meeting", "old_friends"].contains(item.category)
              ? "Знаю человека лично" : "Знаю обстоятельства"
          ).tag("personal")
          Text("Из публикации").tag("elsewhere")
        }
        Toggle("Прикладываю свои контакты или материалы", isOn: $ownContact)
      } footer: {
        Label(
          "Подсказку увидит только автор. Указывайте только свои контакты.",
          systemImage: "lock")
      }.disabled(busy || sent != nil)
      if let error { ErrorNotice(message: error) }
      if sent != nil { Label("Подсказка отправлена", systemImage: "checkmark.circle") }
    }
    .insetListSeparators()
    .fixedActionFooter {
      VStack(spacing: 2) {
        Button(sent == nil ? "Отправить подсказку" : "Готово") {
          Task { await send(sharing: false) }
        }
        .buttonStyle(PrimaryButtonStyle()).disabled(!canSend)
        .accessibilityIdentifier("sendHint")
        Button(sent == nil ? "Отправить и поделиться ссылкой" : "Поделиться ссылкой") {
          Task { await send(sharing: true) }
        }.font(.subheadline).frame(minHeight: 44).disabled(!canSend)
      }.padding(.horizontal, 18).padding(.vertical, 6).background(.bar)
    }
    .navigationTitle("Подсказка автору").navigationBarTitleDisplayMode(.inline).toolbar {
      RoundToolbarItem(placement: .cancellationAction) {
        ToolbarIconButton(label: "Отмена") { dismiss() }
      }
    }

    .sheet(item: $share, onDismiss: { dismiss() }) { ShareSheet(url: $0.url) }
    .onChange(of: text) { _, _ in key = UUID().uuidString }
    .onChange(of: source) { _, _ in key = UUID().uuidString }
    .onChange(of: ownContact) { _, _ in key = UUID().uuidString }
  }
  @MainActor private func send(sharing: Bool) async {
    busy = true
    error = nil
    defer { busy = false }
    do {
      if sent == nil {
        sent = try await ProductRepository().hint(
          caseID: item.id, source: source, text: text, ownContact: ownContact, key: key)
      }
      if sharing, let sent {
        let result = try await ProductRepository().invitation(hint: sent.id)
        guard let url = URL(string: result.text("url")) else {
          throw APIError(code: "url", message: "Не удалось получить ссылку")
        }
        share = SharedURL(url: url)
      } else {
        dismiss()
      }
    } catch { self.error = userMessage(error) }
  }
}

private struct HelpContext: View {
  let item: CaseItem
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 9) {
        Avatar(name: item.authorDisplayName, anonymous: item.isAnonymous == true, size: 28,
               userID: item.author?.id, avatarVersion: item.author?.avatarVersion)
        Text(item.authorDisplayName).font(.subheadline.weight(.semibold))
      }
      Text(item.story).font(.body).lineLimit(3)
      Label(item.placeLabel, systemImage: "mappin")
        .font(.footnote).foregroundStyle(.secondary)
      ListingContext(item: item)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(14)
    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 16))
    .accessibilityElement(children: .combine)
  }
}

struct SharedURL: Identifiable {
  let url: URL
  var id: String { url.absoluteString }
}

struct ListingPreviewLink: View {
  let listing: ListingPreview
  var body: some View {
    NavigationLink {
      CaseDetailView(caseID: listing.id)
    } label: {
      HStack(spacing: 12) {
        Image(systemName: listing.symbol)
          .font(.system(size: NitiMetrics.secondaryIcon, weight: .medium))
          .foregroundStyle(Palette.category(listing.category))
          .frame(width: 30).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 4) {
          Text("\(listing.kind) · №\(String(listing.publicNumber))")
            .font(.footnote).foregroundStyle(.secondary)
          Text(listing.story).font(.subheadline.weight(.semibold))
            .lineLimit(2).foregroundStyle(.primary)
          if !listing.placeLabel.isEmpty {
            Text(listing.placeLabel).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
          .foregroundStyle(.secondary).accessibilityHidden(true)
      }
      .multilineTextAlignment(.leading).padding(.horizontal, 12).padding(.vertical, 10)
      .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14))
      .contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityIdentifier("responseListing")
  }
}

private struct ResponseListing: View {
  let listing: ListingPreview?
  let caseID: String
  let number: Int?
  let unavailable: Bool?
  var body: some View {
    if let listing {
      ListingPreviewLink(listing: listing)
    } else if unavailable == true {
      Label(number.map { "Объявление №\($0) недоступно" } ?? "Объявление недоступно", systemImage: "eye.slash")
        .font(.subheadline).foregroundStyle(.secondary)
    } else {
      NavigationLink {
        CaseDetailView(caseID: caseID)
      } label: {
        Label(number.map { "Объявление №\($0)" } ?? "Объявление", systemImage: "doc.text")
          .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
      }.buttonStyle(.plain)
    }
  }
}

private struct ResponseHeader<Actions: View>: View {
  let name: String
  let author: Author?
  let subtitle: String
  let createdAt: String?
  let status: String
  let positive: Bool
  @ViewBuilder let actions: () -> Actions
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let metadata = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
      : AnyLayout(HStackLayout(alignment: .center, spacing: 7))
    HStack(alignment: .top, spacing: 10) {
      Avatar(name: name, anonymous: author == nil && ["Автор объявления", "Участник", "Аноним"].contains(name),
             size: 40, userID: author?.id, avatarVersion: author?.avatarVersion)
      VStack(alignment: .leading, spacing: 5) {
        metadata {
          Text(name).font(.headline)
          Text(DateText.relative(createdAt)).font(.footnote).foregroundStyle(.secondary)
        }
        metadata {
          if name != subtitle { Text(subtitle).font(.footnote).foregroundStyle(.secondary) }
          HStack(spacing: 4) {
            if positive {
              Image(systemName: "checkmark").font(.caption.weight(.bold)).accessibilityHidden(true)
            }
            Text(status)
          }
          .font(.footnote.weight(.semibold)).foregroundStyle(.primary)
          .padding(.horizontal, 8).padding(.vertical, 3)
          .background(positive ? Color.green.opacity(0.16) : Palette.surface, in: Capsule())
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
      actions()
    }
  }
}

struct ResponseAction: View {
  let title: String
  let symbol: String
  var primary = true
  var expanded = false
  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: symbol).font(.system(size: NitiMetrics.secondaryIcon, weight: .medium))
        .accessibilityHidden(true)
      Text(title).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
    }
      .padding(.horizontal, 14).padding(.vertical, 7)
      .frame(maxWidth: expanded ? .infinity : nil, minHeight: NitiMetrics.hit)
      .foregroundStyle(primary ? Palette.onActionInk : Color.primary)
      .background(primary ? Palette.actionInk : Palette.surface, in: Capsule())
      .contentShape(Capsule())
  }
}

private extension View {
  func responseRow() -> some View {
    frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 16)
      .overlay(alignment: .bottom) { Divider() }
  }
}

private struct ResponseList<Rows: View>: View {
  let loading: Bool
  let empty: Bool
  let error: String?
  let emptyTitle: String
  let emptySymbol: String
  let retry: () -> Void
  @ViewBuilder let rows: () -> Rows
  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        if loading && empty {
          ProgressView().frame(maxWidth: .infinity).padding(.vertical, 18)
        }
        if let error { ErrorNotice(message: error, retry: retry) }
        rows()
      }.padding(.horizontal, NitiMetrics.gutter)
    }
    .emptyState(!loading && empty && error == nil, title: emptyTitle, symbol: emptySymbol)
    .background(Palette.background)
  }
}

@MainActor @Observable final class ResponseListModel<Item: Identifiable & Codable & Sendable> {
  private(set) var items: [Item] = []
  private(set) var cursor: String?
  private(set) var loading = true
  var error: String?
  private var revision = 0

  func load(more: Bool, using fetch: (String?) async throws -> Page<Item>) async {
    if more && (loading || cursor == nil) { return }
    revision += 1
    let request = revision
    let startingCursor = more ? cursor : nil
    let visibleCount = more ? 0 : items.count
    loading = true
    defer { if request == revision { loading = false } }
    do {
      let page = try await Page<Item>.collect(
        after: startingCursor, while: { count, _ in count < visibleCount }, fetch)
      guard request == revision, !Task.isCancelled else { return }
      if more {
        var ids = Set(items.map(\.id))
        items.append(contentsOf: page.items.filter { ids.insert($0.id).inserted })
      } else {
        items = page.items
      }
      cursor = page.nextCursor
      error = nil
    } catch {
      guard request == revision, !Task.isCancelled else { return }
      if let failure = error as? APIError, [401, 403, 404, 410].contains(failure.status) {
        items = []
        cursor = nil
      }
      self.error = userMessage(error)
    }
  }
}

struct HintsView: View {
  var caseID: String?
  var focusID: String?
  @State private var updating = Set<String>()
  @State private var model = ResponseListModel<HintItem>()
  @State private var report: ItemTarget?
  @State private var editing: HintItem?
  var body: some View {
    ResponseList(loading: model.loading, empty: model.items.isEmpty, error: model.error,
                 emptyTitle: "Подсказок пока нет", emptySymbol: "lightbulb",
                 retry: { Task { await load() } }) {
      ForEach(model.items) { hint in
        let mine = hint.isMine ?? (caseID == nil)
        VStack(alignment: .leading, spacing: 13) {
          ResponseHeader(
            name: mine ? hint.listing?.authorDisplayName ?? "Автор объявления" : hint.helper?.username ?? "Участник",
            author: mine ? nil : hint.helper, subtitle: mine ? "Автор объявления" : "Подсказка",
            createdAt: hint.createdAt, status: hint.displayStatus,
            positive: hint.reviewStatus == "helpful"
          ) {
            if !mine {
              Menu {
                Button("Пожаловаться", systemImage: "flag") { report = ItemTarget(id: hint.id, type: "hint") }
              } label: {
                Image(systemName: "ellipsis").font(.system(size: NitiMetrics.secondaryIcon, weight: .semibold))
                  .frame(width: NitiMetrics.hit, height: NitiMetrics.hit).contentShape(Rectangle())
              }.accessibilityLabel("Действия с подсказкой")
            }
          }
          if !hint.body.isEmpty { Text(hint.body).font(.body).textSelection(.enabled) }
          ResponseListing(listing: hint.listing, caseID: hint.caseId, number: hint.caseNumber, unavailable: hint.listingUnavailable)
          if mine, let awarded = hint.awardedPoints, awarded > 0 {
            Label("+\(awarded) баллов", systemImage: "seal").font(.caption.weight(.semibold))
          }
          if hint.status != "removed" && hint.reviewStatus == "unreviewed" {
            if mine {
              Button { editing = hint } label: {
                ResponseAction(title: "Изменить подсказку", symbol: "pencil", primary: false)
              }
            } else {
              ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { reviewButtons(hint) }
                VStack(alignment: .leading, spacing: 8) { reviewButtons(hint) }
              }
            }
          }
        }.buttonStyle(.plain).responseRow().disabled(updating.contains(hint.id))
      }
      if model.cursor != nil { LoadMoreButton(loading: model.loading) { await load(more: true) } }
    }
    .navigationTitle(focusID != nil ? "Подсказка" : caseID == nil ? "Мои подсказки" : "Подсказки")
      .navigationBarTitleDisplayMode(.inline).task { await load() }.refreshable { await load() }
      .sheet(item: $report) { target in
        NavigationStack { ReportView(target: target.type, targetID: target.id) }
      }
      .sheet(
        item: $editing, onDismiss: { Task { await load() } },
        content: { hint in NavigationStack { HintEditView(hint: hint) } })
  }
  @MainActor private func load(more: Bool = false) async {
    await model.load(more: more) { cursor in
      try await ProductRepository().hints(caseID: caseID, cursor: cursor, focusID: focusID)
    }
  }
  @ViewBuilder private func reviewButtons(_ hint: HintItem) -> some View {
    Button { Task { await review(hint, helpful: true) } } label: {
      ResponseAction(title: "Полезная", symbol: "hand.thumbsup")
    }
    Button { Task { await review(hint, helpful: false) } } label: {
      ResponseAction(title: "Не помогла", symbol: "hand.thumbsdown", primary: false)
    }
  }
  @MainActor private func review(_ hint: HintItem, helpful: Bool) async {
    guard updating.insert(hint.id).inserted else { return }
    defer { updating.remove(hint.id) }
    do {
      try await ProductRepository().reviewHint(hint, helpful: helpful)
      await load()
    } catch { model.error = userMessage(error) }
  }
}

struct HintEditView: View {
  let hint: HintItem
  @Environment(\.dismiss) private var dismiss
  @State private var text: String
  @State private var ownContact = false
  @State private var busy = false
  @State private var error: String?
  init(hint: HintItem) {
    self.hint = hint
    _text = State(initialValue: hint.body)
  }
  var body: some View {
    Form {
      Section {
        TextField("Текст подсказки", text: $text, axis: .vertical).lineLimit(4...12)
        Toggle("Прикладываю свои контакты или материалы", isOn: $ownContact)
      } footer: {
        Label("Изменения увидит автор объявления.", systemImage: "lock")
      }
      if let error { ErrorNotice(message: error) }
    }.navigationTitle("Изменить подсказку").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        RoundToolbarItem(placement: .cancellationAction) {
          ToolbarIconButton(label: "Отмена") { dismiss() }
        }
        RoundToolbarItem(placement: .confirmationAction) {
          ToolbarIconButton(label: "Сохранить", symbol: "checkmark") { Task { await save() } }
            .disabled(
              busy || text.trimmingCharacters(in: .whitespacesAndNewlines).count < 5
                || text.count > 1500)
        }
      }
  }
  @MainActor private func save() async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do {
      try await ProductRepository().editHint(hint, text: text, ownContact: ownContact)
      dismiss()
    } catch { self.error = userMessage(error) }
  }
}

struct ItemTarget: Identifiable {
  let id: String
  let type: String
}

struct ClaimComposerView: View {
  let item: CaseItem
  var invitation: String?
  @Environment(\.dismiss) private var dismiss
  @State private var answer = ""
  @State private var context = ""
  @State private var contact = true
  @State private var proof: String?
  @State private var key = UUID().uuidString
  @State private var busy = false
  @State private var error: String?

  private var hasQuestion: Bool { !(item.question ?? "").isEmpty }
  var body: some View {
    List {
      Section { HelpContext(item: item).listRowSeparator(.hidden) }
      if let question = item.question, !question.isEmpty {
        Section {
          Text(question).font(.headline)
          TextField("Ваш ответ", text: $answer).onChange(of: answer) { _, _ in
            proof = nil
            key = UUID().uuidString
          }.accessibilityIdentifier("claimAnswer")
        } header: {
          Text("Вопрос автора")
        }
      }
      Section {
        TextField("Сообщение автору (необязательно)", text: $context, axis: .vertical)
          .lineLimit(3...7).accessibilityIdentifier("claimNote")
      }
      Section {
        if ["meeting", "old_friends"].contains(item.category) {
          Picker("Общение с автором", selection: $contact) {
            Text("Хочу связаться").tag(true)
            Text("Это я, но не хочу общаться").tag(false)
          }.pickerStyle(.inline)
        } else {
          Toggle("Разрешить чат с автором", isOn: $contact)
        }
      } footer: {
        Text(
          contact
            ? "Чат откроется по взаимному согласию."
            : "Автор получит отклик. Ваш профиль останется скрыт.")
      }
      if let error { ErrorNotice(message: error) }
    }
    .insetListSeparators()
    .fixedActionFooter {
      Button("Отправить отклик") { Task { await submit() } }
        .buttonStyle(PrimaryButtonStyle()).disabled(
          busy || context.count > 500
            || (hasQuestion && answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        )
        .padding(.horizontal, 18).padding(.vertical, 8).background(.bar).accessibilityIdentifier(
          "sendClaim")
    }
    .navigationTitle("Отклик").navigationBarTitleDisplayMode(.inline).toolbar {
      RoundToolbarItem(placement: .cancellationAction) {
        ToolbarIconButton(label: "Отмена") { dismiss() }
      }
    }

    .onChange(of: context) { _, _ in key = UUID().uuidString }
    .onChange(of: contact) { _, _ in key = UUID().uuidString }
  }
  @MainActor private func submit() async {
    busy = true
    error = nil
    defer { busy = false }
    do {
      if hasQuestion && proof == nil {
        proof = try await ProductRepository().checkAnswer(caseID: item.id, answer: answer).text(
          "proof")
      }
      _ = try await ProductRepository().createClaim(
        caseID: item.id, proof: proof, contact: contact, context: context, invitation: invitation,
        key: key)
      dismiss()
    } catch { self.error = userMessage(error) }
  }
}

private struct ClaimListAction {
  enum Kind { case reject, withdraw, block }
  let claim: ClaimItem
  let action: Kind
  var title: String {
    switch action {
    case .reject: "Отклонить отклик"
    case .withdraw: "Отозвать отклик"
    case .block: "Заблокировать пользователя"
    }
  }
}
struct ClaimsView: View {
  @State private var openedChat: String?
  @State private var pendingAction: ClaimListAction?
  var caseID: String?
  var focusID: String?
  @State private var updating = Set<String>()
  @State private var model = ResponseListModel<ClaimItem>()
  @State private var report: ItemTarget?
  var body: some View {
    ResponseList(loading: model.loading, empty: model.items.isEmpty, error: model.error,
                 emptyTitle: "Откликов пока нет", emptySymbol: "bubble.left",
                 retry: { Task { await load() } }) {
      ForEach(model.items) { claim in
        let mine = claim.isMine ?? (caseID == nil)
        VStack(alignment: .leading, spacing: 13) {
          ResponseHeader(
            name: mine ? claim.listing?.authorDisplayName ?? "Автор объявления" : claim.claimant?.username ?? "Участник",
            author: mine ? nil : claim.claimant, subtitle: mine ? "Автор объявления" : "Отклик",
            createdAt: claim.createdAt, status: claimStatus(claim.status),
            positive: claim.status == "accepted"
          ) { claimMenu(claim) }
          if let context = claim.context, !context.isEmpty { Text(context).font(.body).textSelection(.enabled) }
          ResponseListing(listing: claim.listing, caseID: claim.caseId, number: claim.caseNumber, unavailable: claim.listingUnavailable)
          if let reason = claim.invalidationReason {
            Text(reason == "question_changed" ? "Вопрос автора изменился" : "Поиск завершен")
              .font(.footnote).foregroundStyle(.secondary)
          }
          if claim.checkStatus == "passed" {
            Label("Ответ совпал", systemImage: "checkmark.seal").font(.footnote).foregroundStyle(.secondary)
          }
          if claim.desiredContact == false {
            Label("Без обмена контактами", systemImage: "lock").font(.footnote).foregroundStyle(.secondary)
          }
          if claim.status == "pending" && !mine {
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 8) { decisionButtons(claim) }
              VStack(alignment: .leading, spacing: 8) { decisionButtons(claim) }
            }
          } else if let chat = claim.chatId {
            NavigationLink {
              ChatView(chatID: chat, contextID: chat)
            } label: {
              ResponseAction(title: "Открыть чат", symbol: "bubble.left.and.bubble.right")
            }.accessibilityIdentifier("responseChat")
          } else if !mine && claim.status == "accepted" && claim.ownerConsent == "unknown" && claim.desiredContact == true {
            Button { Task { await openContact(claim) } } label: {
              ResponseAction(title: "Открыть чат", symbol: "bubble.left.and.bubble.right")
            }
          }
        }.buttonStyle(.plain).responseRow().disabled(updating.contains(claim.id))
      }
      if model.cursor != nil { LoadMoreButton(loading: model.loading) { await load(more: true) } }
    }.navigationTitle(focusID != nil ? "Отклик" : caseID == nil ? "Мои отклики" : "Отклики")
      .navigationBarTitleDisplayMode(.inline).task { await load() }.refreshable { await load() }
      .navigationDestination(item: $openedChat) { chat in ChatView(chatID: chat, contextID: chat) }
      .confirmationDialog(
        (pendingAction?.title ?? "") + "?",
        isPresented: Binding(
          get: { pendingAction != nil }, set: { if !$0 { pendingAction = nil } }
        ), titleVisibility: .visible, presenting: pendingAction
      ) { selection in
        Button(selection.title, role: .destructive) { Task { await confirm(selection) } }
        Button("Отмена", role: .cancel) {}
      }
      .sheet(item: $report) { target in
        NavigationStack { ReportView(target: target.type, targetID: target.id) }
      }
  }
  @ViewBuilder private func decisionButtons(_ claim: ClaimItem) -> some View {
    Button {
      Task { await action(claim, "accept", grant: claim.desiredContact == true) }
    } label: {
      ResponseAction(title: claim.desiredContact == true ? "Принять и открыть чат" : "Принять отклик",
                     symbol: "checkmark")
    }
    Button {
      pendingAction = ClaimListAction(claim: claim, action: .reject)
    } label: {
      ResponseAction(title: "Отклонить", symbol: "xmark", primary: false)
    }
  }
  private func claimMenu(_ claim: ClaimItem) -> some View {
    let mine = claim.isMine ?? (caseID == nil)
    return Menu {
      if !mine && claim.status == "accepted" {
        Button("Отклонить отклик", role: .destructive) {
          pendingAction = ClaimListAction(claim: claim, action: .reject)
        }
      }
      if mine && ["pending", "accepted"].contains(claim.status) {
        Button("Отозвать отклик", role: .destructive) {
          pendingAction = ClaimListAction(claim: claim, action: .withdraw)
        }
      }
      if !mine { Button("Пожаловаться") { report = ItemTarget(id: claim.id, type: "claim") } }
      Button("Заблокировать", role: .destructive) {
        pendingAction = ClaimListAction(claim: claim, action: .block)
      }
    } label: {
      Image(systemName: "ellipsis").font(.system(size: NitiMetrics.secondaryIcon, weight: .semibold))
                  .frame(width: NitiMetrics.hit, height: NitiMetrics.hit).contentShape(Rectangle()).foregroundStyle(.secondary)
    }.accessibilityLabel("Действия с откликом")
  }
  @MainActor private func confirm(_ selection: ClaimListAction) async {
    if selection.action == .block {
      do {
        try await ProductRepository().blockClaim(selection.claim.id)
        await load()
      } catch { model.error = userMessage(error) }
    } else {
      await action(selection.claim, selection.action == .reject ? "reject" : "withdraw")
    }
  }
  private func claimStatus(_ value: String) -> String {
    switch value {
    case "pending": "Ожидает решения"
    case "accepted": "Принят"
    case "rejected": "Отклонен"
    case "withdrawn": "Отозван"
    case "expired": "Истек"
    default: "Недействителен"
    }
  }
  @MainActor private func load(more: Bool = false) async {
    await model.load(more: more) { cursor in
      try await ProductRepository().claims(caseID: caseID, cursor: cursor, focusID: focusID)
    }
  }
  @MainActor private func openContact(_ claim: ClaimItem) async {
    guard updating.insert(claim.id).inserted else { return }
    defer { updating.remove(claim.id) }
    do {
      let updated = try await ProductRepository().consent(claim, status: "granted")
      openedChat = updated.chatId
      await load()
    } catch { model.error = userMessage(error) }
  }
  @MainActor private func action(_ claim: ClaimItem, _ name: String, grant: Bool = false) async {
    guard updating.insert(claim.id).inserted else { return }
    defer { updating.remove(claim.id) }
    do {
      let updated = try await ProductRepository().claimAction(claim, action: name, grant: grant)
      if grant { openedChat = updated.chatId }
      await load()
    } catch { model.error = userMessage(error) }
  }
}

struct ResolutionComposerView: View {
  let item: CaseItem
  @Environment(\.dismiss) private var dismiss
  @State private var hints: [HintItem] = []
  @State private var claims: [ClaimItem] = []
  @State private var hintID = ""
  @State private var claimID = ""
  @State private var external = false
  @State private var outcome = "found_contact"
  @State private var error: String?
  @State private var busy = false
  @State private var key = UUID().uuidString

  @Environment(\.dynamicTypeSize) private var typeSize
  var body: some View {
    GeometryReader { geometry in
      let showsReturnArtwork =
        item.category == "lost" && geometry.size.height >= 575 && !typeSize.isAccessibilitySize
      Form {
        if showsReturnArtwork {
          VStack(spacing: 8) {
            Text(item.lostKind == "pet" ? "Возврат питомца" : "Возврат находки")
              .font(.title.bold()).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            CollectionArtwork(
              name: item.lostKind == "pet" ? "CollectionCollar" : "CollectionKeys",
              height: min(225, geometry.size.height * 0.30))
          }
          .frame(maxWidth: .infinity).padding(.vertical, 6)
          .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }
        Section {
          if ["meeting", "old_friends"].contains(item.category) {
            Picker("Человек найден", selection: $outcome) {
              Text("Мы связались").tag("found_contact")
              Text("Без общения").tag("found_no_contact")
            }
          } else if item.category == "lost" {
            Label(
              item.lostKind == "pet" ? "Питомец вернулся домой" : "Находка у владельца",
              systemImage: "checkmark.circle")
          } else {
            Label("Информация получена", systemImage: "checkmark.circle")
          }
          Toggle("Удалось найти вне Niti", isOn: $external).accessibilityIdentifier(
            "externalResult")
        }
        if !external {
          Section {
            Picker("Отклик", selection: $claimID) {
              Text("Не выбран").tag("")
              ForEach(claims.filter { $0.status == "accepted" }) { claim in
                let title = claim.claimant?.username ?? claim.context.flatMap { $0.isEmpty ? nil : String($0.prefix(48)) }
                Text(title ?? ["Отклик", DateText.relative(claim.createdAt)].filter { !$0.isEmpty }.joined(separator: " · ")).tag(claim.id)
              }
            }
            Picker("Подсказка", selection: $hintID) {
              Text("Без подсказки").tag("")
              ForEach(hints.filter { $0.reviewStatus == "helpful" }) {
                Text($0.helper?.username ?? String($0.body.prefix(40))).tag($0.id)
              }
            }
          } header: {
            Text("Кто помог")
          } footer: {
            if item.category == "lost" {
              Text("Выберите принятый отклик. Участник получит просьбу подтвердить возврат.")
            } else if item.category != "witnesses" {
              Text("Чтобы завершить поиск, выберите принятый отклик.")
            }
          }
        }
        if let error { ErrorNotice(message: error) }
      }.navigationTitle(
        showsReturnArtwork ? "" : item.category == "lost" ? "Подтверждение возврата" : "Завершить поиск")
    }
    .fixedActionFooter {
      Button("Подтвердить результат") { Task { await submit() } }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(busy || (!external && item.category != "witnesses" && claimID.isEmpty))
        .padding(.horizontal, 18).padding(.vertical, 8).background(.bar)
        .accessibilityIdentifier("submitResolution")
    }
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      RoundToolbarItem(placement: .cancellationAction) {
        ToolbarIconButton(label: "Отмена") { dismiss() }
      }
    }

    .onChange(of: external) { _, _ in key = UUID().uuidString }
    .onChange(of: outcome) { _, _ in key = UUID().uuidString }
    .onChange(of: claimID) { _, _ in key = UUID().uuidString }
    .onChange(of: hintID) { _, _ in key = UUID().uuidString }
    .task {
      if item.category == "witnesses" { outcome = "information_received" }
      if item.category == "lost" {
        outcome = item.lostKind == "pet" ? "pet_returned" : "item_returned"
      }
      do {
        let repository = ProductRepository()
        async let loadedHints = repository.allHints(caseID: item.id)
        async let loadedClaims = repository.allClaims(caseID: item.id)
        (hints, claims) = try await (loadedHints, loadedClaims)
        let accepted = claims.filter { $0.status == "accepted" }
        if accepted.count == 1 { claimID = accepted[0].id }
      } catch { self.error = userMessage(error) }
    }
  }
  @MainActor private func submit() async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do {
      _ = try await ProductRepository().resolve(
        caseID: item.id,
        values: [
          "expected_version": .number(Double(item.version)), "outcome": .string(outcome),
          "verification_kind": .string(external ? "author_reported" : "participant_confirmed"),
          "claim_id": !external && !claimID.isEmpty ? .string(claimID) : .null,
          "decisive_hint_id": !external && !hintID.isEmpty ? .string(hintID) : .null,
        ], key: key)
      dismiss()
    } catch { self.error = userMessage(error) }
  }
}

struct ThanksComposerView: View {
  let item: CaseItem
  @Environment(\.dismiss) private var dismiss
  @State private var helpers: [ThanksRecipient] = []
  @State private var helper = ""
  @State private var text = ""
  @State private var error: String?
  @State private var loading = true
  @State private var busy = false
  @State private var submissionKey = UUID().uuidString
  private var selectedRecipient: ThanksRecipient? { helpers.first { $0.id == helper } }
  private var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var validText: Bool { !trimmedText.isEmpty && trimmedText.unicodeScalars.count <= 500 }

  var body: some View {
    Form {
      if loading {
        ProgressView().frame(maxWidth: .infinity)
      } else if !helpers.isEmpty {
        Section {
          Picker("Кому", selection: $helper) {
            Text("Выбрать помощника").tag("")
            ForEach(helpers) { Text($0.name).tag($0.id) }
          }
          TextField("За что вы хотите поблагодарить?", text: $text, axis: .vertical)
            .lineLimit(4...8).accessibilityIdentifier("thanksText")
        } footer: {
          Text("Благодарность появится в профиле, если помощник согласится.")
        }
        .disabled(busy)
      }
      if let error { ErrorNotice(message: error) { Task { await load() } } }
    }
    .emptyState(!loading && helpers.isEmpty && error == nil,
                title: "Пока некому отправить благодарность", symbol: "heart")
    .navigationTitle("Поблагодарить").navigationBarTitleDisplayMode(.inline)
      .fixedActionFooter {
        if !helpers.isEmpty {
          Button("Отправить помощнику") { Task { await send() } }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(selectedRecipient == nil || !validText || busy)
            .padding(.horizontal, 18).padding(.vertical, 8).background(.bar)
        }
      }
      .toolbar {
        RoundToolbarItem(placement: .cancellationAction) {
          ToolbarIconButton(label: "Отмена") { dismiss() }
        }
      }
      .task { await load() }
      .onChange(of: trimmedText) { submissionKey = UUID().uuidString }
      .onChange(of: helper) { submissionKey = UUID().uuidString }
  }
  @MainActor private func load() async {
    loading = true
    defer { loading = false }
    do {
      helpers = try await ProductRepository().thanksRecipients(caseID: item.id)
      if selectedRecipient == nil {
        helper = helpers.count == 1 ? helpers[0].id : ""
      }
      error = nil
    } catch { self.error = userMessage(error) }
  }
  @MainActor private func send() async {
    guard !busy, validText, let recipient = selectedRecipient else { return }
    busy = true
    defer { busy = false }
    do {
      try await ProductRepository().thank(caseID: item.id, recipient: recipient, text: trimmedText, key: submissionKey)
      dismiss()
    } catch { self.error = userMessage(error) }
  }
}
