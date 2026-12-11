import MarketplaceKit
import StoreKit
import SwiftUI

enum ReleaseChannel: String {
  case appStore = "app_store", testflight

  static let testFlightAppURL = URL(string: "https://apps.apple.com/app/testflight/id899247664")!

  static func installed() async -> Self? {
    #if DEBUG || targetEnvironment(simulator)
      return nil
    #else
      if #available(iOS 17.4, *) {
        switch try? await AppDistributor.current {
        case .appStore: return .appStore
        case .testFlight: return .testflight
        default: return nil
        }
      }
      guard let result = try? await AppTransaction.shared, case .verified(let transaction) = result
      else { return nil }
      switch transaction.environment {
      case .production: return .appStore
      case .sandbox: return .testflight
      default: return nil
      }
    #endif
  }

  func allows(_ url: URL) -> Bool {
    switch self {
    case .appStore: return url.absoluteString == "https://apps.apple.com/app/id6836439668"
    case .testflight:
      return url == Self.testFlightAppURL || url.absoluteString.wholeMatch(of: /https:\/\/testflight\.apple\.com\/join\/[A-Za-z0-9]{8}/) != nil
    }
  }
}

struct IOSUpdatePolicy: Decodable, Sendable {
  enum Mode: String, Decodable { case off, optional, required }
  let mode: Mode
  let version: String?
  let build: Int?
  let url: URL?
}

struct UpdatePrompt: Identifiable, Equatable {
  let channel: ReleaseChannel
  let version: String
  let build: Int
  let url: URL
  let required: Bool
  var id: String { "\(channel.rawValue).\(version).\(build)" }

  init?(_ policy: IOSUpdatePolicy, channel: ReleaseChannel) {
    guard policy.mode != .off, let version = policy.version, !version.isEmpty,
          let build = policy.build, build > 0, let url = policy.url, channel.allows(url)
    else { return nil }
    self.channel = channel
    self.version = version
    self.build = build
    self.url = url
    required = policy.mode == .required
  }
}

@MainActor @Observable final class AppUpdateState {
  private(set) var prompt: UpdatePrompt?
  private var lastSuccess: Date?
  private let defaults: UserDefaults
  init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  func accept(_ policy: IOSUpdatePolicy, channel: ReleaseChannel, now: Date = .now) {
    lastSuccess = now
    guard let next = UpdatePrompt(policy, channel: channel),
          next.required || defaults.string(forKey: dismissalKey(channel)) != next.id else {
      prompt = nil
      return
    }
    prompt = next
  }

  func postpone() {
    guard let prompt, !prompt.required else { return }
    defaults.set(prompt.id, forKey: dismissalKey(prompt.channel))
    self.prompt = nil
  }

  func expireIfOffline(now: Date = .now) {
    // A stale required policy cannot strand the user when the server is down.
    if let lastSuccess, now.timeIntervalSince(lastSuccess) >= 600 { prompt = nil }
  }

  private func dismissalKey(_ channel: ReleaseChannel) -> String {
    "niti.update.postponed.\(channel.rawValue)"
  }
}

struct AppUpdateGate<Content: View>: View {
  let api: APIClient
  @ViewBuilder var content: () -> Content
  @Environment(\.scenePhase) private var phase
  @State private var state = AppUpdateState()
  @State private var retry = 0

  var body: some View {
    #if DEBUG && targetEnvironment(simulator)
      if let value = ProcessInfo.processInfo.environment["NITI_UI_TEST_UPDATE_MODE"],
         let mode = IOSUpdatePolicy.Mode(rawValue: value) {
        AppUpdateTestHost(mode: mode)
      } else { live }
    #else
      live
    #endif
  }

  private var live: some View {
    AppUpdatePresentation(state: state, check: { retry += 1 }, content: content)
      .task(id: "\(phase)-\(retry)") {
        guard phase == .active,
              let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        else { return }
        while !Task.isCancelled {
          if let channel = await ReleaseChannel.installed() {
            do {
              let policy: IOSUpdatePolicy = try await api.request("/app/updates/ios",
                query: ["channel": channel.rawValue, "version": version, "build": build], authenticated: false)
              guard !Task.isCancelled else { return }
              state.accept(policy, channel: channel)
            } catch {
              guard !Task.isCancelled else { return }
              state.expireIfOffline()
            }
          } else if !Task.isCancelled {
            state.expireIfOffline()
          }
          do { try await Task.sleep(for: .seconds(state.prompt?.required == true ? 60 : 900)) }
          catch { return }
        }
      }
  }
}

private struct AppUpdatePresentation<Content: View>: View {
  let state: AppUpdateState
  let check: () -> Void
  @ViewBuilder var content: () -> Content

  var body: some View {
    if let prompt = state.prompt, prompt.required {
      AppUpdateScreen(prompt: prompt, postpone: state.postpone, check: check)
    } else {
      content()
        .sheet(item: Binding(get: { state.prompt }, set: { if $0 == nil { state.postpone() } })) {
          AppUpdateScreen(prompt: $0, postpone: state.postpone, check: check).presentationDragIndicator(.visible)
        }
    }
  }
}

private struct AppUpdateScreen: View {
  let prompt: UpdatePrompt
  let postpone: () -> Void
  let check: () -> Void
  @Environment(\.openURL) private var openURL
  @State private var couldNotOpen = false

  var body: some View {
    VStack(spacing: 24) {
      Spacer(minLength: 24)
      Brand(size: 58)
      VStack(spacing: 10) {
        Text("Доступно обновление").font(.title.bold())
          .accessibilityAddTraits(.isHeader)
        Text("Niti \(prompt.version) (\(String(prompt.build)))").foregroundStyle(.secondary)
        if prompt.url == ReleaseChannel.testFlightAppURL {
          Text("Откройте TestFlight в App Store, выберите Niti и нажмите «Обновить».")
            .font(.subheadline).foregroundStyle(.secondary)
        } else if prompt.required {
          Text("Для продолжения установите новую версию.")
            .font(.subheadline).foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 24)
      VStack(spacing: 10) {
        if couldNotOpen { Text("Не удалось открыть страницу обновления").foregroundStyle(.secondary) }
        Button("Обновить") {
          openURL(prompt.url) { accepted in couldNotOpen = !accepted }
        }.buttonStyle(PrimaryButtonStyle())
        if prompt.required { Button("Проверить снова", action: check) }
        else { Button("Не сейчас", action: postpone) }
      }
    }
    .multilineTextAlignment(.center).padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Palette.background)
  }
}


#if DEBUG && targetEnvironment(simulator)
  // Dedicated UI-test scene: exercise the real presentation and capture the outgoing
  // Apple link without requiring a store account or changing a live release policy.
  private struct AppUpdateTestHost: View {
    let mode: IOSUpdatePolicy.Mode
    @State private var state = AppUpdateState(defaults: UserDefaults(suiteName: "niti.update.ui.\(UUID().uuidString)")!)
    @State private var destination = ""
    private let disabled = IOSUpdatePolicy(mode: .off, version: nil, build: nil, url: nil)

    var body: some View {
      AppUpdatePresentation(state: state, check: { state.accept(disabled, channel: .testflight) }) {
        Text(verbatim: destination).accessibilityIdentifier("update-destination")
      }
      .environment(\.openURL, OpenURLAction { url in
        destination = url.absoluteString
        return .handled
      })
      .task {
        state.accept(.init(mode: mode, version: "1.1.0", build: 42,
                           url: ReleaseChannel.testFlightAppURL), channel: .testflight)
      }
    }
  }
#endif
