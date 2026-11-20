import SwiftUI

struct WelcomeGuide: View {
  private enum Topic: String, CaseIterable {
    case post = "Объявление"
    case map = "Карта"
    case hint = "Подсказка"

    var symbol: String {
      switch self {
      case .post: "key.fill"
      case .map: "mappin.and.ellipse"
      case .hint: "bubble.left.fill"
      }
    }
    var title: String {
      switch self {
      case .post: "Потеряли или нашли?"
      case .map: "Что случилось рядом"
      case .hint: "Узнали пропажу?"
      }
    }
    var detail: String {
      switch self {
      case .post: "Добавьте фото и отметьте место, где в последний раз видели вещь или питомца."
      case .map: "Передвиньте карту и выберите радиус поиска. Объявления появятся под картой."
      case .hint: "Отправьте подсказку автору. Переписку можно открыть по обоюдному согласию."
      }
    }
  }
  @State private var topic: Topic = .post
  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      Picker("О приложении", selection: $topic) {
        ForEach(Topic.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.pickerStyle(.segmented)
      VStack(alignment: .leading, spacing: 14) {
        Image(systemName: topic.symbol)
          .font(.system(size: 32, weight: .medium)).foregroundStyle(Palette.accent)
          .frame(width: 60, height: 60).background(Palette.accent.opacity(0.10), in: Circle())
          .accessibilityHidden(true)
        Text(topic.title).font(.largeTitle.bold()).tracking(-1)
        Text(topic.detail).font(.body).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 22))
    }
  }
}
