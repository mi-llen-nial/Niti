import SwiftUI

struct CaseDetailView: View {
  let caseID: String
  @Environment(\.dynamicTypeSize) private var typeSize
  var invitation: String?
  var opensComments = false
  var focusedCommentID: String?
  @Environment(AppState.self) private var state
  @State private var photos: [Data] = []
  @State private var preparingPhotos = false
  @State private var model = CaseDetailModel()
  @State private var text = ""
  @State private var sending = false
  @State private var commentError: String?
  @State private var replyTarget: CommentItem?
  @State private var unavailableReplyID: String?
  @FocusState private var commentFocused: Bool
  @State private var commentKey = UUID().uuidString
  @State private var sheet: DetailSheet?
  @State private var confirmClose = false
  @State private var savingBookmark = false
  @State private var sentCommentID: String?
  @State private var confirmBlock = false

  var body: some View {
    ScrollViewReader { scroller in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          if model.loading && model.item == nil { ProgressView().frame(maxWidth: .infinity).padding(60) }
          if let error = model.error { ErrorNotice(message: error) { Task { await model.load(caseID) } }.padding(.vertical) }
          if let item = model.item {
            listingSummary(item)
              .padding(.vertical, 16)
            if item.isMine {
              ownerActions(item)
            } else if item.canInteract {
              let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
              layout { visitorActions(item) }
                .padding(.bottom, 16)
            }
            Divider()
            commentsSection(item)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, NitiMetrics.gutter)
      }
      .scrollDismissesKeyboard(.interactively)
      .task(id: focusedCommentID ?? caseID) {
        for await event in state.live.events(caseIDs: [caseID]) {
          guard !Task.isCancelled else { return }
          switch event {
          case .reset:
            await loadDiscussion()
            guard !Task.isCancelled, opensComments || focusedCommentID != nil else { continue }
            await Task.yield()
            let target = focusedCommentID.flatMap { id in model.comments.contains { $0.id == id } ? id : nil }
            scroller.scrollTo(target ?? "comments", anchor: .top)
          case .change(let change):
            await model.receive(change, caseID: caseID)
          }
        }
      }
      .refreshable { await loadDiscussion() }
      .onChange(of: sentCommentID) { _, id in
        guard let id else { return }
        withAnimation(.easeOut(duration: 0.25)) { scroller.scrollTo(id, anchor: .bottom) }
      }
    }
    .navigationTitle("Объявление").navigationBarTitleDisplayMode(.inline)
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if model.item?.canInteract == true {
        commentComposer
      }
    }
    .background { Palette.background.ignoresSafeArea() }
    .onChange(of: text) { resetCommentAttempt() }
    .onChange(of: photos) { commentKey = UUID().uuidString }
    .onChange(of: replyTarget?.id) { resetCommentAttempt() }
    .toolbar {
      if let item = model.item {
        RoundToolbarItem(placement: .topBarTrailing) {
          Menu {
            Button {
              Task {
                guard !savingBookmark else { return }
                savingBookmark = true
                defer { savingBookmark = false }
                await perform {
                  let enabled = item.isFollowed != true
                  try await FeedModel.follow(item, enabled: enabled)
                  model.item?.isFollowed = enabled
                }
              }
            } label: {
              Label(item.bookmarkActionTitle, systemImage: item.isFollowed == true ? "bookmark.slash" : "bookmark")
            }.disabled(savingBookmark)
            ShareLink(
              item: AppConfiguration.webURL.appendingPathComponent("c/\(item.publicNumber)")
            ) {
              Label("Поделиться", systemImage: "square.and.arrow.up")
            }
            if item.isMine && item.lifecycle == "open" {
              Button("Редактировать") { sheet = .edit }
              Button("Закрыть без результата", role: .destructive) { confirmClose = true }
            }
            if item.isMine && ["solved", "closed"].contains(item.lifecycle) {
              Button("Архивировать") {
                Task { await perform { try await model.repository.caseAction(item, action: "archive") } }
              }
            }
            if !item.isMine {
              Button("Пожаловаться") { sheet = .reportCase }
              Button("Заблокировать автора", role: .destructive) { confirmBlock = true }
            }
          } label: {
            Image(systemName: "ellipsis").frame(width: 44, height: 44)
          }.accessibilityLabel("Действия с объявлением").accessibilityIdentifier("listingMenu")
        }
      }
    }
    .sheet(item: $sheet, onDismiss: { Task { await model.load(caseID) } }) { route in
      if let item = model.item {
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
      "Закрыть объявление без результата?", isPresented: $confirmClose, titleVisibility: .visible
    ) {
      Button("Закрыть без результата", role: .destructive) {
        if let item = model.item {
          Task { await perform { try await model.repository.caseAction(item, action: "close") } }
        }
      }
      Button("Отмена", role: .cancel) {}
    }
    .confirmationDialog(
      "Заблокировать автора?", isPresented: $confirmBlock, titleVisibility: .visible
    ) {
      Button("Заблокировать", role: .destructive) {
        Task { await perform { try await model.repository.block(caseID: caseID) } }
      }
      Button("Отмена", role: .cancel) {}
    } message: {
      Text("Вы больше не сможете общаться друг с другом в Niti.")
    }
  }

  @MainActor private func loadDiscussion() async {
    await model.load(caseID)
    if let focusedCommentID, !Task.isCancelled { await model.includeFocused(caseID, id: focusedCommentID) }
  }

  private func listingSummary(_ item: CaseItem) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      if let author = item.author {
        NavigationLink {
          PublicProfileView(userID: author.id)
        } label: {
          authorHeader(item)
        }.buttonStyle(.plain).accessibilityHint("Открыть профиль")
      } else {
        authorHeader(item)
      }
      Text(item.story).font(.body).lineSpacing(2).textSelection(.enabled)
      if item.visiblePhotoCount > 0 { CasePhotoGallery(item: item) }
      CaseLocationLine(item: item)
      if let signs = item.signs, !signs.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          Text("Приметы").font(.subheadline.weight(.semibold))
          Text(signs).textSelection(.enabled)
        }
      }
      if let resolution = model.resolution, resolution.text("status") == "pending_confirmation" {
        resolutionSection(resolution, item: item)
      }
    }
  }

  @ViewBuilder private func commentsSection(_ item: CaseItem) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text("Комментарии").font(.title3.weight(.semibold))
      let count = item.commentCount ?? model.comments.count
      if count > 0 { Text(count.formatted()).font(.subheadline).foregroundStyle(.secondary) }
    }.padding(.top, 18).padding(.bottom, 10)
      .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
      .id("comments")
    if let failure = model.focusError {
      Text(failure).font(.footnote).foregroundStyle(.secondary).padding(.bottom, 8)
    }
    if model.comments.isEmpty && !model.loading && model.error == nil {
      EmptyNotice(title: "Комментариев пока нет", symbol: "text.bubble").padding(.vertical, 26)
    }
    ForEach(model.thread) { entry in
      if entry.startsBranch && entry.id != model.thread.first?.id {
        Divider().padding(.vertical, 7).accessibilityHidden(true)
      }
      commentRow(entry, item: item).id(entry.id)
    }
    if model.commentCursor != nil {
      LoadMoreButton(title: "Еще комментарии", loading: model.loading || model.loadingMore) {
        await model.loadMoreComments(caseID)
      }
    }
  }

  private var commentComposer: some View {
    let body = CommentBody(text, photoCount: photos.count)
    return VStack(alignment: .leading, spacing: 3) {
      if let commentError {
        Text(commentError).font(.footnote).foregroundStyle(.red)
      } else if body == nil && text.contains(where: { !$0.isWhitespace }) {
        Text("До \(CommentBody.limit) символов").font(.footnote).foregroundStyle(.secondary)
      }
      if let replyTarget {
        HStack(spacing: 8) {
          if unavailableReplyID == replyTarget.id {
            Label("Исходный комментарий недоступен", systemImage: "arrowshape.turn.up.left")
              .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
          } else {
            CommentQuotation(author: replyTarget.authorDisplayName ?? "Участник", text: replyTarget.body)
          }
          Button {
            self.replyTarget = nil
          } label: {
            Image(systemName: "xmark").font(.caption.weight(.semibold)).frame(width: 44, height: 44)
          }.accessibilityLabel("Отменить ответ").disabled(sending)
        }
      }
      if !photos.isEmpty {
        ScrollView(.horizontal) {
          HStack(spacing: 8) {
            ForEach(photos.indices, id: \.self) { index in
              if let photo = UIImage(data: photos[index]) {
                Image(uiImage: photo).resizable().scaledToFill().frame(width: 64, height: 64)
                  .clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityLabel("Фото \(index + 1)")
                  .overlay(alignment: .topTrailing) {
                    Button {
                      photos.remove(at: index)
                    } label: {
                      Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.7)).padding(4)
                        .frame(width: 44, height: 44, alignment: .topTrailing)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Удалить фото \(index + 1)").disabled(sending)
                  }
              }
            }
          }
        }.scrollIndicators(.hidden)
      }
      HStack(alignment: .bottom, spacing: 2) {
        let anonymous = model.item?.isAnonymous == true && model.item?.isMine == true
        Avatar(name: state.user?.username ?? "", anonymous: anonymous, size: 26,
               userID: state.user?.id, avatarVersion: state.user?.avatarVersion)
          .padding(.leading, 10).padding(.bottom, 9)
        TextField(replyTarget == nil ? "Ваш комментарий" : "Ваш ответ", text: $text, axis: .vertical)
          .lineLimit(1...5).padding(.leading, 6).padding(.vertical, 11)
          .focused($commentFocused).disabled(sending)
          .accessibilityIdentifier("publicCommentField")
        AttachmentPhotoPicker(photos: $photos, busy: $preparingPhotos, error: $commentError) {
          Image(systemName: "photo.on.rectangle").font(.system(size: 19))
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }.disabled(sending).foregroundStyle(.secondary).accessibilityIdentifier("addCommentPhotos")
        ComposerSendButton(
          label: "Отправить комментарий", sending: sending,
          enabled: body != nil && !preparingPhotos && (replyTarget == nil || replyTarget?.id != unavailableReplyID)
        ) {
          if let body { Task { await sendComment(body) } }
        }.accessibilityIdentifier("sendComment")
      }.background(Palette.surface, in: RoundedRectangle(cornerRadius: 23))
    }
    .padding(.horizontal, NitiMetrics.gutter).padding(.vertical, 6)
    .background(Palette.background)
    .keyboardBackdrop()
  }

  private func authorHeader(_ item: CaseItem) -> some View {
    HStack(alignment: .center, spacing: 10) {
      Avatar(name: item.authorDisplayName, anonymous: item.author == nil, size: 42,
             userID: item.author?.id, avatarVersion: item.author?.avatarVersion)
      VStack(alignment: .leading, spacing: 3) {
        PostByline(
          name: item.authorDisplayName, isMine: item.isMine, date: DateText.relative(item.createdAt)
        )
        ListingContext(item: item)
      }
    }.frame(minHeight: 44).contentShape(Rectangle())
      .accessibilityElement(children: .combine)
  }

  @ViewBuilder private func visitorActions(_ item: CaseItem) -> some View {
    Button {
      sheet = .claim
    } label: {
      ResponseAction(title: claimTitle(item), symbol: "bubble.left", expanded: true)
    }.buttonStyle(.plain).accessibilityIdentifier("claimAction")
    Button {
      sheet = .hint
    } label: {
      ResponseAction(title: "Подсказать", symbol: "lightbulb", primary: false, expanded: true)
    }.buttonStyle(.plain).accessibilityLabel("Отправить подсказку").accessibilityIdentifier("hintAction")
  }

  private func ownerActions(_ item: CaseItem) -> some View {
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
    return VStack(alignment: .leading, spacing: 10) {
      layout {
        NavigationLink {
          ClaimsView(caseID: item.id)
        } label: {
          ownerShortcut("Отклики", symbol: "bubble.left.and.bubble.right")
        }.accessibilityIdentifier("ownerClaims")
        NavigationLink {
          HintsView(caseID: item.id)
        } label: {
          ownerShortcut("Подсказки", symbol: "lightbulb", count: item.hintCount)
        }.accessibilityIdentifier("ownerHints")
      }
      if item.canInteract && model.resolution?.text("status") != "pending_confirmation" {
        Button {
          sheet = .resolution
        } label: {
          Label("Завершить объявление", systemImage: "checkmark.circle")
        }.buttonStyle(PrimaryButtonStyle()).accessibilityIdentifier("finishListing")
      } else if item.lifecycle == "solved" {
        Button {
          sheet = .thanks
        } label: {
          Label("Поблагодарить", systemImage: "heart")
        }.buttonStyle(PrimaryButtonStyle())
      }
    }
    .buttonStyle(.plain)
    .padding(.bottom, 18)
  }

  private func ownerShortcut(_ title: LocalizedStringKey, symbol: String, count: Int? = nil) -> some View {
    HStack(spacing: 8) {
      Image(systemName: symbol).font(.system(size: NitiMetrics.secondaryIcon, weight: .medium))
        .accessibilityHidden(true)
      Text(title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      if let count, count > 0 {
        Text(count, format: .number).font(.footnote.weight(.semibold).monospacedDigit())
          .foregroundStyle(.secondary)
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 8)
    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    .contentShape(Rectangle())
  }

  private func commentRow(_ entry: CommentThreadRow, item: CaseItem) -> some View {
    let comment = entry.comment
    return DiscussionComment(entry: entry, listing: item,
      busy: model.changing.contains(comment.id), canReply: item.canInteract && comment.canReply == true && !sending,
      needsReplies: (comment.replyCount ?? 0) > entry.loadedReplyCount && !model.completeReplies.contains(comment.id),
      loadingReplies: model.loadingReplies.contains(comment.id), failure: model.failures[comment.id],
      reply: { beginReply(to: comment) },
      react: { reaction in
        Task { await model.change(comment.id) {
          try await model.repository.setCommentReaction(comment.id, reaction: comment.viewerReaction == reaction ? nil : reaction)
        } }
      },
      bookmark: {
        Task { await model.change(comment.id) {
          try await model.repository.setCommentBookmark(comment.id, saved: comment.viewerSaved != true)
        } }
      },
      loadReplies: { Task { await model.loadReplies(caseID, parentID: comment.id) } },
      markHelpful: { Task { await perform { try await model.repository.helpfulComment(comment) } } },
      remove: { Task { await perform { try await model.repository.deleteComment(comment.id) } } },
      report: { sheet = .reportComment(comment.id) })
  }

  private func beginReply(to comment: CommentItem) {
    guard !sending else { return }
    replyTarget = comment
    commentFocused = true
  }

  private func claimTitle(_ item: CaseItem) -> String {
    if item.category == "witnesses" { return "Я свидетель" }
    if item.category == "lost" { return item.lostDirection == "found" ? "Это мое" : "Я нашел" }
    return "Это я"
  }
  private func resolutionSection(_ record: Record, item: CaseItem) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(item.isMine ? "Ожидаем подтверждение возврата" : "Находка вернулась владельцу?").font(
        .headline)
      if item.isMine {
        Button("Отменить предложение", role: .destructive) {
          Task { await perform { try await model.repository.resolutionAction(record, action: "cancel") } }
        }
      } else {
        Button("Подтверждаю возврат") {
          Task {
            await perform { try await model.repository.resolutionAction(record, action: "confirm") }
          }
        }.buttonStyle(PrimaryButtonStyle())
        Button("Возврат не состоялся", role: .destructive) {
          Task { await perform { try await model.repository.resolutionAction(record, action: "reject") } }
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading).padding(16).background(
      Palette.surface, in: RoundedRectangle(cornerRadius: 16))
  }
  private func resetCommentAttempt() {
    commentKey = UUID().uuidString
    commentError = nil
  }

  @MainActor private func sendComment(_ body: CommentBody) async {
    guard !sending else { return }
    sending = true
    commentError = nil
    defer { sending = false }
    do {
      let created = try await model.repository.comment(caseID, body: body, replyTo: replyTarget?.id, photos: photos, key: commentKey)
      model.acceptCommitted(created)
      sentCommentID = created.id
      replyTarget = nil
      commentFocused = false
      text = ""
      photos = []
    } catch {
      if (error as? APIError)?.code == "reply_unavailable" {
        unavailableReplyID = replyTarget?.id
      } else {
        commentError = userMessage(error)
      }
    }
  }
  @MainActor private func perform(_ action: () async throws -> Void) async {
    do {
      try await action()
      await model.load(caseID)
    } catch { model.error = userMessage(error) }
  }
}

struct CommentThreadRow: Identifiable {
  let comment: CommentItem
  let depth: Int
  let hasVisibleParent: Bool
  let loadedReplyCount: Int
  let continuingLevels: [Int]
  let startsBranch: Bool
  var id: String { comment.id }

  // Input is newest first. Keep root order from the API and read each branch oldest reply first.
  static func ordered(_ comments: [CommentItem]) -> [Self] {
    var byID: [String: CommentItem] = [:]
    var children: [String: [String]] = [:]
    var roots: [String] = []
    var knownRoots = Set<String>()
    for comment in comments { byID[comment.id] = comment }
    for comment in comments {
      if let parent = comment.replyTo?.id {
        children[parent, default: []].append(comment.id)
        if byID[parent] == nil && knownRoots.insert(parent).inserted { roots.append(parent) }
      } else if knownRoots.insert(comment.id).inserted {
        roots.append(comment.id)
      }
    }
    var rows: [Self] = []
    var stack = roots.reversed().map { (id: $0, depth: 0, lines: [Int](), startsBranch: true) }
    var seen = Set<String>()
    while let (id, level, lines, startsBranch) = stack.popLast() {
      guard seen.insert(id).inserted else { continue }
      var depth = level
      if let comment = byID[id] {
        if comment.isReply == true && comment.replyTo == nil { depth = max(1, depth) }
        rows.append(Self(comment: comment, depth: depth,
                         hasVisibleParent: comment.replyTo.map { byID[$0.id] != nil } ?? false,
                         loadedReplyCount: children[id]?.count ?? 0, continuingLevels: lines, startsBranch: startsBranch))
      }
      for (index, child) in (children[id] ?? []).enumerated() {
        let continues = byID[id] != nil && depth < 2 && index > 0
        stack.append((child, depth + 1, continues ? lines + [depth] : lines, byID[id] == nil))
      }
    }
    return rows
  }
}

@MainActor @Observable final class CaseDetailModel {
  var item: CaseItem?
  private(set) var comments: [CommentItem] = [] {
    didSet { thread = CommentThreadRow.ordered(comments) }
  }
  private(set) var thread: [CommentThreadRow] = []
  private(set) var commentCursor: String?
  private(set) var resolution: Record?
  private(set) var loading = true
  private(set) var loadingMore = false
  var error: String?
  let repository: ProductRepository
  private var revision = 0

  init(repository: ProductRepository = ProductRepository()) {
    self.repository = repository
  }

  private(set) var focusError: String?
  private(set) var changing: Set<String> = []
  private(set) var failures: [String: String] = [:]
  private(set) var loadingReplies: Set<String> = []
  private(set) var completeReplies: Set<String> = []
  private var replyCursors: [String: String] = [:]
  // A refresh started before a successful mutation can return an older version of the row.
  private var changedDuringLoad: [String: CommentItem] = [:]
  private var removedDuringLoad: Set<String> = []
  private var mutationVersion = 0
  private var commentVersions: [String: Int] = [:]

  /// A successful mutation is authoritative even when an older page request is in flight.
  func acceptCommitted(_ comment: CommentItem) {
    mutationVersion += 1
    commentVersions[comment.id] = mutationVersion
    removedDuringLoad.remove(comment.id)
    if loading { changedDuringLoad[comment.id] = comment }
    merge([comment])
  }

  func receive(_ change: RealtimeChange, caseID: String) async {
    guard change.caseID == caseID || (change.kind == "case" && change.id == caseID), item?.id == caseID else { return }
    let current = revision
    if change.kind == "comment", let id = change.id {
      let started = mutationVersion
      do {
        let comment = try await repository.commentDetail(caseID, id: id)
        guard isCurrent(current), commentVersions[id, default: 0] <= started else { return }
        acceptCommitted(comment)
      } catch let failure as APIError where failure.status == 404 {
        guard isCurrent(current), commentVersions[id, default: 0] <= started else { return }
        mutationVersion += 1
        commentVersions[id] = mutationVersion
        changedDuringLoad[id] = nil
        if loading { removedDuringLoad.insert(id) }
        comments.removeAll { $0.id == id }
      } catch { /* Keep visible content; reconnect reconciles any missed change. */ }
    } else if change.kind == "case" || change.kind == "bookmark" {
      do {
        let updated = try await repository.caseDetail(caseID)
        guard isCurrent(current), (item?.version ?? 0) <= updated.version else { return }
        item = updated
        FeedModel.didEdit(updated)
      } catch let failure as APIError where [403, 404, 410].contains(failure.status) {
        guard isCurrent(current) else { return }
        clearContent()
        error = userMessage(failure)
      } catch { }
    }
  }

  func change(_ id: String, action: () async throws -> CommentItem) async {
    guard changing.insert(id).inserted else { return }
    failures[id] = nil
    defer { changing.remove(id) }
    do {
      let updated = try await action()
      acceptCommitted(updated)
    } catch { failures[id] = userMessage(error) }
  }

  func loadReplies(_ caseID: String, parentID: String) async {
    guard item?.id == caseID, loadingReplies.insert(parentID).inserted else { return }
    let current = revision
    let started = mutationVersion
    defer { if isCurrent(current) { loadingReplies.remove(parentID) } }
    do {
      let page = try await repository.comments(caseID, cursor: replyCursors[parentID], parentID: parentID)
      guard isCurrent(current) else { return }
      merge(page.items, started: started)
      replyCursors[parentID] = page.nextCursor
      if !page.hasMore { completeReplies.insert(parentID) }
      failures[parentID] = nil
    } catch { if isCurrent(current) { failures[parentID] = userMessage(error) } }
  }

  func includeFocused(_ caseID: String, id: String) async {
    guard item?.id == caseID, !comments.contains(where: { $0.id == id }) else { return }
    let current = revision
    do {
      let comment = try await repository.commentDetail(caseID, id: id)
      guard isCurrent(current) else { return }
      merge([comment])
    } catch {
      guard isCurrent(current) else { return }
      focusError = (error as? APIError)?.status == 404 ? "Комментарий недоступен" : userMessage(error)
    }
  }

  private func merge(_ items: [CommentItem], started: Int? = nil) {
    var rows = comments
    for item in items {
      if let started, commentVersions[item.id, default: 0] > started { continue }
      if let index = rows.firstIndex(where: { $0.id == item.id }) {
        rows[index] = item
      } else {
        // Preserve server order for equal timestamps and existing rows while inserting new arrivals.
        let index = rows.firstIndex(where: { $0.createdAt < item.createdAt }) ?? rows.endIndex
        rows.insert(item, at: index)
      }
    }
    comments = rows
  }

  func load(_ caseID: String) async {
    revision += 1
    let current = revision
    if item?.id != caseID { clearContent() }
    loadingReplies.removeAll()
    replyCursors.removeAll()
    completeReplies.removeAll()
    changedDuringLoad.removeAll()
    removedDuringLoad.removeAll()
    focusError = nil
    let minimum = comments.count
    loading = true
    loadingMore = false
    defer { if current == revision { loading = false } }
    do {
      let detail = try await repository.caseDetail(caseID)
      guard isCurrent(current) else { return }
      item = detail
      let page = try await Page<CommentItem>.collect(while: { count, _ in count < minimum }) { cursor in
        try await self.repository.comments(caseID, cursor: cursor)
      }
      guard isCurrent(current) else { return }
      comments = page.items.filter { !removedDuringLoad.contains($0.id) }.map { changedDuringLoad[$0.id] ?? $0 }
      merge(Array(changedDuringLoad.values))
      commentCursor = page.nextCursor
      error = nil
      // Only an open lost-and-found listing can be waiting for return confirmation.
      guard detail.canInteract, detail.category == "lost" else {
        resolution = nil
        return
      }
      do {
        let result = try await repository.resolution(caseID: caseID)
        if isCurrent(current) { resolution = result }
      } catch let failure as APIError where failure.status == 404 {
        if isCurrent(current) { resolution = nil }
      }
    } catch {
      guard isCurrent(current) else { return }
      if let failure = error as? APIError, [401, 403, 404, 410].contains(failure.status) {
        clearContent()
      }
      self.error = userMessage(error)
    }
  }

  func loadMoreComments(_ caseID: String) async {
    guard !loading, !loadingMore, item?.id == caseID, let cursor = commentCursor else { return }
    let current = revision
    loadingMore = true
    let started = mutationVersion
    defer { if current == revision { loadingMore = false } }
    do {
      let page = try await repository.comments(caseID, cursor: cursor)
      guard isCurrent(current) else { return }
      merge(page.items, started: started)
      commentCursor = page.hasMore ? page.nextCursor : nil
      error = nil
    } catch {
      if isCurrent(current) { self.error = userMessage(error) }
    }
  }

  private func isCurrent(_ current: Int) -> Bool { current == revision && !Task.isCancelled }

  private func clearContent() {
    item = nil
    comments = []
    commentCursor = nil
    resolution = nil
    commentVersions.removeAll()
    changedDuringLoad.removeAll()
    removedDuringLoad.removeAll()
  }
}

struct CommentReplyGesture: ViewModifier {
  let enabled: Bool
  let reply: () -> Void
  @Environment(\.layoutDirection) private var direction

  @ViewBuilder func body(content: Content) -> some View {
    if enabled {
      if #available(iOS 18, *) {
        content.gesture(CommentSwipe(direction: direction, reply: reply))
          .accessibilityAction(named: "Ответить", reply)
      } else {
        content.simultaneousGesture(DragGesture(minimumDistance: 28).onEnded { value in
          let x = direction == .rightToLeft ? -value.translation.width : value.translation.width
          if x >= 44 && x > 1.5 * abs(value.translation.height) { reply() }
        }).accessibilityAction(named: "Ответить", reply)
      }
    } else {
      content
    }
  }
}

@available(iOS 18, *)
private struct CommentSwipe: UIGestureRecognizerRepresentable {
  let direction: LayoutDirection
  let reply: () -> Void

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      var view = touch.view
      while let node = view {
        if let scroll = node as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 2 { return false }
        view = node.superview
      }
      guard let window = touch.window else { return true }
      let x = touch.location(in: window).x
      return x > 24 && x < window.bounds.width - 24
    }
  }

  func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

  func makeUIGestureRecognizer(context: Context) -> UISwipeGestureRecognizer {
    let recognizer = UISwipeGestureRecognizer()
    recognizer.direction = direction == .rightToLeft ? .left : .right
    recognizer.delegate = context.coordinator
    recognizer.cancelsTouchesInView = false
    return recognizer
  }

  func updateUIGestureRecognizer(_ recognizer: UISwipeGestureRecognizer, context: Context) {
    recognizer.direction = direction == .rightToLeft ? .left : .right
  }

  func handleUIGestureRecognizerAction(_ recognizer: UISwipeGestureRecognizer, context: Context) {
    if recognizer.state == .ended { reply() }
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

enum ReportReasons {
  static let choices = [
    ("personal_data", "Личные данные"), ("harassment", "Преследование"),
    ("minor", "Несовершеннолетний"), ("false_hint", "Ложная подсказка"), ("spam", "Спам"),
    ("abuse", "Оскорбления или угрозы"), ("other", "Другое"),
  ]
  static func title(_ value: String) -> String { choices.first { $0.0 == value }?.1 ?? "Другое" }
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
  var body: some View {
    Form {
      if sent {
        Section {
          Label("Жалоба отправлена на проверку", systemImage: "checkmark.circle")
        }
      } else {
        Section {
          Picker("Причина", selection: $reason) {
            ForEach(ReportReasons.choices, id: \.0) { Text($0.1).tag($0.0) }
          }
          TextField("Подробности", text: $details, axis: .vertical).lineLimit(3...8)
        }
        if let error { ErrorNotice(message: error) }
      }
    }
    .navigationTitle("Жалоба").navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if sent {
        RoundToolbarItem(placement: .confirmationAction) {
          ToolbarIconButton(label: "Готово", symbol: "checkmark") { dismiss() }
        }
      } else {
        RoundToolbarItem(placement: .cancellationAction) {
          ToolbarIconButton(label: "Закрыть") { dismiss() }
        }
        RoundToolbarItem(placement: .confirmationAction) {
          ToolbarIconButton(label: "Отправить жалобу", symbol: "paperplane") {
            Task { await submit() }
          }.disabled(busy)
        }
      }
    }
  }

  @MainActor private func submit() async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do {
      try await ProductRepository().report(target: target, id: targetID, reason: reason, details: details)
      sent = true
    } catch { self.error = userMessage(error) }
  }
}
