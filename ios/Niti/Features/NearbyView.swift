import CoreLocation
import MapKit
import Observation
import SwiftUI

@MainActor @Observable
final class LocationStore: NSObject, @preconcurrency CLLocationManagerDelegate {
  private let manager = CLLocationManager()
  private(set) var authorization: CLAuthorizationStatus
  private(set) var coordinate: CLLocationCoordinate2D?
  private(set) var fullAccuracy: Bool
  private(set) var updates = 0
  private(set) var locating = false
  private(set) var unavailable = false
  private var waitingForAuthorization = false

  var authorized: Bool { authorization == .authorizedWhenInUse || authorization == .authorizedAlways }
  var denied: Bool { authorization == .denied || authorization == .restricted }

  override init() {
    authorization = manager.authorizationStatus
    fullAccuracy = manager.accuracyAuthorization == .fullAccuracy
    super.init()
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
  }

  func requestOnboardingPermission() {
    guard manager.authorizationStatus == .notDetermined,
          !UserDefaults.standard.bool(forKey: "onboardingLocationPromptRequested") else { return }
    UserDefaults.standard.set(true, forKey: "onboardingLocationPromptRequested")
    manager.requestWhenInUseAuthorization()
  }

  func requestCoordinate(allowPrompt: Bool) {
    authorization = manager.authorizationStatus
    guard !locating else { return }
    unavailable = false
    if authorized {
      locating = true
      manager.requestLocation()
    } else if authorization == .notDetermined && allowPrompt {
      locating = true
      waitingForAuthorization = true
      manager.requestWhenInUseAuthorization()
    }
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    authorization = manager.authorizationStatus
    fullAccuracy = manager.accuracyAuthorization == .fullAccuracy
    if authorized && waitingForAuthorization {
      waitingForAuthorization = false
      manager.requestLocation()
    } else if !authorized && authorization != .notDetermined {
      waitingForAuthorization = false
      locating = false
      coordinate = nil
    }
  }

  static func recentFix(in locations: [CLLocation], now: Date = .now) -> CLLocation? {
    locations.last {
      let age = now.timeIntervalSince($0.timestamp)
      return (-5...90).contains(age) && $0.horizontalAccuracy >= 0 &&
        CLLocationCoordinate2DIsValid($0.coordinate)
    }
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    locating = false
    guard authorized, let fix = Self.recentFix(in: locations) else {
      unavailable = authorized
      return
    }
    coordinate = fix.coordinate
    updates += 1
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    authorization = manager.authorizationStatus
    locating = false
    unavailable = !denied
  }
}

private enum NearbyPanel: Int {
  case handle, preview, list

  func step(_ direction: Int) -> Self {
    Self(rawValue: min(2, max(0, rawValue + direction))) ?? self
  }

  func height(in available: CGFloat, accessible: Bool) -> CGFloat {
    let compact = min(available, accessible ? 84.0 : 60.0)
    switch self {
    case .handle: return compact
    case .preview: return min(available, max(compact, available * (accessible ? 0.62 : 0.42)))
    case .list: return min(available, max(compact, available * 0.87))
    }
  }
}

private struct NearbyPoint: Hashable {
  let latitude: Double
  let longitude: Double

  init?(_ item: CaseItem) {
    guard let latitude = item.latitude, let longitude = item.longitude else { return nil }
    self.latitude = latitude
    self.longitude = longitude
  }
}

private struct NearbyPin: Identifiable {
  let point: NearbyPoint
  let first: CaseItem
  var count: Int
  var id: String { first.id }
}

struct NearbyView: View {
  @Environment(AppState.self) private var state
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var scenePhase
  @Namespace private var mapScope
  @State private var location = LocationStore()
  @State private var model = FeedModel()
  @State private var position: MapCameraPosition = .region(
    .init(
      center: .init(latitude: 43.2389, longitude: 76.8897),
      span: .init(latitudeDelta: 0.045, longitudeDelta: 0.045)))
  @State private var center = CLLocationCoordinate2D(latitude: 43.2389, longitude: 76.8897)
  @State private var cameraCenter = CLLocationCoordinate2D(latitude: 43.2389, longitude: 76.8897)
  @State private var panel = NearbyPanel.preview
  @State private var showLocationSettings = false
  @State private var showLocationFailure = false
  @State private var requestedInitialCenter = false
  @State private var explicitLocationRequest = false
  @State private var radius = 2000
  @State private var category = ""
  @State private var usingLocation = false
  @State private var selectedPoint: NearbyPoint?
  @State private var focusedID: String?
  @State private var detail: CaseItem?
  @State private var scrollTarget: String?
  private var pins: [NearbyPin] {
    var pins: [NearbyPin] = []
    var indexes: [NearbyPoint: Int] = [:]
    for item in model.items {
      guard let point = NearbyPoint(item) else { continue }
      if let index = indexes[point] {
        pins[index].count += 1
      } else {
        indexes[point] = pins.count
        pins.append(NearbyPin(point: point, first: item, count: 1))
      }
    }
    return pins
  }
  private var visibleItems: [CaseItem] {
    guard panel == .preview, let selectedPoint else { return model.items }
    return model.items.filter { NearbyPoint($0) == selectedPoint }
  }

  private var query: [String: String] {
    [
      "lat": String(center.latitude), "lon": String(center.longitude), "radius_m": String(radius),
      "category": category,
    ]
  }
  private var moved: Bool {
    abs(cameraCenter.latitude - center.latitude) > 0.001
      || abs(cameraCenter.longitude - center.longitude) > 0.001
  }
  private var liveCityIDs: [String] {
    let origin = CLLocation(latitude: center.latitude, longitude: center.longitude)
    let nearest = state.cities.compactMap { city -> (String, Double)? in
      guard let lat = city.latitude, let lon = city.longitude else { return nil }
      return (city.id, origin.distance(from: CLLocation(latitude: lat, longitude: lon)))
    }.min { $0.1 < $1.1 }?.0
    let cities = Set(model.items.compactMap(\.cityId)).subtracting(nearest.map { [$0] } ?? []).sorted()
    return Array(((nearest.map { [$0] } ?? []) + cities).prefix(5))
  }
  private var syncKey: String { queryKey + "|" + liveCityIDs.joined(separator: ",") }
  private var queryKey: String { "\(center.latitude)|\(center.longitude)|\(radius)|\(category)" }

  var body: some View {
    GeometryReader { geometry in
      let height = panel.height(in: geometry.size.height, accessible: typeSize.isAccessibilitySize)
      ZStack(alignment: .bottom) {
        map
          .safeAreaPadding(.bottom, geometry.safeAreaInsets.bottom +
            NearbyPanel.handle.height(in: geometry.size.height, accessible: typeSize.isAccessibilitySize) + 14)
          .ignoresSafeArea(.container)
        drawer(height: height)
          .padding(.horizontal, 8).padding(.bottom, 6)
      }
      .overlay(alignment: .top) { mapControls }
    }
    .toolbar(.hidden, for: .navigationBar)
    .toolbarBackground(.hidden, for: .tabBar)
    .onChange(of: state.cities.first(where: { $0.id == state.user?.cityId }), initial: true) { _, city in
      guard !usingLocation, !position.positionedByUser, let lat = city?.latitude,
            let lon = city?.longitude else { return }
      let coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
      center = coordinate
      cameraCenter = coordinate
      position = .region(.init(center: coordinate, latitudinalMeters: 4500, longitudinalMeters: 4500))
    }
    .task(id: syncKey) {
      selectedPoint = nil
      focusedID = nil
      scrollTarget = nil
      for await event in state.live.events(cityIDs: liveCityIDs) {
        guard !Task.isCancelled else { return }
        await model.receive(event, query: query, collection: "/cases/nearby")
      }
    }
    .task(id: state.selectedTab == .nearby && scenePhase == .active && location.authorized) {
      guard state.selectedTab == .nearby, scenePhase == .active, location.authorized,
            !requestedInitialCenter, !position.positionedByUser else { return }
      requestedInitialCenter = true
      location.requestCoordinate(allowPrompt: false)
    }
    .onChange(of: location.denied) {
      if location.denied {
        usingLocation = false
        requestedInitialCenter = false
        explicitLocationRequest = false
      }
    }
    .onChange(of: location.unavailable) {
      if location.unavailable && explicitLocationRequest {
        explicitLocationRequest = false
        showLocationFailure = true
      }
    }
    .onChange(of: location.updates) { _, _ in
      let shouldCenter = explicitLocationRequest || !position.positionedByUser
      explicitLocationRequest = false
      guard state.selectedTab == .nearby, scenePhase == .active, shouldCenter,
            let coordinate = location.coordinate else { return }
      center = coordinate
      cameraCenter = coordinate
      usingLocation = true
      position = .region(
        .init(center: coordinate, latitudinalMeters: 4500, longitudinalMeters: 4500))
    }
    .alert("Доступ к геопозиции", isPresented: $showLocationSettings) {
      Button("Открыть настройки") {
        if let url = URL(string: UIApplication.openSettingsURLString) {
          UIApplication.shared.open(url)
        }
      }
      Button("Отмена", role: .cancel) {}
    } message: {
      Text("Разрешите геопозицию в настройках iPhone или выберите место на карте.")
    }
    .alert("Не удалось определить геопозицию", isPresented: $showLocationFailure) {
      Button("Повторить") { locate() }
      Button("Отмена", role: .cancel) {}
    }
    .sheet(item: $detail) { item in
      NavigationStack {
        CaseDetailView(caseID: item.id).toolbar {
          RoundToolbarItem(placement: .cancellationAction) {
            ToolbarIconButton(label: "Закрыть") { detail = nil }
          }
        }
      }
    }
  }

  private var map: some View {
    let highlightedPoint =
      selectedPoint ?? model.items.first(where: { $0.id == focusedID }).flatMap(NearbyPoint.init)
    return Map(position: $position, scope: mapScope) {
      if location.authorized && state.selectedTab == .nearby && scenePhase == .active { UserAnnotation() }
      ForEach(pins) { pin in
        Annotation(
          pin.first.placeLabel,
          coordinate: .init(latitude: pin.point.latitude, longitude: pin.point.longitude)
        ) {
          let focused = highlightedPoint == pin.point
          Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
              selectedPoint = pin.point
              focusedID = pin.id
              panel = .preview
              scrollTarget = pin.id
            }
          } label: {
            Group {
              if pin.count > 1 {
                Text("\(pin.count)").monospacedDigit()
              } else {
                Image(systemName: CaseCategory(rawValue: pin.first.category)?.symbol ?? "mappin")
              }
            }
            .font(.system(size: 15, weight: .bold)).foregroundStyle(focused ? Palette.onAccent : .primary)
            .frame(width: focused ? 39 : 34, height: focused ? 39 : 34)
            .background(focused ? Palette.accent : Palette.background, in: Circle())
            .overlay(
              Circle().stroke(focused ? Palette.background : Palette.separator, lineWidth: 1.5)
            )
            .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
            .frame(width: 44, height: 44).contentShape(Rectangle())
          }.buttonStyle(.plain)
            .accessibilityLabel(
              pin.count > 1
                ? "Объявлений в этой точке: \(pin.count)"
                : "\(pin.first.placeLabel), \(pin.first.story)"
            )
            .accessibilityIdentifier("nearbyMapPin-\(pin.id)")
        }.annotationTitles(.hidden)
      }
    }
    .mapStyle(.standard(elevation: .flat, emphasis: .muted))
    .mapControls {}
    .onMapCameraChange(frequency: .onEnd) { cameraCenter = $0.region.center }
  }

  private var mapControls: some View {
    HStack(alignment: .top, spacing: 8) {
      MapCompass(scope: mapScope)
      Spacer(minLength: 0)
      if moved {
        Button {
          center = cameraCenter
          usingLocation = false
        } label: {
          Label("Искать здесь", systemImage: "magnifyingglass")
            .font(.subheadline.weight(.semibold)).padding(.horizontal, 14).frame(minHeight: 44)
        }.buttonStyle(.plain).modifier(MapGlass(shape: Capsule()))
          .accessibilityLabel("Искать в этой области")
      }
      Spacer(minLength: 0)
      VStack(spacing: 8) {
        Button(action: locate) {
          Image(systemName: usingLocation && !moved ? "location.fill" : "location")
            .font(.system(size: NitiMetrics.actionIcon, weight: .medium))
            .frame(width: NitiMetrics.hit, height: NitiMetrics.hit).contentShape(Circle())
        }.buttonStyle(.plain).modifier(MapGlass(shape: Circle()))
          .accessibilityLabel("Использовать мою геопозицию")
          .accessibilityValue(location.locating ? "Определяем геопозицию" : usingLocation && !moved ? "Карта у вашей геопозиции" : "")
        if #unavailable(iOS 27.0) {
          Button { state.composerPresented = true } label: {
            Image(systemName: "plus").font(.system(size: NitiMetrics.actionIcon, weight: .medium))
              .frame(width: 44, height: 44).contentShape(Circle())
          }.buttonStyle(.plain).modifier(MapGlass(shape: Circle()))
            .accessibilityLabel("Создать объявление").accessibilityIdentifier("createCaseAction")
        }
      }
    }.padding(.horizontal, 12).padding(.top, 8)
  }

  private func locate() {
    if location.denied {
      showLocationSettings = true
    } else {
      explicitLocationRequest = true
      location.requestCoordinate(allowPrompt: true)
    }
  }

  private func drawer(height: CGFloat) -> some View {
    let outline = RoundedRectangle(cornerRadius: 30, style: .continuous)
    return VStack(spacing: 0) {
      drawerHeader
      if panel != .handle {
        filterBar
        InsetDivider()
      }
      results
        .accessibilityHidden(panel == .handle)
        .allowsHitTesting(panel != .handle)
        .frame(maxHeight: panel == .handle ? 0 : .infinity).clipped()
    }
    .frame(maxWidth: .infinity).frame(height: height, alignment: .top)
    .clipShape(outline)
    .modifier(MapGlass(shape: outline))
  }

  private var drawerHeader: some View {
    HStack(spacing: 6) {
      Button {
        changePanel(panel == .handle ? .preview : .handle)
      } label: {
        HStack(spacing: 8) {
          Text(panel == .preview && selectedPoint != nil ? "В этой точке" : "Объявления рядом")
            .font(.title3.weight(.bold)).lineLimit(2)
          if panel == .handle {
            Text("\(radius / 1000) км").font(.caption).foregroundStyle(.secondary)
          }
          Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
      }.buttonStyle(.plain)
        .accessibilityLabel(panel == .handle ? "Развернуть список" : "Свернуть список")
        .accessibilityValue(
          panel == .handle ? "Свернут" : panel == .list ? "Полный список" : "Краткий список"
        )
        .accessibilityIdentifier("nearbyDrawer")
        .accessibilityAdjustableAction { direction in
          switch direction {
          case .increment: changePanel(panel.step(1))
          case .decrement: changePanel(panel.step(-1))
          @unknown default: break
          }
        }
      Button {
        changePanel(panel == .list ? .preview : .list)
      } label: {
        Image(systemName: panel == .list ? "arrow.down.right.and.arrow.up.left" : "list.bullet")
          .font(.system(size: NitiMetrics.actionIcon, weight: .medium))
          .frame(width: NitiMetrics.hit, height: NitiMetrics.hit)
      }.buttonStyle(.plain)
        .accessibilityLabel(panel == .list ? "Краткий список" : "Полный список")
        .accessibilityIdentifier("nearbyFullList")
    }
    .padding(.horizontal, 16).padding(.top, 9)
    .overlay(alignment: .top) {
      Capsule().fill(.tertiary).frame(width: 36, height: 4).padding(.top, 5)
        .accessibilityHidden(true).allowsHitTesting(false)
    }
    .contentShape(Rectangle())
    .simultaneousGesture(
      DragGesture(minimumDistance: 12).onEnded { drag in
        let distance = drag.translation.height
        if abs(distance) >= 18, abs(distance) > abs(drag.translation.width) {
          changePanel(panel.step(distance < 0 ? 1 : -1))
        }
      })
  }

  private var filterBar: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 6) {
        ForEach([1000, 2000, 5000], id: \.self) { distance in
          let selected = radius == distance
          Button {
            radius = distance
          } label: {
            Text("\(distance / 1000) км")
              .font(.subheadline.weight(selected ? .semibold : .medium))
              .padding(.horizontal, 15).padding(.vertical, 6)
              .background(selected ? Palette.surface : .clear, in: Capsule())
              .overlay { Capsule().strokeBorder(Palette.separator, lineWidth: 1) }
              .frame(minHeight: 44).contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        }
        Menu {
          Picker("Категория", selection: $category) {
            Text("Все категории").tag("")
            ForEach(CaseCategory.allCases) { Text($0.title).tag($0.rawValue) }
          }
        } label: {
          HStack(spacing: 5) {
            Image(systemName: "slider.horizontal.3")
            Text(CaseCategory(rawValue: category)?.title ?? "Категория")
          }.font(.subheadline.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 6)
            .foregroundStyle(.primary)
            .background(category.isEmpty ? Color.clear : Palette.surface, in: Capsule())
            .overlay { Capsule().strokeBorder(Palette.separator, lineWidth: 1) }
            .frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("Категория")
          .accessibilityValue(CaseCategory(rawValue: category)?.title ?? "Все")
      }
    }
    .contentMargins(.horizontal, 16, for: .scrollContent)
    .scrollIndicators(.hidden).padding(.bottom, 5)
  }

  private var results: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        if let error = model.error {
          ErrorNotice(message: error) { Task { await load() } }.padding()
        }
        if model.loading && model.items.isEmpty { ProgressView().padding(24) }
        ForEach(visibleItems) { item in
          Button {
            focusedID = item.id
            detail = item
          } label: {
            CaseRow(item: item)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(focusedID == item.id ? Palette.accent.opacity(0.06) : .clear)
              .overlay(alignment: .leading) {
                if focusedID == item.id { Rectangle().fill(Palette.accent).frame(width: 3) }
              }
              .overlay(alignment: .bottom) { InsetDivider() }
          }.buttonStyle(.plain).accessibilityIdentifier("nearbyResult-\(item.id)").id(item.id)
        }
        if model.cursor != nil {
          LoadMoreButton(loading: model.loading) {
            await model.load(query: query, collection: "/cases/nearby", reset: false)
          }
        }
      }.scrollTargetLayout()
    }
    .emptyState(model.loaded && model.items.isEmpty && !model.loading && model.error == nil,
                title: "Поблизости пока нет объявлений", symbol: "mappin.slash")
    .scrollPosition(id: $scrollTarget, anchor: .top)
    .refreshable { await load() }
  }
  private func changePanel(_ destination: NearbyPanel) {
    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
      if destination == .list { selectedPoint = nil }
      panel = destination
    }
  }
  @MainActor private func load() async {
    await model.load(query: query, collection: "/cases/nearby")
    if let selectedPoint, !model.items.contains(where: { NearbyPoint($0) == selectedPoint }) {
      self.selectedPoint = nil
      focusedID = nil
    }
  }
}


private struct MapGlass<Outline: Shape>: ViewModifier {
  let shape: Outline

  @ViewBuilder func body(content: Content) -> some View {
    if #available(iOS 26.0, *) {
      content.glassEffect(.regular, in: shape)
    } else {
      content.background(.regularMaterial, in: shape)
    }
  }
}
