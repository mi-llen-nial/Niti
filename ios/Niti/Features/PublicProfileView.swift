import SwiftUI

struct PublicProfileView: View {
  let userID: String
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var profile: Record?
  @State private var error: String?
  @State private var report = false
  @State private var block = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        if let error {
          ErrorNotice(message: error) { Task { await load() } }.padding(.horizontal, 16)
        }
        if let profile {
          ProfileIdentity(
            name: profile.text("username"), subtitle: rankTitle(profile.text("rank")), symbol: "seal",
            userID: userID, avatarVersion: profile.values["avatar_version"]?.string
          ).padding(.horizontal, 16).padding(.vertical, 12)
          InsetDivider()
          Text("Участие").font(.headline).accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 12)
          let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
          layout {
            metric("Подтвержденные раскрытия", count: profile.number("confirmed_solved_count"))
            metric("Полезные подсказки", count: profile.number("helpful_hint_count"))
          }.padding(.horizontal, 16).padding(.bottom, 18)
          let thanks =
            profile.values["thanks"]?.array?.compactMap { $0.object?["body"]?.string } ?? []
          if !thanks.isEmpty {
            InsetDivider()
            Text("Благодарности").font(.headline).accessibilityAddTraits(.isHeader)
              .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 5)
            ForEach(Array(thanks.enumerated()), id: \.offset) { _, body in
              HStack(alignment: .top, spacing: 12) {
                Image(systemName: "heart").font(.system(size: NitiMetrics.secondaryIcon, weight: .medium))
                  .frame(width: 36, height: 36).background(Palette.surface, in: Circle())
                  .accessibilityHidden(true)
                Text(body).font(.body)
                  .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
              }.padding(.horizontal, 16).padding(.vertical, 10)
              InsetDivider(leading: 64)
            }
          }
        } else if error == nil {
          ProgressView().frame(maxWidth: .infinity).padding()
        }
      }
    }.background(Palette.background).navigationTitle("Профиль").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        RoundToolbarItem(placement: .topBarTrailing) {
          Menu {
            Button {
              report = true
            } label: {
              Label("Пожаловаться", systemImage: "flag")
            }
            Button(role: .destructive) {
              block = true
            } label: {
              Label("Заблокировать", systemImage: "hand.raised")
            }
          } label: {
            Image(systemName: "ellipsis")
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
              dismiss()
            } catch { self.error = userMessage(error) }
          }
        }
        Button("Отмена", role: .cancel) {}
      }
      .task(id: userID) { await load() }.refreshable { await load() }
  }

  private func metric(_ title: LocalizedStringKey, count: Int) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(count, format: .number).font(.title3.bold()).monospacedDigit()
      Text(title).font(.footnote).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }.frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
  }

  private func load() async {
    do {
      let result = try await ProductRepository().profile(userID)
      guard !Task.isCancelled else { return }
      profile = result
      error = nil
    } catch {
      guard !Task.isCancelled else { return }
      profile = nil
      self.error = userMessage(error)
    }
  }
}
