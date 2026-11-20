import MapKit
import SwiftUI

struct ComposerView: View {
  @Environment(AppState.self) private var state
  @Environment(\.dismiss) private var dismiss
  var editing: CaseItem?
  @State private var draft = CaseDraft()
  @State private var loaded = false
  @State private var busy = false
  @State private var importing = false
  @State private var originalPhotos: [Data]?
  @State private var loadingPhotos = false
  @State private var error: String?
  @State private var fields: [String: String] = [:]
  @State private var showClose = false
  @State private var showMap = false
  @State private var replaceQuestion = false
  @State private var removeQuestion = false
  @State private var submissionKey = UUID().uuidString
  private var people: Bool { ["meeting", "old_friends"].contains(draft.category) }
  private var checkAction: String {
    if removeQuestion && draft.category != "meeting" { return "remove" }
    if replaceQuestion
      || (editing?.question == nil && (!draft.question.isEmpty || !draft.answer.isEmpty))
    {
      return "replace"
    }
    return "keep"
  }
  private var valid: Bool {
    draft.story.count >= 20 && draft.story.count <= 1500 && draft.place.count >= 2
      && draft.occurred.count >= 2 && !draft.districtID.isEmpty && draft.locationChosen
      && (!people || draft.searchAllowed || editing != nil)
      && (editing != nil && checkAction != "replace"
        || (draft.category != "meeting" && draft.question.isEmpty && draft.answer.isEmpty)
        || (!draft.question.isEmpty && draft.answer.count >= 2))
  }
  var body: some View {
    Form {
      Section {
        Picker("Категория", selection: $draft.category) {
          ForEach(CaseCategory.allCases) { Text($0.title).tag($0.rawValue) }
        }.disabled(editing != nil)
        if draft.category == "lost" {
          Picker("Объявление", selection: $draft.lostDirection) {
            Text("Потерял").tag("lost")
            Text("Нашел").tag("found")
          }.disabled(editing != nil)
          Picker("Кого или что", selection: $draft.lostKind) {
            Text("Вещь").tag("item")
            Text("Питомец").tag("pet")
          }.disabled(editing != nil)
        }
      }
      Section {
        VStack(alignment: .leading) {
          FieldLabel(title: "Что произошло", error: fields["story"])
          TextField(
            draft.category == "lost" ? "Опишите вещь или питомца" : "Расскажите о событии",
            text: $draft.story, axis: .vertical
          ).lineLimit(5...14)
            .accessibilityIdentifier("caseStoryField")
          Text(
            draft.story.count > 0 && draft.story.count < 20
              ? "Еще \(20 - draft.story.count) симв." : "\(draft.story.count)/1500"
          ).font(.caption2).foregroundStyle(
            draft.story.count > 1500 ? .red : .secondary
          ).frame(maxWidth: .infinity, alignment: .trailing)
        }
        TextField("Приметы и детали", text: $draft.signs, axis: .vertical).lineLimit(2...5)
        if draft.category == "lost" {
          if let editing, (editing.photoCount ?? 0) > 0, originalPhotos == nil {
            Button {
              Task { await loadPhotos(editing) }
            } label: {
              if loadingPhotos {
                ProgressView()
              } else {
                Label("Изменить фотографии", systemImage: "photo.on.rectangle")
              }
            }.disabled(loadingPhotos)
          } else {
            CasePhotoEditor(
              photos: Binding(get: { draft.photos ?? [] }, set: { draft.photos = $0 }),
              busy: $importing, error: $error)
          }
        }
      }
      Section {
        TextField("Где", text: $draft.place).accessibilityIdentifier("casePlaceField")
        Picker("Район события", selection: $draft.districtID) {
          Text("Выбрать").tag("")
          ForEach(state.districts) { Text($0.name).tag($0.id) }
        }.accessibilityIdentifier("caseDistrictPicker")
        Button {
          showMap = true
        } label: {
          Label(
            draft.locationChosen ? "Место на карте выбрано" : "Выбрать место на карте",
            systemImage: "mappin.and.ellipse")
        }
        TextField("Когда", text: $draft.occurred).accessibilityIdentifier("caseWhenField")
      }
      Section {
        if editing?.question != nil {
          Toggle("Изменить проверочный вопрос", isOn: $replaceQuestion)
          if draft.category != "meeting" {
            Toggle("Удалить проверочный вопрос", isOn: $removeQuestion)
          }
        }
        if editing == nil || replaceQuestion || editing?.question == nil {
          TextField("Проверочный вопрос", text: $draft.question, axis: .vertical)
            .accessibilityIdentifier("caseQuestionField")
          TextField("Ответ", text: $draft.answer).textContentType(nil).autocorrectionDisabled()
            .textInputAutocapitalization(.never).privacySensitive()
            .accessibilityIdentifier("caseAnswerField")
        }
      } header: {
        Text("Проверка обстоятельств")
      } footer: {
        if editing == nil || replaceQuestion {
          Text("Ответ виден только вам до публикации. Не включайте его в описание.")
        }
      }
      if editing == nil {
        Section {
          Toggle("Анонимно", isOn: $draft.anonymous)
          if people {
            Toggle("Ищу совершеннолетнего и не обхожу отказ в общении", isOn: $draft.searchAllowed)
              .accessibilityIdentifier("searchAllowedToggle")
          }
          Link(
            "Правила публикации",
            destination: AppConfiguration.webURL.appendingPathComponent("terms"))
        }
      }
      if let error { Section { ErrorNotice(message: error) } }
    }
    .navigationTitle(editing == nil ? "Новое дело" : "Редактирование")
    .navigationBarTitleDisplayMode(.inline)
    .scrollDismissesKeyboard(.interactively)
    .toolbar {
      ToolbarItemGroup(placement: .keyboard) {
        Spacer()
        ToolbarIconButton(label: "Готово", symbol: "checkmark") {
          UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
      }
      ToolbarItem(placement: .cancellationAction) {
        ToolbarIconButton(label: "Отмена") {
          if draft.hasContent { showClose = true } else { dismiss() }
        }
      }
      ToolbarItem(placement: .confirmationAction) {
        Button {
          Task { await publish() }
        } label: {
          if busy {
            ProgressView()
          } else {
            Text(editing == nil ? "Опубликовать" : "Сохранить").fontWeight(.semibold)
          }
        }.disabled(!valid || busy || importing || loadingPhotos).accessibilityIdentifier(
          "publishCaseButton")
      }
    }
    .interactiveDismissDisabled(draft.hasContent)
    .onChange(of: removeQuestion) { _, value in if value { replaceQuestion = false } }
    .onChange(of: replaceQuestion) { _, value in if value { removeQuestion = false } }
    .confirmationDialog("Закрыть дело?", isPresented: $showClose, titleVisibility: .visible) {
      if editing == nil {
        Button("Сохранить черновик") {
          saveDraft()
          dismiss()
        }
        Button("Удалить черновик", role: .destructive) {
          if let id = state.user?.id { DraftStore.remove(userID: id) }
          dismiss()
        }
      } else {
        Button("Не сохранять изменения", role: .destructive) { dismiss() }
      }
      Button("Продолжить", role: .cancel) {}
    }
    .sheet(isPresented: $showMap) {
      NavigationStack {
        PlacePicker(
          latitude: $draft.latitude, longitude: $draft.longitude, selected: $draft.locationChosen)
      }
    }
    .task {
      if let item = editing {
        draft.category = item.category
        draft.story = item.story
        draft.signs = item.signs ?? ""
        draft.place = item.placeLabel
        draft.occurred = item.occurredLabel
        draft.districtID = item.districtId
        draft.latitude = item.latitude ?? 43.2389
        draft.longitude = item.longitude ?? 76.8897
        draft.locationChosen = true
        draft.question = item.question ?? ""
        draft.lostDirection = item.lostDirection ?? "lost"
        draft.lostKind = item.lostKind ?? "item"
      } else if let id = state.user?.id, let saved = DraftStore.load(userID: id) {
        draft = saved
      }
      loaded = true
    }
    .onChange(of: draft.category) { _, category in
      if category != "lost" { draft.photos = nil }
    }
    .onChange(of: draft) { _, _ in submissionKey = UUID().uuidString }
    .task(id: draft) {
      guard loaded && editing == nil else { return }
      do {
        try await Task.sleep(for: .milliseconds(700))
        saveDraft()
      } catch {}
    }
  }
  @MainActor private func loadPhotos(_ item: CaseItem) async {
    loadingPhotos = true
    defer { loadingPhotos = false }
    do {
      var images: [Data] = []
      for index in 0..<(item.photoCount ?? 0) {
        images.append(try await ProductRepository().photo(item.id, index: index).image)
      }
      originalPhotos = images
      draft.photos = images
    } catch { self.error = userMessage(error) }
  }
  private func saveDraft() {
    guard editing == nil, let id = state.user?.id else { return }
    do { try DraftStore.save(draft, userID: id) } catch {
      self.error = "Не удалось сохранить черновик"
    }
  }
  @MainActor private func publish() async {
    busy = true
    error = nil
    fields = [:]
    defer { busy = false }
    var body: [String: JSONValue] = [
      "story": .string(draft.story), "signs": .string(draft.signs),
      "place_label": .string(draft.place), "occurred_label": .string(draft.occurred),
      "district_id": .string(draft.districtID), "latitude": .number(draft.latitude),
      "longitude": .number(draft.longitude),
    ]
    if draft.category == "lost", let photos = draft.photos, photos != originalPhotos {
      body["photos"] = .array(photos.map { .string($0.base64EncodedString()) })
    }
    do {
      if let editing {
        body["expected_version"] = .number(Double(editing.version))
        body["check_action"] = .string(checkAction)
        if checkAction == "replace" {
          body["question"] = .string(draft.question)
          body["answer"] = .string(draft.answer)
        }
        _ = try await ProductRepository().editCase(editing.id, values: body)
      } else {
        body["category"] = .string(draft.category)
        body["city_id"] = .string(state.user?.cityId ?? state.cities.first?.id ?? "")
        body["is_anonymous"] = .bool(draft.anonymous)
        body["adult_search_confirmed"] = .bool(draft.searchAllowed)
        body["respects_refusal"] = .bool(draft.searchAllowed)
        if !draft.question.isEmpty {
          body["question"] = .string(draft.question)
          body["answer"] = .string(draft.answer)
        }
        if draft.category == "lost" {
          body["lost_direction"] = .string(draft.lostDirection)
          body["lost_kind"] = .string(draft.lostKind)
        }
        let created = try await ProductRepository().createCase(body, key: submissionKey)
        if let id = state.user?.id { DraftStore.remove(userID: id) }
        state.createdCaseID = created.id
      }
      dismiss()
    } catch {
      self.error = userMessage(error)
      fields = (error as? APIError)?.fields ?? [:]
    }
  }
}

struct PlacePicker: View {
  @Environment(\.dismiss) private var dismiss
  @Binding var latitude: Double
  @Binding var longitude: Double
  @Binding var selected: Bool
  @State private var position: MapCameraPosition = .automatic
  @State private var center = CLLocationCoordinate2D(latitude: 43.2389, longitude: 76.8897)
  @State private var searching = false
  var body: some View {
    Map(position: $position).onMapCameraChange(frequency: .onEnd) { center = $0.region.center }
      .overlay {
        Image(systemName: "mappin.circle.fill").font(.system(size: 36)).foregroundStyle(
          Palette.accent
        ).accessibilityHidden(true)
      }
      .overlay(alignment: .topTrailing) {
        Button {
          searching = true
        } label: {
          Image(systemName: "magnifyingglass").frame(width: 44, height: 44)
            .background(.regularMaterial, in: Circle())
        }.accessibilityLabel("Найти место").padding()
      }
      .sheet(isPresented: $searching) {
        PlaceSearch(center: center) { coordinate in
          center = coordinate
          position = .region(
            .init(center: coordinate, latitudinalMeters: 900, longitudinalMeters: 900))
          searching = false
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
      }
      .navigationTitle("Место события").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          ToolbarIconButton(label: "Отмена") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          ToolbarIconButton(label: "Выбрать точку", symbol: "checkmark") {
            latitude = center.latitude
            longitude = center.longitude
            selected = true
            dismiss()
          }
        }
      }
      .onAppear {
        center = .init(latitude: latitude, longitude: longitude)
        position = .region(
          .init(center: center, span: .init(latitudeDelta: 0.025, longitudeDelta: 0.025)))
      }
  }
}

private struct PlaceSearch: View {
  @Environment(\.dismiss) private var dismiss
  let center: CLLocationCoordinate2D
  let select: (CLLocationCoordinate2D) -> Void
  @State private var query = ""
  @State private var matches: [MKMapItem] = []
  @State private var status: String?
  @State private var loading = false
  @FocusState private var focused: Bool

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        HStack {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("Адрес или название", text: $query).focused($focused)
            .submitLabel(.search).accessibilityIdentifier("placeSearchField")
          if !query.isEmpty {
            Button {
              query = ""
            } label: {
              Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }.accessibilityLabel("Очистить поиск")
          }
        }.padding(12).background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
          .padding(.horizontal)
        if loading { ProgressView().padding() }
        if let status { Text(status).font(.subheadline).foregroundStyle(.secondary).padding() }
        List(matches, id: \.self) { item in
          Button {
            select(item.placemark.coordinate)
          } label: {
            VStack(alignment: .leading, spacing: 4) {
              Text(item.name ?? "Место").foregroundStyle(.primary)
              if let address = item.placemark.title, address != item.name {
                Text(address).font(.caption).foregroundStyle(.secondary)
              }
            }
          }
        }.listStyle(.plain)
      }
      .navigationTitle("Поиск места").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          ToolbarIconButton(label: "Закрыть поиск") { dismiss() }
        }
      }
      .onAppear { focused = true }
      .task(id: query) {
        matches = []
        status = nil
        loading = false
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2 else { return }
        do {
          try await Task.sleep(for: .milliseconds(350))
          loading = true
          let request = MKLocalSearch.Request()
          request.naturalLanguageQuery = text
          request.region = .init(
            center: center, latitudinalMeters: 25000, longitudinalMeters: 25000)
          let response = try await MKLocalSearch(request: request).start()
          try Task.checkCancellation()
          matches = response.mapItems
          if matches.isEmpty { status = "Место не найдено" }
        } catch {
          guard !Task.isCancelled else { return }
          status =
            (error as? MKError)?.code == .placemarkNotFound
            ? "Место не найдено" : "Поиск недоступен. Можно указать точку на карте."
        }
        loading = false
      }
    }
  }
}
