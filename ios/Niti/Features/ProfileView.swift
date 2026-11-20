import Observation
import SwiftUI
import UserNotifications

struct ProfileView: View {
  @Environment(AppState.self) private var state
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var profile: Record?
  @State private var error: String?
  var body: some View {
    List {
      Section {
        VStack(alignment: .leading, spacing: 18) {
          headerLayout {
            Avatar(name: state.user?.username ?? "", size: 60)
            VStack(alignment: .leading, spacing: 4) {
              Text(state.user?.username ?? "").font(.title2.bold())
              Text(
                state.districts.first(where: { $0.id == state.user?.districtId })?.name ?? "Алматы"
              ).font(.subheadline).foregroundStyle(.secondary)
            }
            if !typeSize.isAccessibilitySize { Spacer() }
          }
          if let profile {
            headerLayout {
              Text(rankTitle(profile.text("current_rank"))).font(.subheadline.weight(.semibold))
              if !typeSize.isAccessibilitySize { Spacer() }
              Text("\(profile.number("points")) баллов").font(.subheadline.weight(.semibold))
                .foregroundStyle(Palette.accent)
            }
            if !profile.text("next_rank").isEmpty {
              ProgressView(
                value: profile.values["progress"].flatMap {
                  if case .number(let n) = $0 { return n }
                  return nil
                } ?? 0
              ).tint(Palette.accent)
            }
            headerLayout {
              stat("Раскрытий", value: profile.number("confirmed_solved_count"))
              stat("Подсказок", value: profile.number("sent_hint_count"))
              stat("Полезных", value: profile.number("helpful_hint_count"))
            }
            if let reputation = profile.values["reputation"]?.int {
              let reviews = String(localized: "\(profile.number("review_count")) оценок")
              Text("Полезных подсказок: \(reputation)% · \(reviews)")
                .font(.caption).foregroundStyle(.secondary)
            } else {
              Text("Репутация: недостаточно данных").font(.caption).foregroundStyle(.secondary)
            }
            if !profile.text("monthly_title").isEmpty {
              Text(profile.text("monthly_title")).font(.caption.weight(.medium)).foregroundStyle(
                Palette.accent)
            }
          } else if error == nil {
            ProgressView()
          }
        }.padding(.vertical, 8)
      }.listRowSeparator(.hidden)
      if let error { ErrorNotice(message: error) { Task { await load() } } }
      Section {
        NavigationLink {
          CaseCollectionView(title: "Мои дела", collection: "/me/cases")
        } label: {
          Label("Мои дела", systemImage: "doc.text")
        }
        NavigationLink {
          HintsView()
        } label: {
          Label("Мои подсказки", systemImage: "lightbulb")
        }
        NavigationLink {
          ClaimsView()
        } label: {
          Label("Мои отклики", systemImage: "person.crop.circle.badge.checkmark")
        }
        NavigationLink {
          CaseCollectionView(title: "Отслеживаемые", collection: "/me/followed-cases")
        } label: {
          Label("Отслеживаемые", systemImage: "bookmark")
        }
      }
      Section {
        NavigationLink {
          RankView(profile: profile)
        } label: {
          Label("Звания и значки", systemImage: "seal")
        }
        NavigationLink {
          RankingView()
        } label: {
          Label("Битва районов", systemImage: "chart.bar")
        }
        NavigationLink {
          LedgerView()
        } label: {
          Label("История баллов", systemImage: "list.bullet.rectangle")
        }
        NavigationLink {
          ThanksListView()
        } label: {
          Label("Благодарности", systemImage: "heart.text.square")
        }
        if ["detective", "inspector", "legend"].contains(profile?.text("rank_key") ?? "") {
          NavigationLink {
            CaseCollectionView(
              title: "Сложные дела", collection: "/cases", query: ["feed": "complex"])
          } label: {
            Label("Сложные дела", systemImage: "folder.badge.questionmark")
          }
        }
        if ["inspector", "legend"].contains(profile?.text("rank_key") ?? "") {
          NavigationLink {
            CommunityReviewView()
          } label: {
            Label("Помочь модерации", systemImage: "checkmark.shield")
          }
        }
      }
      Section {
        NavigationLink {
          SettingsView()
        } label: {
          Label("Настройки", systemImage: "gearshape")
        }
      }
    }.listStyle(.insetGrouped).navigationTitle("Профиль").navigationBarTitleDisplayMode(.inline)
      .task { await load() }.refreshable {
        await load()
        await state.refreshUser()
      }
  }
  private var headerLayout: AnyLayout {
    typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
      : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
  }
  private func stat(_ label: String, value: Int) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text("\(value)").font(.title3.bold())
      Text(label).font(.caption).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
  @MainActor private func load() async {
    do {
      profile = try await ProductRepository().progression()
      error = nil
    } catch { self.error = userMessage(error) }
  }
}

struct RankView: View {
  var profile: Record?
  private let ranks = [
    ("witness", "Очевидец", "Начальный уровень"),
    ("tracker", "Следопыт", "Одна полезная подсказка или раскрытие"),
    ("sleuth", "Сыщик", "5 подтвержденных раскрытий"),
    ("detective", "Детектив", "15 раскрытий · Сложные дела"),
    ("inspector", "Инспектор", "40 раскрытий · Помощь модерации"),
    ("legend", "Легенда Niti", "100 подтвержденных раскрытий"),
  ]
  var body: some View {
    List {
      Section("Звания") {
        ForEach(ranks, id: \.0) { rank in
          HStack(spacing: 14) {
            Image(systemName: profile?.text("rank_key") == rank.0 ? "seal.fill" : "seal")
              .foregroundStyle(profile?.text("rank_key") == rank.0 ? Palette.accent : .secondary)
            VStack(alignment: .leading, spacing: 4) {
              Text(rank.1).font(.headline)
              Text(rank.2).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
          }.padding(.vertical, 5)
        }
      }
      Section("Значки") {
        if let badges = profile?.values["badges"]?.array, !badges.isEmpty {
          ForEach(Array(badges.enumerated()), id: \.offset) { _, badge in
            if let value = badge.object {
              Label(value.string("title"), systemImage: "star.circle").foregroundStyle(
                Palette.accent)
            }
          }
        } else {
          Text("Значков пока нет").foregroundStyle(.secondary)
        }
      }
      Section("Шерлок района") {
        Text("Победитель месячного рейтинга района. Титул действует следующий месяц.").font(
          .subheadline)
      }
    }.navigationTitle("Звания и значки").navigationBarTitleDisplayMode(.inline)
  }
}

struct RankingView: View {
  @Environment(AppState.self) private var state
  @State private var districts: [Record] = []
  @State private var users: [Record] = []
  @State private var selected = ""
  @State private var month = 0
  @State private var error: String?
  private var monthKey: String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Almaty")!
    let date = calendar.date(byAdding: .month, value: month, to: .now)!
    let parts = calendar.dateComponents([.year, .month], from: date)
    return String(format: "%04d-%02d", parts.year!, parts.month!)
  }
  var body: some View {
    List {
      Section {
        HStack {
          Button {
            month -= 1
          } label: {
            Image(systemName: "chevron.left").frame(width: 44, height: 44)
          }.accessibilityLabel("Предыдущий месяц")
          Spacer()
          Text(monthKey).font(.headline)
          Spacer()
          Button {
            month += 1
          } label: {
            Image(systemName: "chevron.right").frame(width: 44, height: 44)
          }.disabled(month == 0).accessibilityLabel("Следующий месяц")
        }
      }
      if let error { ErrorNotice(message: error) { Task { await load() } } }
      Section("Районы") {
        ForEach(districts) { record in
          Button {
            selected = record.text("district_id")
            Task { await loadUsers() }
          } label: {
            HStack {
              Text("\(record.number("place"))").foregroundStyle(.secondary).frame(width: 24)
              Text(record.text("name")).foregroundStyle(.primary)
              Spacer()
              Text("\(record.number("score"))").fontWeight(.semibold).foregroundStyle(
                Palette.accent)
            }
          }.listRowBackground(
            selected == record.text("district_id") ? Palette.accent.opacity(0.06) : nil)
        }
      }
      Section("Участники района") {
        if users.isEmpty { Text("Пока нет участников в рейтинге").foregroundStyle(.secondary) }
        ForEach(users) { record in
          HStack {
            Text("\(record.number("place"))").foregroundStyle(.secondary).frame(width: 24)
            Text(record.text("username")).fontWeight(
              record.values.bool("is_me") ? .semibold : .regular)
            Spacer()
            Text("\(record.number("score"))")
          }
        }
      }
      Section {
        Text(
          "При равных баллах учитываются раскрытия за месяц, время достижения результата и стабильный порядок участников."
        ).font(.caption).foregroundStyle(.secondary)
      }
    }.navigationTitle("Битва районов").navigationBarTitleDisplayMode(.inline).task(id: monthKey) {
      if selected.isEmpty { selected = state.user?.districtId ?? "" }
      await load()
    }.refreshable { await load() }
  }
  @MainActor private func load() async {
    do {
      districts = try await ProductRepository().records(
        "/rankings/districts", query: ["city_id": state.user?.cityId ?? "", "month": monthKey]
      ).items
      error = nil
      await loadUsers()
    } catch { self.error = userMessage(error) }
  }
  @MainActor private func loadUsers() async {
    guard !selected.isEmpty else { return }
    do {
      users = try await ProductRepository().records(
        "/rankings/users", query: ["district_id": selected, "month": monthKey]
      ).items
    } catch { self.error = userMessage(error) }
  }
}

struct LedgerView: View {
  @State private var rows: [Record] = []
  @State private var cursor: String?
  @State private var error: String?
  var body: some View {
    List {
      if let error { ErrorNotice(message: error) { Task { await load() } } }
      if rows.isEmpty && error == nil {
        EmptyNotice(title: "Начислений пока нет", symbol: "list.bullet.rectangle")
      }
      ForEach(rows) { row in
        HStack {
          VStack(alignment: .leading, spacing: 5) {
            Text(reasonTitle(row.text("reason"))).font(.subheadline)
            Text(DateText.relative(row.text("created_at"))).font(.caption).foregroundStyle(
              .secondary)
          }
          Spacer()
          Text(row.number("amount").formatted(.number.sign(strategy: .always()))).font(.headline)
            .foregroundStyle(row.number("amount") >= 0 ? Palette.accent : .red)
        }
      }
      if cursor != nil { Button("Показать еще") { Task { await load(more: true) } } }
    }.navigationTitle("История баллов").navigationBarTitleDisplayMode(.inline).task { await load() }
      .refreshable { await load() }
  }
  private func reasonTitle(_ reason: String) -> String {
    switch reason {
    case "helpful_hint": "Полезная подсказка"
    case "helpful_comment": "Полезный комментарий"
    case "solve", "case_solved": "Помощь в раскрытии"
    case "contact", "contact_bonus": "Контакт состоялся"
    case "penalty": "Решение модерации"
    case "reversal", "restoration": "Коррекция начисления"
    default: "Начисление по делу"
    }
  }
  @MainActor private func load(more: Bool = false) async {
    do {
      let page = try await ProductRepository().records(
        "/me/points-ledger", query: ["cursor": more ? cursor ?? "" : ""])
      if more { rows += page.items } else { rows = page.items }
      cursor = page.nextCursor
      error = nil
    } catch { self.error = userMessage(error) }
  }
}

@MainActor @Observable private final class ProfileRecords {
  var items: [Record] = []
  var cursor: String?
  var loading = false
  var loaded = false
  var error: String?
  private let collection: String
  private var generation = 0
  private var failedPageWasMore = false

  init(_ collection: String) { self.collection = collection }

  func load(more: Bool = false) async {
    if more && (loading || cursor == nil) { return }
    if !more { generation += 1 }
    let current = generation
    loading = true
    error = nil
    failedPageWasMore = more
    defer { if current == generation { loading = false } }
    do {
      let page = try await ProductRepository().records(
        collection, query: more ? ["cursor": cursor ?? ""] : [:])
      guard current == generation, !Task.isCancelled else { return }
      var merged = more ? items : []
      for item in page.items {
        if let index = merged.firstIndex(where: { $0.id == item.id }) {
          merged[index] = item
        } else {
          merged.append(item)
        }
      }
      items = merged
      cursor = page.hasMore ? page.nextCursor : nil
      loaded = true
    } catch {
      if current == generation && !Task.isCancelled { self.error = userMessage(error) }
    }
  }

  func retry() async { await load(more: failedPageWasMore) }
}

private struct ProfileRecordsFooter: View {
  let records: ProfileRecords
  var body: some View {
    if let error = records.error {
      ErrorNotice(message: error) { Task { await records.retry() } }
    }
    if records.loading {
      ProgressView().frame(maxWidth: .infinity)
    } else if records.cursor != nil {
      Button("Показать еще") { Task { await records.load(more: true) } }
    }
  }
}

struct ThanksListView: View {
  @State private var records = ProfileRecords("/me/thanks")
  var body: some View {
    List {
      if records.loaded && records.items.isEmpty && records.error == nil {
        EmptyNotice(title: "Благодарностей пока нет", symbol: "heart.text.square")
      }
      ForEach(records.items) { row in
        VStack(alignment: .leading, spacing: 12) {
          Text(row.text("body")).textSelection(.enabled)
          Text(row.text("from_display_name", fallback: "Автор дела")).font(.caption)
            .foregroundStyle(.secondary)
          if row.values.bool("is_recipient") {
            if row.text("publication_consent") == "granted" {
              Button("Снять с публикации", role: .destructive) {
                Task { await consent(row, "revoked") }
              }.buttonStyle(.borderless)
            } else {
              HStack {
                Button("Опубликовать") { Task { await consent(row, "granted") } }
                Spacer()
                Button("Отклонить") { Task { await consent(row, "declined") } }
              }.buttonStyle(.borderless)
            }
          }
          if row.values.bool("is_mine") {
            Button("Удалить", role: .destructive) {
              Task {
                do {
                  try await ProductRepository().deleteThanks(row.id)
                  await records.load()
                } catch { records.error = userMessage(error) }
              }
            }.buttonStyle(.borderless)
          }
        }.padding(.vertical, 6)
      }
      ProfileRecordsFooter(records: records)
    }.navigationTitle("Благодарности").navigationBarTitleDisplayMode(.inline).task {
      await records.load()
    }
    .refreshable { await records.load() }
  }
  @MainActor private func consent(_ row: Record, _ status: String) async {
    do {
      try await ProductRepository().thanksConsent(
        row.id, status: status, version: row.number("version"))
      await records.load()
    } catch { records.error = userMessage(error) }
  }
}

struct SettingsView: View {
  @Environment(AppState.self) private var state
  @State private var username = ""
  @State private var district = ""
  @State private var error: String?
  @State private var busy = false
  @State private var deletePresented = false
  @State private var logoutAll = false
  var body: some View {
    @Bindable var state = state
    Form {
      Section("Профиль") {
        TextField("Ник", text: $username).textInputAutocapitalization(.never)
          .autocorrectionDisabled()
        Picker("Район", selection: $district) {
          ForEach(state.districts) { Text($0.name).tag($0.id) }
        }
        Button("Сохранить профиль") {
          Task {
            busy = true
            defer { busy = false }
            do {
              state.user = try await state.auth.updateProfile([
                "username": .string(username), "district_id": .string(district),
              ])
              error = nil
            } catch { self.error = userMessage(error) }
          }
        }.disabled(busy || username.count < 3)
      }
      Section {
        Picker("Тема", selection: $state.theme) {
          Text("Системная").tag("system")
          Text("Светлая").tag("light")
          Text("Темная").tag("dark")
        }.onChange(of: state.theme) { _, value in
          UserDefaults.standard.set(value, forKey: "theme")
          Task {
            do { try await state.auth.updateSettings(["theme": .string(value)]) } catch {
              self.error = userMessage(error)
            }
          }
        }
        NavigationLink("Уведомления") { NotificationSettingsView() }
        NavigationLink("Пароль") { PasswordSettingsView() }
        NavigationLink("Заблокированные") { BlocksView() }
        NavigationLink("Мои жалобы и решения") { ModerationInboxView() }
      }
      Section {
        Link("Правила", destination: AppConfiguration.webURL.appendingPathComponent("terms"))
        Link(
          "Конфиденциальность",
          destination: AppConfiguration.webURL.appendingPathComponent("privacy"))
        Link("Поддержка", destination: AppConfiguration.webURL.appendingPathComponent("support"))
      }
      if let error { ErrorNotice(message: error) }
      Section {
        Button("Выйти") { Task { await state.signOut() } }
        Button("Выйти со всех устройств") { logoutAll = true }
        Button("Удалить аккаунт", role: .destructive) { deletePresented = true }
      }
    }.navigationTitle("Настройки").navigationBarTitleDisplayMode(.inline)
      .task {
        username = state.user?.username ?? ""
        district = state.user?.districtId ?? ""
      }
      .sheet(isPresented: $deletePresented) { NavigationStack { DeleteAccountView() } }
      .confirmationDialog(
        "Выйти со всех устройств?", isPresented: $logoutAll, titleVisibility: .visible
      ) {
        Button("Выйти со всех устройств", role: .destructive) {
          Task { await state.signOut(all: true) }
        }
        Button("Отмена", role: .cancel) {}
      }
  }
}

struct PasswordSettingsView: View {
  @Environment(AppState.self) private var state
  @Environment(\.dismiss) private var dismiss
  @State private var usePassword = false
  @State private var currentPassword = ""
  @State private var challenge: Challenge?
  @State private var code = ""
  @State private var proof: String?
  @State private var newPassword = ""
  @State private var confirmation = ""
  @State private var busy = false
  @State private var error: String?
  @State private var requestKey = UUID().uuidString
  @State private var verifyKey = UUID().uuidString
  @State private var saveKey = UUID().uuidString
  var body: some View {
    Form {
      if proof != nil {
        Section {
          SecureField("Новый пароль", text: $newPassword).textContentType(.newPassword)
            .accessibilityIdentifier("newPasswordField")
          SecureField("Повторите пароль", text: $confirmation).textContentType(.newPassword)
            .accessibilityIdentifier("confirmPasswordField")
        } footer: {
          Text("От 15 до 128 символов")
        }
        .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
        Button("Сохранить пароль") { Task { await save() } }.disabled(
          newPassword.count < 15 || newPassword.count > 128 || newPassword != confirmation || busy)
      } else {
        Section("Подтверждение входа") {
          if usePassword {
            SecureField("Текущий пароль", text: $currentPassword).textContentType(.password)
              .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
              .accessibilityIdentifier("currentPasswordField")
            Button("Продолжить") { Task { await verify() } }
              .disabled(currentPassword.isEmpty || currentPassword.count > 128 || busy)
          } else if challenge != nil {
            SecureField("Код из письма", text: $code).keyboardType(.numberPad).textContentType(
              .oneTimeCode
            )
            .accessibilityIdentifier("passwordReauthCode")
            .onChange(of: code) { _, value in code = String(value.filter(\.isNumber).prefix(6)) }
            Button("Продолжить") { Task { await verify() } }.disabled(code.count != 6 || busy)
          } else {
            Button("Получить код подтверждения") { Task { await request() } }.disabled(busy)
          }
          if state.user?.hasPassword == true {
            Button(usePassword ? "Подтвердить по коду" : "Подтвердить паролем") {
              usePassword.toggle()
              currentPassword = ""
              code = ""
              error = nil
            }.frame(minHeight: 44).disabled(busy)
          }
        }
      }
      if busy { ProgressView() }
      if let error { ErrorNotice(message: error) }
    }.navigationTitle("Пароль").navigationBarTitleDisplayMode(.inline)
      .onAppear { usePassword = state.user?.hasPassword == true }
      .onChange(of: currentPassword) { _, _ in verifyKey = UUID().uuidString }
      .onChange(of: code) { _, _ in verifyKey = UUID().uuidString }
      .onChange(of: newPassword) { _, _ in saveKey = UUID().uuidString }
      .onChange(of: confirmation) { _, _ in saveKey = UUID().uuidString }
      .disabled(busy)
  }
  @MainActor private func request() async {
    guard !busy else { return }
    busy = true
    error = nil
    defer { busy = false }
    do {
      challenge = try await state.auth.reauthRequest(operation: "change_password", key: requestKey)
      requestKey = UUID().uuidString
    } catch { self.error = userMessage(error) }
  }
  @MainActor private func verify() async {
    guard !busy else { return }
    busy = true
    error = nil
    defer { busy = false }
    do {
      let result: Record
      if usePassword {
        result = try await state.auth.reauthPassword(
          currentPassword, operation: "change_password", key: verifyKey)
      } else if let challenge {
        result = try await state.auth.reauthVerify(
          challenge: challenge.challengeId, code: code, key: verifyKey)
      } else {
        return
      }
      let value = result.text("reauth_proof")
      guard !value.isEmpty else {
        throw APIError(code: "invalid_response", message: "Не удалось подтвердить вход")
      }
      proof = value
      currentPassword = ""
      code = ""
    } catch { self.error = userMessage(error) }
  }
  @MainActor private func save() async {
    guard !busy, let proof else { return }
    busy = true
    error = nil
    defer { busy = false }
    do {
      state.user = try await state.auth.setPassword(newPassword, proof: proof, key: saveKey)
      if let user = state.user { CacheStore.save(user, key: "account") }
      newPassword = ""
      confirmation = ""
      dismiss()
    } catch {
      if (error as? APIError)?.code == "reauth_required" {
        self.proof = nil
        challenge = nil
        requestKey = UUID().uuidString
      }
      self.error = userMessage(error)
    }
  }
}

struct NotificationSettingsView: View {
  @Environment(AppState.self) private var state
  @State private var preferences: [String: Bool] = [:]
  @State private var error: String?
  private let options = [
    ("hints", "Подсказки"), ("comments", "Комментарии"), ("claims", "Отклики"), ("chats", "Чаты"),
    ("rewards", "Баллы и звания"), ("moderation", "Модерация"),
    ("district_cases", "Новые дела района"), ("thanks", "Благодарности"),
    ("follows", "Отслеживаемые дела"),
  ]
  var body: some View {
    Form {
      Section {
        ForEach(options, id: \.0) { option in
          Toggle(
            option.1,
            isOn: Binding(
              get: { preferences[option.0] ?? false },
              set: { value in
                preferences[option.0] = value
                Task { await save() }
              }))
        }
      }
      if AppConfiguration.pushEnabled {
        Section {
          Button("Разрешить push-уведомления") {
            Task {
              do {
                _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [
                  .alert, .sound, .badge,
                ])
                await MainActor.run { UIApplication.shared.registerForRemoteNotifications() }
              } catch { self.error = userMessage(error) }
            }
          }
        }
      }
      if let error { ErrorNotice(message: error) }
    }.navigationTitle("Уведомления").navigationBarTitleDisplayMode(.inline).task {
      if let values = state.user?.settings?["notification_preferences"]?.object {
        preferences = values.mapValues { $0.bool ?? false }
      }
    }
  }
  @MainActor private func save() async {
    do {
      try await state.auth.updateSettings([
        "notification_preferences": .object(preferences.mapValues(JSONValue.bool))
      ])
      await state.refreshUser()
      error = nil
    } catch { self.error = userMessage(error) }
  }
}

struct BlocksView: View {
  @State private var records = ProfileRecords("/me/blocks")
  var body: some View {
    List {
      if records.loaded && records.items.isEmpty && records.error == nil {
        EmptyNotice(title: "Заблокированных нет", symbol: "person.slash")
      }
      ForEach(records.items) { row in
        HStack {
          Text(row.text("label", fallback: "Участник дела"))
          Spacer()
          Button("Разблокировать") {
            Task {
              do {
                try await ProductRepository().unblock(row.id)
                await records.load()
              } catch { records.error = userMessage(error) }
            }
          }.font(.caption)
        }
      }
      ProfileRecordsFooter(records: records)
    }.navigationTitle("Заблокированные").navigationBarTitleDisplayMode(.inline).task {
      await records.load()
    }.refreshable { await records.load() }
  }
}

struct DeleteAccountView: View {
  @Environment(AppState.self) private var state
  @Environment(\.dismiss) private var dismiss
  @State private var challenge: Challenge?
  @State private var code = ""
  @State private var password = ""
  @State private var passwordMode = false
  @State private var error: String?
  @State private var busy = false
  @State private var key = UUID().uuidString
  @State private var requestKey = UUID().uuidString
  var body: some View {
    Form {
      Section {
        Text(
          "Профиль, дела и ваши сообщения будут скрыты сразу, затем удалены. Восстановить аккаунт не получится."
        )
      }
      if passwordMode {
        Section {
          SecureField("Пароль", text: $password).textContentType(.password)
            .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
            .accessibilityIdentifier("deleteAccountPassword").disabled(busy)
            .onChange(of: password) { _, _ in key = UUID().uuidString }
          Button("Удалить аккаунт", role: .destructive) { Task { await delete() } }
            .disabled(password.isEmpty || password.count > 128 || busy)
        }
      } else if challenge == nil {
        Button("Получить код подтверждения") {
          Task {
            busy = true
            defer { busy = false }
            do {
              challenge = try await state.auth.reauthRequest(key: requestKey)
              requestKey = UUID().uuidString
              error = nil
            } catch { self.error = userMessage(error) }
          }
        }.disabled(busy)
      } else {
        Section {
          SecureField("Код из письма", text: $code).keyboardType(.numberPad).textContentType(
            .oneTimeCode
          ).disabled(busy).onChange(of: code) { _, value in
            code = String(value.filter(\.isNumber).prefix(6))
            key = UUID().uuidString
          }
          Button("Удалить аккаунт", role: .destructive) { Task { await delete() } }.disabled(
            code.count != 6 || busy)
        }
      }
      if state.user?.hasPassword == true {
        Button(passwordMode ? "Подтвердить по коду" : "Подтвердить паролем") {
          passwordMode.toggle()
          password = ""
          code = ""
          error = nil
          key = UUID().uuidString
        }.frame(minHeight: 44).disabled(busy).accessibilityIdentifier("deleteAuthMethodSwitch")
      }
      if busy { ProgressView() }
      if let error { ErrorNotice(message: error) }
    }.navigationTitle("Удаление аккаунта").navigationBarTitleDisplayMode(.inline).toolbar {
      ToolbarItem(placement: .cancellationAction) {
        ToolbarIconButton(label: "Отмена") { dismiss() }
      }
    }.onAppear { passwordMode = state.user?.hasPassword == true }
  }
  @MainActor private func delete() async {
    guard !busy else { return }
    guard passwordMode || challenge != nil else { return }
    busy = true
    defer { busy = false }
    do {
      let result: Record
      if passwordMode {
        result = try await state.auth.reauthPassword(password, key: key)
      } else if let challenge {
        result = try await state.auth.reauthVerify(
          challenge: challenge.challengeId, code: code, key: key)
      } else {
        return
      }
      let deletion = try await state.auth.deleteAccount(proof: result.text("reauth_proof"))
      let receipt = deletion.text("receipt")
      guard !receipt.isEmpty else {
        throw APIError(code: "invalid_response", message: "Не удалось получить статус удаления")
      }
      try KeychainStore.save(receipt, account: "deletion-receipt")
      state.deletionReceipt = receipt
      try await state.clearLocal()
      dismiss()
    } catch { self.error = userMessage(error) }
  }
}

struct DeletionStatusView: View {
  @Environment(AppState.self) private var state
  @Environment(\.scenePhase) private var scenePhase
  @State private var status: String?
  @State private var error: String?
  var body: some View {
    VStack(spacing: 20) {
      Image(systemName: status == "completed" ? "checkmark.circle" : "clock")
        .font(.system(size: 40, weight: .light))
        .foregroundStyle(Palette.accent)
      Text(status == "completed" ? "Аккаунт удален" : "Удаление аккаунта")
        .font(.title2.bold())
      if status == "pending" {
        Text("Профиль и публикации скрыты. Удаление данных продолжается.")
          .foregroundStyle(.secondary).multilineTextAlignment(.center)
      }
      if let error { ErrorNotice(message: error, retry: { Task { await refresh() } }) }
      if status == "completed" {
        Button("Готово") {
          do {
            try KeychainStore.delete(account: "deletion-receipt")
            state.deletionReceipt = nil
          } catch { self.error = userMessage(error) }
        }.buttonStyle(.borderedProminent)
      } else {
        ProgressView()
      }
    }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
      .task(id: scenePhase) {
        guard scenePhase == .active else { return }
        repeat {
          await refresh()
          if status == "completed" { break }
          try? await Task.sleep(for: .seconds(5))
        } while !Task.isCancelled
      }
  }
  @MainActor private func refresh() async {
    guard let receipt = state.deletionReceipt else { return }
    do {
      status = try await state.auth.deletionStatus(receipt: receipt).text("status")
      error = nil
    } catch { self.error = userMessage(error) }
  }
}

struct LimitedAccountView: View {
  @Environment(AppState.self) private var state
  @State private var deleting = false
  var body: some View {
    List {
      Section {
        Text("Аккаунт ограничен").font(.headline)
        NavigationLink("Решение и апелляция") { ModerationInboxView(limited: true) }
      }
      Section {
        Button("Удалить аккаунт", role: .destructive) { deleting = true }
        Button("Выйти") { Task { await state.signOut() } }
      }
    }.navigationTitle("Аккаунт").sheet(isPresented: $deleting) {
      NavigationStack { DeleteAccountView() }
    }
  }
}

struct ModerationInboxView: View {
  var limited = false
  @State private var actions = ProfileRecords("/me/moderation-actions")
  @State private var reports = ProfileRecords("/me/reports")
  @State private var appeals = ProfileRecords("/me/appeals")
  @State private var selected: Record?
  var body: some View {
    List {
      Section("Решения") {
        if actions.loaded && actions.items.isEmpty && actions.error == nil {
          Text("Решений пока нет").foregroundStyle(.secondary)
        }
        ForEach(actions.items) { row in
          VStack(alignment: .leading, spacing: 10) {
            Text(row.text("reason", fallback: "Решение модерации"))
            Text(DateText.relative(row.text("created_at"))).font(.caption).foregroundStyle(
              .secondary)
            Button("Подать апелляцию") { selected = row }
          }
        }
        ProfileRecordsFooter(records: actions)
      }
      Section("Апелляции") {
        ForEach(appeals.items) { row in
          VStack(alignment: .leading, spacing: 6) {
            Text(statusLabel(row.text("status")))
            if !row.text("decision").isEmpty { Text(row.text("decision")).textSelection(.enabled) }
            Text(DateText.relative(row.text("created_at"))).font(.caption).foregroundStyle(
              .secondary)
          }
        }
        if appeals.loaded && appeals.items.isEmpty && appeals.error == nil {
          Text("Апелляций пока нет").foregroundStyle(.secondary)
        }
        ProfileRecordsFooter(records: appeals)
      }
      if !limited {
        Section("Мои жалобы") {
          ForEach(reports.items) { row in
            VStack(alignment: .leading, spacing: 6) {
              Text(statusLabel(row.text("status")))
              Text(DateText.relative(row.text("created_at"))).font(.caption).foregroundStyle(
                .secondary)
            }
          }
          if reports.loaded && reports.items.isEmpty && reports.error == nil {
            Text("Жалоб пока нет").foregroundStyle(.secondary)
          }
          ProfileRecordsFooter(records: reports)
        }
      }
    }.navigationTitle("Модерация").navigationBarTitleDisplayMode(.inline).task { await load() }
      .refreshable { await load() }.sheet(
        item: $selected, onDismiss: { Task { await load() } },
        content: { action in NavigationStack { AppealView(actionID: action.id) } })
  }
  private func statusLabel(_ value: String) -> String {
    switch value {
    case "open", "pending": "На рассмотрении"
    case "in_review": "На проверке"
    case "resolved_action_taken", "accepted": "Решение принято"
    case "dismissed", "rejected": "Отклонено"
    default: "Рассмотрено"
    }
  }
  @MainActor private func load() async {
    await actions.load()
    await appeals.load()
    if !limited { await reports.load() }
  }
}

struct AppealView: View {
  let actionID: String
  @Environment(\.dismiss) private var dismiss
  @State private var text = ""
  @State private var error: String?
  @State private var busy = false
  var body: some View {
    Form {
      TextField("Причина апелляции", text: $text, axis: .vertical).lineLimit(5...12)
      if let error { ErrorNotice(message: error) }
      Button("Отправить апелляцию") {
        Task {
          busy = true
          defer { busy = false }
          do {
            try await ProductRepository().appeal(actionID, text: text)
            dismiss()
          } catch { self.error = userMessage(error) }
        }
      }.disabled(text.count < 5 || busy)
    }.navigationTitle("Апелляция").navigationBarTitleDisplayMode(.inline).toolbar {
      ToolbarItem(placement: .cancellationAction) {
        ToolbarIconButton(label: "Отмена") { dismiss() }
      }
    }
  }
}

struct CommunityReviewView: View {
  @State private var records = ProfileRecords("/community-reviews")
  var body: some View {
    List {
      if records.loaded && records.items.isEmpty && records.error == nil {
        EmptyNotice(title: "Заданий пока нет", symbol: "checkmark.shield")
      }
      ForEach(records.items) { row in
        VStack(alignment: .leading, spacing: 12) {
          Text(row.text("public_context", fallback: row.text("excerpt")))
          Button("Есть нарушение") { Task { await vote(row, "violation") } }
          Button("Нарушения не вижу") { Task { await vote(row, "no_violation") } }
          Button("Недостаточно контекста") { Task { await vote(row, "insufficient_context") } }
        }.buttonStyle(.borderless)
      }
      ProfileRecordsFooter(records: records)
    }.navigationTitle("Помочь модерации").navigationBarTitleDisplayMode(.inline).task {
      await records.load()
    }.refreshable { await records.load() }
  }
  @MainActor private func vote(_ row: Record, _ value: String) async {
    do {
      try await ProductRepository().advisoryVote(row.id, vote: value)
      await records.load()
    } catch { records.error = userMessage(error) }
  }
}
