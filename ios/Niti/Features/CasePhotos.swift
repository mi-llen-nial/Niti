import CoreTransferable
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct CasePhotoFile: Transferable, Sendable {
  let data: Data

  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(importedContentType: .image) { file in
      let fileSize = try file.file.resourceValues(forKeys: [.fileSizeKey]).fileSize
      guard let fileSize, (1...128 * 1024 * 1024).contains(fileSize),
            let source = CGImageSourceCreateWithURL(file.file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
      else {
        throw CocoaError(.fileReadCorruptFile)
      }
      guard let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        let width = info[kCGImagePropertyPixelWidth] as? Int,
        let height = info[kCGImagePropertyPixelHeight] as? Int,
        width > 0, height > 0, width <= 150_000_000 / height
      else { throw CocoaError(.fileReadCorruptFile) }
      let longestSide = min(1600, max(width, height))
      let smallerSizes = [1440, 1200, 1000, 800, 640, 500].filter { $0 < longestSide }
      for side in [longestSide] + smallerSizes {
        let options: [CFString: Any] = [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { break }
        // Keep the larger version only if it fits without aggressive JPEG compression.
        let qualities = side > 1200 ? [0.86, 0.72, 0.58] : [0.86, 0.8, 0.68, 0.58, 0.4]
        for quality in qualities {
          let output = NSMutableData()
          guard
            let destination = CGImageDestinationCreateWithData(
              output, UTType.jpeg.identifier as CFString, 1, nil
            )
          else { break }
          let settings = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
          CGImageDestinationAddImage(destination, image, settings)
          if CGImageDestinationFinalize(destination), output.length <= 192 * 1024 {
            return CasePhotoFile(data: output as Data)
          }
        }
      }
      throw CocoaError(.fileReadCorruptFile)
    }
  }
}

struct CasePhotoEditor<Actions: View>: View {
  @Binding var photos: [Data]
  @Binding var busy: Bool
  @Binding var error: String?
  @ViewBuilder var actions: () -> Actions
  @State private var page = 0
  @State private var fullScreen = false

  var body: some View {
    let isFull = photos.count >= CaseItem.photoLimit
    VStack(alignment: .leading, spacing: 8) {
      if !photos.isEmpty {
        ScrollView(.horizontal) {
          HStack(spacing: 6) {
            ForEach(photos.indices, id: \.self) { index in
              if let image = UIImage(data: photos[index]) {
                Button {
                  page = index
                  fullScreen = true
                } label: {
                  Color.clear.frame(width: 96, height: 112)
                    .overlay { Image(uiImage: image).resizable().interpolation(.high).scaledToFill() }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain).accessibilityLabel("Посмотреть фото \(index + 1)")
                  .contextMenu {
                    if index > 0 {
                      Button("Сделать первым", systemImage: "arrow.left.to.line") {
                        let photo = photos.remove(at: index)
                        photos.insert(photo, at: 0)
                      }
                    }
                  }
                  .overlay(alignment: .topTrailing) {
                    Button {
                      photos.remove(at: index)
                    } label: {
                      Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.72))
                        .font(.title3).frame(width: 44, height: 44)
                    }.buttonStyle(.plain).accessibilityLabel("Удалить фото \(index + 1)")
                  }
              }
            }
          }
        }.scrollIndicators(.hidden)
      }
      ScrollView(.horizontal) {
        HStack(spacing: 6) {
          AttachmentPhotoPicker(photos: $photos, busy: $busy, error: $error) {
            VStack(spacing: 4) {
              Image(systemName: "photo.on.rectangle").font(.system(size: NitiMetrics.actionIcon, weight: .medium))
              Text(isFull ? "\(CaseItem.photoLimit)/\(CaseItem.photoLimit)" : "Фото").font(.caption.weight(.medium))
            }.frame(minWidth: NitiMetrics.hit, minHeight: 48).contentShape(Rectangle())
          }.accessibilityIdentifier("addCasePhotos")
          actions()
        }.foregroundStyle(.secondary)
      }.scrollIndicators(.hidden)
    }
    .fullScreenCover(isPresented: $fullScreen) {
      CasePhotoPages(count: photos.count, page: $page) { index in
        if photos.indices.contains(index), let image = UIImage(data: photos[index]) {
          Image(uiImage: image).resizable().interpolation(.high).scaledToFit().accessibilityLabel("Фото \(index + 1)")
        }
      }
    }
  }
}

struct AttachmentPhotoPicker<Label: View>: View {
  @Binding var photos: [Data]
  @Binding var busy: Bool
  @Binding var error: String?
  @ViewBuilder var label: () -> Label
  @State private var selection: [PhotosPickerItem] = []
  @State private var pickerPresented = false

  var body: some View {
    Group {
      if busy {
        ProgressView().frame(width: 44, height: 44).accessibilityLabel("Подготовка фото")
      } else {
        Button { pickerPresented = true } label: { label() }
          .photosPicker(isPresented: $pickerPresented, selection: $selection,
                        maxSelectionCount: max(1, CaseItem.photoLimit - photos.count),
                        selectionBehavior: .ordered, matching: .images)
          .buttonStyle(.plain).accessibilityLabel("Добавить фото")
          .accessibilityValue("\(photos.count) из \(CaseItem.photoLimit)")
          .disabled(photos.count >= CaseItem.photoLimit)
      }
    }
    .task(id: selection) {
      guard !selection.isEmpty else { return }
      let items = selection
      busy = true
      defer { busy = false }
      for item in items {
        do {
          guard let picture = try await item.loadTransferable(type: CasePhotoFile.self)
          else { throw CocoaError(.fileReadCorruptFile) }
          try Task.checkCancellation()
          if photos.count < CaseItem.photoLimit { photos.append(picture.data) }
        } catch {
          if Task.isCancelled { return }
          self.error = "Не удалось открыть фото. Выберите другой снимок."
        }
      }
      selection = []
    }
    .onDisappear { busy = false }
  }
}

struct CasePhotoResponse: Decodable, Sendable {
  let image: Data
}

struct CasePhotoView: View {
  let caseID: String
  var index: Int
  var version: Int
  var fit = false
  var thumbnail = false
  var commentID: String?
  @State private var photo: UIImage?
  @State private var failed = false
  @State private var attempt = 0
  var body: some View {
    ZStack {
      if let photo {
        Image(uiImage: photo).resizable().interpolation(.high).aspectRatio(contentMode: fit ? .fit : .fill)
          .accessibilityLabel("Фото \(index + 1)").accessibilityIdentifier("casePhotoPixels")
      } else if failed && !fit {
        Image(systemName: "photo").foregroundStyle(.secondary)
      } else if failed {
        Button {
          attempt += 1
        } label: {
          Label("Загрузить фото", systemImage: "arrow.clockwise").padding()
        }.buttonStyle(.borderless)
      } else {
        ProgressView()
      }
    }
    .accessibilityLabel("Фото \(index + 1)")
    .task(id: "\(caseID)-\(commentID ?? "")-\(version)-\(index)-\(attempt)") {
      photo = nil
      failed = false
      do {
        let repository = ProductRepository()
        let response: CasePhotoResponse
        if let commentID {
          response = try await repository.commentPhoto(caseID, commentID: commentID, index: index, thumbnail: thumbnail)
        } else {
          response = try await repository.photo(caseID, index: index, thumbnail: thumbnail)
        }
        try Task.checkCancellation()
        if let image = UIImage(data: response.image) { photo = image } else { failed = true }
      } catch { if !Task.isCancelled { failed = true } }
    }
  }
}

private struct CasePhotoPages<Content: View>: View {
  let count: Int
  @Binding var page: Int
  @ViewBuilder var content: (Int) -> Content
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      TabView(selection: $page) {
        ForEach(0..<count, id: \.self) { index in
          content(index).frame(maxWidth: .infinity, maxHeight: .infinity).tag(index)
        }
      }.tabViewStyle(.page(indexDisplayMode: count > 1 ? .automatic : .never))
        .background(.black)
        .navigationTitle("\(page + 1) из \(count)").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          RoundToolbarItem(placement: .cancellationAction) {
            ToolbarIconButton(label: "Закрыть") { dismiss() }
          }
        }
    }.preferredColorScheme(.dark)
  }
}

struct CasePhotoGallery: View {
  let item: CaseItem
  var feedLeadingInset: CGFloat?

  var body: some View {
    CasePhotoCarousel(count: item.visiblePhotoCount, identifier: "casePhotoCarousel-\(item.id)", feedLeadingInset: feedLeadingInset) { index, fullSize in
      CasePhotoView(caseID: item.id, index: index, version: item.version, fit: fullSize, thumbnail: !fullSize && feedLeadingInset == nil)
    }.id(item.id)
  }
}

struct DraftPhotoGallery: View {
  let photos: [Data]

  var body: some View {
    CasePhotoCarousel(count: photos.count) { index, fullSize in
      if photos.indices.contains(index), let image = UIImage(data: photos[index]) {
        Image(uiImage: image).resizable().interpolation(.high)
          .aspectRatio(contentMode: fullSize ? .fit : .fill)
      }
    }
  }
}

struct CasePhotoCarousel<Photo: View>: View {
  let count: Int
  var identifier = "casePhotoCarousel"
  var feedLeadingInset: CGFloat?
  @ViewBuilder var photo: (Int, Bool) -> Photo
  @State private var visible: Int? = 0
  @State private var page = 0
  @State private var presented = false

  var body: some View {
    if count > 0 {
      let leading = feedLeadingInset ?? 0
      let restingMargin: CGFloat = feedLeadingInset == nil ? 0 : NitiMetrics.gutter
      let trailing: CGFloat = count > 1 ? 28 : restingMargin
      // The tile sets the height. Only the scrollable viewport spans the whole row.
      Color.clear
        .aspectRatio(4.0 / 3.0, contentMode: .fit)
        .padding(.leading, leading)
        .padding(.trailing, trailing)
        .overlay {
          GeometryReader { geometry in
            let tileWidth = max(1, geometry.size.width - leading - trailing)
            ScrollView(.horizontal) {
              LazyHStack(spacing: 8) {
                ForEach(0..<count, id: \.self) { index in
                  Button {
                    page = index
                    presented = true
                  } label: {
                    Palette.surface.frame(width: tileWidth, height: geometry.size.height)
                      .overlay { photo(index, false) }
                      .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                      .contentShape(Rectangle())
                  }.buttonStyle(.plain)
                    .accessibilityLabel(index == 0 ? "Открыть фотографии, \(count)" : "Открыть фото \(index + 1)")
                    .accessibilityValue("\(index + 1) из \(count)").id(index)
                }
              }.scrollTargetLayout()
            }
            .contentMargins(.leading, leading, for: .scrollContent)
            .contentMargins(.trailing, trailing, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
            .scrollPosition(id: $visible)
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .accessibilityIdentifier(identifier)
          }
        }
        .fullScreenCover(isPresented: $presented, onDismiss: { visible = page }) {
          CasePhotoPages(count: count, page: $page) { index in photo(index, true) }
        }
        .onChange(of: count) { _, newCount in
          page = min(page, max(newCount - 1, 0))
          if let visible, visible >= newCount { self.visible = page }
        }
    }
  }
}
