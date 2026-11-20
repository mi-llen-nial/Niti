import SwiftUI

enum Palette {
  static let accent = Color(
    uiColor: UIColor {
      $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.92, green: 0.48, blue: 0.27, alpha: 1)
        : UIColor(red: 0.76, green: 0.255, blue: 0.047, alpha: 1)
    })
  static let background = Color(
    uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.071, alpha: 1) : .white })
  static let surface = Color(
    uiColor: UIColor {
      $0.userInterfaceStyle == .dark
        ? UIColor(white: 0.118, alpha: 1) : UIColor(white: 0.965, alpha: 1)
    })
  static let separator = Color(
    uiColor: UIColor {
      $0.userInterfaceStyle == .dark
        ? UIColor(white: 0.165, alpha: 1) : UIColor(white: 0.925, alpha: 1)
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
  var body: some View {
    HStack(spacing: 0) {
      Text("Niti").foregroundStyle(.primary)
      Text(".").foregroundStyle(Palette.accent)
    }
    .font(.system(size: size, weight: .heavy, design: .rounded)).tracking(-1.4)
    .accessibilityElement(children: .ignore).accessibilityLabel("Niti")
  }
}
struct PrimaryButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.headline).frame(maxWidth: .infinity).padding(.vertical, 16)
      .foregroundStyle(.white).background(
        Palette.accent.opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.4),
        in: RoundedRectangle(cornerRadius: 14))
  }
}
struct ToolbarIconButton: View {
  let label: String
  var symbol = "xmark"
  var action: () -> Void
  var body: some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 17, weight: .semibold))
        .frame(width: 44, height: 44).contentShape(Rectangle())
    }.accessibilityLabel(Text(label))
  }
}
struct Avatar: View {
  let name: String
  var anonymous = false
  var size: CGFloat = 38
  var body: some View {
    ZStack {
      Circle().fill(Palette.surface)
      if anonymous {
        Image(systemName: "person.fill").font(.system(size: size * 0.48)).foregroundStyle(
          .secondary)
      } else {
        Text(String(name.prefix(2)).uppercased()).font(
          .system(size: size * 0.32, weight: .semibold)
        ).foregroundStyle(Palette.accent)
      }
    }
    .frame(width: size, height: size).accessibilityHidden(true)
  }
}
struct CategoryLabel: View {
  let category: String
  var direction: String?
  private var title: String {
    if category == "lost", let direction { return direction == "found" ? "Находка" : "Пропажа" }
    return CaseCategory(rawValue: category)?.title ?? "Дело"
  }
  var body: some View {
    Text(title).font(.caption.weight(.medium))
      .foregroundStyle(Palette.category(category)).padding(.horizontal, 8).padding(.vertical, 4)
      .background(Palette.category(category).opacity(0.08), in: Capsule())
  }
}
struct ErrorNotice: View {
  let message: String
  var retry: (() -> Void)?
  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: "exclamationmark.circle")
      Text(message).font(.subheadline)
      Spacer(minLength: 0)
      if let retry { Button("Повторить", action: retry).font(.subheadline.weight(.semibold)) }
    }.foregroundStyle(.red).padding(12).background(
      Color.red.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
  }
}
struct EmptyNotice: View {
  let title: String
  var symbol = "tray"
  var body: some View {
    VStack(spacing: 12) {
      Image(systemName: symbol).font(.system(size: 30, weight: .light))
      Text(title).font(.subheadline)
    }.foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 56)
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
  func inputStyle() -> some View {
    padding(12).background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
  }
}

func userMessage(_ error: Error) -> String {
  if error is CancellationError { return "" }
  if let api = error as? APIError { return api.message }
  if let url = error as? URLError { return APIError.transportMessage(url) }
  return "Не удалось выполнить действие. Попробуйте еще раз"
}
