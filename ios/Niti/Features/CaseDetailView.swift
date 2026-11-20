import SwiftUI

struct CaseDetailView: View {
  let caseID: String
  var invitation: String?
  @State private var item: CaseItem?
  @State private var comments: [CommentItem] = []
  @State private var commentCursor: String?
  @State private var resolution: Record?
  @State private var text = ""
  @State private var error: String?
  @State private var loading = true
  @State private var sending = false
  @State private var commentKey = UUID().uuidString
  @State private var sheet: DetailSheet?
  @State private var confirmClose = false
  @State private var confirmBlock = false
  private let repository = ProductRepository()
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        if loading && item == nil { ProgressView().frame(maxWidth: .infinity).padding(60) }
        if let error { ErrorNotice(message: error) { Task { await load() } }.padding() }
        if let item {
          VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 11) {
              Avatar(name: item.authorDisplayName, anonymous: item.author == nil)
              VStack(alignment: .leading, spacing: 3) {
                Group {
                  if let author = item.author {
                    NavigationLink(author.username) { PublicProfileView(userID: author.id) }
                  } else {
                    Text(item.authorDisplayName)
                  }
                }.font(.subheadline.weight(.semibold))
                Text(DateText.relative(item.createdAt)).font(.caption).foregroundStyle(.secondary)
              }
              Spacer()
              CategoryLabel(category: item.category, direction: item.lostDirection)
            }
            Text(item.story).font(.body).lineSpacing(5).textSelection(.enabled)
            CasePhotoGallery(item: item)
            if let signs = item.signs, !signs.isEmpty {
              Text(signs).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
            }
            VStack(alignment: .leading, spacing: 8) {
              Label(item.placeLabel, systemImage: "mappin.and.ellipse")
              Label(item.occurredLabel, systemImage: "clock")
              Label(
                item.statusText,
                systemImage: item.lifecycle == "solved" ? "checkmark.circle" : "circle.dotted")
            }.font(.subheadline).foregroundStyle(.secondary)
            if item.isMine {
              HStack {
                NavigationLink {
                  HintsView(caseID: item.id)
                } label: {
                  Label("Подсказки", systemImage: "lightbulb")
                }
                Spacer()
                NavigationLink {
                  ClaimsView(caseID: item.id)
                } label: {
                  Label("Отклики", systemImage: "person.crop.circle.badge.checkmark")
                }
              }.font(.subheadline).padding(.vertical, 6)
              if item.canInteract {
                Button("Подтвердить результат") { sheet = .resolution }.buttonStyle(
                  PrimaryButtonStyle())
              }
              if item.lifecycle == "solved" {
                Button("Поблагодарить помощника") { sheet = .thanks }.font(.subheadline)
              }
            } else if item.canInteract {
              HStack(spacing: 10) {
                Button("Помочь") { sheet = .hint }.buttonStyle(PrimaryButtonStyle())
                Button(claimTitle(item)) { sheet = .claim }.font(.headline).frame(
                  maxWidth: .infinity
                ).padding(.vertical, 16).background(
                  Palette.surface, in: RoundedRectangle(cornerRadius: 14))
              }
            }
            HStack {
              Button {
                Task {
                  await perform {
                    try await repository.follow(item.id, enabled: item.isFollowed != true)
                  }
                }
              } label: {
                Label(
                  item.isFollowed == true ? "В отслеживаемых" : "Следить за делом",
                  systemImage: item.isFollowed == true ? "bookmark.fill" : "bookmark")
              }
              Spacer()
              ShareLink(
                item: AppConfiguration.webURL.appendingPathComponent("c/\(item.publicNumber)")
              ) { Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44) }
              .accessibilityLabel("Поделиться делом")
            }.font(.subheadline)
          }.padding(16)
          if let resolution, resolution.text("status") == "pending_confirmation" {
            resolutionSection(resolution, item: item)
          }
          Divider()
          HStack {
            Text("Комментарии").font(.headline)
            Spacer()
            Text("\(item.commentCount ?? comments.count)").foregroundStyle(.secondary)
          }.padding(16)
          if comments.isEmpty { EmptyNotice(title: "Комментариев пока нет", symbol: "bubble") }
          ForEach(comments) { comment in
            HStack(alignment: .top, spacing: 10) {
              Avatar(
                name: comment.authorDisplayName ?? comment.author?.username ?? "Автор дела",
                anonymous: comment.author == nil, size: 32)
              VStack(alignment: .leading, spacing: 7) {
                HStack {
                  Text(comment.authorDisplayName ?? comment.author?.username ?? "Автор дела").font(
                    .subheadline.weight(.semibold))
                  Spacer()
                  Text(DateText.relative(comment.createdAt)).font(.caption2).foregroundStyle(
                    .secondary)
                }
                Text(comment.body).font(.subheadline).textSelection(.enabled)
                HStack {
                  if comment.helpful == true || comment.helpfulAt != nil {
                    Label("Полезный", systemImage: "checkmark").font(.caption).foregroundStyle(
                      .green)
                  }
                  Spacer()
                  Menu {
                    if item.isMine && comment.isMine != true && comment.helpful != true {
                      Button("Отметить полезным") {
                        Task { await perform { try await repository.helpfulComment(comment) } }
                      }
                    }
                    if comment.isMine == true {
                      Button("Удалить", role: .destructive) {
                        Task { await perform { try await repository.deleteComment(comment.id) } }
                      }
                    } else {
                      Button("Пожаловаться") { sheet = .reportComment(comment.id) }
                    }
                  } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 32)
                  }.accessibilityLabel("Действия с комментарием")
                }
              }
            }.padding(.horizontal, 16).padding(.vertical, 10)
          }
          if commentCursor != nil {
            Button("Еще комментарии") { Task { await loadCommentsMore() } }.padding(16)
          }
        }
      }
    }
    .refreshable { await load() }
    .navigationTitle(item?.title ?? "Дело").navigationBarTitleDisplayMode(.inline)
    .safeAreaInset(edge: .bottom) {
      if item?.canInteract == true {
        HStack(alignment: .bottom, spacing: 10) {
          TextField("Комментарий", text: $text, axis: .vertical).lineLimit(1...5).inputStyle()
          Button {
            Task { await sendComment() }
          } label: {
            if sending {
              ProgressView()
            } else {
              Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
            }
          }.frame(width: 44, height: 44).disabled(
            text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.count > 1000
              || sending
          ).accessibilityLabel("Отправить комментарий")
        }.padding(12).background(Palette.background)
      }
    }
    .toolbar {
      if let item {
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            if item.isMine && item.lifecycle == "open" {
              Button("Редактировать") { sheet = .edit }
              Button("Закрыть без результата", role: .destructive) { confirmClose = true }
            }
            if item.isMine && ["solved", "closed"].contains(item.lifecycle) {
              Button("Архивировать") {
                Task { await perform { try await repository.caseAction(item, action: "archive") } }
              }
            }
            if !item.isMine {
              Button("Пожаловаться") { sheet = .reportCase }
              Button("Заблокировать автора", role: .destructive) { confirmBlock = true }
            }
          } label: {
            Image(systemName: "ellipsis").frame(width: 44, height: 44)
          }.accessibilityLabel("Действия с делом")
        }
      }
    }
    .sheet(item: $sheet, onDismiss: { Task { await load() } }) { route in
      if let item {
        NavigationStack {
          switch route {
          case .hint: HintComposerView(item: item)
          case .claim: ClaimComposerView(item: item, invitation: invitation)
          case .edit: ComposerView(editing: item)
          case .resolution: ResolutionComposerView(item: item)
          case .reportCase: ReportView(target: "case", targetID: item.id)
          case .reportComment(let id): ReportView(target: "comment", targetID: id)
          case .thanks: ThanksComposerView(item: item)
          }
        }
      }
    }
    .confirmationDialog(
      "Закрыть дело без результата?", isPresented: $confirmClose, titleVisibility: .visible
    ) {
      Button("Закрыть без результата", role: .destructive) {
        if let item {
          Task { await perform { try await repository.caseAction(item, action: "close") } }
        }
      }
      Button("Отмена", role: .cancel) {}
    }
    .confirmationDialog(
      "Заблокировать автора?", isPresented: $confirmBlock, titleVisibility: .visible
    ) {
      Button("Заблокировать", role: .destructive) {
        Task { await perform { try await repository.block(caseID: caseID) } }
      }
      Button("Отмена", role: .cancel) {}
    } message: {
      Text("Общение по общим делам будет прекращено.")
    }
    .task { await load() }
  }
  private func claimTitle(_ item: CaseItem) -> String {
    if item.category == "witnesses" { return "Я свидетель" }
    if item.category == "lost" { return item.lostDirection == "found" ? "Это мое" : "Я нашел" }
    return "Это я"
  }
  private func resolutionSection(_ record: Record, item: CaseItem) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Подтверждение возврата").font(.headline)
      if item.isMine {
        Button("Отменить предложение", role: .destructive) {
          Task { await perform { try await repository.resolutionAction(record, action: "cancel") } }
        }
      } else {
        Button("Подтверждаю возврат") {
          Task {
            await perform { try await repository.resolutionAction(record, action: "confirm") }
          }
        }.buttonStyle(PrimaryButtonStyle())
        Button("Возврат не состоялся", role: .destructive) {
          Task { await perform { try await repository.resolutionAction(record, action: "reject") } }
        }
      }
    }.padding(16).background(Palette.surface)
  }
  @MainActor private func load() async {
    loading = true
    defer { loading = false }
    do {
      item = try await repository.caseDetail(caseID)
      let page = try await repository.comments(caseID)
      comments = page.items
      commentCursor = page.nextCursor
      error = nil
      do { resolution = try await repository.resolution(caseID: caseID) } catch let e as APIError
        where e.status == 404
      { resolution = nil }
    } catch { if !Task.isCancelled { self.error = userMessage(error) } }
  }
  @MainActor private func loadCommentsMore() async {
    do {
      let page = try await repository.comments(caseID, cursor: commentCursor)
      let ids = Set(comments.map(\.id))
      comments += page.items.filter { !ids.contains($0.id) }
      commentCursor = page.nextCursor
    } catch { self.error = userMessage(error) }
  }
  @MainActor private func sendComment() async {
    sending = true
    defer { sending = false }
    do {
      _ = try await repository.comment(caseID, text: text, key: commentKey)
      text = ""
      commentKey = UUID().uuidString
      await load()
    } catch { self.error = userMessage(error) }
  }
  @MainActor private func perform(_ action: () async throws -> Void) async {
    do {
      try await action()
      await load()
    } catch { self.error = userMessage(error) }
  }
}

enum DetailSheet: Identifiable {
  case hint, claim, edit, resolution, reportCase
  case reportComment(String)
  case thanks
  var id: String {
    switch self {
    case .hint: "hint"
    case .claim: "claim"
    case .edit: "edit"
    case .resolution: "resolution"
    case .reportCase: "reportCase"
    case .reportComment(let id): "report" + id
    case .thanks: "thanks"
    }
  }
}

struct ReportView: View {
  let target: String
  let targetID: String
  @Environment(\.dismiss) private var dismiss
  @State private var reason = "personal_data"
  @State private var details = ""
  @State private var busy = false
  @State private var error: String?
  @State private var sent = false
  private let reasons = [
    ("personal_data", "Личные данные"), ("harassment", "Преследование"),
    ("minor", "Несовершеннолетний"), ("false_hint", "Ложная подсказка"), ("spam", "Спам"),
    ("abuse", "Оскорбления или угрозы"), ("other", "Другое"),
  ]
  var body: some View {
    Form {
      if sent {
        Section {
          Label("Жалоба отправлена на проверку", systemImage: "checkmark.circle")
        }
      } else {
        Section {
          Picker("Причина", selection: $reason) {
            ForEach(reasons, id: \.0) { Text($0.1).tag($0.0) }
          }
          TextField("Подробности", text: $details, axis: .vertical).lineLimit(3...8)
        }
        if let error { ErrorNotice(message: error) }
        Button("Отправить жалобу") {
          Task {
            busy = true
            defer { busy = false }
            do {
              try await ProductRepository().report(
                target: target, id: targetID, reason: reason, details: details)
              sent = true
            } catch { self.error = userMessage(error) }
          }
        }.disabled(busy)
      }
    }.navigationTitle("Жалоба").navigationBarTitleDisplayMode(.inline).toolbar {
      ToolbarItem(placement: sent ? .confirmationAction : .cancellationAction) {
        ToolbarIconButton(label: sent ? "Готово" : "Закрыть", symbol: sent ? "checkmark" : "xmark")
        { dismiss() }
      }
    }
  }
}
