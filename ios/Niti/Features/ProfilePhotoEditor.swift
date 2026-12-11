import PhotosUI
import SwiftUI

struct EditableProfileAvatar: View {
  let user: User
  @Environment(AppState.self) private var state
  @State private var item: PhotosPickerItem?
  @State private var picker = false
  @State private var menu = false
  @State private var confirmRemoval = false
  @State private var preparing = false
  @State private var selection: SelectedPortrait?
  @State private var error: String?

  var body: some View {
    VStack(spacing: 8) {
      Button {
        if user.avatarVersion == nil { picker = true } else { menu = true }
      } label: {
        VStack(spacing: 10) {
          Group {
            if user.avatarVersion != nil {
              Avatar(name: user.username ?? "", size: 96, userID: user.id, avatarVersion: user.avatarVersion)
            } else {
              ZStack {
                Circle().fill(LinearGradient(
                  colors: [Palette.accent.opacity(0.25), Palette.accent.opacity(0.07)],
                  startPoint: .topLeading, endPoint: .bottomTrailing))
                if let name = user.username, !name.isEmpty {
                  Text(String(name.prefix(2)).uppercased())
                    .font(.system(size: 33, weight: .semibold, design: .rounded))
                } else {
                  Image(systemName: "person.fill").font(.system(size: 38))
                }
              }.foregroundStyle(Palette.accent).frame(width: 96, height: 96)
            }
          }.accessibilityHidden(true)
            .overlay(alignment: .bottomTrailing) {
              Image(systemName: "camera.fill").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white).frame(width: 28, height: 28)
                .background(Palette.accent, in: Circle())
                .overlay { Circle().stroke(Color(uiColor: .systemGroupedBackground), lineWidth: 2) }
            }
          Text(user.avatarVersion == nil ? "Добавить фото" : "Изменить фото")
            .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.accent)
        }.contentShape(Rectangle())
      }.buttonStyle(.plain).disabled(preparing)
        .accessibilityIdentifier("editProfilePhoto")
      if preparing { ProgressView().accessibilityLabel("Подготовка фото") }
      if let error { ErrorNotice(message: error) }
    }.frame(maxWidth: .infinity).padding(.vertical, 6)
      .photosPicker(isPresented: $picker, selection: $item, matching: .images)
      .confirmationDialog("Фото профиля", isPresented: $menu) {
        Button("Выбрать новое фото") { picker = true }
        Button("Удалить фото", role: .destructive) { confirmRemoval = true }
        Button("Отмена", role: .cancel) {}
      }
      .alert("Удалить фото профиля?", isPresented: $confirmRemoval) {
        Button("Удалить", role: .destructive) {
          Task {
            preparing = true
            defer { preparing = false }
            do { try await state.saveAvatar(nil); error = nil } catch { self.error = userMessage(error) }
          }
        }
        Button("Отмена", role: .cancel) {}
      }
      .onChange(of: item) { _, selected in
        if let selected {
          Task { await prepare(selected) }
        }
      }
      .sheet(item: $selection) { portrait in
        ProfilePhotoCrop(portrait: portrait) { data in
          try await state.saveAvatar(data)
        }
      }
  }

  @MainActor private func prepare(_ selected: PhotosPickerItem) async {
    let uid = user.id
    preparing = true
    defer { preparing = false; item = nil }
    do {
      guard let file = try await selected.loadTransferable(type: CasePhotoFile.self),
            let photo = UIImage(data: file.data)?.cgImage else { throw CocoaError(.fileReadCorruptFile) }
      guard state.user?.id == uid else { return }
      error = nil
      selection = SelectedPortrait(image: photo)
    } catch {
      self.error = "Не удалось открыть фото. Попробуйте выбрать другое."
    }
  }
}

private struct SelectedPortrait: Identifiable {
  let id = UUID()
  let image: CGImage
}

struct PortraitFraming {
  var zoom: CGFloat = 1
  var center = CGPoint(x: 0.5, y: 0.5)

  func crop(in size: CGSize, drag: CGSize = .zero, diameter: CGFloat) -> CGRect {
    let side = min(size.width, size.height) / zoom
    let factor = side / max(1, diameter)
    let x = min(max(0, center.x * size.width - side / 2 - drag.width * factor), size.width - side)
    let y = min(max(0, center.y * size.height - side / 2 - drag.height * factor), size.height - side)
    return CGRect(x: x, y: y, width: side, height: side)
  }

  mutating func finishDrag(_ drag: CGSize, in size: CGSize, diameter: CGFloat) {
    let rect = crop(in: size, drag: drag, diameter: diameter)
    center = CGPoint(x: rect.midX / size.width, y: rect.midY / size.height)
  }
}

private struct ProfilePhotoCrop: View {
  let portrait: SelectedPortrait
  let save: (Data) async throws -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var framing = PortraitFraming()
  @GestureState private var drag: CGSize = .zero
  @State private var busy = false
  @State private var error: String?
  private var pixels: CGSize { CGSize(width: portrait.image.width, height: portrait.image.height) }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: 24) {
          GeometryReader { geometry in
            let diameter = min(geometry.size.width, geometry.size.height)
            let rect = framing.crop(in: pixels, drag: drag, diameter: diameter)
            let scale = diameter / rect.width
            ZStack(alignment: .topLeading) {
              Color.clear
              Image(decorative: portrait.image, scale: 1)
                .resizable().interpolation(.high)
                .frame(width: pixels.width * scale, height: pixels.height * scale)
                .offset(x: -rect.minX * scale, y: -rect.minY * scale)
            }.frame(width: diameter, height: diameter, alignment: .topLeading)
              .clipShape(Circle()).contentShape(Circle())
              .gesture(DragGesture().updating($drag) { value, delta, _ in delta = value.translation }
                .onEnded { framing.finishDrag($0.translation, in: pixels, diameter: diameter) })
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .accessibilityLabel("Кадрирование фотографии")
          }.aspectRatio(1, contentMode: .fit)
          HStack(spacing: 12) {
            Image(systemName: "minus.magnifyingglass").accessibilityHidden(true)
            Slider(value: $framing.zoom, in: 1...3).accessibilityLabel("Масштаб фото")
            Image(systemName: "plus.magnifyingglass").accessibilityHidden(true)
          }.foregroundStyle(.secondary)
          if let error { ErrorNotice(message: error) }
        }.frame(maxWidth: 320).padding(24).frame(maxWidth: .infinity)
      }.navigationTitle("Фото профиля").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          RoundToolbarItem(placement: .cancellationAction) {
            ToolbarIconButton(label: "Отмена") { dismiss() }.disabled(busy)
          }
          RoundToolbarItem(placement: .confirmationAction) {
            if busy { ProgressView() } else {
              ToolbarIconButton(label: "Сохранить фото", symbol: "checkmark") { Task { await upload() } }
            }
          }
        }
    }.interactiveDismissDisabled(busy).presentationDetents([.large])
  }

  @MainActor private func upload() async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do {
      let rect = framing.crop(in: pixels, diameter: 1)
      guard let square = portrait.image.cropping(to: rect.integral) else { throw CocoaError(.fileReadCorruptFile) }
      let side = CGFloat(min(512, square.width, square.height))
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      format.opaque = true
      let size = CGSize(width: side, height: side)
      let photo = UIGraphicsImageRenderer(size: size, format: format).image { _ in
        UIImage(cgImage: square).draw(in: CGRect(origin: .zero, size: size))
      }
      let bytes = [0.87, 0.76, 0.64].lazy.compactMap { photo.jpegData(compressionQuality: $0) }
        .first { $0.count <= 192 * 1024 }
      guard let bytes else { throw CocoaError(.fileReadCorruptFile) }
      try await save(bytes)
      dismiss()
    } catch { self.error = userMessage(error) }
  }
}
