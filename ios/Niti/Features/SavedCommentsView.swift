import SwiftUI

private struct SavedComment: Codable, Identifiable, Sendable {
  let comment: CommentItem
  let listing: ListingPreview
  var id: String { comment.id }
}

struct SavedCommentsView: View {
  @State private var model = ResponseListModel<SavedComment>()
  private let repository = ProductRepository()

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        if let error = model.error {
          ErrorNotice(message: error) { Task { await load() } }
        }
        if model.loading && model.items.isEmpty {
          ProgressView().frame(maxWidth: .infinity).padding(.vertical)
        }
        ForEach(model.items) { saved in
          NavigationLink {
            CaseDetailView(caseID: saved.listing.id, focusedCommentID: saved.comment.id)
          } label: {
            row(saved)
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("savedComment-" + saved.id)
          .contextMenu {
            Button("Убрать из сохраненных", systemImage: "bookmark.slash") {
              Task { await unsave(saved.id) }
            }
          }
        }
        if model.cursor != nil {
          LoadMoreButton(loading: model.loading) { await load(more: true) }
        }
      }.padding(.horizontal, NitiMetrics.gutter)
    }
    .emptyState(!model.loading && model.error == nil && model.items.isEmpty,
                title: "Нет сохраненных комментариев", symbol: "bookmark")
    .background(Palette.background)
    .navigationTitle("Сохраненные комментарии").navigationBarTitleDisplayMode(.inline)
    .task { await load() }
    .refreshable { await load() }
  }

  private func row(_ saved: SavedComment) -> some View {
    let comment = saved.comment
    let name = comment.authorDisplayName ?? comment.author?.username ?? "Участник"
    return HStack(alignment: .top, spacing: 10) {
      Avatar(name: name, anonymous: comment.author == nil, size: 36,
             userID: comment.author?.id, avatarVersion: comment.author?.avatarVersion)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        PostByline(name: name, date: DateText.relative(comment.createdAt))
        if !comment.body.isEmpty { Text(comment.body).font(.body).lineLimit(3) }
        if comment.visiblePhotoCount > 0 {
          Label("Фото: \(comment.visiblePhotoCount)", systemImage: "photo").font(.footnote)
        }
        Text(saved.listing.story).font(.footnote).lineLimit(1).foregroundStyle(.secondary)
      }.frame(maxWidth: .infinity, alignment: .leading)
      Image(systemName: "chevron.forward").font(.footnote).foregroundStyle(.secondary).accessibilityHidden(true)
    }
    .padding(.vertical, 12).contentShape(Rectangle()).accessibilityElement(children: .combine)
  }

  private func load(more: Bool = false) async {
    await model.load(more: more) { cursor in
      try await repository.api.request("/me/saved-comments", query: cursor.map { ["cursor": $0] } ?? [:])
    }
  }

  private func unsave(_ id: String) async {
    do {
      _ = try await repository.setCommentBookmark(id, saved: false)
      await load()
    } catch { model.error = userMessage(error) }
  }
}
