import SwiftUI

struct DiscussionComment: View {
  let entry: CommentThreadRow
  let listing: CaseItem
  let busy: Bool
  let canReply: Bool
  let needsReplies: Bool
  let loadingReplies: Bool
  let failure: String?
  let reply: () -> Void
  let react: (CommentReaction) -> Void
  let bookmark: () -> Void
  let loadReplies: () -> Void
  let markHelpful: () -> Void
  let remove: () -> Void
  let report: () -> Void

  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.layoutDirection) private var layoutDirection
  private var comment: CommentItem { entry.comment }
  private var author: String { comment.authorDisplayName ?? comment.author?.username ?? "Участник" }
  private var depth: Int { min(entry.depth, typeSize.isAccessibilitySize ? 1 : 2) }
  private var indent: CGFloat { CGFloat(depth) * 28 }
  private var diameter: CGFloat { depth == 0 ? 34 : 28 }
  private var shareURL: URL { ProductLink.commentURL(number: listing.publicNumber, id: comment.id) }

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      avatar
      VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
          ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) { byline }
            VStack(alignment: .leading, spacing: 2) { byline }
          }
          Spacer(minLength: 0)
          options
        }
        if let parent = comment.replyTo, !entry.hasVisibleParent {
          CommentQuotation(author: parent.authorDisplayName, text: parent.body)
        } else if comment.isReply == true && comment.replyTo == nil {
          Label("Исходный комментарий недоступен", systemImage: "arrowshape.turn.up.left")
            .font(.subheadline).foregroundStyle(.secondary)
        } else if entry.depth > depth, let parent = comment.replyTo {
          Text("Ответ для \(parent.authorDisplayName)").font(.subheadline).foregroundStyle(.secondary)
        }
        if !comment.body.isEmpty { Text(comment.body).font(.body).textSelection(.enabled) }
        if comment.visiblePhotoCount > 0 {
          CasePhotoCarousel(count: comment.visiblePhotoCount, identifier: "commentPhotos-\(comment.id)") { index, fullSize in
            CasePhotoView(caseID: listing.id, index: index, version: comment.version ?? 1, fit: fullSize,
                          thumbnail: !fullSize, commentID: comment.id)
          }.padding(.top, 4)
        }
        if comment.helpful == true || comment.helpfulAt != nil {
          Label("Полезный", systemImage: "checkmark.seal").font(.subheadline).foregroundStyle(.secondary)
        }
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 2) { reactions; utilityActions }
          VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) { reactions }
            HStack(spacing: 2) { utilityActions }
          }
        }.buttonStyle(.plain)
        if needsReplies {
          Button(action: loadReplies) {
            HStack(spacing: 7) {
              if loadingReplies { ProgressView().controlSize(.small) }
              Text("Еще ответы")
            }.font(.footnote.weight(.medium)).foregroundStyle(.secondary).frame(minHeight: 44)
          }.buttonStyle(.plain).disabled(loadingReplies)
        }
        if let failure { Text(failure).font(.footnote).foregroundStyle(.red) }
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.leading, indent).padding(.vertical, 6)
    .background { branchLines }
    .contentShape(Rectangle())
    .modifier(CommentReplyGesture(enabled: canReply, reply: reply))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("\(canReply ? "replyableCommentRow" : "commentRow")-\(comment.id)")
  }

  private var avatar: some View {
    Avatar(name: author, anonymous: comment.author == nil, size: diameter,
           userID: comment.author?.id, avatarVersion: comment.author?.avatarVersion)
  }

  @ViewBuilder private var byline: some View {
    Text(author).font(.subheadline.weight(.semibold))
    HStack(spacing: 4) {
      Text(DateText.relative(comment.createdAt))
      if comment.isCaseAuthor == true {
        Text("·").accessibilityHidden(true)
        Text("Автор")
      }
    }.font(.footnote).foregroundStyle(.secondary)
  }

  private var options: some View {
    Menu {
      if !comment.body.isEmpty {
        Button("Скопировать текст", systemImage: "document.on.document") { UIPasteboard.general.string = comment.body }
      }
      if listing.isMine && comment.isMine != true && comment.helpful != true && comment.helpfulAt == nil {
        Button("Отметить полезным", systemImage: "checkmark.seal", action: markHelpful)
      }
      if comment.isMine == true {
        Button("Удалить", systemImage: "trash", role: .destructive, action: remove)
      } else {
        Button("Пожаловаться", systemImage: "flag", action: report)
      }
    } label: {
      Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold))
        .foregroundStyle(.secondary).frame(width: 44, height: 36, alignment: .trailing)
        .contentShape(Rectangle())
    }.accessibilityLabel("Действия с комментарием")
  }

  @ViewBuilder private var reactions: some View {
    if comment.canReact != nil {
      likeButton
    }
    if canReply {
      Button(action: reply) { actionIcon("bubble.left", count: comment.replyCount ?? entry.loadedReplyCount) }
        .accessibilityLabel("Ответить").accessibilityValue("\(comment.replyCount ?? entry.loadedReplyCount) ответов")
        .accessibilityIdentifier("replyToComment-\(comment.id)")
    } else if (comment.replyCount ?? entry.loadedReplyCount) > 0 {
      actionIcon("bubble.left", count: comment.replyCount ?? entry.loadedReplyCount)
        .accessibilityLabel("Ответов: \(comment.replyCount ?? entry.loadedReplyCount)")
    }
  }

  private var likeButton: some View {
    let chosen = comment.viewerReaction == .like
    let count = comment.likeCount ?? 0
    return Button { react(.like) } label: {
      actionIcon(chosen ? "heart.fill" : "heart", count: count, selected: chosen, opticalInset: 2)
    }.disabled(busy || comment.canReact != true)
      .accessibilityLabel("Нравится")
      .accessibilityValue("\(count)")
      .accessibilityAddTraits(chosen ? .isSelected : [])
      .accessibilityIdentifier("likeComment-\(comment.id)")
  }

  @ViewBuilder private var utilityActions: some View {
    ShareLink(item: shareURL) { actionIcon("paperplane") }
      .accessibilityLabel("Поделиться комментарием")
    if let saved = comment.viewerSaved {
      Button(action: bookmark) { actionIcon(saved ? "bookmark.fill" : "bookmark", selected: saved) }
        .disabled(busy).accessibilityLabel(saved ? "Убрать из сохраненных комментариев" : "Сохранить комментарий")
        .accessibilityAddTraits(saved ? .isSelected : [])
        .accessibilityIdentifier("bookmarkComment-\(comment.id)")
    }
  }

  private func actionIcon(_ symbol: String, count: Int = 0, selected: Bool = false, opticalInset: CGFloat = 0) -> some View {
    HStack(spacing: 4) {
      Image(systemName: symbol).font(.system(size: 18, weight: .regular))
        // Compensate for the heart glyph's sidebearing without moving its touch target or adjacent actions.
        .offset(x: layoutDirection == .leftToRight ? -opticalInset : opticalInset)
      if count > 0 { Text(count.formatted()).font(.footnote).monospacedDigit() }
    }.foregroundStyle(selected ? Palette.accent : Color.secondary)
      .padding(.trailing, 6)
      .frame(minWidth: 44, minHeight: 44, alignment: .leading).contentShape(Rectangle())
  }

  private var branchLines: some View {
    let maxDepth = typeSize.isAccessibilitySize ? 1 : 2
    return Canvas { context, size in
      let y = 6 + diameter / 2
      func center(_ level: Int) -> CGFloat {
        CGFloat(min(level, maxDepth)) * 28 + (level == 0 ? 17 : 14)
      }
      var path = Path()
      for level in entry.continuingLevels where level < depth {
        let x = center(level)
        path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height))
      }
      let ownX = center(depth)
      if entry.hasVisibleParent && entry.depth > 0 {
        let parentX = center(entry.depth - 1)
        if parentX < ownX {
          let endX = indent - 4
          path.move(to: CGPoint(x: parentX, y: 0))
          path.addLine(to: CGPoint(x: parentX, y: y - 9))
          path.addQuadCurve(to: CGPoint(x: endX, y: y), control: CGPoint(x: parentX, y: y))
        } else {
          path.move(to: CGPoint(x: ownX, y: 0)); path.addLine(to: CGPoint(x: ownX, y: 3))
        }
      }
      if entry.loadedReplyCount > 0 {
        path.move(to: CGPoint(x: ownX, y: diameter + 10)); path.addLine(to: CGPoint(x: ownX, y: size.height))
      }
      context.stroke(path, with: .color(Color.secondary.opacity(0.35)),
                     style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
    }.flipsForRightToLeftLayoutDirection(true).allowsHitTesting(false).accessibilityHidden(true)
  }
}

struct CommentQuotation: View {
  let author: String
  let text: String
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Label(author, systemImage: "arrowshape.turn.up.left").font(.subheadline.weight(.semibold))
      Text(text.isEmpty ? "Фото" : text).font(.body)
        .lineLimit(typeSize.isAccessibilitySize ? 3 : 2).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }.padding(.leading, 10).padding(.vertical, 4)
      .overlay(alignment: .leading) { Capsule().fill(Palette.accent).frame(width: 2) }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("commentQuotation")
  }
}
