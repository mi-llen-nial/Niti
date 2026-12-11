import SwiftUI

struct FeedSkeleton: View {
  @ScaledMetric(relativeTo: .body) private var avatar: CGFloat = 40

  var body: some View {
    ScrollView {
      VStack(spacing: 0) {
        ForEach(0..<5) { index in
          HStack(alignment: .top, spacing: 10) {
            Circle().fill(Palette.surface).frame(width: avatar, height: avatar)
            VStack(alignment: .leading, spacing: 9) {
              Capsule().fill(Palette.surface).frame(width: 108, height: 13)
              Capsule().fill(Palette.surface).frame(height: 11)
              Capsule().fill(Palette.surface).frame(maxWidth: 190).frame(height: 11)
              if index == 0 {
                RoundedRectangle(cornerRadius: 14)
                  .fill(Palette.surface).aspectRatio(4.0 / 3.0, contentMode: .fit)
              }
            }
          }
          .padding(.horizontal, NitiMetrics.gutter).padding(.vertical, 14)
          InsetDivider()
        }
      }
    }
    .scrollDisabled(true)
    .accessibilityElement(children: .ignore).accessibilityLabel("Загрузка ленты")
    .accessibilityIdentifier("feedSkeleton")
  }
}

struct FeedLoadFailure: View {
  let message: String
  let retry: () -> Void

  var body: some View {
    ContentUnavailableView {
      Label("Не удалось загрузить ленту", systemImage: "arrow.clockwise.circle")
    } description: {
      Text(message)
    } actions: {
      Button("Попробовать снова", action: retry)
        .buttonStyle(PrimaryButtonStyle()).frame(maxWidth: 260)
        .accessibilityIdentifier("startupRetry")
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
