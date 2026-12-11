import Observation
import SwiftUI
import UserNotifications

struct ProfileView: View {
  @AppStorage("niti.profile.notificationSettingsOffered") private var offeredNotificationSettings = false
  @State private var showsNotificationSettings = false
  @Environment(\.scenePhase) private var phase
  @Environment(\.openURL) private var openURL
  @Environment(AppState.self) private var state
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var segment = 0
  @State private var own = FeedModel()
  @State private var saved = FeedModel(savedCollection: true)
  private var model: FeedModel { segment == 0 ? own : saved }
  private var collection: String { segment == 0 ? "/me/cases" : "/me/followed-cases" }
  private var location: String? {
    let city = state.cities.first(where: { $0.id == state.user?.cityId })?.name
    let district = state.districts.first(where: { $0.id == state.user?.districtId })?.name
    let parts = [city, district == city ? nil : district].compactMap { $0 }.filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  var body: some View {
    GeometryReader { viewport in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          profileHeader
          if let error = model.error {
            ErrorNotice(message: error) { Task { await reload() } }.padding()
          }
          if model.loading && model.items.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 42)
          } else if model.loaded && model.items.isEmpty && model.error == nil {
            Spacer(minLength: 8)
            EmptyNotice(
              title: segment == 0 ? "Объявлений пока нет" : "Нет сохраненных объявлений",
              symbol: segment == 0 ? "text.below.photo" : "bookmark",
              action: segment == 0 ? ("Добавить первое объявление", { state.composerPresented = true }) : nil)
            Spacer(minLength: 8)
          }
          LazyVStack(spacing: 0) {
            ForEach(model.items) { item in
              CaseRow(item: item, showsActions: true)
              InsetDivider()
            }
            if model.cursor != nil {
              LoadMoreButton(loading: model.loading) {
                await model.load(query: [:], collection: collection, reset: false)
              }
            }
          }
        }
        .frame(minHeight: viewport.size.height, alignment: .top)
      }
    }.background(Palette.background).navigationTitle("").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        RoundToolbarItem(placement: .topBarLeading) {
          NavigationLink {
            ReputationView()
          } label: {
            Image(systemName: "chart.bar.xaxis").foregroundStyle(.primary)
          }.accessibilityLabel("Репутация")
        }
        RoundToolbarItem(placement: .topBarTrailing) {
          NavigationLink {
            SettingsView()
          } label: {
            Image(systemName: "gearshape").foregroundStyle(.primary)
          }.accessibilityLabel("Настройки")
        }
      }
      .task(id: state.selectedTab) {
        guard phase == .active, state.selectedTab == .profile else { return }
        let push = PushNotifications.shared
        let status = await push.authorizationStatus()
        guard !Task.isCancelled, state.selectedTab == .profile else { return }
        if status == .notDetermined {
          await push.requestPermission()
        } else if status == .denied && !offeredNotificationSettings {
          offeredNotificationSettings = true
          showsNotificationSettings = true
        }
      }
      .alert("Включить уведомления?", isPresented: $showsNotificationSettings) {
        Button("Открыть настройки") {
          if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
        }
        Button("Не сейчас", role: .cancel) {}
      } message: {
        Text("Разрешите Niti сообщать об откликах и новых сообщениях.")
      }
      .onAppear { saved.savedCollectionVisible(true) }
      .onDisappear { saved.savedCollectionVisible(false) }
      .task(id: segment) {
        for await event in state.live.events() {
          guard !Task.isCancelled else { return }
          await model.receive(event, query: [:], collection: collection)
        }
      }
      .refreshable {
        await reload()
        await state.refreshUser()
      }
  }
  @ViewBuilder private var profileHeader: some View {
    ProfileIdentity(
      name: state.user?.username ?? "", subtitle: location, symbol: "mappin",
      userID: state.user?.id, avatarVersion: state.user?.avatarVersion
    ).padding(.horizontal, 16).padding(.top, 8)
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
    layout {
      NavigationLink {
        ClaimsView()
      } label: {
        action("Мои отклики", symbol: "bubble.left.and.bubble.right")
      }
      NavigationLink {
        HintsView()
      } label: {
        action("Мои подсказки", symbol: "lightbulb")
      }
    }.buttonStyle(.plain).padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 4)
    ProfileSections(selection: $segment)
    if segment == 1 {
      NavigationLink {
        SavedCommentsView()
      } label: {
        HStack(spacing: 10) {
          Label("Сохраненные комментарии", systemImage: "text.bubble")
            .font(.subheadline.weight(.semibold))
          Spacer()
          Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12).frame(minHeight: NitiMetrics.hit)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14))
      }
      .buttonStyle(.plain).padding(.horizontal, NitiMetrics.gutter).padding(.top, 8)
      .accessibilityIdentifier("openSavedComments")
    }
  }

  private func action(_ title: LocalizedStringKey, symbol: String) -> some View {
    HStack(spacing: 8) {
      Image(systemName: symbol).font(.system(size: NitiMetrics.secondaryIcon, weight: .medium))
        .accessibilityHidden(true)
      Text(title).font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
    }
    .padding(.horizontal, 8).padding(.vertical, 7)
    .frame(maxWidth: .infinity, minHeight: NitiMetrics.hit)
    .background(Palette.surface, in: Capsule())
  }
  private func reload() async { await model.load(query: [:], collection: collection) }
}

struct ProfileIdentity: View {
  let name: String
  let subtitle: String?
  let symbol: String
  var userID: String?
  var avatarVersion: String?
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    HStack(alignment: .center, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Text(name).font(.title2.bold()).tracking(-0.5)
          .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
        if let subtitle, !subtitle.isEmpty {
          Label(subtitle, systemImage: symbol)
            .font(.subheadline).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
      if !typeSize.isAccessibilitySize {
        Avatar(name: name, size: 64, userID: userID, avatarVersion: avatarVersion)
          .accessibilityHidden(true)
      }
    }.padding(.vertical, 2)
  }
}

private struct ProfileSections: View {
  @Binding var selection: Int
  @Environment(\.dynamicTypeSize) private var typeSize
  private let titles: [LocalizedStringKey] = ["Мои объявления", "Сохраненные"]

  var body: some View {
    let stacked = typeSize.isAccessibilitySize
    let layout = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
    layout {
      ForEach(titles.indices, id: \.self) { index in
        let selected = selection == index
        Button { selection = index } label: {
          HStack(spacing: 8) {
            Text(titles[index])
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(selected ? Color.primary : Color.secondary)
            if stacked && selected {
              Image(systemName: "checkmark").font(.subheadline.bold()).accessibilityHidden(true)
            }
          }
          .padding(.horizontal, 4).padding(.vertical, 8).frame(minHeight: 44)
          .overlay(alignment: .bottom) {
            if selected && !stacked { Rectangle().fill(.primary).frame(height: 2) }
          }
          .frame(maxWidth: .infinity, alignment: stacked ? .leading : .center)
          .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
      }
    }.padding(.horizontal, 16).background(alignment: .bottom) { InsetDivider() }
  }
}

private struct ReputationView: View {
  @State private var profile: Record?
  @State private var error: String?
  var body: some View {
    List {
      if let error { ErrorNotice(message: error) { Task { await load() } } }
      if let profile {
        Section {
          VStack(alignment: .leading, spacing: 8) {
            Label(rankTitle(profile.text("current_rank")), systemImage: "seal")
              .font(.headline).foregroundStyle(Palette.accent)
            Text("\(profile.number("points")) баллов").font(.title.bold())
            if !profile.text("next_rank").isEmpty,
              case .number(let progress) = profile.values["progress"]
            {
              ProgressView(value: progress).tint(Palette.accent)
              Text("Следующее звание — \(rankTitle(profile.text("next_rank")))").font(.caption)
                .foregroundStyle(.secondary)
            }
            if !profile.text("monthly_title").isEmpty {
              Text(profile.text("monthly_title")).font(.subheadline)
            }
          }.padding(.vertical, 6)
          NavigationLink("Звания и значки") { RankView(profile: profile) }
          NavigationLink("История баллов") { LedgerView() }
        }
        Section("Участие") {
          LabeledContent(
            "Подтвержденные раскрытия", value: String(profile.number("confirmed_solved_count")))
          LabeledContent("Отправленные подсказки", value: String(profile.number("sent_hint_count")))
          LabeledContent("Полезные подсказки", value: String(profile.number("helpful_hint_count")))
          if let reputation = profile.values["reputation"]?.int {
            LabeledContent("Доля полезных подсказок", value: "\(reputation)%")
            LabeledContent("Оценок", value: String(profile.number("review_count")))
          }
        }
      } else if error == nil {
        ProgressView().frame(maxWidth: .infinity)
      }
      Section {
        NavigationLink {
          ThanksListView()
        } label: {
          Label("Благодарности", systemImage: "heart")
        }
        NavigationLink {
          RankingView()
        } label: {
          Label("Битва районов", systemImage: "chart.bar")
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
    }.listStyle(.insetGrouped).navigationTitle("Репутация").task { await load() }.refreshable { await load() }
  }
  private func load() async {
    do {
      profile = try await ProductRepository().progression()
      error = nil
    } catch { if !Task.isCancelled { self.error = userMessage(error) } }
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
          EmptyNotice(title: "Значков пока нет", symbol: "rosette").padding(.vertical, 8)
        }
      }
      Section("Шерлок района") {
        Text("Победитель месячного рейтинга района. Титул действует следующий месяц.").font(
          .subheadline)
      }
    }.listStyle(.insetGrouped).navigationTitle("Звания и значки").navigationBarTitleDisplayMode(.inline)
  }
}

struct RankingView: View {
  @Environment(AppState.self) private var state
  @State private var districts: [Record] = []
  @State private var users: [Record] = []
  @State private var selected = ""
  @State private var month = 0
  @State private var rankingLoaded = false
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
        if rankingLoaded && districts.isEmpty && error == nil {
          EmptyNotice(title: "За этот месяц нет результатов", symbol: "chart.bar")
        }
        ForEach(districts) { record in
          Button {
            selected = record.text("district_id")
            Task { await loadUsers() }
          } label: {
            HStack {
              Text("\(record.number("place"))").foregroundStyle(.secondary).frame(width: 24)
              Text(record.text("name")).foregroundStyle(.primary)
              Spacer()
              Text("\(record.number("score"))").fontWeight(.semibold).foregroundStyle(.primary)
            }
          }.listRowBackground(
            selected == record.text("district_id") ? Palette.accent.opacity(0.06) : nil)
        }
      }
      Section("Участники района") {
        if rankingLoaded && users.isEmpty && error == nil && !districts.isEmpty {
          EmptyNotice(title: "Участников пока нет", symbol: "person.2")
        }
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
    }.listStyle(.insetGrouped).navigationTitle("Битва районов").navigationBarTitleDisplayMode(.inline).task(id: monthKey) {
      if selected.isEmpty { selected = state.user?.districtId ?? "" }
      await load()
    }.refreshable { await load() }
  }
  @MainActor private func load() async {
    rankingLoaded = false
    do {
      districts = try await ProductRepository().records(
        "/rankings/districts", query: ["city_id": state.user?.cityId ?? "", "month": monthKey]
      ).items
      error = nil
      await loadUsers()
      rankingLoaded = true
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
  @State private var records = ProfileRecords("/me/points-ledger")
  var body: some View {
    List {
      ForEach(records.items) { row in
        HStack {
          VStack(alignment: .leading, spacing: 5) {
            Text(reasonTitle(row.text("reason"))).font(.subheadline)
            Text(DateText.relative(row.text("created_at"))).font(.caption).foregroundStyle(
              .secondary)
          }
          Spacer()
          Text(row.number("amount").formatted(.number.sign(strategy: .always()))).font(.headline)
            .foregroundStyle(row.number("amount") >= 0 ? Color.primary : .red)
        }
      }
      ProfileRecordsFooter(records: records)
    }.listStyle(.insetGrouped)
      .emptyState(records.isEmpty, title: "Начислений пока нет", symbol: "list.bullet.rectangle")
      .navigationTitle("История баллов").navigationBarTitleDisplayMode(.inline)
      .task { await records.load() }.refreshable { await records.load() }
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
}

@MainActor @Observable private final class ProfileRecords {
  var items: [Record] = []
  var cursor: String?
  var loading = false
  var loaded = false
  var error: String?
  var isEmpty: Bool { loaded && !loading && items.isEmpty && error == nil }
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
    if records.cursor != nil {
      LoadMoreButton(loading: records.loading) { await records.load(more: true) }
    } else if records.loading {
      ProgressView().frame(maxWidth: .infinity)
    }
  }
}

struct ThanksListView: View {
  @State private var records = ProfileRecords("/me/thanks")
  var body: some View {
    List {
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
    }.listStyle(.insetGrouped)
      .emptyState(records.isEmpty, title: "Благодарностей пока нет", symbol: "heart.text.square")
      .navigationTitle("Благодарности").navigationBarTitleDisplayMode(.inline).task {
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
  @FocusState private var editingName: Bool
  @State private var username = ""
  @State private var district = ""
  @State private var error: String?
  @State private var busy = false
  @State private var saved = false
  @State private var deletePresented = false
  @State private var logoutAll = false
  private var changed: Bool {
    username != (state.user?.username ?? "") || district != (state.user?.districtId ?? "")
  }
  private var validName: Bool { username.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 }

  var body: some View {
    @Bindable var state = state
    Form {
      if let user = state.user {
        Section {
          EditableProfileAvatar(user: user)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 2, trailing: 16))
        }
      }
      Section {
        LabeledContent {
          TextField("Ник", text: $username)
            .multilineTextAlignment(.trailing).textInputAutocapitalization(.never)
            .autocorrectionDisabled().focused($editingName).submitLabel(.done)
            .onSubmit { editingName = false; if changed && validName { Task { await saveDetails() } } }
            .accessibilityIdentifier("settingsUsername")
        } label: { settingsLabel("Ник", icon: "at") }
        NavigationLink {
          ProfileDistrictPicker(places: state.districts, selected: $district)
        } label: {
          LabeledContent {
            Text(state.districts.first(where: { $0.id == district })?.name ?? "Выбрать")
          } label: { settingsLabel("Район", icon: "mappin.and.ellipse") }
        }
      } footer: {
        if saved && !changed {
          Label("Профиль сохранен", systemImage: "checkmark").font(.footnote)
        }
        if let error { ErrorNotice(message: error) }
      }
      Section("Приложение") {
        Picker(selection: $state.theme) {
          Text("Системная").tag("system")
          Text("Светлая").tag("light")
          Text("Темная").tag("dark")
        } label: { settingsLabel("Тема", icon: "circle.lefthalf.filled") }
        .onChange(of: state.theme) { _, value in
          UserDefaults.standard.set(value, forKey: "theme")
          Task {
            do { try await state.auth.updateSettings(["theme": .string(value)]) } catch {
              self.error = userMessage(error)
            }
          }
        }
        NavigationLink { NotificationSettingsView() } label: { settingsLabel("Уведомления", icon: "bell") }
      }
      Section("Безопасность") {
        NavigationLink { PasswordSettingsView() } label: { settingsLabel("Пароль", icon: "key") }
        NavigationLink { BlocksView() } label: { settingsLabel("Заблокированные", icon: "hand.raised") }
        NavigationLink { ModerationInboxView() } label: { settingsLabel("Мои жалобы и решения", icon: "flag") }
      }
      Section("О приложении") {
        Link("Правила", destination: AppConfiguration.webURL.appendingPathComponent("terms"))
        Link(
          "Конфиденциальность",
          destination: AppConfiguration.webURL.appendingPathComponent("privacy"))
        Link("Поддержка", destination: AppConfiguration.webURL.appendingPathComponent("support"))
      }
      Section("Аккаунт") {
        Button("Выйти") { Task { await state.signOut() } }
        Button("Выйти со всех устройств") { logoutAll = true }
        Button("Удалить аккаунт", role: .destructive) { deletePresented = true }
      }
    }.navigationTitle("Настройки").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if changed {
          RoundToolbarItem(placement: .confirmationAction) {
            if busy { ProgressView() } else {
              ToolbarIconButton(label: "Сохранить профиль", symbol: "checkmark") {
                Task { await saveDetails() }
              }.disabled(!validName)
            }
          }
        }
      }
      .task(id: state.user?.id) {
        username = state.user?.username ?? ""
        district = state.user?.districtId ?? ""
      }
      .onChange(of: username) { _, _ in saved = false }
      .onChange(of: district) { _, _ in saved = false }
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
  private func settingsLabel(_ title: LocalizedStringKey, icon: String) -> some View {
    HStack(spacing: 10) {
      Image(systemName: icon).font(.system(size: NitiMetrics.secondaryIcon, weight: .regular))
        .foregroundStyle(.secondary).frame(width: 24).accessibilityHidden(true)
      Text(title)
    }
  }

  @MainActor private func saveDetails() async {
    guard !busy, validName, changed else { return }
    var changes: [String: JSONValue] = [:]
    if username != state.user?.username {
      changes["username"] = .string(username.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    if district != (state.user?.districtId ?? "") { changes["district_id"] = .string(district) }
    busy = true
    defer { busy = false }
    do {
      try await state.saveProfileDetails(changes)
      username = state.user?.username ?? username
      district = state.user?.districtId ?? district
      saved = true
      error = nil
    } catch { self.error = userMessage(error) }
  }

}


private struct ProfileDistrictPicker: View {
  let places: [CatalogItem]
  @Binding var selected: String
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    List(places) { place in
      Button {
        selected = place.id
        dismiss()
      } label: {
        HStack {
          Text(place.name)
          Spacer()
          if selected == place.id {
            Image(systemName: "checkmark").foregroundStyle(Palette.accent).accessibilityHidden(true)
          }
        }.contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityAddTraits(selected == place.id ? .isSelected : [])
    }.listStyle(.insetGrouped).navigationTitle("Район").navigationBarTitleDisplayMode(.inline)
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
  @State private var saving = false
  @Environment(\.scenePhase) private var scenePhase
  private let push = PushNotifications.shared
  private let options = [
    ("comments", "Комментарии и ответы"), ("claims", "Отклики на объявления"),
    ("hints", "Подсказки"), ("chats", "Сообщения в чатах"),
    ("rewards", "Баллы и звания"), ("moderation", "Модерация"),
    ("district_cases", "Новые дела района"), ("thanks", "Благодарности"),
    ("follows", "Отслеживаемые дела"), ("announcements", "Новости Niti"),
  ]
  var body: some View {
    Form {
      if AppConfiguration.pushEnabled {
        Section("На этом iPhone") {
          if push.serverAvailable == false {
            Text("Серверные push-уведомления пока не подключены").foregroundStyle(.secondary)
          } else if push.serverAvailable == true {
            switch push.permission {
            case .denied:
              Button("Открыть настройки уведомлений") {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                  UIApplication.shared.open(url)
                }
              }
            case .notDetermined:
              Button("Разрешить уведомления") { Task { await push.requestPermission() } }
            default:
              LabeledContent("Уведомления", value: push.registered ? "Включены" : "Подключение")
            }
          } else if push.error == nil {
            ProgressView()
          }
          if let message = push.error {
            ErrorNotice(message: message) { Task { await push.synchronize(account: state.user?.id) } }
          }
        }
      }
      Section {
        NearbyRecommendationSettings(account: state.user?.id)
      } header: {
        Text("Рядом")
      } footer: {
        Text("Напомним, когда вы окажетесь примерно в 350 м от места пропажи.")
      }
      Section("События") {
        ForEach(options, id: \.0) { option in
          Toggle(
            option.1,
            isOn: Binding(
              get: { preferences[option.0] ?? !["district_cases", "announcements"].contains(option.0) },
              set: { value in
                guard !saving else { return }
                let previous = preferences[option.0]
                preferences[option.0] = value
                saving = true
                Task { await save(option.0, value: value, previous: previous) }
              }))
            .accessibilityIdentifier("notificationPreference.\(option.0)")
        }
      }
      .disabled(saving)
      if let error { ErrorNotice(message: error) }
    }.navigationTitle("Уведомления").navigationBarTitleDisplayMode(.inline).task(id: scenePhase) {
      guard scenePhase == .active else { return }
      if let values = state.user?.settings?["notification_preferences"]?.object {
        preferences = values.mapValues { $0.bool ?? false }
      }
      await push.synchronize(account: state.user?.id)
    }
  }
  @MainActor private func save(_ key: String, value: Bool, previous: Bool?) async {
    defer { saving = false }
    do {
      try await state.auth.updateSettings([
        "notification_preferences": .object([key: .bool(value)])
      ])
      await state.refreshUser()
      error = nil
    } catch { preferences[key] = previous; self.error = userMessage(error) }
  }
}

struct BlocksView: View {
  @State private var records = ProfileRecords("/me/blocks")
  var body: some View {
    List {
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
    }.listStyle(.insetGrouped)
      .emptyState(records.isEmpty, title: "Заблокированных нет", symbol: "person.slash")
      .navigationTitle("Заблокированные").navigationBarTitleDisplayMode(.inline).task {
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
      RoundToolbarItem(placement: .cancellationAction) {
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
    }.listStyle(.insetGrouped).navigationTitle("Аккаунт").sheet(isPresented: $deleting) {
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
  private var empty: Bool { (limited || reports.isEmpty) && actions.isEmpty && appeals.isEmpty }

  var body: some View {
    List {
      if !limited && !reports.isEmpty {
        Section("Мои жалобы") {
          ForEach(reports.items) { row in
            VStack(alignment: .leading, spacing: 8) {
              heading(reportTitle(row.text("target_type")), symbol: "flag", row: row)
              Text(ReportReasons.title(row.text("reason"))).font(.subheadline.weight(.semibold))
              if !row.text("details").isEmpty { Text(row.text("details")).textSelection(.enabled) }
              status(row.text("status"))
            }.padding(.vertical, 6)
          }
          ProfileRecordsFooter(records: reports)
        }
      }
      if !actions.isEmpty {
        Section("Решения") {
          ForEach(actions.items) { row in
            VStack(alignment: .leading, spacing: 10) {
              heading(actionTitle(row.text("action")), symbol: "checkmark.shield", row: row)
              Text(row.text("reason")).textSelection(.enabled)
              if appeals.items.contains(where: { $0.text("moderation_action_id") == row.id }) {
                Label("Апелляция подана", systemImage: "checkmark.circle").font(.footnote).foregroundStyle(.secondary)
              } else {
                Button { selected = row } label: {
                  Label("Подать апелляцию", systemImage: "arrow.uturn.backward")
                }.buttonStyle(.bordered).buttonBorderShape(.capsule)
              }
            }.padding(.vertical, 6)
          }
          ProfileRecordsFooter(records: actions)
        }
      }
      if !appeals.isEmpty {
        Section("Апелляции") {
          ForEach(appeals.items) { row in
            VStack(alignment: .leading, spacing: 9) {
              let action = actions.items.first { $0.id == row.text("moderation_action_id") }
              heading(action.map { actionTitle($0.text("action")) } ?? "Апелляция", symbol: "text.bubble", row: row)
              if !row.text("body").isEmpty { Text(row.text("body")).textSelection(.enabled) }
              status(row.text("status"))
              if !row.text("decision").isEmpty { Text(row.text("decision")).font(.subheadline).textSelection(.enabled) }
            }.padding(.vertical, 6)
          }
          ProfileRecordsFooter(records: appeals)
        }
      }
    }.listStyle(.insetGrouped)
      .emptyState(empty, title: limited ? "Решений пока нет" : "Жалоб и решений пока нет", symbol: "flag")
      .navigationTitle(limited ? "Решения и апелляции" : "Жалобы и решения")
      .navigationBarTitleDisplayMode(.inline).task { await load() }
      .refreshable { await load() }
      .sheet(item: $selected, onDismiss: { Task { await load() } }) {
        action in NavigationStack { AppealView(actionID: action.id) }
      }
  }

  private func heading(_ title: String, symbol: String, row: Record) -> some View {
    HStack(alignment: .center, spacing: 12) {
      Image(systemName: symbol).font(.system(size: NitiMetrics.secondaryIcon, weight: .medium))
        .frame(width: 38, height: 38).background(Palette.surface, in: Circle())
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(title).font(.headline).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        Text(DateText.relative(row.text("created_at"))).font(.footnote).foregroundStyle(.secondary)
      }
    }
  }

  private func reportTitle(_ target: String) -> String {
    switch target {
    case "case": "Жалоба на объявление"
    case "comment": "Жалоба на комментарий"
    case "hint": "Жалоба на подсказку"
    case "claim": "Жалоба на отклик"
    case "message": "Жалоба на сообщение"
    case "thanks": "Жалоба на благодарность"
    case "user": "Жалоба на профиль"
    default: "Жалоба"
    }
  }

  private func actionTitle(_ value: String) -> String {
    switch value {
    case "ban", "ban_author": "Аккаунт заблокирован"
    case "unban": "Аккаунт разблокирован"
    case "request_edit": "Нужны правки"
    case "reject": "Публикация отклонена"
    case "approve": "Публикация одобрена"
    case "restore": "Публикация восстановлена"
    case "remove": "Материал удален"
    case "close_case": "Объявление закрыто"
    case "penalty", "reverse_award", "restore_award": "Изменение баллов"
    case "reverse_resolution", "restore_resolution": "Изменение результата поиска"
    default: "Решение модерации"
    }
  }

  private func status(_ value: String) -> some View {
    let info: (String, String) = switch value {
    case "open", "pending": ("На рассмотрении", "clock")
    case "in_review": ("На проверке", "magnifyingglass")
    case "resolved_action_taken": ("Приняты меры", "checkmark.circle")
    case "dismissed": ("Жалоба отклонена", "minus.circle")
    case "upheld": ("Решение оставлено в силе", "checkmark.shield")
    case "overturned": ("Решение отменено", "arrow.uturn.backward.circle")
    default: ("Рассмотрено", "checkmark.circle")
    }
    return Label(info.0, systemImage: info.1).font(.footnote.weight(.medium))
      .padding(.horizontal, 9).padding(.vertical, 5).background(Palette.surface, in: Capsule())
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
      RoundToolbarItem(placement: .cancellationAction) {
        ToolbarIconButton(label: "Отмена") { dismiss() }
      }
    }
  }
}

struct CommunityReviewView: View {
  @State private var records = ProfileRecords("/community-reviews")
  var body: some View {
    List {
      ForEach(records.items) { row in
        VStack(alignment: .leading, spacing: 12) {
          Text(row.text("public_context", fallback: row.text("excerpt")))
          Button("Есть нарушение") { Task { await vote(row, "violation") } }
          Button("Нарушения не вижу") { Task { await vote(row, "no_violation") } }
          Button("Недостаточно контекста") { Task { await vote(row, "insufficient_context") } }
        }.buttonStyle(.borderless)
      }
      ProfileRecordsFooter(records: records)
    }.listStyle(.insetGrouped)
      .emptyState(records.isEmpty, title: "Заданий пока нет", symbol: "checkmark.shield")
      .navigationTitle("Помочь модерации").navigationBarTitleDisplayMode(.inline).task {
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
