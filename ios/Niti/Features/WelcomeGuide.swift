import SwiftUI

struct WelcomeGuide: View {
  private enum Topic: String, CaseIterable {
    case post = "Объявления"
    case map = "Карта района"
    case hint = "Подсказки автору"

    var symbol: String {
      switch self {
      case .post: "text.bubble"
      case .map: "map"
      case .hint: "bubble.left.and.bubble.right"
      }
    }
    var detail: String {
      switch self {
      case .post: "Расскажите о встрече, пропаже или находке. Соседи смогут откликнуться."
      case .map: "Посмотрите, что ищут рядом с домом или в другом районе."
      case .hint: "Подсказку видит автор. Чат откроется, когда вы оба согласитесь."
      }
    }
  }
  @State private var selected: Topic? = .post
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("Объявления рядом").font(.largeTitle.bold()).tracking(-1)
        .accessibilityAddTraits(.isHeader)
      CollectionArtwork(name: "CollectionCompass", height: 138)
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Topic.allCases, id: \.self) { topic in
          Divider()
          Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
              selected = selected == topic ? nil : topic
            }
          } label: {
            HStack(spacing: 14) {
              Image(systemName: topic.symbol).font(.system(size: NitiMetrics.actionIcon, weight: .regular))
                .frame(width: 24).accessibilityHidden(true)
              Text(topic.rawValue).font(.headline)
              Spacer()
              Image(systemName: selected == topic ? "chevron.up" : "chevron.down")
                .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
            }.frame(minHeight: 50).contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityValue(selected == topic ? "Развернуто" : "Свернуто")
          if selected == topic {
            Text(topic.detail).foregroundStyle(.secondary).font(.subheadline)
              .fixedSize(horizontal: false, vertical: true)
              .padding(.leading, 38).padding(.bottom, 16)
          }
        }
        Divider()
      }
    }
  }
}
