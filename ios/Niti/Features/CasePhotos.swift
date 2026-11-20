import CoreTransferable
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct CasePhotoFile: Transferable, Sendable {
  let data: Data

  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(importedContentType: .image) { file in
      guard let source = CGImageSourceCreateWithURL(file.file as CFURL, nil) else {
        throw CocoaError(.fileReadCorruptFile)
      }
      for side in [1200, 800, 500] {
        let options: [CFString: Any] = [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { break }
        for quality in [0.8, 0.58, 0.4] {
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

struct CasePhotoEditor: View {
  @Binding var photos: [Data]
  @Binding var busy: Bool
  @Binding var error: String?
  @State private var selection: [PhotosPickerItem] = []

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if !photos.isEmpty {
        ScrollView(.horizontal) {
          HStack(spacing: 10) {
            ForEach(photos.indices, id: \.self) { index in
              if let image = UIImage(data: photos[index]) {
                Image(uiImage: image).resizable().scaledToFill().frame(width: 86, height: 86)
                  .clipped().clipShape(RoundedRectangle(cornerRadius: 10))
                  .overlay(alignment: .topTrailing) {
                    Button {
                      photos.remove(at: index)
                    } label: {
                      Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.75)).padding(9)
                        .frame(minWidth: 44, minHeight: 44, alignment: .topTrailing)
                    }.buttonStyle(.plain).accessibilityLabel("Удалить фото \(index + 1)")
                  }
              }
            }
          }
        }.scrollIndicators(.hidden)
      }
      if busy {
        ProgressView("Подготовка фото")
      } else if photos.count < 3 {
        PhotosPicker(
          selection: $selection, maxSelectionCount: 3 - photos.count,
          selectionBehavior: .ordered, matching: .images
        ) {
          Label("Добавить фото", systemImage: "photo.on.rectangle.angled")
            .frame(minHeight: 44)
        }.accessibilityIdentifier("addCasePhotos")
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
          if photos.count < 3 { photos.append(picture.data) }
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
  @State private var photo: UIImage?
  @State private var failed = false
  @State private var attempt = 0
  var body: some View {
    ZStack {
      if let photo {
        Image(uiImage: photo).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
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
    .task(id: "\(caseID)-\(version)-\(index)-\(attempt)") {
      photo = nil
      failed = false
      do {
        let response = try await ProductRepository().photo(caseID, index: index)
        try Task.checkCancellation()
        if let image = UIImage(data: response.image) { photo = image } else { failed = true }
      } catch { if !Task.isCancelled { failed = true } }
    }
  }
}

struct CasePhotoGallery: View {
  let item: CaseItem
  private var count: Int { item.photoCount ?? 0 }
  @State private var selection = 0
  @State private var fullScreen = false

  var body: some View {
    if count > 0 {
      Button {
        fullScreen = true
      } label: {
        ZStack(alignment: .bottomTrailing) {
          Color.clear.overlay { CasePhotoView(caseID: item.id, index: 0, version: item.version) }
            .clipped()
          Label("\(count)", systemImage: "photo.on.rectangle").font(.caption.bold())
            .padding(7).background(.black.opacity(0.65), in: Capsule())
            .foregroundStyle(.white).padding(10)
        }.frame(height: 216).background(Palette.surface)
          .clipShape(RoundedRectangle(cornerRadius: 15))
      }.buttonStyle(.plain).accessibilityLabel("Открыть фотографии, \(count)")
        .fullScreenCover(isPresented: $fullScreen) {
          NavigationStack {
            TabView(selection: $selection) {
              ForEach(0..<count, id: \.self) { index in
                CasePhotoView(caseID: item.id, index: index, version: item.version, fit: true)
                  .frame(maxWidth: .infinity, maxHeight: .infinity).tag(index)
              }
            }.tabViewStyle(.page(indexDisplayMode: count > 1 ? .automatic : .never))
              .background(.black)
              .navigationTitle("\(selection + 1) из \(count)").navigationBarTitleDisplayMode(
                .inline
              )
              .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                  ToolbarIconButton(label: "Закрыть") { fullScreen = false }
                }
              }
          }.preferredColorScheme(.dark)
        }
    }
  }
}
