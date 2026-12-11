import Combine
import Observation
import SwiftUI

@MainActor @Observable final class FeedModel {
  var items: [CaseItem] = []
  var cursor: String?
  var loading = false
  var error: String?
  var loaded = false
  private var generation = 0
  private var activeCollection = "/cases"
  private var preferredDistrictID: String?
  private var pendingReset: (query: [String: String], collection: String)?
  private let savedCollection: Bool
  private let repository: ProductRepository
  private enum Change {
    case bookmark(CaseItem)
    case edited(CaseItem)
    case removed(String)
    case synchronized(CaseItem)
  }

  @ObservationIgnored private var pendingChanges: [Change] = []
  @ObservationIgnored private var subscription: AnyCancellable?
  @ObservationIgnored private var retainSavedSelection = false
  private static let changes = PassthroughSubject<Change, Never>()

  init(savedCollection: Bool = false, repository: ProductRepository = ProductRepository()) {
    self.savedCollection = savedCollection
    self.repository = repository
    subscription = Self.changes.sink { [weak self] change in
      guard let self else { return }
      if loading { pendingChanges.append(change) }
      apply(change)
    }
  }

  static func didEdit(_ item: CaseItem) {
    changes.send(.edited(item))
  }

  private func apply(_ change: Change) {
    switch change {
    case .removed(let id): items.removeAll { $0.id == id }
    case .synchronized(let item):
      if let index = items.firstIndex(where: { $0.id == item.id }) {
        guard items[index].version <= item.version else { return }
        items[index] = item
        if activeCollection == "/cases/nearby" { items.sort(by: orderedBefore) }
      } else if cursor == nil || items.last.map({ orderedBefore(item, $0) }) == true {
        let index = items.firstIndex(where: { orderedBefore(item, $0) }) ?? items.endIndex
        items.insert(item, at: index)
      }
    case .bookmark(let item):
      applyBookmark(item)
    case .edited(var item):
      guard let index = items.firstIndex(where: { $0.id == item.id }),
            items[index].version <= item.version else { return }
      // These fields belong to the current collection and can change independently of a case edit.
      item.distanceM = items[index].distanceM
      item.isFollowed = items[index].isFollowed ?? item.isFollowed
      items[index] = item
    }
  }

  static func follow(_ item: CaseItem, enabled: Bool) async throws {
    try await ProductRepository().follow(item.id, enabled: enabled)
    var updated = item
    updated.isFollowed = enabled
    changes.send(.bookmark(updated))
  }

  func savedCollectionVisible(_ visible: Bool) {
    // Keep the origin of a pushed NavigationLink alive until the reader returns.
    retainSavedSelection = !visible
    if visible { items.removeAll { $0.isFollowed == false } }
  }

  private func applyBookmark(_ item: CaseItem) {
    if savedCollection, item.isFollowed == false, !retainSavedSelection {
      items.removeAll { $0.id == item.id }
    } else if let index = items.firstIndex(where: { $0.id == item.id }) {
      items[index].isFollowed = item.isFollowed
    } else if savedCollection, item.isFollowed == true, loaded {
      items.insert(item, at: 0)
    }
  }

  /// Fetch only invalidated IDs, with the same server-side membership and permission filters.
  func receive(_ event: RealtimeEvent, query: [String: String], collection: String = "/cases", districtID: String? = nil) async {
    preferredDistrictID = districtID
    activeCollection = collection
    switch event {
    case .reset:
      if loading { pendingReset = (query, collection) }
      else { await load(query: query, collection: collection) }
    case .change(let change):
      guard ["case", "bookmark"].contains(change.kind), let id = change.caseID ?? change.id else { return }
      let start = generation
      do {
        var filter = query
        filter["ids"] = id
        let page = try await repository.cases(query: filter, collection: collection)
        guard start == generation, !Task.isCancelled else { return }
        let update: Change = page.items.first(where: { $0.id == id }).map(Change.synchronized) ?? .removed(id)
        if loading { pendingChanges.append(update) }
        apply(update)
      } catch { /* A reconnect reconciles the collection; keep the visible page usable. */ }
    }
  }

  private func orderedBefore(_ left: CaseItem, _ right: CaseItem) -> Bool {
    if activeCollection == "/cases/nearby" {
      let a = left.distanceM ?? .infinity, b = right.distanceM ?? .infinity
      return a == b ? left.id < right.id : a < b
    }
    if activeCollection == "/cases", let preferredDistrictID {
      let a = left.districtId == preferredDistrictID, b = right.districtId == preferredDistrictID
      if a != b { return a }
    }
    return left.createdAt == right.createdAt ? left.id > right.id : left.createdAt > right.createdAt
  }

  func clear() {
    generation += 1
    items = []
    cursor = nil
    loading = false
    loaded = false
    error = nil
    pendingChanges.removeAll()
    pendingReset = nil
  }
  func load(query: [String: String], collection: String = "/cases", reset: Bool = true) async {
    if !reset && (loading || cursor == nil) { return }
    if reset { generation += 1 }
    let start = generation
    let minimum = reset ? items.count : 0
    activeCollection = collection
    loading = true
    error = nil
    pendingChanges.removeAll()
    defer {
      if start == generation {
        // Replay changes committed while this page request was in flight.
        for change in pendingChanges { apply(change) }
        pendingChanges.removeAll()
        loading = false
        if let pending = pendingReset {
          pendingReset = nil
          Task {
            guard start == generation else { return }
            await receive(.reset, query: pending.query, collection: pending.collection, districtID: preferredDistrictID)
          }
        }
      }
    }
    var q = query
    if !reset { q["cursor"] = cursor }
    do {
      let page: Page<CaseItem>
      if reset && minimum > 20 {
        page = try await Page<CaseItem>.collect(while: { count, _ in count < minimum }) { cursor in
          var pageQuery = query
          pageQuery["cursor"] = cursor
          return try await self.repository.cases(query: pageQuery, collection: collection)
        }
      } else {
        page = try await repository.cases(query: q, collection: collection)
      }
      guard start == generation, !Task.isCancelled else { return }
      if reset {
        items = page.items
      } else {
        let ids = Set(items.map(\.id))
        items += page.items.filter { !ids.contains($0.id) }
      }
      cursor = page.nextCursor
      loaded = true
    } catch {
      if start == generation && !Task.isCancelled {
        self.error = userMessage(error)
      }
    }
  }
}

private struct FeedFilters: Equatable {
  var feed = "for_you"
  var category = ""
  var district = ""
  var status = ""

  func query(search: String) -> [String: String] {
    ["feed": feed, "category": category, "q": search, "district_id": district, "status": status]
  }
  var collectionTitle: String {
    switch feed {
    case "cold": "Ищут больше месяца"
    case "complex": "Сложные поиски"
    default: "Все объявления"
    }
  }
}

struct FeedView: View {
  @Environment(AppState.self) private var state
  @State private var model = FeedModel()
  @State private var filters = FeedFilters()
  @State private var filterPresented = false
  @State private var searching = false
  @State private var search = ""
  @State private var displayedQuery: [String: String]?
  @State private var complexAvailable = false
  @FocusState private var searchFocused: Bool
  private var query: [String: String] {
    filters.query(search: search.trimmingCharacters(in: .whitespacesAndNewlines))
  }
  var body: some View {
    VStack(spacing: 0) {
      if searching {
        HStack(spacing: 10) {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("Поиск объявлений", text: $search)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .submitLabel(.search).focused($searchFocused)
            .onSubmit { searchFocused = false }
            .onAppear { searchFocused = true }
            .accessibilityIdentifier("feedSearchField")
          if !search.isEmpty {
            ToolbarIconButton(label: "Очистить поиск", symbol: "xmark.circle.fill") { search = "" }
          }
        }.padding(.horizontal, 13).frame(minHeight: 44)
          .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14))
          .padding(.horizontal, 16).padding(.vertical, 8)
      }
      if filters != FeedFilters() {
        Button {
          filterPresented = true
        } label: {
          HStack(spacing: 7) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill")
            Text(activeFilters).multilineTextAlignment(.leading)
            Spacer()
            Image(systemName: "chevron.down")
          }.font(.subheadline.weight(.medium)).padding(.horizontal, 18).frame(minHeight: 44)
        }.buttonStyle(.plain)
      }
      if isOpeningFeed {
        if let error = model.error {
          FeedLoadFailure(message: error) { Task { await refresh() } }
        } else {
          FeedSkeleton()
        }
      } else {
        feedRows
      }
    }
    .navigationBarTitleDisplayMode(.inline)
    .toolbar(isOpeningFeed ? .hidden : .automatic, for: .tabBar)
    .toolbar {
      ToolbarItem(placement: .principal) { Brand(size: 26).fixedSize() }
      if !isOpeningFeed {
        if #available(iOS 26.0, *) {
          ToolbarItem(placement: .topBarLeading) { filterButton }
            .sharedBackgroundVisibility(.hidden)
          ToolbarItem(placement: .topBarTrailing) { searchButton }
            .sharedBackgroundVisibility(.hidden)
        } else {
          ToolbarItem(placement: .topBarLeading) { filterButton }
          ToolbarItem(placement: .topBarTrailing) { searchButton }
        }
      }
    }
    .task(id: query) {
      let request = query
      if displayedQuery != request {
        model.clear()
        displayedQuery = request
      }
      if !request["q", default: ""].isEmpty {
        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
      }
      for await event in state.live.events() {
        guard !Task.isCancelled else { return }
        await model.receive(event, query: request, districtID: state.user?.districtId)
      }
    }
    .task {
      if let profile = try? await ProductRepository().progression() {
        complexAvailable = ["detective", "inspector", "legend"].contains(profile.text("rank_key"))
      }
    }
    .sheet(isPresented: $filterPresented) {
      FeedFilterSheet(
        filters: filters, districts: state.districts, complexAvailable: complexAvailable
      ) {
        filters = $0
      }
    }
  }
  private var isOpeningFeed: Bool {
    !model.loaded && !searching && search.isEmpty && filters == FeedFilters()
  }

  private var feedRows: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        if let error = model.error {
          ErrorNotice(message: error) { Task { await refresh() } }.padding(16)
        }
        if model.items.isEmpty && model.loading { ProgressView().padding(50) }
        ForEach(model.items) { item in
          CaseRow(item: item, showsActions: true)
          InsetDivider()
        }
        if model.cursor != nil {
          LoadMoreButton(loading: model.loading) { await model.load(query: query, reset: false) }
            .padding(.vertical, 8)
        }
      }
    }
    .overlay {
      if model.loaded && !model.loading && model.items.isEmpty && model.error == nil {
        if filters != FeedFilters() || !search.isEmpty {
          EmptyNotice(title: "Объявления не найдены", symbol: "magnifyingglass",
                      action: ("Сбросить поиск и фильтры", {
                        filters = FeedFilters()
                        search = ""
                        searchFocused = false
                      }))
        } else {
          EmptyNotice(title: "Объявлений пока нет", symbol: "text.below.photo")
            .allowsHitTesting(false)
        }
      }
    }
    .scrollDismissesKeyboard(.interactively).refreshable { await refresh() }
  }

  private var filterButton: some View {
    ToolbarIconButton(
      label: "Фильтры",
      symbol: filters == FeedFilters()
        ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill"
    ) {
      filterPresented = true
    }
    .foregroundStyle(filters == FeedFilters() ? Color.primary : Palette.accent)
    .accessibilityIdentifier("feedFilters")
  }

  private var searchButton: some View {
    ToolbarIconButton(
      label: searching ? "Закрыть поиск" : "Поиск",
      symbol: searching ? "xmark" : "magnifyingglass"
    ) {
      searching.toggle()
      if !searching { search = "" }
    }.foregroundStyle(.primary).accessibilityIdentifier("feedSearch")
  }

  private var activeFilters: String {
    [
      filters.feed == "for_you" ? nil : filters.collectionTitle,
      CaseCategory(rawValue: filters.category)?.title,
      state.districts.first { $0.id == filters.district }?.name,
      filters.status.isEmpty ? nil : filters.status == "open" ? "Открытые" : "Завершенные",
    ]
    .compactMap { $0 }.joined(separator: " · ")
  }
  @MainActor private func refresh() async {
    await model.load(query: query)
  }
}

private struct FeedFilterSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State var filters: FeedFilters
  let districts: [CatalogItem]
  let complexAvailable: Bool
  let apply: (FeedFilters) -> Void

  var body: some View {
    NavigationStack {
      Form {
        Section("Подборка") {
          pick("Все объявления", "rectangle.stack", value: "for_you")
          pick("Ищут больше месяца", "calendar", value: "cold")
          if complexAvailable { pick("Сложные поиски", "square.stack.3d.up", value: "complex") }
        }
        Section {
          Picker("Категория", selection: $filters.category) {
            Text("Все").tag("")
            ForEach(CaseCategory.allCases) { Text($0.title).tag($0.rawValue) }
          }
          Picker("Район", selection: $filters.district) {
            Text("Все районы").tag("")
            ForEach(districts) { Text($0.name).tag($0.id) }
          }
          if filters.feed == "for_you" {
            Picker("Статус", selection: $filters.status) {
              Text("Любой").tag("")
              Text("Открытые").tag("open")
              Text("Завершенные").tag("solved")
            }
          }
        }
        if filters != FeedFilters() { Button("Сбросить фильтры") { filters = FeedFilters() } }
      }
      .navigationTitle("Фильтры").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        RoundToolbarItem(placement: .cancellationAction) {
          ToolbarIconButton(label: "Отмена") { dismiss() }
        }
        RoundToolbarItem(placement: .confirmationAction) {
          ToolbarIconButton(label: "Готово", symbol: "checkmark") {
            apply(filters)
            dismiss()
          }
        }
      }
    }.presentationDetents([.large]).presentationDragIndicator(.visible)
  }
  private func pick(_ title: String, _ symbol: String, value: String) -> some View {
    Button {
      filters.feed = value
      if value != "for_you" { filters.status = "" }
    } label: {
      HStack(spacing: 12) {
        Image(systemName: symbol).frame(width: 24).foregroundStyle(.secondary)
        Text(title).foregroundStyle(.primary)
        Spacer()
        if filters.feed == value { Image(systemName: "checkmark").foregroundStyle(Palette.accent) }
      }.contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityAddTraits(filters.feed == value ? .isSelected : [])
  }
}

struct CategoryPicker: View {
  @Binding var selection: String
  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        chip("Все", value: "")
        ForEach(CaseCategory.allCases) { chip($0.title, value: $0.rawValue) }
      }.padding(.horizontal, 16).padding(.vertical, 10)
    }
  }
  private func chip(_ title: String, value: String) -> some View {
    Button {
      selection = value
    } label: {
      Text(title).font(.subheadline.weight(selection == value ? .semibold : .regular)).padding(
        .horizontal, 13
      ).padding(.vertical, 9).foregroundStyle(selection == value ? Color.primary : .secondary)
        .background(
          selection == value ? Palette.accent.opacity(0.09) : Palette.surface, in: Capsule())
    }.accessibilityAddTraits(selection == value ? .isSelected : [])
  }
}

struct ListingContext: View {
  let item: CaseItem
  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) {
        category
        status
      }
      VStack(alignment: .leading, spacing: 5) {
        category
        status
      }
    }
  }
  private var category: some View {
    CategoryLabel(category: item.category, direction: item.lostDirection)
  }
  @ViewBuilder private var status: some View {
    if !item.canInteract {
      Label(
        item.statusText,
        systemImage: item.lifecycle == "solved" ? "checkmark.circle" : "circle.dotted"
      )
      .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
    }
  }
}

private enum PostLayout {
  static let avatar: CGFloat = 40
  static let columnGap: CGFloat = 10
  static let textInset = NitiMetrics.gutter + avatar + columnGap
}

struct CaseRow: View {
  let item: CaseItem
  var showsActions = false
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var saving = false
  @State private var saveError: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top, spacing: PostLayout.columnGap) {
        if showsActions, let author = item.author {
          NavigationLink { PublicProfileView(userID: author.id) } label: { avatar }
            .buttonStyle(.plain).accessibilityLabel("Профиль \(author.username)")
        } else {
          avatar
        }
        VStack(alignment: .leading, spacing: 0) {
          if showsActions {
            NavigationLink { CaseDetailView(caseID: item.id) } label: { post }.buttonStyle(.plain)
              .accessibilityIdentifier("listing-\(item.id)")
          } else {
            post
            summary
          }
        }
      }.padding(.horizontal, NitiMetrics.gutter)

      if showsActions {
        if item.visiblePhotoCount > 0 {
          CasePhotoGallery(item: item, feedLeadingInset: PostLayout.textInset).padding(.top, 10)
        }
        VStack(alignment: .leading, spacing: 0) {
          actions
          if let saveError { ErrorNotice(message: saveError) }
        }.padding(.leading, typeSize.isAccessibilitySize ? NitiMetrics.gutter : PostLayout.textInset)
          .padding(.trailing, NitiMetrics.gutter)
      }
    }
    .padding(.top, 13).padding(.bottom, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
  }

  private var avatar: some View {
    Avatar(name: item.authorDisplayName, anonymous: item.author == nil, size: PostLayout.avatar,
           userID: item.author?.id, avatarVersion: item.author?.avatarVersion)
      .frame(width: PostLayout.avatar, height: NitiMetrics.hit, alignment: .top)
      .contentShape(.interaction, Rectangle().inset(by: -2))
  }

  private var post: some View {
    VStack(alignment: .leading, spacing: 6) {
      PostByline(
        name: item.authorDisplayName, isMine: item.isMine,
        date: DateText.relative(item.createdAt))
      Text(item.story).font(.body).lineSpacing(1)
        .lineLimit(typeSize.isAccessibilitySize ? nil : 6).multilineTextAlignment(.leading)
      if !showsActions, item.visiblePhotoCount > 0 {
        Color.clear.aspectRatio(4.0 / 3.0, contentMode: .fit).overlay {
          CasePhotoView(caseID: item.id, index: 0, version: item.version, thumbnail: true)
        }.clipped().background(Palette.surface).clipShape(RoundedRectangle(cornerRadius: 14))
          .accessibilityLabel("Фото: \(item.visiblePhotoCount)")
      }
      CaseLocationLine(item: item)
      ListingContext(item: item)
    }.frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle()).accessibilityElement(children: .combine)
  }

  private var commentsLabel: some View {
    Label("\(item.commentCount ?? 0)", systemImage: "bubble.right")
      .accessibilityLabel("Комментарии: \(item.commentCount ?? 0)")
  }

  @ViewBuilder private var hintsLabel: some View {
    if let count = item.hintCount, count > 0 {
      Label("\(count)", systemImage: "lightbulb")
        .accessibilityLabel("Подсказки: \(count)")
    }
  }

  private var actions: some View {
    HStack(spacing: 6) {
      NavigationLink {
        CaseDetailView(caseID: item.id, opensComments: true)
      } label: {
        commentsLabel.frame(minWidth: NitiMetrics.hit, minHeight: NitiMetrics.hit, alignment: .leading)
          .contentShape(Rectangle())
      }
      if item.isMine, (item.hintCount ?? 0) > 0 {
        NavigationLink { HintsView(caseID: item.id) } label: {
          hintsLabel.frame(minWidth: NitiMetrics.hit, minHeight: NitiMetrics.hit).contentShape(Rectangle())
        }
      } else {
        hintsLabel
      }
      ShareLink(item: AppConfiguration.webURL.appendingPathComponent("c/\(item.publicNumber)")) {
        Image(systemName: "paperplane").frame(width: NitiMetrics.hit, height: NitiMetrics.hit).contentShape(Rectangle())
      }.accessibilityLabel("Поделиться")
      Spacer(minLength: 0)
      Button {
        Task {
          guard !saving else { return }
          saving = true
          defer { saving = false }
          let enabled = item.isFollowed != true
          do {
            try await FeedModel.follow(item, enabled: enabled)
            saveError = nil
          } catch { saveError = userMessage(error) }
        }
      } label: {
        Group {
          if saving {
            ProgressView().controlSize(.small)
          } else {
            Image(systemName: item.isFollowed == true ? "bookmark.fill" : "bookmark")
              .foregroundStyle(item.isFollowed == true ? Palette.accent : .primary)
          }
        }.frame(width: NitiMetrics.hit, height: NitiMetrics.hit)
          .contentShape(Rectangle())
      }.disabled(saving)
        .accessibilityIdentifier("bookmark-\(item.id)")
        .accessibilityLabel(item.bookmarkActionTitle)
        .accessibilityAddTraits(item.isFollowed == true ? .isSelected : [])
    }.buttonStyle(.plain)
      .font(.system(size: NitiMetrics.actionIcon, weight: .regular))
      .foregroundStyle(.primary)
      .labelStyle(PostActionLabelStyle())
  }

  private var summary: some View {
    HStack(spacing: 16) {
      commentsLabel
      hintsLabel
      if item.isFollowed == true {
        Image(systemName: "bookmark.fill").foregroundStyle(Palette.accent)
          .accessibilityLabel("В сохраненных")
      }
    }.font(.subheadline).foregroundStyle(.secondary).labelStyle(PostActionLabelStyle())
      .padding(.vertical, 9)
  }
}

private struct PostActionLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 5) {
      configuration.icon
      configuration.title.font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
    }
  }
}

struct PostByline: View {
  let name: String
  var isMine = false
  let date: String

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: 7) {
        author
        timestamp
      }
      VStack(alignment: .leading, spacing: 2) {
        author
        timestamp
      }
    }
  }

  private var author: some View {
    Text(isMine ? "\(name) · Вы" : name).font(.headline)
      .foregroundStyle(.primary)
  }

  private var timestamp: some View {
    Text(date).font(.footnote).foregroundStyle(.secondary)
  }
}

struct CaseLocationLine: View {
  let item: CaseItem

  var body: some View {
    let parts = [item.placeLabel, item.occurredLabel].filter { !$0.isEmpty }
    if !parts.isEmpty || item.distanceM != nil {
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        Image(systemName: "mappin.and.ellipse").accessibilityHidden(true)
        Text((parts + [distance].compactMap { $0 }).joined(separator: " · "))
          .multilineTextAlignment(.leading)
      }.font(.footnote).foregroundStyle(.secondary)
    }
  }

  private var distance: String? {
    guard let meters = item.distanceM else { return nil }
    return meters < 1000
      ? "≈ \(Int(meters / 100) * 100) м" : String(format: "≈ %.1f км", meters / 1000)
  }
}

struct CaseCollectionView: View {
  @Environment(AppState.self) private var state
  let title: String
  let collection: String
  var query: [String: String] = [:]
  @State private var model = FeedModel()
  var body: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        if let error = model.error {
          ErrorNotice(message: error) {
            Task { await model.load(query: query, collection: collection) }
          }.padding()
        }
        if model.loading && model.items.isEmpty { ProgressView().padding(50) }
        ForEach(model.items) { item in
          CaseRow(item: item, showsActions: true)
          InsetDivider()
        }
        if model.cursor != nil {
          LoadMoreButton(loading: model.loading) {
            await model.load(query: query, collection: collection, reset: false)
          }
        }
      }
    }
    .emptyState(model.loaded && !model.loading && model.items.isEmpty && model.error == nil,
                title: "Объявлений пока нет", symbol: "text.below.photo")
    .navigationTitle(title).navigationBarTitleDisplayMode(.inline).task {
      for await event in state.live.events() {
        guard !Task.isCancelled else { return }
        await model.receive(event, query: query, collection: collection, districtID: state.user?.districtId)
      }
    }.refreshable { await model.load(query: query, collection: collection) }
  }
}

func rankTitle(_ rank: String) -> String {
  switch rank {
  case "eyewitness": "Очевидец"
  case "tracker": "Следопыт"
  case "sleuth": "Сыщик"
  case "detective": "Детектив"
  case "inspector": "Инспектор"
  case "legend": "Легенда Niti"
  default: rank
  }
}
