import CoreLocation
import MapKit
import Observation
import SwiftUI

@MainActor @Observable
final class LocationStore: NSObject, @preconcurrency CLLocationManagerDelegate {
  private let manager = CLLocationManager()
  var coordinate: CLLocationCoordinate2D?
  var updates = 0
  var denied = false
  override init() {
    super.init()
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
  }
  func request() {
    switch manager.authorizationStatus {
    case .notDetermined: manager.requestWhenInUseAuthorization()
    case .authorizedAlways, .authorizedWhenInUse: manager.requestLocation()
    default: denied = true
    }
  }
  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    if manager.authorizationStatus == .authorizedWhenInUse
      || manager.authorizationStatus == .authorizedAlways
    {
      manager.requestLocation()
    }
    denied = manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted
  }
  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    coordinate = locations.last?.coordinate
    updates += 1
  }
  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    denied = manager.authorizationStatus == .denied
  }
}

struct NearbyView: View {
  @State private var location = LocationStore()
  @State private var model = FeedModel()
  @State private var position: MapCameraPosition = .region(
    .init(
      center: .init(latitude: 43.2389, longitude: 76.8897),
      span: .init(latitudeDelta: 0.045, longitudeDelta: 0.045)))
  @State private var center = CLLocationCoordinate2D(latitude: 43.2389, longitude: 76.8897)
  @State private var cameraCenter = CLLocationCoordinate2D(latitude: 43.2389, longitude: 76.8897)
  @State private var expanded = true
  @State private var showLocationSettings = false
  @State private var radius = 2000
  @State private var category = ""
  @State private var moved = false
  @State private var usingLocation = false
  @State private var selected: CaseItem?
  private var query: [String: String] {
    [
      "lat": String(center.latitude), "lon": String(center.longitude), "radius_m": String(radius),
      "category": category,
    ]
  }
  var body: some View {
    GeometryReader { geometry in
      VStack(spacing: 0) {
        Map(position: $position) {
          ForEach(model.items) { item in
            if let lat = item.latitude, let lon = item.longitude {
              Annotation(item.placeLabel, coordinate: .init(latitude: lat, longitude: lon)) {
                Button {
                  selected = item
                } label: {
                  Image(systemName: CaseCategory(rawValue: item.category)?.symbol ?? "mappin").font(
                    .system(size: 15, weight: .semibold)
                  ).foregroundStyle(.white).frame(width: 34, height: 34).background(
                    Palette.category(item.category), in: Circle()
                  ).overlay(Circle().stroke(.white, lineWidth: 2))
                }.accessibilityLabel("\(item.title), \(item.placeLabel)")
              }
            }
          }
        }
        .frame(maxHeight: .infinity)
        .clipped()
        .onMapCameraChange(frequency: .onEnd) { context in
          cameraCenter = context.region.center
          moved =
            abs(cameraCenter.latitude - center.latitude) > 0.001
            || abs(cameraCenter.longitude - center.longitude) > 0.001
        }
        .overlay(alignment: .bottom) {
          if moved {
            Button("Искать в этой области") {
              Task {
                center = cameraCenter
                moved = false
                usingLocation = false
                await load()
              }
            }.font(.subheadline.weight(.semibold)).padding(.horizontal, 16).padding(.vertical, 11)
              .background(Palette.background, in: Capsule()).padding(12).shadow(
                color: .black.opacity(0.1), radius: 4)
          }
        }
        .overlay(alignment: .topTrailing) {
          Button {
            if location.denied { showLocationSettings = true } else { location.request() }
          } label: {
            Image(systemName: usingLocation ? "location.fill" : "location")
              .frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
          }.accessibilityLabel("Использовать мою геопозицию").padding(12)
        }
        VStack(spacing: 0) {
          Button {
            toggleDrawer()
          } label: {
            VStack(spacing: 6) {
              Capsule().fill(.tertiary).frame(width: 36, height: 4)
              HStack {
                Text("Дела рядом").font(.headline)
                if !category.isEmpty {
                  Image(systemName: "line.3.horizontal.decrease.circle.fill")
                    .foregroundStyle(Palette.accent)
                }
                Spacer()
                Text("\(radius / 1000) км").font(.subheadline).foregroundStyle(.secondary)
                Image(systemName: expanded ? "chevron.down" : "chevron.up")
                  .font(.caption.bold()).foregroundStyle(.secondary)
              }.padding(.horizontal, 18)
            }.padding(.vertical, 8).contentShape(Rectangle())
          }.buttonStyle(.plain)
            .accessibilityLabel(expanded ? "Свернуть список" : "Развернуть список")
            .accessibilityIdentifier("nearbyDrawer")
            .simultaneousGesture(
              DragGesture(minimumDistance: 18).onEnded { drag in
                if abs(drag.translation.height) > 18 {
                  withAnimation(.easeOut(duration: 0.2)) { expanded = drag.translation.height < 0 }
                }
              })
          if expanded {
            Picker("Радиус", selection: $radius) {
              Text("1 км").tag(1000)
              Text("2 км").tag(2000)
              Text("5 км").tag(5000)
            }.pickerStyle(.segmented).padding(.horizontal, 16).padding(.top, 4)
            CategoryPicker(selection: $category)
            ScrollView {
              LazyVStack(spacing: 0) {
                if let error = model.error {
                  ErrorNotice(message: error) { Task { await load() } }.padding()
                }
                if model.loading && model.items.isEmpty { ProgressView().padding(30) }
                if model.loaded && model.items.isEmpty {
                  EmptyNotice(title: "Поблизости дел нет", symbol: "map")
                }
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
                    Task {
                      await model.load(query: query, collection: "/cases/nearby", reset: false)
                    }
                  }.padding()
                }
              }
            }.refreshable { await load() }
          }
        }
        .frame(height: expanded ? max(175, geometry.size.height * 0.47) : 58)
        .layoutPriority(1)
        .background(
          Palette.background, in: UnevenRoundedRectangle(topLeadingRadius: 18, topTrailingRadius: 18))
      }
    }.navigationTitle("Рядом").navigationBarTitleDisplayMode(.inline)
      .task(id: "\(radius)-\(category)") { await load() }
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
      .onChange(of: location.updates) { _, _ in
        if let coordinate = location.coordinate {
          center = coordinate
          usingLocation = true
          moved = false
          position = .region(
            .init(center: coordinate, span: .init(latitudeDelta: 0.045, longitudeDelta: 0.045)))
          Task { await load() }
        }
      }
      .sheet(item: $selected) { item in
        NavigationStack {
          CaseDetailView(caseID: item.id).toolbar {
            ToolbarItem(placement: .cancellationAction) {
              ToolbarIconButton(label: "Закрыть") { selected = nil }
            }
          }
        }
      }
  }
  private func toggleDrawer() {
    withAnimation(.easeOut(duration: 0.2)) { expanded.toggle() }
  }
  @MainActor private func load() async {
    await model.load(query: query, collection: "/cases/nearby")
  }
}
