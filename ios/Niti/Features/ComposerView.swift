import MapKit
import SwiftUI

struct ComposerView: View {
  @Environment(AppState.self) private var state
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase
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
  private var storyReady: Bool { (20...1500).contains(draft.story.count) }
  private var placeReady: Bool {
    draft.place.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
      && !draft.districtID.isEmpty && draft.locationChosen
  }
  private var timeReady: Bool { draft.occurred.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 }
  private var questionReady: Bool {
    (editing != nil && checkAction != "replace")
      || (draft.category != "meeting" && draft.question.isEmpty && draft.answer.isEmpty)
      || (!draft.question.isEmpty && draft.answer.count >= 2)
  }
  private var valid: Bool {
    storyReady && placeReady && timeReady && questionReady && (!people || draft.searchAllowed || editing != nil)
  }
  private enum Details: String { case place, time, signs, question }
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var activeDetail: Details?
  @State private var showOptions = false
  @State private var prompted: Details?
  @State private var showPreview = false
  @State private var finished = false
  @State private var originalDraft = CaseDraft()

  private var needsCloseConfirmation: Bool {
    editing == nil
      ? draft != CaseDraft() : draft != originalDraft || replaceQuestion || removeQuestion
  }

  private enum Field: Hashable { case story, signs, place, occurred, question, answer }
  @FocusState private var focusedField: Field?

  private var storyPrompt: String {
    switch draft.category {
    case "lost": return draft.lostKind == "pet" ? "Как выглядит питомец?" : "Как выглядит вещь?"
    case "witnesses": return "Что мог видеть очевидец?"
    case "old_friends": return "Кого вы хотите найти?"
    default: return "Расскажите о встрече"
    }
  }
  private var categoryTitle: String {
    if draft.category == "lost" { return draft.lostDirection == "found" ? "Находка" : "Пропажа" }
    return CaseCategory(rawValue: draft.category)?.title ?? "Объявление"
  }

  private var authorName: String {
    if let editing { return editing.authorDisplayName }
    return draft.anonymous ? "Анонимно" : state.user?.username ?? "Вы"
  }

  private var isAnonymous: Bool {
    editing.map { $0.isAnonymous ?? ($0.author == nil) } ?? draft.anonymous
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          if editing == nil { categoryChooser }
          postEditor
          if let activeDetail {
            detailEditor(activeDetail).id("detailEditor")
          }
          if let error { ErrorNotice(message: error).padding(16) }
        }
        .frame(maxWidth: 630, alignment: .leading).frame(maxWidth: .infinity)
      }
      .fixedActionFooter { publicationBar(proxy) }
    }
    .background(Palette.background)
    .navigationTitle(editing == nil ? "Объявление" : "Правка")
    .navigationBarTitleDisplayMode(.inline)
    .scrollDismissesKeyboard(.interactively)
    .toolbar {
      RoundToolbarItem(placement: .cancellationAction) {
        ToolbarIconButton(label: "Отмена") {
          if needsCloseConfirmation { showClose = true } else { dismiss() }
        }
      }
      RoundToolbarItem(placement: .topBarTrailing) {
        ToolbarIconButton(label: "Предпросмотр", symbol: "eye") { showPreview = true }
          .disabled(draft.story.isEmpty || importing || loadingPhotos)
          .accessibilityIdentifier("composerPreview")
      }
    }
    .interactiveDismissDisabled(needsCloseConfirmation)
    .onChange(of: removeQuestion) { _, value in if value { replaceQuestion = false } }
    .onChange(of: replaceQuestion) { _, value in if value { removeQuestion = false } }
    .confirmationDialog("Закрыть редактор?", isPresented: $showClose, titleVisibility: .visible) {
      if editing == nil {
        Button("Сохранить черновик") {
          if saveDraft() {
            finished = true
            dismiss()
          }
        }
        Button("Удалить черновик", role: .destructive) {
          finished = true
          if let id = state.user?.id { DraftStore.remove(userID: id) }
          dismiss()
        }
      } else {
        Button("Не сохранять изменения", role: .destructive) { dismiss() }
      }
      Button("Продолжить", role: .cancel) {}
    }
    .sheet(isPresented: $showOptions) { optionsSheet }
    .sheet(isPresented: $showPreview) { preview }
    .sheet(isPresented: $showMap) {
      NavigationStack {
        PlacePicker(draft: draft, cityID: draft.cityID ?? editing?.cityId ?? state.user?.cityId ?? "") {
          city, district, label, coordinate in
          draft.cityID = city
          draft.districtID = district
          draft.place = label
          draft.latitude = coordinate.latitude
          draft.longitude = coordinate.longitude
          draft.locationChosen = true
          prompted = nil
        }
      }
    }
    .task {
      guard !loaded else { return }
      if let item = editing {
        draft.category = item.category
        draft.story = item.story
        draft.signs = item.signs ?? ""
        draft.place = item.placeLabel
        draft.occurred = item.occurredLabel
        draft.cityID = item.cityId
        draft.districtID = item.districtId
        if let latitude = item.latitude, let longitude = item.longitude {
          draft.latitude = latitude
          draft.longitude = longitude
          draft.locationChosen = true
        }
        draft.question = item.question ?? ""
        draft.lostDirection = item.lostDirection ?? "lost"
        draft.lostKind = item.lostKind ?? "item"
      } else if let id = state.user?.id, let saved = DraftStore.load(userID: id) {
        draft = saved
      }
      originalDraft = draft
      loaded = true
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .background && loaded && editing == nil && !finished { saveDraft() }
    }
    .onDisappear {
      if loaded && editing == nil && !finished { saveDraft() }
    }
    .onChange(of: draft) { _, _ in submissionKey = UUID().uuidString }
    .task(id: draft) {
      guard loaded && editing == nil else { return }
      do {
        try await Task.sleep(for: .milliseconds(700))
        if !finished { saveDraft() }
      } catch {}
    }
  }
  private var categoryChooser: some View {
    let categories: [CaseCategory] = [.meeting, .lost, .witnesses, .oldFriends]
    let column = GridItem(.flexible(), spacing: 8, alignment: .leading)
    return VStack(alignment: .leading, spacing: 10) {
      Text("Тип объявления").font(.headline).accessibilityAddTraits(.isHeader)
      LazyVGrid(columns: typeSize.isAccessibilitySize ? [column] : [column, column], spacing: 8) {
        ForEach(categories) { category in
          let selected = draft.category == category.rawValue
          Button {
            focusedField = nil
            draft.category = category.rawValue
            prompted = nil
          } label: {
            HStack(spacing: 8) {
              Image(systemName: category == .lost ? "key" : category.symbol)
                .foregroundStyle(selected ? Palette.accent : Color.secondary)
                .frame(width: 21)
              Text(category == .lost ? "Пропажа" : category.title)
                .font(.subheadline.weight(selected ? .bold : .medium))
                .fixedSize(horizontal: false, vertical: true)
            }.padding(.horizontal, 12).padding(.vertical, 7)
              .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
              .background(selected ? Palette.accent.opacity(0.12) : Palette.surface,
                          in: RoundedRectangle(cornerRadius: 14))
              .overlay {
                if selected {
                  RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.accent.opacity(0.75), lineWidth: 1)
                }
              }
          }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("composerCategory-\(category.rawValue)")
            .disabled(busy || importing || loadingPhotos)
        }
      }
    }.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 6)
  }

  private func detailEditor(_ item: Details) -> some View {
    VStack(alignment: .leading, spacing: 9) {
      InsetDivider()
      VStack(alignment: .leading, spacing: 7) {
        switch item {
        case .place:
          Text("Место события").font(.headline).accessibilityAddTraits(.isHeader)
          Button(draft.place.isEmpty ? "Выбрать место" : draft.place) { showMap = true }
          fieldError("place_label")
          fieldError("district_id")
        case .time:
          Text("Когда это было?").font(.headline).accessibilityAddTraits(.isHeader)
          TextField("Например, вчера вечером", text: $draft.occurred)
            .focused($focusedField, equals: .occurred).frame(minHeight: 44)
            .accessibilityIdentifier("caseWhenField")
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { timeShortcuts }
            VStack(alignment: .leading, spacing: 2) { timeShortcuts }
          }
          fieldError("occurred_label")
        case .signs:
          Text("Приметы и детали").font(.headline).accessibilityAddTraits(.isHeader)
          TextField("Особые приметы", text: $draft.signs, axis: .vertical)
            .lineLimit(2...6).focused($focusedField, equals: .signs)
          fieldError("signs")
        case .question:
          Text("Проверочный вопрос").font(.headline).accessibilityAddTraits(.isHeader)
          questionFields
        }
      }.padding(.horizontal, 18).padding(.vertical, 7)
    }
  }

  @ViewBuilder private var timeShortcuts: some View {
    ForEach(["Сегодня", "Вчера", "На этой неделе"], id: \.self) { value in
      Button {
        draft.occurred = value
        focusedField = nil
      } label: {
        Text(value).font(.footnote.weight(.medium))
          .padding(.horizontal, 12).padding(.vertical, 6).background(Palette.surface, in: Capsule())
          .frame(minHeight: 44)
      }.buttonStyle(.plain).accessibilityAddTraits(draft.occurred == value ? .isSelected : [])
    }
  }

  private var optionsSheet: some View {
    NavigationStack {
      Form {
        Toggle("Скрыть мое имя", isOn: $draft.anonymous)
        if people {
          Toggle("Ищу совершеннолетнего и не обхожу отказ в общении", isOn: $draft.searchAllowed)
            .accessibilityIdentifier("searchAllowedToggle")
        }
        Link("Правила публикации", destination: AppConfiguration.webURL.appendingPathComponent("terms"))
      }
      .navigationTitle("Параметры").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        RoundToolbarItem(placement: .confirmationAction) {
          ToolbarIconButton(label: "Готово", symbol: "checkmark") { showOptions = false }
            .accessibilityIdentifier("composerOptionsDone")
        }
      }
    }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
  }

  private var postEditor: some View {
    HStack(alignment: .top, spacing: 10) {
      if !typeSize.isAccessibilitySize {
        VStack(spacing: 7) {
          Avatar(name: authorName, anonymous: isAnonymous, size: 38,
                 userID: state.user?.id, avatarVersion: state.user?.avatarVersion)
          Rectangle().fill(Palette.separator).frame(width: 1.5).accessibilityHidden(true)
        }.padding(.bottom, 5)
      }
      VStack(alignment: .leading, spacing: 4) {
        Text(authorName).font(.subheadline.weight(.semibold))
        if editing != nil { Text(categoryTitle).font(.subheadline).foregroundStyle(.secondary) }
        if draft.category == "lost" { lostOptions }
        storySection
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 16).padding(.vertical, 15)
  }

  private var lostOptions: some View {
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
      : AnyLayout(HStackLayout(spacing: 12))
    return layout {
      Picker("Объявление", selection: $draft.lostDirection) {
        Text("Потерял").tag("lost")
        Text("Нашел").tag("found")
      }.pickerStyle(.segmented)
      Menu {
        Picker("Кого или что", selection: $draft.lostKind) {
          Text("Вещь").tag("item")
          Text("Питомец").tag("pet")
        }
      } label: {
        HStack(spacing: 4) {
          Text(draft.lostKind == "pet" ? "Питомец" : "Вещь")
          Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
        }.font(.subheadline.weight(.medium)).foregroundStyle(.primary).frame(minHeight: 44)
      }.accessibilityLabel("Кого или что")
        .accessibilityValue(draft.lostKind == "pet" ? "Питомец" : "Вещь")
    }.disabled(editing != nil).padding(.bottom, 6)
  }

  private func publicationBar(_ proxy: ScrollViewProxy) -> some View {
    let enabled = storyReady && !busy && !importing && !loadingPhotos
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 4))
      : AnyLayout(HStackLayout(spacing: 12))
    return VStack(spacing: 0) {
      InsetDivider()
      layout {
        if editing == nil {
          Button { showOptions = true } label: {
            Label("Параметры", systemImage: "slider.horizontal.3")
              .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
              .frame(minHeight: 44)
          }.buttonStyle(.plain).accessibilityIdentifier("composerOptions")
        }
        if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
        Button {
          if valid { Task { await publish() } }
          else { showNextDetails(proxy) }
        } label: {
          Group {
            if busy { ProgressView() }
            else if !valid { Text("Далее") }
            else { Text(editing == nil ? "Опубликовать" : "Сохранить") }
          }.font(.subheadline.weight(.semibold)).padding(.horizontal, 18)
            .padding(.vertical, 8).frame(minHeight: 38)
            .foregroundStyle(enabled ? Palette.onActionInk : Color.secondary)
            .background(enabled ? Palette.actionInk : Palette.surface, in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!enabled).accessibilityIdentifier("publishCaseButton")
      }.padding(.horizontal, 16).padding(.vertical, 4).frame(maxWidth: 630)
    }.frame(maxWidth: .infinity).background(Palette.background)
  }

  private func showNextDetails(_ proxy: ScrollViewProxy) {
    focusedField = nil
    let details: Details
    if !placeReady { showMap = true; return }
    if !timeReady { details = .time }
    else if !questionReady { details = .question }
    else { showOptions = true; return }
    prompted = details
    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
      activeDetail = details
    }
    Task { @MainActor in
      await Task.yield()
      withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
        proxy.scrollTo("detailEditor", anchor: .top)
      }
    }
  }

  private var storySection: some View {
    VStack(alignment: .leading, spacing: 8) {
      TextField(storyPrompt, text: $draft.story, axis: .vertical)
        .lineLimit(2...14).font(.body).focused($focusedField, equals: .story).accessibilityIdentifier("caseStoryField")
      if !draft.story.isEmpty {
        Text(
          draft.story.count < 20
            ? "Еще \(20 - draft.story.count) симв." : "\(draft.story.count)/1500"
        )
        .font(.caption.monospacedDigit())
        .foregroundStyle(draft.story.count > 1500 ? .red : .secondary)
        .frame(maxWidth: .infinity, alignment: .trailing)
      }
      fieldError("story")
      let context = [draft.place, draft.occurred].filter { !$0.isEmpty }
      if !context.isEmpty {
        Label(context.joined(separator: " · "), systemImage: draft.place.isEmpty ? "clock" : "mappin")
          .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      if let editing, (editing.photoCount ?? 0) > 0, originalPhotos == nil {
        ScrollView(.horizontal) {
          HStack(spacing: 6) {
            Button {
              Task { await loadPhotos(editing) }
            } label: {
              if loadingPhotos {
                ProgressView().frame(width: 44, height: 44)
              } else {
                VStack(spacing: 4) {
                  Image(systemName: "photo.on.rectangle").font(.system(size: NitiMetrics.actionIcon, weight: .regular))
                  Text("Фото").font(.caption.weight(.medium))
                }.frame(minWidth: 44, minHeight: 48)
              }
            }.disabled(loadingPhotos).accessibilityLabel("Изменить фотографии")
            attachmentActions
          }.buttonStyle(.plain).foregroundStyle(.secondary)
        }.scrollIndicators(.hidden)
      } else {
        CasePhotoEditor(
          photos: Binding(get: { draft.photos ?? [] }, set: { draft.photos = $0 }),
          busy: $importing, error: $error
        ) { attachmentActions }
      }
    }
  }

  @ViewBuilder private var attachmentActions: some View {
    detailTool(.place, title: "Место", symbol: "mappin.and.ellipse", filled: draft.locationChosen || !draft.place.isEmpty)
    detailTool(.time, title: "Время", symbol: "clock", filled: !draft.occurred.isEmpty)
    detailTool(.signs, title: "Приметы", symbol: "list.bullet", filled: !draft.signs.isEmpty)
    detailTool(.question, title: "Вопрос", symbol: "lock", filled: !draft.question.isEmpty && !removeQuestion)
  }

  private func detailTool(_ item: Details, title: String, symbol: String, filled: Bool) -> some View {
    let selected = activeDetail == item
    return Button {
      focusedField = nil
      if item == .place { showMap = true; return }
      withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
        activeDetail = selected ? nil : item
      }
    } label: {
      VStack(spacing: 4) {
        Image(systemName: symbol).font(.system(size: NitiMetrics.actionIcon, weight: .regular))
        Text(title).font(.caption.weight(.medium))
      }
      .foregroundStyle(selected ? Palette.accent : filled ? Color.primary : Color.secondary)
      .padding(.horizontal, 3).frame(minWidth: 44, minHeight: 48)
      .background(selected ? Palette.accent.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
      .contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityLabel(Text(title))
      .accessibilityAddTraits(selected ? .isSelected : [])
      .accessibilityValue(filled ? "Заполнено" : "")
      .accessibilityIdentifier("composer\(item.rawValue.capitalized)Details")
  }

  @ViewBuilder private func fieldError(_ field: String) -> some View {
    if let message = fields[field] ?? missingFieldMessage(field) {
      Text(message).font(.footnote).foregroundStyle(.red)
    }
  }

  private func missingFieldMessage(_ field: String) -> String? {
    if prompted == .place {
      if draft.place.count < 2 { return field == "place_label" ? "Укажите место" : nil }
      if draft.districtID.isEmpty { return field == "district_id" ? "Выберите район" : nil }
      if !draft.locationChosen { return field == "coordinates" ? "Отметьте место на карте" : nil }
    }
    if prompted == .time && !timeReady && field == "occurred_label" { return "Укажите время" }
    if prompted == .question && !questionReady {
      if draft.question.isEmpty { return field == "question" ? "Введите вопрос" : nil }
      return field == "answer" ? "Введите ответ от двух символов" : nil
    }
    return nil
  }

  private var questionFields: some View {
    VStack(alignment: .leading, spacing: 9) {
      if editing?.question != nil {
        Toggle("Изменить проверочный вопрос", isOn: $replaceQuestion)
        if draft.category != "meeting" { Toggle("Удалить вопрос", isOn: $removeQuestion) }
      }
      if editing == nil || replaceQuestion || editing?.question == nil {
        TextField("Проверочный вопрос", text: $draft.question, axis: .vertical).lineLimit(1...4)
          .frame(minHeight: 44).focused($focusedField, equals: .question).accessibilityIdentifier("caseQuestionField")
        Divider()
        TextField("Ответ", text: $draft.answer).textContentType(nil).autocorrectionDisabled()
          .textInputAutocapitalization(.never).privacySensitive().frame(minHeight: 44)
          .focused($focusedField, equals: .answer).accessibilityIdentifier("caseAnswerField")
        Text("Ответ не публикуется.").font(.footnote).foregroundStyle(.secondary)
      }
      fieldError("question")
      fieldError("answer")
    }.font(.body)
  }

  private var preview: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          HStack(spacing: 10) {
            Avatar(name: authorName, anonymous: isAnonymous, size: 40,
                 userID: state.user?.id, avatarVersion: state.user?.avatarVersion)
            VStack(alignment: .leading, spacing: 3) {
              Text(authorName).font(.subheadline.weight(.semibold))
              CategoryLabel(category: draft.category, direction: draft.lostDirection)
            }
          }
          if !draft.place.isEmpty {
            Label(draft.place, systemImage: "mappin")
              .font(.headline)
          }
          if !draft.occurred.isEmpty {
            Text(draft.occurred).foregroundStyle(.secondary).font(.subheadline)
          }
          Text(draft.story).font(.body).lineSpacing(3)
          if !draft.signs.isEmpty { Text(draft.signs).font(.subheadline) }
          if let images = draft.photos, !images.isEmpty {
            DraftPhotoGallery(photos: images)
          } else if let editing, originalPhotos == nil {
            CasePhotoGallery(item: editing)
          }
          if !draft.question.isEmpty && checkAction != "remove" {
            Divider()
            Text(draft.question).font(.subheadline.weight(.semibold))
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
      }.navigationTitle("Предпросмотр").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          RoundToolbarItem(placement: .cancellationAction) {
            ToolbarIconButton(label: "Закрыть") { showPreview = false }
          }
        }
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
  @discardableResult private func saveDraft() -> Bool {
    guard editing == nil, let id = state.user?.id else { return false }
    do {
      try DraftStore.save(draft, userID: id)
      return true
    } catch {
      self.error = "Не удалось сохранить черновик"
      return false
    }
  }
  @MainActor private func publish() async {
    guard valid, !busy, !importing, !loadingPhotos else { return }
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
    if let photos = draft.photos, photos != originalPhotos {
      body["photos"] = .array(photos.map { .string($0.base64EncodedString()) })
    }
    do {
      if let editing {
        if let city = draft.cityID, city != editing.cityId { body["city_id"] = .string(city) }
        body["expected_version"] = .number(Double(editing.version))
        body["check_action"] = .string(checkAction)
        if checkAction == "replace" {
          body["question"] = .string(draft.question)
          body["answer"] = .string(draft.answer)
        }
        let updated = try await ProductRepository().editCase(editing.id, values: body)
        FeedModel.didEdit(updated)
      } else {
        body["category"] = .string(draft.category)
        body["city_id"] = .string(draft.cityID ?? state.user?.cityId ?? "")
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
        finished = true
        if let id = state.user?.id { DraftStore.remove(userID: id) }
        state.createdCaseID = created.id
      }
      dismiss()
    } catch {
      self.error = userMessage(error)
      fields = (error as? APIError)?.fields ?? [:]
      if ["place_label", "district_id", "latitude", "longitude"].contains(where: { fields[$0] != nil }) {
        activeDetail = .place
      } else if fields["occurred_label"] != nil {
        activeDetail = .time
      } else if fields["question"] != nil || fields["answer"] != nil {
        activeDetail = .question
      } else if fields["signs"] != nil {
        activeDetail = .signs
      }
    }
  }
}

private struct PlacePicker: View {
  @Environment(AppState.self) private var state
  @Environment(\.dismiss) private var dismiss
  @State private var cityID: String
  @State private var districtID: String
  @State private var districts: [CatalogItem] = []
  @State private var districtChosenManually = false
  @State private var label: String
  @State private var pin: CLLocationCoordinate2D?
  @State private var position: MapCameraPosition = .automatic
  @State private var mapCenter: CLLocationCoordinate2D?
  @State private var searching = false
  @State private var catalogError: String?
  @State private var pinError: String?
  @FocusState private var editingLabel: Bool

  let save: (String, String, String, CLLocationCoordinate2D) -> Void

  init(draft: CaseDraft, cityID: String,
       save: @escaping (String, String, String, CLLocationCoordinate2D) -> Void) {
    _cityID = State(initialValue: cityID)
    _districtID = State(initialValue: draft.districtID)
    _label = State(initialValue: draft.place)
    if draft.locationChosen {
      _pin = State(initialValue: CLLocationCoordinate2D(latitude: draft.latitude, longitude: draft.longitude))
    }
    self.save = save
  }

  private var city: CatalogItem? { state.cities.first { $0.id == cityID } }
  private var cityCenter: CLLocationCoordinate2D? {
    guard let lat = city?.latitude, let lon = city?.longitude else { return nil }
    return CLLocationCoordinate2D(latitude: lat, longitude: lon)
  }
  private var offeredDistricts: [CatalogItem] { districts.filter { $0.cityId == cityID } }
  private var selectionReady: Bool {
    let length = label.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count
    return pin != nil && catalogError == nil && pinError == nil && offeredDistricts.contains { $0.id == districtID }
      && (length == 0 || (2...160).contains(length))
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Picker("Город", selection: $cityID) {
          ForEach(state.cities) { Text($0.name).tag($0.id) }
        }.accessibilityIdentifier("caseCityPicker")
        Spacer()
        if offeredDistricts.count > 1 {
          Picker("Район", selection: Binding(get: { districtID }, set: {
            districtID = $0
            districtChosenManually = true
          })) {
            if districtID.isEmpty { Text("Район").tag("") }
            ForEach(offeredDistricts) { Text($0.name).tag($0.id) }
          }.accessibilityIdentifier("caseDistrictPicker")
        }
      }.padding(.horizontal, NitiMetrics.gutter).frame(minHeight: 44)
      Button {
        editingLabel = false
        searching = true
      } label: {
        Label("Найти адрес или место", systemImage: "magnifyingglass")
          .frame(maxWidth: .infinity, alignment: .leading).frame(minHeight: 44)
          .padding(.horizontal, 12).background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
      }.buttonStyle(.plain).accessibilityIdentifier("placeSearch")
        .padding(.horizontal, NitiMetrics.gutter).padding(.bottom, 8).disabled(cityCenter == nil)
      MapReader { proxy in
        Map(position: $position) {
          if let pin { Marker(label.isEmpty ? "Место" : label, coordinate: pin).tint(Palette.accent) }
        }
        .onTapGesture { point in
          guard let coordinate = proxy.convert(point, from: .local) else { return }
          editingLabel = false
          selectPin(coordinate)
        }
        .onMapCameraChange { mapCenter = $0.region.center }
        .accessibilityIdentifier("casePlaceMap")
        .accessibilityAction(named: "Отметить центр карты") {
          if let mapCenter { selectPin(mapCenter) }
        }
      }
      if let pinError {
        Text(pinError).font(.footnote).foregroundStyle(.red)
          .padding(.horizontal, NitiMetrics.gutter)
      }
      if let catalogError {
        ErrorNotice(message: catalogError) { Task { await loadDistricts() } }
          .padding(.horizontal, NitiMetrics.gutter)
      }
      if pin != nil {
        TextField("Ориентир (необязательно)", text: $label)
          .focused($editingLabel).submitLabel(.done).frame(minHeight: 48)
          .accessibilityIdentifier("casePlaceField").padding(.horizontal, NitiMetrics.gutter)
      } else {
        Text("Коснитесь карты, чтобы поставить метку").font(.subheadline).foregroundStyle(.secondary)
          .frame(minHeight: 48)
      }
    }
    .navigationTitle("Место события").navigationBarTitleDisplayMode(.inline)
    .toolbar {
      RoundToolbarItem(placement: .cancellationAction) {
        ToolbarIconButton(label: "Отмена") { dismiss() }
      }
      RoundToolbarItem(placement: .confirmationAction) {
        ToolbarIconButton(label: "Выбрать точку", symbol: "checkmark") {
          guard let pin, let city, selectionReady else { return }
          let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
          save(city.id, districtID, name.isEmpty ? city.name + ", точка на карте" : name, pin)
          dismiss()
        }.disabled(!selectionReady)
      }
    }
    .sheet(isPresented: $searching) {
      if let center = cityCenter {
        PlaceSearch(center: center) { item in
          searching = false
          let coordinate = item.placemark.coordinate
          guard selectPin(coordinate) else { return }
          label = item.name ?? item.placemark.title ?? ""
          show(coordinate)
        }.presentationDetents([.large]).presentationDragIndicator(.visible)
      }
    }
    .onChange(of: cityID) {
      pin = nil
      label = ""
      districtID = ""
      districts = []
      districtChosenManually = false
      pinError = nil
      catalogError = nil
    }
    .task(id: cityID) { await loadDistricts() }
  }

  @discardableResult private func selectPin(_ coordinate: CLLocationCoordinate2D) -> Bool {
    let point = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
    let nearest = state.cities.compactMap { city -> (CatalogItem, CLLocationDistance)? in
      guard let lat = city.latitude, let lon = city.longitude else { return nil }
      return (city, point.distance(from: CLLocation(latitude: lat, longitude: lon)))
    }.min { $0.1 < $1.1 }
    if let (nearbyCity, _) = nearest, nearbyCity.id != cityID {
      pinError = "Ближайший город — " + nearbyCity.name + ". Выберите его в списке."
      return false
    }
    pinError = nil
    if pin != nil {
      label = ""
      if !districtChosenManually, offeredDistricts.contains(where: { $0.id == cityID }) {
        districtID = cityID
      }
    }
    pin = coordinate
    return true
  }

  private func show(_ coordinate: CLLocationCoordinate2D, distance: Double = 1700) {
    position = .region(.init(center: coordinate, latitudinalMeters: distance, longitudinalMeters: distance))
  }

  @MainActor private func loadDistricts() async {
    if state.cities.isEmpty { await state.loadCatalog() }
    guard !Task.isCancelled else { return }
    if cityID.isEmpty, let first = state.cities.first { cityID = first.id; return }
    guard let center = cityCenter else { catalogError = "Не удалось загрузить города"; return }
    if let pin { show(pin) } else { show(center, distance: 8500) }
    do {
      let items = try await state.auth.districts(city: cityID).items
      guard !Task.isCancelled else { return }
      districts = items
      districtID = items.districtID(in: cityID, keeping: districtID)
      catalogError = items.isEmpty ? "Для города пока нет доступных мест" : nil
    } catch {
      if !Task.isCancelled { self.catalogError = userMessage(error) }
    }
  }
}

private struct PlaceSearch: View {
  @Environment(\.dismiss) private var dismiss
  let center: CLLocationCoordinate2D
  let select: (MKMapItem) -> Void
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
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(matches, id: \.self) { item in
              Button {
                select(item)
              } label: {
                VStack(alignment: .leading, spacing: 4) {
                  Text(item.name ?? "Место").foregroundStyle(.primary)
                  if let address = item.placemark.title, address != item.name {
                    Text(address).font(.caption).foregroundStyle(.secondary)
                  }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.vertical, 5).contentShape(Rectangle())
              }.buttonStyle(.plain).accessibilityIdentifier("placeSearchResult")
              Divider()
            }
          }.padding(.horizontal, NitiMetrics.gutter)
        }
        .overlay {
          if let status {
            EmptyNotice(title: status, symbol: "magnifyingglass").allowsHitTesting(false)
          }
        }
        .scrollDismissesKeyboard(.interactively)
      }
      .navigationTitle("Поиск места").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        RoundToolbarItem(placement: .cancellationAction) {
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
          if #available(iOS 18.0, *) { request.regionPriority = .required }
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
