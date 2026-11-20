import SwiftUI

struct AuthView: View {
  private enum Field: Hashable { case email, code, password }
  @Environment(AppState.self) private var state
  @Environment(\.scenePhase) private var scenePhase
  @State private var started = false
  @State private var email = ""
  @State private var code = ""
  @State private var password = ""
  @State private var passwordMode = false
  @State private var challenge: Challenge?
  @State private var delivery = ""
  @State private var busy = false
  @State private var error: String?
  @State private var requestKey = UUID().uuidString
  @State private var verifyKey = UUID().uuidString
  @State private var passwordKey = UUID().uuidString
  @FocusState private var focused: Field?
  private let auth = AuthRepository()
  private var normalizedEmail: String {
    email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }
  private var canSignIn: Bool {
    normalizedEmail.contains("@") && !password.isEmpty && password.count <= 128 && !busy
  }
  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 28) {
          Brand(size: 46).padding(.top, 48)
          if !started {
            WelcomeGuide()
            Button("Продолжить с почтой") {
              started = true
              focused = .email
            }.buttonStyle(PrimaryButtonStyle())
          } else if let challenge {
            Text("Код из письма").font(.largeTitle.bold())
            Text(maskedEmail).font(.subheadline).foregroundStyle(.secondary)
            SecureField("Код", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
              .font(.system(size: 32, weight: .semibold, design: .monospaced)).tracking(10)
              .inputStyle().focused($focused, equals: .code).accessibilityIdentifier("otpField")
              .disabled(busy)
              .onChange(of: code) { _, new in
                code = String(new.filter(\.isNumber).prefix(6))
                verifyKey = UUID().uuidString
              }
            if delivery == "queued" {
              Label("Отправляем код", systemImage: "clock").font(.footnote).foregroundStyle(
                .secondary)
            }
            if delivery == "failed" { ErrorNotice(message: "Не удалось отправить письмо") }
            if let error { ErrorNotice(message: error) }
            Button {
              Task { await verify() }
            } label: {
              if busy { ProgressView().tint(.white) } else { Text("Войти") }
            }.buttonStyle(PrimaryButtonStyle()).disabled(code.count != 6 || busy)
              .accessibilityIdentifier("verifyButton")
            TimelineView(.periodic(from: .now, by: 1)) { context in
              let seconds = max(
                0,
                Int(
                  (DateText.date(challenge.resendAvailableAt) ?? .distantPast)
                    .timeIntervalSince(context.date)))
              Button(seconds > 0 ? "Новый код через \(seconds) с" : "Отправить код снова") {
                Task { await request() }
              }.disabled(seconds > 0 || busy).font(.subheadline).frame(minHeight: 44)
            }
            Button("Изменить почту") {
              self.challenge = nil
              code = ""
              error = nil
              focused = .email
            }.font(.subheadline).foregroundStyle(.secondary).frame(minHeight: 44).disabled(busy)
            passwordSwitch
          } else {
            Text(passwordMode ? "Вход с паролем" : "Вход с почтой").font(.largeTitle.bold())
            TextField("Электронная почта", text: $email).keyboardType(.emailAddress)
              .textContentType(passwordMode ? .username : .emailAddress)
              .autocorrectionDisabled().textInputAutocapitalization(.never)
              .submitLabel(passwordMode ? .next : .go)
              .inputStyle().focused($focused, equals: .email).accessibilityIdentifier("emailField")
              .disabled(busy)
              .onSubmit {
                if passwordMode {
                  focused = .password
                } else if normalizedEmail.contains("@") {
                  Task { await request() }
                }
              }
            if passwordMode {
              SecureField("Пароль", text: $password).textContentType(.password)
                .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                .submitLabel(.go).inputStyle().focused($focused, equals: .password)
                .accessibilityIdentifier("passwordField")
                .disabled(busy)
                .onSubmit { if canSignIn { Task { await signInWithPassword() } } }
            }
            if let error { ErrorNotice(message: error) }
            if passwordMode {
              Button {
                Task { await signInWithPassword() }
              } label: {
                if busy { ProgressView().tint(.white) } else { Text("Войти") }
              }.buttonStyle(PrimaryButtonStyle()).disabled(!canSignIn)
                .accessibilityIdentifier("passwordSignInButton")
            } else {
              Button {
                Task { await request() }
              } label: {
                if busy { ProgressView().tint(.white) } else { Text("Получить код") }
              }.buttonStyle(PrimaryButtonStyle()).disabled(!normalizedEmail.contains("@") || busy)
                .accessibilityIdentifier("requestCodeButton")
            }
            passwordSwitch
          }
          HStack(spacing: 16) {
            Link("Правила", destination: AppConfiguration.webURL.appendingPathComponent("terms"))
            Link(
              "Конфиденциальность",
              destination: AppConfiguration.webURL.appendingPathComponent("privacy"))
          }.font(.caption).foregroundStyle(.secondary).padding(.top, 8)
        }.padding(24).frame(maxWidth: 520, alignment: .leading).frame(maxWidth: .infinity)
      }
      .scrollDismissesKeyboard(.interactively)
      .onChange(of: email) { _, _ in
        requestKey = UUID().uuidString
        passwordKey = UUID().uuidString
        error = nil
      }
      .onChange(of: password) { _, _ in passwordKey = UUID().uuidString }
      .task(id: "\(challenge?.challengeId ?? ""):\(scenePhase == .active)") {
        guard scenePhase == .active, let id = challenge?.challengeId else { return }
        while !Task.isCancelled && delivery == "queued" {
          do {
            let status = try await auth.delivery(id)
            delivery = status.text("delivery_state", fallback: "queued")
            try await Task.sleep(for: .seconds(2))
          } catch { break }
        }
      }
    }
  }
  private var passwordSwitch: some View {
    Button(passwordMode ? "Войти по коду" : "Войти с паролем") {
      passwordMode.toggle()
      challenge = nil
      code = ""
      password = ""
      error = nil
      focused = passwordMode && !email.isEmpty ? .password : .email
    }.font(.subheadline.weight(.medium)).frame(minHeight: 44)
      .disabled(busy).accessibilityIdentifier("authMethodSwitch")
  }
  private var maskedEmail: String {
    let parts = email.split(separator: "@")
    guard parts.count == 2 else { return email }
    return String(parts[0].prefix(2)) + "•••@" + parts[1]
  }
  @MainActor private func request() async {
    guard !busy else { return }
    busy = true
    error = nil
    defer { busy = false }
    do {
      challenge = try await auth.requestCode(email: normalizedEmail, key: requestKey)
      requestKey = UUID().uuidString
      delivery = challenge?.deliveryState ?? "queued"
      code = ""
      verifyKey = UUID().uuidString
      focused = .code
    } catch { self.error = userMessage(error) }
  }
  @MainActor private func verify() async {
    guard let challenge, !busy else { return }
    busy = true
    error = nil
    defer { busy = false }
    do {
      let tokens = try await auth.verify(
        challenge: challenge.challengeId, code: code, key: verifyKey)
      await state.signedIn(tokens)
    } catch { self.error = userMessage(error) }
  }
  @MainActor private func signInWithPassword() async {
    guard canSignIn else { return }
    busy = true
    error = nil
    defer { busy = false }
    do {
      let tokens = try await auth.passwordLogin(
        email: normalizedEmail, password: password, key: passwordKey)
      await state.signedIn(tokens)
      password = ""
    } catch { self.error = userMessage(error) }
  }
}

struct OnboardingProfileView: View {
  @Environment(AppState.self) private var state
  @State private var username = ""
  @State private var district = ""
  @State private var adult = false
  @State private var terms = false
  @State private var available: Bool?
  @State private var busy = false
  @State private var error: String?
  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Ник", text: $username).textInputAutocapitalization(.never)
            .autocorrectionDisabled().accessibilityIdentifier("usernameField")
          if let available {
            Text(available ? "Ник свободен" : "Ник занят").font(.caption).foregroundStyle(
              available ? .green : .red)
          }
          LabeledContent("Город", value: state.cities.first?.name ?? "Алматы")
          Picker("Район", selection: $district) {
            Text("Выбрать").tag("")
            ForEach(state.districts) { Text($0.name).tag($0.id) }
          }.accessibilityIdentifier("onboardingDistrict")
        }
        Section {
          Toggle("Мне исполнилось 18 лет", isOn: $adult).accessibilityIdentifier("adultToggle")
          Toggle("Принимаю правила", isOn: $terms).accessibilityIdentifier("termsToggle")
          Link(
            "Правила сообщества",
            destination: AppConfiguration.webURL.appendingPathComponent("terms"))
        }
        if let error { Section { ErrorNotice(message: error) } }
        Section {
          Button {
            Task { await submit() }
          } label: {
            if busy { ProgressView() } else { Text("Продолжить").frame(maxWidth: .infinity) }
          }.disabled(
            !adult || !terms || district.isEmpty || username.count < 3 || available == false || busy
          ).accessibilityIdentifier("finishOnboardingButton")
        }
      }
      .navigationTitle("Ваш профиль")
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button("Выйти") { Task { await state.signOut() } }
        }
      }
      .task {
        if state.cities.isEmpty { await state.loadCatalog() }
        username = state.user?.username ?? ""
        district = state.user?.districtId ?? ""
      }
      .task(id: username) {
        guard username.count >= 3 else {
          available = nil
          return
        }
        do {
          try await Task.sleep(for: .milliseconds(450))
          let result = try await state.auth.usernameAvailable(username.lowercased())
          available = result.values.bool("available")
        } catch { if !(error is CancellationError) { available = nil } }
      }
    }
  }
  @MainActor private func submit() async {
    guard let city = state.cities.first?.id else { return }
    busy = true
    defer { busy = false }
    do {
      state.user = try await state.auth.onboard(
        username: username.lowercased(), city: city, district: district,
        termsVersion: state.currentTermsVersion)
      if let user = state.user { CacheStore.save(user, key: "account") }
      state.scope = "product"
      await state.consumeLink()
    } catch { self.error = userMessage(error) }
  }
}

struct UpdatedTermsView: View {
  @Environment(AppState.self) private var state
  @State private var accepted = false
  @State private var busy = false
  @State private var error: String?
  var body: some View {
    Form {
      Section {
        Link("Правила", destination: AppConfiguration.webURL.appendingPathComponent("terms"))
        Link(
          "Конфиденциальность",
          destination: AppConfiguration.webURL.appendingPathComponent("privacy"))
        Toggle("Принимаю обновленные правила", isOn: $accepted)
      }
      if let error { ErrorNotice(message: error) }
      Button("Продолжить") {
        Task {
          guard let user = state.user, let username = user.username,
            let city = user.cityId, let district = user.districtId
          else { return }
          busy = true
          defer { busy = false }
          do {
            state.user = try await state.auth.onboard(
              username: username, city: city, district: district,
              termsVersion: state.currentTermsVersion)
            await state.refreshSession()
          } catch { self.error = userMessage(error) }
        }
      }.disabled(!accepted || busy)
      Button("Выйти") { Task { await state.signOut() } }.disabled(busy)
    }.navigationTitle("Правила обновились").navigationBarTitleDisplayMode(.inline)
  }
}
