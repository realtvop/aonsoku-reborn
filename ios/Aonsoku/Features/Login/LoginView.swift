import AonsokuKit
import Perception
import SwiftUI

/// Connects to a Subsonic server: the web login form, with the same
/// validation and protocol check.
struct LoginView: View {
    @Environment(AppModel.self) private var app
    @Environment(SessionStore.self) private var session
    @Environment(DesktopMigrationStore.self) private var desktopMigration
    @Environment(SettingsStore.self) private var settings
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    @State private var url = "https://"
    @State private var fallbackUrl = ""
    @State private var username = ""
    @State private var password = ""
    @State private var showsErrors = false
    @State private var isConnecting = false
    @State private var isAskingToForce = false
    @FocusState private var focus: Field?
    #if os(macOS)
    @State private var formMargin: CGFloat = 20
    #endif

    private enum Field: Hashable {
        case url
        case fallbackUrl
        case username
        case password
    }

    var body: some View {
        WithPerceptionTracking {
            NavigationStack {
                WithPerceptionTracking {
                    ThemedForm {
                        WithPerceptionTracking {
                            headerSection

                            if desktopMigration.isAvailable {
                                Section {
                                    Button {
                                        desktopMigration.present()
                                    } label: {
                                        Label(
                                            t("native.mac.desktopMigration.entry"),
                                            systemImage: "square.and.arrow.down.on.square"
                                        )
                                    }
                                }
                                .themedRow()
                            }

                            Section {
                                LabeledContent(t("login.form.url")) {
                                    TextField(t("login.form.url"), text: $url, prompt: Text(verbatim: "https://"))
                                        .appURLField()
                                        .autocorrectionDisabled()
                                        .submitLabel(.next)
                                        .focused($focus, equals: .url)
                                        .onSubmit { focus = .fallbackUrl }
                                }
                            } footer: {
                                if showsErrors, let urlError {
                                    ValidationMessage(text: urlError)
                                } else {
                                    Text(t("login.form.urlDescription"))
                                }
                            }
                            .themedRow()

                            if #available(iOS 18.1, *), TailscaleSupport.isAvailable {
                                Section { TailscaleSettingsLink() }
                            }

                            Section {
                                LabeledContent(t("settings.server.fallbackUrl.label")) {
                                    TextField(
                                        t("settings.server.fallbackUrl.label"),
                                        text: $fallbackUrl,
                                        prompt: Text(t("settings.server.fallbackUrl.placeholder"))
                                    )
                                    .appURLField()
                                    .autocorrectionDisabled()
                                    .submitLabel(.next)
                                    .focused($focus, equals: .fallbackUrl)
                                    .onSubmit { focus = .username }
                                }
                            } footer: {
                                if showsErrors, let fallbackUrlError {
                                    ValidationMessage(text: fallbackUrlError)
                                } else {
                                    Text(t("settings.server.fallbackUrl.info"))
                                }
                            }
                            .themedRow()

                            Section {
                                LabeledContent(t("login.form.username")) {
                                    TextField(
                                        t("login.form.username"),
                                        text: $username,
                                        prompt: Text(t("login.form.usernamePlaceholder"))
                                    )
                                    .textContentType(.username)
                                    .appAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .submitLabel(.next)
                                    .focused($focus, equals: .username)
                                    .onSubmit { focus = .password }
                                }
                                LabeledContent(t("login.form.password")) {
                                    SecureField(t("login.form.password"), text: $password, prompt: passwordPrompt)
                                        .textContentType(.password)
                                        .submitLabel(.go)
                                        .focused($focus, equals: .password)
                                        .onSubmit { connect() }
                                }
                            } footer: {
                                #if os(macOS)
                                // A Mac window is far taller than the form, so
                                // Connect follows the fields instead of the
                                // window's bottom edge.
                                VStack(alignment: .leading, spacing: 16) {
                                    if showsErrors, let credentialsError {
                                        ValidationMessage(text: credentialsError)
                                    }
                                    // The footer insets its content like a
                                    // row's text; the button spans the group.
                                    connectButton
                                        .padding(.horizontal, -10)
                                }
                                .padding(.top, 4)
                                #else
                                if showsErrors, let credentialsError {
                                    ValidationMessage(text: credentialsError)
                                }
                                #endif
                            }
                            .themedRow()
                        }
                    }
                    #if os(macOS)
                    .contentMargins(.horizontal, formMargin, for: .scrollContent)
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { width in
                        formMargin = max(20, (width - 480) / 2)
                    }
                    #endif
                    .multilineTextAlignment(.trailing)
                    .disabled(isConnecting)
                    .scrollDismissesKeyboard(.interactively)
                    #if !os(macOS)
                    .safeAreaInset(edge: .bottom) {
                        connectButton
                    }
                    #endif
                    .toolbar {
                        ToolbarItem(placement: .appTrailing) {
                            WithPerceptionTracking {
                                LanguageMenu()
                            }
                        }
                    }
                    .alert(t("server.incompatible.title"), isPresented: $isAskingToForce) {
                        Button(t("server.incompatible.skip")) {
                            connect(force: true)
                        }
                        Button(t("generic.cancel"), role: .cancel) {}
                    } message: {
                        Text(t("server.incompatible.description"))
                    }
                    .appHideNavigationBarBackground()
                }
            }
            #if os(iOS)
            .appStatusBarBlur()
            #endif
        }
    }

    /// A Mac grouped form draws every section as a box and ignores a clear
    /// row background, so there the header is the section's header instead.
    @ViewBuilder private var headerSection: some View {
        #if os(macOS)
        Section {} header: {
            header
        }
        #else
        Section {
            header
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
        #endif
    }

    private var header: some View {
        VStack(spacing: 14) {
            AonsokuMark()
                .frame(width: 88, height: 88)
                .padding(18)
                .appGlass(in: RoundedRectangle(cornerRadius: 30))
            VStack(spacing: 6) {
                Text(t("login.form.server"))
                    .displayFont(.largeTitle)
                Text(t("login.form.description"))
                    .font(.body)
                    .themeForeground(.mutedForeground)
            }
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    /// iOS shows the field's title as its placeholder. A Mac row hides that
    /// title beside its own label, which would leave the field blank.
    private var passwordPrompt: Text? {
        #if os(macOS)
        Text(t("native.mac.login.passwordPlaceholder"))
        #else
        nil
        #endif
    }

    private var connectButton: some View {
        Button {
            connect()
        } label: {
            HStack(spacing: 8) {
                if isConnecting {
                    ProgressView()
                        .tint(.white)
                }
                Text(t(isConnecting ? "login.form.connecting" : "login.form.connect"))
            }
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity)
        }
        .appGlassButtonStyle(prominent: true)
        .controlSize(.large)
        .disabled(isConnecting)
        #if os(macOS)
        .keyboardShortcut(.defaultAction)
        #else
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
        .frame(maxWidth: 560)
        #endif
    }

    // MARK: Validation

    private var trimmedURL: String {
        url.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var urlError: String? {
        let value = trimmedURL
        guard let components = URLComponents(string: value),
              components.scheme != nil,
              let host = components.host, !host.isEmpty
        else {
            return t("login.form.validations.url")
        }
        guard value.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil else {
            return t("login.form.validations.protocol")
        }
        return nil
    }

    private var fallbackUrlError: String? {
        let value = ServerAddress.normalize(fallbackUrl)
        guard !value.isEmpty else { return nil }
        return ServerAddress.isValid(value)
            ? nil
            : t("settings.server.validation.fallbackUrl")
    }

    private var credentialsError: String? {
        if username.isEmpty { return t("login.form.validations.username") }
        if username.count < 2 { return t("login.form.validations.usernameLength") }
        if password.isEmpty { return t("login.form.validations.password") }
        if password.count < 2 { return t("login.form.validations.passwordLength") }
        return nil
    }

    // MARK: Connecting

    private func connect(force: Bool = false) {
        guard !isConnecting else { return }
        showsErrors = true
        if urlError != nil {
            focus = .url
            return
        }
        if fallbackUrlError != nil {
            focus = .fallbackUrl
            return
        }
        if credentialsError != nil {
            focus = username.count < 2 ? .username : .password
            return
        }
        let serverUrl = ServerAddress.normalize(trimmedURL)
        let fallback = ServerAddress.normalize(fallbackUrl)
        focus = nil
        isConnecting = true
        Task {
            if !force {
                let primaryCompatibility = await session.compatibility(
                    serverUrl: serverUrl,
                    username: username,
                    password: password
                )
                var fallbackCompatibility: ServerCompatibility?
                if primaryCompatibility == .unknown, !fallback.isEmpty {
                    fallbackCompatibility = await session.compatibility(
                        serverUrl: fallback,
                        username: username,
                        password: password
                    )
                }
                if ServerCompatibility.requiresOverride(
                    primary: primaryCompatibility,
                    fallback: fallbackCompatibility
                ) {
                    isConnecting = false
                    isAskingToForce = true
                    return
                }
            }
            do {
                try await app.signIn(
                    serverUrl: serverUrl,
                    fallbackUrl: fallback.isEmpty ? nil : fallback,
                    username: username,
                    password: password
                )
                // A sign-in that waits on the account-switch alert reports
                // success once the user has decided.
                if !app.isAwaitingAccountDecision {
                    toasts.success("toast.server.success")
                }
            } catch {
                toasts.show(.key("toast.server.error"), style: .error)
            }
            isConnecting = false
        }
    }
}

private struct ValidationMessage: View {
    let text: String

    var body: some View {
        WithPerceptionTracking {
            Label(text, systemImage: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
        }
    }
}

/// Picks the interface language; "System" follows the device.
struct LanguageMenu: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Menu {
                Picker(t("menu.language"), selection: selection) {
                    ForEach(AppLanguage.all) { language in
                        WithPerceptionTracking {
                            Text(verbatim: "\(language.flagEmoji)  \(language.nativeName)")
                                .tag(language.code)
                        }
                    }
                }
            } label: {
                Label(t("menu.language"), systemImage: "globe")
            }
        }
    }

    private var selection: Binding<String> {
        Binding(
            get: { t.language.code },
            set: { code in settings.update { $0.languageCode = code } }
        )
    }
}
