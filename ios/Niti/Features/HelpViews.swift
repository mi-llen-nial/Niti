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
  var body: some View {
    Form {
      Section {
        Picker("Источник", selection: $source) {
          Text("Видел лично").tag("firsthand")
          Text("Живу или работаю рядом").tag("nearby")
          Text(
            ["meeting", "old_friends"].contains(item.category)
              ? "Знаю человека лично" : "Знаю обстоятельства"
          ).tag("personal")
          Text("Видел пост или материалы").tag("elsewhere")
        }
        TextField("Подсказка", text: $text, axis: .vertical).lineLimit(5...12)
          .accessibilityIdentifier("hintTextField")
        Toggle("Передаю свои контакты или материалы", isOn: $ownContact)
      } footer: {
        Text("Текст увидит автор дела. Не передавайте чужие контакты без согласия.")
      }
      if let error { ErrorNotice(message: error) }
      Section {
        Button("Отправить") { Task { await send(sharing: false) } }.disabled(
          text.count < 5 || text.count > 1500 || busy)
        Button("Отправить и поделиться") { Task { await send(sharing: true) } }.disabled(
          text.count < 5 || text.count > 1500 || busy)
      }
    }.navigationTitle("Приватная подсказка").navigationBarTitleDisplayMode(.inline).toolbar {
      ToolbarItem(placement: .cancellationAction) {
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
struct SharedURL: Identifiable {
  let url: URL
  var id: String { url.absoluteString }
}

struct HintsView: View {
  var caseID: String?
  @State private var items: [HintItem] = []
  @State private var cursor: String?
  @State private var loading = true
  @State private var error: String?
  @State private var report: ItemTarget?
  @State private var editing: HintItem?
  var body: some View {
    List {
      if loading { ProgressView() }
      if let error { ErrorNotice(message: error) { Task { await load() } } }
      if !loading && items.isEmpty { EmptyNotice(title: "Подсказок пока нет", symbol: "lightbulb") }
      ForEach(items) { hint in
        VStack(alignment: .leading, spacing: 10) {
          HStack {
            Text(hint.helper?.username ?? "Подсказка").font(.subheadline.weight(.semibold))
            Spacer()
            Text(hint.displayStatus).font(.caption).foregroundStyle(
              hint.reviewStatus == "helpful" ? .green : .secondary)
          }
          Text(hint.body).textSelection(.enabled)
          Text(DateText.relative(hint.createdAt)).font(.caption).foregroundStyle(.secondary)
          if caseID != nil && hint.reviewStatus == "unreviewed" {
            HStack {
              Button("Полезная") { Task { await review(hint, helpful: true) } }
              Spacer()
              Button("Не помогла") { Task { await review(hint, helpful: false) } }.foregroundStyle(
                .secondary)
            }.buttonStyle(.borderless)
          }
          if caseID == nil {
            if let points = hint.awardedPoints, points > 0 {
              Text("\(points) баллов").font(.caption).foregroundStyle(Palette.accent)
            }
            if hint.isMine == true && hint.reviewStatus == "unreviewed" {
              Button("Изменить") { editing = hint }.buttonStyle(.borderless)
            }
            NavigationLink("Открыть дело") { CaseDetailView(caseID: hint.caseId) }.font(
              .subheadline)
          }
          Button("Пожаловаться") { report = ItemTarget(id: hint.id, type: "hint") }.font(.caption)
            .foregroundStyle(.secondary)
        }.padding(.vertical, 6)
      }
      if cursor != nil {
        Button("Показать еще") { Task { await load(more: true) } }.disabled(loading)
      }
    }.listStyle(.plain).navigationTitle(caseID == nil ? "Мои подсказки" : "Подсказки")
      .navigationBarTitleDisplayMode(.inline).task { await load() }.refreshable { await load() }
      .sheet(item: $report) { target in
        NavigationStack { ReportView(target: target.type, targetID: target.id) }
      }
      .sheet(
        item: $editing, onDismiss: { Task { await load() } },
        content: { hint in NavigationStack { HintEditView(hint: hint) } })
  }
  @MainActor private func load(more: Bool = false) async {
    loading = true
    defer { loading = false }
    do {
      let page = try await ProductRepository().hints(caseID: caseID, cursor: more ? cursor : nil)
      if more {
        items += page.items.filter { new in !items.contains(where: { $0.id == new.id }) }
      } else {
        items = page.items
      }
      cursor = page.nextCursor
      error = nil
    } catch { self.error = userMessage(error) }
  }
  @MainActor private func review(_ hint: HintItem, helpful: Bool) async {
    do {
      try await ProductRepository().reviewHint(hint, helpful: helpful)
      await load()
    } catch { self.error = userMessage(error) }
  }
}
struct HintEditView: View {
  let hint: HintItem
  @Environment(\.dismiss) private var dismiss
  @State private var text = ""
  @State private var ownContact = false
  @State private var busy = false
  @State private var error: String?
  var body: some View {
    Form {
      TextField("Подсказка", text: $text, axis: .vertical).lineLimit(5...12)
      Toggle("Передаю свои контакты или материалы", isOn: $ownContact)
      if let error { ErrorNotice(message: error) }
      Button("Сохранить") {
        Task {
          busy = true
          defer { busy = false }
          do {
            try await ProductRepository().editHint(hint, text: text, ownContact: ownContact)
            dismiss()
          } catch { self.error = userMessage(error) }
        }
      }.disabled(busy || text.count < 5 || text.count > 1500)
    }.navigationTitle("Подсказка").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          ToolbarIconButton(label: "Отмена") { dismiss() }
        }
      }
      .onAppear { text = hint.body }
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
  var body: some View {
    Form {
      if let question = item.question, !question.isEmpty {
        Section(question) {
          TextField("Ответ", text: $answer).onChange(of: answer) { _, _ in
            proof = nil
            key = UUID().uuidString
          }
        }
      }
      Section { TextField("Контекст для автора", text: $context, axis: .vertical).lineLimit(3...7) }
      Section {
        if ["meeting", "old_friends"].contains(item.category) {
          Picker("Контакт", selection: $contact) {
            Text("Хочу связаться").tag(true)
            Text("Это я, но не хочу контакта").tag(false)
          }.pickerStyle(.inline)
        } else {
          Toggle("Согласен открыть чат с автором", isOn: $contact)
        }
      } footer: {
        Text(
          contact
            ? "Чат откроется, когда автор примет отклик и согласится на общение."
            : "Ваш профиль останется скрыт. Дело завершает автор.")
      }
      if let error { ErrorNotice(message: error) }
      Button("Отправить отклик") { Task { await submit() } }.disabled(
        busy || context.count > 500 || (item.question != nil && answer.isEmpty))
    }.navigationTitle("Отклик").navigationBarTitleDisplayMode(.inline).toolbar {
      ToolbarItem(placement: .cancellationAction) {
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
      if item.question != nil && proof == nil {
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

struct ClaimsView: View {
  var caseID: String?
  @State private var items: [ClaimItem] = []
  @State private var cursor: String?
  @State private var loading = true
  @State private var error: String?
  @State private var report: ItemTarget?
  var body: some View {
    List {
      if loading { ProgressView() }
      if let error { ErrorNotice(message: error) { Task { await load() } } }
      if !loading && items.isEmpty {
        EmptyNotice(title: "Откликов пока нет", symbol: "person.crop.circle")
      }
      ForEach(items) { claim in
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            Text(claim.claimant?.username ?? "Отклик").font(.headline)
            Spacer()
            Text(claimStatus(claim.status)).font(.caption).foregroundStyle(.secondary)
          }
          if let context = claim.context, !context.isEmpty { Text(context).font(.subheadline) }
          if let reason = claim.invalidationReason {
            Text(reason == "question_changed" ? "Вопрос изменен" : "Дело завершено")
              .font(.caption).foregroundStyle(.secondary)
          }
          Text(claim.checkStatus == "passed" ? "Ответ совпал" : "Без проверочного вопроса").font(
            .caption
          ).foregroundStyle(.secondary)
          if claim.desiredContact == false {
            Text("Без контакта").font(.subheadline).foregroundStyle(.secondary)
          }
          if claim.status == "pending" && caseID != nil {
            Button(claim.desiredContact == true ? "Принять и открыть чат" : "Принять") {
              Task { await action(claim, "accept", grant: claim.desiredContact == true) }
            }.buttonStyle(.borderless)
            Button("Отклонить", role: .destructive) { Task { await action(claim, "reject") } }
              .buttonStyle(.borderless)
          }
          if claim.status == "accepted", claim.ownerConsent == "unknown", caseID != nil,
            claim.desiredContact == true
          {
            Button("Открыть чат") {
              Task {
                do {
                  try await ProductRepository().consent(claim, status: "granted")
                  await load()
                } catch { self.error = userMessage(error) }
              }
            }
          }
          if let chat = claim.chatId { NavigationLink("Открыть чат") { ChatView(chatID: chat) } }
          if claim.status == "accepted" && caseID != nil {
            Button("Отклонить отклик", role: .destructive) {
              Task { await action(claim, "reject") }
            }.buttonStyle(.borderless)
          }
          if caseID == nil {
            NavigationLink("Открыть дело") { CaseDetailView(caseID: claim.caseId) }
            if ["pending", "accepted"].contains(claim.status) {
              Button("Отозвать отклик", role: .destructive) {
                Task { await action(claim, "withdraw") }
              }.buttonStyle(.borderless)
            }
          }
          HStack {
            Button("Пожаловаться") { report = ItemTarget(id: claim.id, type: "claim") }
            Spacer()
            Button("Заблокировать", role: .destructive) {
              Task {
                do {
                  try await ProductRepository().blockClaim(claim.id)
                  await load()
                } catch { self.error = userMessage(error) }
              }
            }
          }.font(.caption).buttonStyle(.borderless)
        }.padding(.vertical, 8)
      }
      if cursor != nil {
        Button("Показать еще") { Task { await load(more: true) } }.disabled(loading)
      }
    }.listStyle(.plain).navigationTitle(caseID == nil ? "Мои отклики" : "Отклики")
      .navigationBarTitleDisplayMode(.inline).task { await load() }.refreshable { await load() }
      .sheet(item: $report) { target in
        NavigationStack { ReportView(target: target.type, targetID: target.id) }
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
    loading = true
    defer { loading = false }
    do {
      let page = try await ProductRepository().claims(caseID: caseID, cursor: more ? cursor : nil)
      if more {
        items += page.items.filter { new in !items.contains(where: { $0.id == new.id }) }
      } else {
        items = page.items
      }
      cursor = page.nextCursor
      error = nil
    } catch { self.error = userMessage(error) }
  }
  @MainActor private func action(_ claim: ClaimItem, _ name: String, grant: Bool = false) async {
    do {
      try await ProductRepository().claimAction(claim, action: name, grant: grant)
      await load()
    } catch { self.error = userMessage(error) }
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
  var body: some View {
    Form {
      Section {
        Toggle("Результат получен вне приложения", isOn: $external)
        if ["meeting", "old_friends"].contains(item.category) {
          Picker("Результат", selection: $outcome) {
            Text("Найден, контакт состоялся").tag("found_contact")
            Text("Найден, без контакта").tag("found_no_contact")
          }
        } else {
          Text(item.category == "witnesses" ? "Нужная информация получена" : "Возврат состоялся")
        }
      }
      if !external {
        Section {
          Picker("Принятый отклик", selection: $claimID) {
            Text("Без отклика").tag("")
            ForEach(claims.filter { $0.status == "accepted" }) {
              Text(
                $0.claimant?.username
                  ?? ($0.desiredContact == false ? "Отклик без контакта" : "Принятый отклик")
              ).tag($0.id)
            }
          }
          Picker("Основная подсказка", selection: $hintID) {
            Text("Без награды помощнику").tag("")
            ForEach(hints.filter { $0.reviewStatus == "helpful" }) {
              Text($0.helper?.username ?? String($0.body.prefix(40))).tag($0.id)
            }
          }
        }
      }
      if item.category == "lost" && !external {
        Text("Возврат также подтвердит второй участник.").font(.footnote).foregroundStyle(
          .secondary)
      }
      if let error { ErrorNotice(message: error) }
      Button("Подтвердить результат") { Task { await submit() } }.disabled(
        busy || (!external && item.category != "witnesses" && claimID.isEmpty))
    }.navigationTitle("Результат дела").navigationBarTitleDisplayMode(.inline).toolbar {
      ToolbarItem(placement: .cancellationAction) {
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
        hints = try await ProductRepository().allHints(caseID: item.id)
        claims = try await ProductRepository().allClaims(caseID: item.id)
      } catch { self.error = userMessage(error) }
    }
  }
  @MainActor private func submit() async {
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
  @State private var hints: [HintItem] = []
  @State private var helper = ""
  @State private var text = ""
  @State private var error: String?
  @State private var busy = false
  var body: some View {
    Form {
      Picker("Помощник", selection: $helper) {
        Text("Выбрать").tag("")
        ForEach(hints.filter { $0.reviewStatus == "helpful" }) {
          if let author = $0.helper { Text(author.username).tag(author.id) }
        }
      }
      TextField("Благодарность", text: $text, axis: .vertical).lineLimit(4...8)
      if let error { ErrorNotice(message: error) }
      Button("Отправить на согласование") {
        Task {
          busy = true
          defer { busy = false }
          do {
            try await ProductRepository().thank(caseID: item.id, to: helper, text: text)
            dismiss()
          } catch { self.error = userMessage(error) }
        }
      }.disabled(helper.isEmpty || text.isEmpty || text.count > 500 || busy)
    }.navigationTitle("Благодарность").navigationBarTitleDisplayMode(.inline).toolbar {
      ToolbarItem(placement: .cancellationAction) {
        ToolbarIconButton(label: "Отмена") { dismiss() }
      }
    }.task {
      do { hints = try await ProductRepository().allHints(caseID: item.id) } catch {
        self.error = userMessage(error)
      }
    }
  }
}
