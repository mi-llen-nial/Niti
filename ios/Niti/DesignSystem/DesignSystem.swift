import SwiftUI

enum NitiMetrics {
  static let gutter: CGFloat = 16
  static let hit: CGFloat = 44
  static let actionIcon: CGFloat = 21
  static let secondaryIcon: CGFloat = 18
}

enum Palette {
  // Primary actions use system ink on an inverse background in either appearance.
  static let actionInk = Color(uiColor: .label)
  static let onActionInk = Color(uiColor: .systemBackground)
  static let accent = Color("AccentColor")
  static let onAccent = Color.black
  static let background = Color(
    uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 16 / 255, alpha: 1) : .white })
  static let surface = Color(
    uiColor: UIColor {
      $0.userInterfaceStyle == .dark
        ? UIColor(white: 30 / 255, alpha: 1) : UIColor(white: 0.965, alpha: 1)
    })
  static let separator = Color(
    uiColor: UIColor {
      $0.userInterfaceStyle == .dark
        ? UIColor(white: 43 / 255, alpha: 1) : UIColor(white: 0.925, alpha: 1)
    })
  static func category(_ value: String) -> Color {
    switch value {
    case "witnesses": .blue
    case "lost": .green
    case "old_friends": .brown
    default: accent
    }
  }
}

struct Brand: View {
  var size: CGFloat = 29
  var showsName = false
  var body: some View {
    HStack(spacing: 10) {
      Image(decorative: "NitiLogo").renderingMode(.original).resizable().scaledToFit()
        .frame(width: size * 740 / 884, height: size)
      if showsName {
        Text("Niti").font(.system(size: size * 0.75, weight: .bold, design: .rounded))
          .foregroundStyle(.primary)
      }
    }
    .accessibilityElement(children: .ignore).accessibilityLabel("Niti")
  }
}
struct PrimaryButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.headline)
      .lineLimit(nil).multilineTextAlignment(.center)
      .padding(.horizontal, 16).padding(.vertical, 13)
      .frame(maxWidth: .infinity, minHeight: 48)
      .foregroundStyle(enabled ? Palette.onActionInk : .secondary)
      .background(
        enabled ? Palette.actionInk.opacity(configuration.isPressed ? 0.78 : 1) : Palette.surface,
        in: Capsule())
  }
}
struct RoundToolbarItem<Content: View>: ToolbarContent {
  let placement: ToolbarItemPlacement
  @ViewBuilder var content: () -> Content

  var body: some ToolbarContent {
    if #available(iOS 26.0, *) {
      ToolbarItem(placement: placement) {
        content().buttonBorderShape(.circle)
          .frame(width: NitiMetrics.hit, height: NitiMetrics.hit)
          .glassEffect(.regular.interactive(), in: Circle())
      }.sharedBackgroundVisibility(.hidden)
    } else {
      ToolbarItem(placement: placement) { content().buttonBorderShape(.circle) }
    }
  }
}

struct ToolbarIconButton: View {
  let label: String
  var symbol = "xmark"
  var action: () -> Void
  var body: some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: NitiMetrics.secondaryIcon, weight: .semibold))
        .frame(width: NitiMetrics.hit, height: NitiMetrics.hit).contentShape(Rectangle())
    }.accessibilityLabel(Text(label))
  }
}
/// Shared by chat and discussion composers: visible control and touch target have separate sizes.
struct ComposerSendButton: View {
  let label: String
  var sending = false
  var enabled = true
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      ZStack {
        Circle().fill(enabled ? Palette.accent : Palette.separator)
        if sending {
          ProgressView().tint(Palette.onAccent)
        } else {
          Image(systemName: "arrow.up").font(.system(size: 19, weight: .bold))
            .foregroundStyle(enabled ? Palette.onAccent : Color.secondary)
        }
      }.frame(width: 34, height: 34)
        .frame(width: NitiMetrics.hit, height: NitiMetrics.hit)
        .contentShape(Rectangle())
    }.buttonStyle(.plain).disabled(!enabled || sending)
      .accessibilityLabel(Text(label))
  }
}

struct Avatar: View {
  let name: String
  var anonymous = false
  var size: CGFloat = 38
  var userID: String?
  var avatarVersion: String?
  @State private var picture: UIImage?
  @State private var loadedKey: String?

  private var imageKey: String? {
    guard !anonymous, let userID, let avatarVersion else { return nil }
    return userID + "/" + avatarVersion
  }

  var body: some View {
    ZStack {
      Circle().fill(Palette.surface)
      if let imageKey, loadedKey == imageKey, let picture {
        Image(uiImage: picture).resizable().interpolation(.high).scaledToFill()
          .frame(width: size, height: size).clipShape(Circle())
      } else if anonymous || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        Image(systemName: "person.fill")
          .font(.system(size: size * 0.56)).foregroundStyle(.secondary)
      } else {
        Text(String(name.prefix(2)).uppercased())
          .font(.system(size: size * 0.34, weight: .semibold)).foregroundStyle(.primary)
      }
    }
    .overlay { Circle().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) }
    .frame(width: size, height: size).accessibilityHidden(true)
    .task(id: imageKey) {
      guard let key = imageKey, let userID, let avatarVersion else {
        picture = nil
        loadedKey = nil
        return
      }
      guard loadedKey != key else { return }
      guard let data = try? await ProductRepository().avatar(userID, version: avatarVersion),
            !Task.isCancelled, let image = UIImage(data: data) else { return }
      picture = image
      loadedKey = key
    }
  }
}
struct CategoryLabel: View {
  let category: String
  var direction: String?
  private var title: String {
    if category == "lost", let direction { return direction == "found" ? "Находка" : "Пропажа" }
    return CaseCategory(rawValue: category)?.title ?? "Объявление"
  }
  var body: some View {
    HStack(spacing: 5) {
      Circle().fill(Palette.category(category)).frame(width: 6, height: 6).accessibilityHidden(true)
      Text(title).font(.footnote.weight(.medium)).foregroundStyle(.primary)
    }.accessibilityElement(children: .combine)
  }
}
struct InsetDivider: View {
  var leading: CGFloat = NitiMetrics.gutter
  var trailing: CGFloat = NitiMetrics.gutter

  var body: some View {
    VStack(spacing: 0) { Divider() }
      .padding(.leading, leading).padding(.trailing, trailing)
      .accessibilityHidden(true).allowsHitTesting(false)
  }
}

struct ErrorNotice: View {
  let message: String
  var retry: (() -> Void)?
  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.accent)
        .accessibilityHidden(true)
      Text(message).font(.subheadline)
      Spacer(minLength: 0)
      if let retry { Button("Повторить", action: retry).font(.subheadline.weight(.semibold)) }
    }.foregroundStyle(.primary).padding(12).background(
      Palette.surface, in: RoundedRectangle(cornerRadius: 12))
  }
}
struct LoadMoreButton: View {
  var title: LocalizedStringKey = "Показать еще"
  let loading: Bool
  let load: () async -> Void

  var body: some View {
    Button {
      Task { await load() }
    } label: {
      Group {
        if loading { ProgressView() } else { Text(title) }
      }.frame(maxWidth: .infinity, minHeight: 44)
    }
    .disabled(loading)
    .accessibilityLabel(Text(title))
  }
}

struct CollectionArtwork: View {
  let name: String
  let height: CGFloat
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.verticalSizeClass) private var verticalSize

  var body: some View {
    if !typeSize.isAccessibilitySize && verticalSize != .compact {
      Image(decorative: name).renderingMode(.original).resizable().interpolation(.high).scaledToFit()
        .frame(maxWidth: height * 1.45).frame(height: height)
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
  }
}

struct EmptyNotice: View {
  let title: String
  let symbol: String
  var action: (title: String, perform: () -> Void)? = nil

  var body: some View {
    VStack(spacing: 10) {
      Image(systemName: symbol)
        .font(.title.weight(.regular))
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text(title)
        .font(.callout.weight(.medium))
        .foregroundStyle(.primary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
      if let action {
        Button(action: action.perform) {
          Text(action.title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(Palette.surface, in: Capsule())
            .frame(minHeight: NitiMetrics.hit)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
    }
    .padding(.horizontal, NitiMetrics.gutter)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity)
  }
}

extension View {
  func emptyState(_ visible: Bool, title: String, symbol: String) -> some View {
    overlay {
      if visible {
        EmptyNotice(title: title, symbol: symbol).allowsHitTesting(false)
      }
    }
  }
}

struct FieldLabel: View {
  let title: String
  let error: String?
  var body: some View {
    HStack {
      Text(title).font(.subheadline.weight(.medium))
      if let error {
        Spacer()
        Text(error).font(.caption).foregroundStyle(.red)
      }
    }
  }
}
struct ShareSheet: UIViewControllerRepresentable {
  let url: URL
  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: [url], applicationActivities: nil)
  }
  func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
extension View {
  func insetListSeparators() -> some View {
    listStyle(.plain).padding(.horizontal, 16)
  }

  func inputStyle() -> some View {
    padding(.horizontal, 15).padding(.vertical, 13)
      .frame(minHeight: 48, alignment: .leading)
      .background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
  }
}

func userMessage(_ error: Error) -> String {
  if error is CancellationError { return "" }
  if let api = error as? APIError { return api.message }
  if let url = error as? URLError { return APIError.transportMessage(url) }
  return "Не удалось выполнить действие. Попробуйте еще раз"
}
