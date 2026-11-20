import SwiftUI

struct PublicProfileView: View {
  let userID: String
  @State private var profile: Record?
  @State private var error: String?
  @State private var report = false
  @State private var block = false
  var body: some View {
    List {
      if let error { ErrorNotice(message: error) { Task { await load() } } }
      if let profile {
        Section {
          HStack(spacing: 14) {
            Avatar(name: profile.text("username"), size: 56)
            VStack(alignment: .leading, spacing: 5) {
              Text(profile.text("username")).font(.title2.bold())
              Text(profile.text("rank")).font(.subheadline).foregroundStyle(.secondary)
            }
          }
          LabeledContent(
            "Подтвержденных раскрытий", value: String(profile.number("confirmed_solved_count")))
          LabeledContent("Полезных подсказок", value: String(profile.number("helpful_hint_count")))
        }
        if let thanks = profile.values["thanks"]?.array, !thanks.isEmpty {
          Section("Благодарности") {
            ForEach(Array(thanks.enumerated()), id: \.offset) { _, value in
              if let text = value.object?["body"]?.string { Text(text) }
            }
          }
        }
      }
    }.navigationTitle("Профиль").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            Button("Пожаловаться") { report = true }
            Button("Заблокировать", role: .destructive) { block = true }
          } label: {
            Image(systemName: "ellipsis").frame(width: 44, height: 44)
          }.accessibilityLabel("Действия с профилем")
        }
      }
      .sheet(isPresented: $report) {
        NavigationStack { ReportView(target: "user", targetID: userID) }
      }
      .confirmationDialog(
        "Заблокировать участника?", isPresented: $block, titleVisibility: .visible
      ) {
        Button("Заблокировать", role: .destructive) {
          Task {
            do {
              try await ProductRepository().blockUser(userID)
              profile = nil
              error = "Участник заблокирован"
            } catch { self.error = userMessage(error) }
          }
        }
        Button("Отмена", role: .cancel) {}
      }
      .task { await load() }
  }
  @MainActor private func load() async {
    do {
      profile = try await ProductRepository().profile(userID)
      error = nil
    } catch { self.error = userMessage(error) }
  }
}
