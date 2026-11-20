import Observation
import SwiftUI

@MainActor @Observable final class FeedModel {
  var items: [CaseItem] = []
  var cursor: String?
  var loading = false
  var error: String?
  var loaded = false
  var cacheKey: String?
  private var generation = 0
  func load(query: [String: String], collection: String = "/cases", reset: Bool = true) async {
    if !reset && (loading || cursor == nil) { return }
    if reset { generation += 1 }
    let start = generation
    loading = true
    error = nil
    var q = query
    if !reset { q["cursor"] = cursor }
    do {
      let page = try await ProductRepository().cases(query: q, collection: collection)
      guard start == generation, !Task.isCancelled else { return }
      if reset {
        items = page.items
      } else {
        let ids = Set(items.map(\.id))
        items += page.items.filter { !ids.contains($0.id) }
      }
      cursor = page.nextCursor
      loaded = true
      if let cacheKey, reset { CacheStore.save(items, key: cacheKey) }
    } catch {
      if start == generation && !Task.isCancelled {
        self.error = userMessage(error)
        if items.isEmpty, let cacheKey, let cached = CacheStore.load([CaseItem].self, key: cacheKey)
        {
          items = cached
          loaded = true
        }
      }
    }
    if start == generation { loading = false }
  }
}

struct FeedView: View {
  @Environment(AppState.self) private var state
  @State private var model = FeedModel()
  @State private var feed = "for_you"
  @State private var category = ""
  @State private var search = ""
  @State private var district = ""
  @State private var status = ""
  @State private var filterPresented = false
  @State private var points: Int?
  @State private var rank = ""
  private var query: [String: String] {
    ["feed": feed, "category": category, "q": search, "district_id": district, "status": status]
  }
  private var filterKey: String {
    [feed, category, search, district, status].joined(separator: "|")
  }
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Picker("Лента", selection: $feed) {
          Text("Для вас").tag("for_you")
          Text("Холодные дела").tag("cold")
        }.pickerStyle(.segmented)
        Button {
          filterPresented = true
        } label: {
          Image(
            systemName: district.isEmpty && status.isEmpty
              ? "slider.horizontal.3" : "line.3.horizontal.decrease.circle.fill"
          ).frame(width: 44, height: 44)
        }.accessibilityLabel("Фильтры")
      }.padding(.horizontal, 16)
      CategoryPicker(selection: $category)
      ScrollView {
        LazyVStack(spacing: 0) {
          if let error = model.error {
            ErrorNotice(message: error) { Task { await model.load(query: query) } }.padding(16)
          }
          if model.items.isEmpty && model.loading { ProgressView().padding(60) }
          if model.items.isEmpty && model.loaded && !model.loading {
            EmptyNotice(title: "По этим фильтрам дел нет", symbol: "magnifyingglass")
            if !category.isEmpty || !search.isEmpty || !district.isEmpty || !status.isEmpty {
              Button("Сбросить фильтры") {
                category = ""
                search = ""
                district = ""
                status = ""
              }
            }
          }
          ForEach(model.items) { item in
            NavigationLink(value: item) { CaseRow(item: item) }.buttonStyle(.plain)
            Rectangle().fill(Palette.separator).frame(height: 0.5)
          }
          if model.cursor != nil {
            Button {
              Task { await model.load(query: query, reset: false) }
            } label: {
              if model.loading { ProgressView() } else { Text("Показать еще") }
            }.padding(20)
          }
        }
      }.refreshable { await model.load(query: query) }
    }
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if #available(iOS 26.0, *) {
        ToolbarItem(placement: .topBarLeading) { Brand().fixedSize() }
          .sharedBackgroundVisibility(.hidden)
      } else {
        ToolbarItem(placement: .topBarLeading) { Brand().fixedSize() }
      }
      ToolbarItem(placement: .topBarTrailing) {
        Button {
          state.selectedTab = 3
        } label: {
          VStack(alignment: .trailing, spacing: 1) {
            if !rank.isEmpty { Text(rank).font(.caption) }
            if let points {
              Text("\(points) баллов").font(.caption2).foregroundStyle(Color.secondary)
            }
          }
        }
      }
    }
    .searchable(
      text: $search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Поиск дел"
    )
    .navigationDestination(for: CaseItem.self) { CaseDetailView(caseID: $0.id) }
    .onChange(of: state.composerPresented) { _, presented in
      if !presented { Task { await model.load(query: query) } }
    }
    .task(id: filterKey) {
      model.cacheKey = filterKey == "for_you||||" ? "feed-" + (state.user?.id ?? "unknown") : nil
      if !search.isEmpty { try? await Task.sleep(for: .milliseconds(350)) }
      guard !Task.isCancelled else { return }
      await model.load(query: query)
    }
    .task {
      if let profile = try? await ProductRepository().progression() {
        points = profile.number("points")
        rank = rankTitle(profile.text("current_rank"))
      }
    }
    .sheet(isPresented: $filterPresented) {
      NavigationStack {
        Form {
          Picker("Район", selection: $district) {
            Text("Все районы").tag("")
            ForEach(state.districts) { Text($0.name).tag($0.id) }
          }
          Picker("Статус", selection: $status) {
            Text("Все").tag("")
            Text("Открытые").tag("open")
            Text("Раскрытые").tag("solved")
          }
        }.navigationTitle("Фильтры").navigationBarTitleDisplayMode(.inline).toolbar {
          ToolbarItem(placement: .confirmationAction) {
            ToolbarIconButton(label: "Готово", symbol: "checkmark") { filterPresented = false }
          }
        }
      }.presentationDetents([.medium])
    }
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
      ).padding(.vertical, 9).foregroundStyle(selection == value ? Palette.accent : .secondary)
        .background(
          selection == value ? Palette.accent.opacity(0.09) : Palette.surface, in: Capsule())
    }.accessibilityAddTraits(selection == value ? .isSelected : [])
  }
}
struct CaseRow: View {
  let item: CaseItem
  @Environment(\.dynamicTypeSize) private var typeSize
  private var accessible: Bool { typeSize.isAccessibilitySize }
  private var metadataLayout: AnyLayout {
    accessible
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
      : AnyLayout(HStackLayout(spacing: 5))
  }
  var body: some View {
    HStack(alignment: .top, spacing: 11) {
      if !accessible { Avatar(name: item.authorDisplayName, anonymous: item.author == nil) }
      VStack(alignment: .leading, spacing: 9) {
        metadataLayout {
          Text(item.authorDisplayName).font(.subheadline.weight(.semibold)).lineLimit(
            accessible ? nil : 1)
          if !accessible { Text("·").foregroundStyle(.tertiary) }
          Text(DateText.relative(item.createdAt)).font(.caption).foregroundStyle(.secondary)
          if !accessible { Spacer(minLength: 0) }
          if item.isMine {
            Image(systemName: "person.crop.circle.badge.checkmark").font(.caption).foregroundStyle(
              .secondary
            ).accessibilityLabel("Ваше дело")
          }
        }
        metadataLayout {
          CategoryLabel(category: item.category, direction: item.lostDirection)
          Text(item.statusText).font(.caption).foregroundStyle(
            item.lifecycle == "solved" ? .green : .secondary)
        }
        Text(item.story).font(.body).lineSpacing(3).lineLimit(accessible ? nil : 5)
          .multilineTextAlignment(.leading)
          .foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
        if let count = item.photoCount, count > 0 {
          Color.clear.overlay {
            CasePhotoView(caseID: item.id, index: 0, version: item.version)
          }.frame(height: 165).clipped().background(Palette.surface)
            .overlay(alignment: .bottomTrailing) {
              if count > 1 {
                Label("\(count)", systemImage: "photo.on.rectangle").font(.caption.bold())
                  .foregroundStyle(.white).padding(7)
                  .background(.black.opacity(0.65), in: Capsule()).padding(8)
              }
            }.clipShape(RoundedRectangle(cornerRadius: 12))
        }
        metadataLayout {
          Label(item.placeLabel, systemImage: "mappin").lineLimit(accessible ? nil : 1)
          if !accessible { Text("·") }
          Text(item.occurredLabel).lineLimit(accessible ? nil : 1)
        }.font(.caption).foregroundStyle(.secondary)
        HStack(spacing: 24) {
          Label("\(item.commentCount ?? 0)", systemImage: "bubble")
          Label("\(item.hintCount ?? 0)", systemImage: "lightbulb")
          Spacer()
          if let distance = item.distanceM {
            Text(
              distance < 1000
                ? "≈ \(Int(distance / 100) * 100) м" : String(format: "≈ %.1f км", distance / 1000))
          }
          if item.isFollowed == true {
            Image(systemName: "bookmark.fill").foregroundStyle(Palette.accent)
          }
        }.font(.caption).foregroundStyle(.secondary)
      }
    }.padding(.horizontal, 16).padding(.vertical, 17).contentShape(Rectangle())
  }
}

struct CaseCollectionView: View {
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
        if model.loaded && model.items.isEmpty { EmptyNotice(title: "Дел пока нет") }
        ForEach(model.items) { item in
          NavigationLink {
            CaseDetailView(caseID: item.id)
          } label: {
            CaseRow(item: item)
          }.buttonStyle(.plain)
          Divider()
        }
        if model.cursor != nil {
          Button("Показать еще") {
            Task { await model.load(query: query, collection: collection, reset: false) }
          }.padding()
        }
      }
    }.navigationTitle(title).navigationBarTitleDisplayMode(.inline).task {
      await model.load(query: query, collection: collection)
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
