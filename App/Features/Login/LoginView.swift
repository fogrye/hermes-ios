import HermesCore
import SwiftUI
import UIKit

/// "Connect to existing Hermes": gateway URL, then whichever sign-in methods the gateway offers.
struct LoginView: View {
    @Bindable var model: LoginViewModel
    @FocusState private var focus: Field?
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private enum Field: Hashable {
        case url, username, password, token
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: Theme.Spacing.xl) {
                    header
                    VStack(spacing: Theme.Spacing.l) {
                        addressField.id(Field.url)
                        stageContent
                        if let message = model.errorMessage {
                            errorBanner(message)
                        }
                    }
                }
                .frame(maxWidth: 520)
                .padding(.horizontal, Theme.Spacing.xl)
                .padding(.top, Theme.Spacing.xxl)
                .padding(.bottom, Theme.Spacing.xl)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
            // Keeps the end of the form (the Sign in button) in view as the keyboard shrinks the scroll view.
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            // A phone on its side has the keyboard over most of the screen: the field that has the focus is brought to the
            // middle of what is left (a phone held upright has room for the form and keeps the anchor above). The focus can
            // already be on the username field when the keyboard first comes up (it is set when the sign-in methods arrive,
            // before any tap), so the keyboard itself is the trigger as well as a change of field.
            .onChange(of: focus) { reveal(focused: proxy) }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                reveal(focused: proxy)
            }
        }
        .background(background)
        .animation(.smooth(duration: 0.3), value: model.stage)
        .animation(.snappy, value: model.errorMessage)
        .animation(.smooth, value: model.showsTokenEntry)
        .onAppear { model.start() }
        .onChange(of: model.discovery) { _, discovery in
            guard let discovery else { return }
            if !discovery.passwordProviders.isEmpty { focus = .username }
        }
    }

    private func reveal(focused proxy: ScrollViewProxy) {
        guard verticalSizeClass == .compact else { return }
        Task { @MainActor in
            // After the keyboard's own animation: the area it leaves is what the field is centred in.
            try? await Task.sleep(for: .milliseconds(250))
            guard let field = focus else { return }
            withAnimation(.smooth(duration: 0.25)) { proxy.scrollTo(field, anchor: .center) }
        }
    }

    // MARK: Pieces

    private var background: some View {
        ZStack(alignment: .top) {
            Color(.systemGroupedBackground)
            RadialGradient(
                colors: [Color.accentColor.opacity(0.22), .clear],
                center: .top,
                startRadius: 0,
                endRadius: 420
            )
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        VStack(spacing: Theme.Spacing.m) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 76, height: 76)
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
                .accessibilityHidden(true)
            Text("Hermes")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
            Text("Connect to existing Hermes")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.bottom, Theme.Spacing.s)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var addressField: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Text("Gateway URL")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, Theme.Spacing.xs)
            TextField("https://gateway.example.com/hermes", text: $model.urlText)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($focus, equals: .url)
                .onSubmit { Task { await model.continueTapped() } }
                .disabled(model.isBusy)
                .field()
                .accessibilityIdentifier("login.url")
        }
    }

    @ViewBuilder private var stageContent: some View {
        switch model.stage {
        case .address:
            Button {
                focus = nil
                Task { await model.continueTapped() }
            } label: {
                Text("Continue").frame(maxWidth: .infinity).onAccentLabel()
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(!model.canContinue)
            .accessibilityIdentifier("login.continue")
            .transition(.opacity)

        case .detecting:
            HStack(spacing: Theme.Spacing.m) {
                ProgressView()
                Text("Detecting gateway authentication...")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .shimmering()
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Theme.Spacing.m)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("login.detecting")
            .transition(.opacity)

        case let .methods(discovery):
            methods(discovery)
                .transition(.opacity.combined(with: .move(edge: .bottom)))

        case let .proxy(discovery):
            proxySection(discovery)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    private func proxySection(_ discovery: AuthDiscovery) -> some View {
        VStack(spacing: Theme.Spacing.m) {
            Label("This gateway is behind a sign-in proxy", systemImage: "lock.shield")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Sign in to \(discovery.proxyLoginURL?.host ?? "the proxy") first, second factor included. Then Hermes continues with its own sign-in.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                focus = nil
                Task { await model.signInThroughProxy() }
            } label: {
                busyLabel("Sign in to proxy", busy: model.activity == .proxy).onAccentLabel()
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(model.isBusy)
            .accessibilityIdentifier("login.proxy")
        }
        .padding(Theme.Spacing.l)
        .background(Theme.cardBackground, in: .rect(cornerRadius: Theme.Radius.large))
    }

    private var proxySignedInNote: some View {
        Label("Signed in to the sign-in proxy", systemImage: "checkmark.shield")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("login.proxySignedIn")
    }

    private func methods(_ discovery: AuthDiscovery) -> some View {
        VStack(spacing: Theme.Spacing.l) {
            if model.isSignedInToProxy { proxySignedInNote }
            if !discovery.requiresSignIn {
                connectSection(discovery)
            }
            if discovery.requiresSignIn, !discovery.passwordProviders.isEmpty {
                passwordSection(discovery.passwordProviders[0])
            }
            if !model.browserOptions.isEmpty {
                if !discovery.passwordProviders.isEmpty { orDivider }
                browserSection(model.browserOptions)
            }
            tokenSection
        }
    }

    private func connectSection(_ discovery: AuthDiscovery) -> some View {
        VStack(spacing: Theme.Spacing.m) {
            Text("This gateway doesn't require a sign-in.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                Task { await model.connect() }
            } label: {
                busyLabel("Connect", busy: model.activity == .connect).onAccentLabel()
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(model.isBusy)
            .accessibilityIdentifier("login.connect")
        }
    }

    private func passwordSection(_ provider: AuthProviderInfo) -> some View {
        VStack(spacing: Theme.Spacing.m) {
            TextField("Username", text: $model.username)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($focus, equals: .username)
                .onSubmit { focus = .password }
                .field()
                .accessibilityIdentifier("login.username")
                .id(Field.username)
            SecureField("Password", text: $model.password)
                .textContentType(.password)
                .submitLabel(.go)
                .focused($focus, equals: .password)
                .onSubmit { Task { await model.signInWithPassword() } }
                .field()
                .accessibilityIdentifier("login.password")
                .id(Field.password)
            Button {
                focus = nil
                Task { await model.signInWithPassword() }
            } label: {
                busyLabel("Sign in", busy: model.activity == .password).onAccentLabel()
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(!model.canSignInWithPassword)
            .accessibilityIdentifier("login.signIn")
        }
        .disabled(model.isBusy && model.activity != .password)
    }

    private var orDivider: some View {
        HStack(spacing: Theme.Spacing.m) {
            Rectangle().fill(.separator).frame(height: 1)
            Text("or").font(.footnote).foregroundStyle(.secondary)
            Rectangle().fill(.separator).frame(height: 1)
        }
        .accessibilityHidden(true)
    }

    private func browserSection(_ options: [LoginViewModel.BrowserOption]) -> some View {
        VStack(spacing: Theme.Spacing.m) {
            ForEach(options) { option in
                Button {
                    focus = nil
                    Task { await model.signInWithBrowser(provider: option.provider) }
                } label: {
                    busyLabel(option.title, busy: model.activity == .browser(provider: option.provider.name))
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .disabled(model.isBusy)
                .accessibilityIdentifier("login.browser.\(option.provider.name)")
            }
        }
    }

    private var tokenSection: some View {
        DisclosureGroup(isExpanded: $model.showsTokenEntry) {
            VStack(spacing: Theme.Spacing.m) {
                SecureField("Paste session token", text: $model.sessionToken)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($focus, equals: .token)
                    .onSubmit { Task { await model.signInWithToken() } }
                    .field()
                    .accessibilityIdentifier("login.tokenField")
                    .id(Field.token)
                Button {
                    focus = nil
                    Task { await model.signInWithToken() }
                } label: {
                    busyLabel("Sign in with token", busy: model.activity == .token)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .disabled(!model.canSignInWithToken)
                .accessibilityIdentifier("login.token")
            }
            .padding(.top, Theme.Spacing.m)
        } label: {
            Text("Use a session token")
                .font(.subheadline.weight(.medium))
        }
        .tint(.secondary)
        .padding(Theme.Spacing.l)
        .background(Theme.cardBackground, in: .rect(cornerRadius: Theme.Radius.large))
    }

    private func busyLabel(_ title: String, busy: Bool) -> some View {
        ZStack {
            Text(title).opacity(busy ? 0 : 1)
            if busy { ProgressView() }
        }
        .frame(maxWidth: .infinity)
    }

    private func errorBanner(_ message: String) -> some View {
        Label {
            Text(message).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .font(.subheadline)
        .foregroundStyle(.red)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Theme.Spacing.m)
        .background(Theme.errorTint, in: .rect(cornerRadius: Theme.Radius.medium))
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
        .accessibilityIdentifier("login.error")
    }
}

private extension View {
    /// The rounded text-field surface shared by every input on this screen.
    func field() -> some View {
        padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, Theme.Spacing.m + 2)
            .background(Theme.cardBackground, in: .rect(cornerRadius: Theme.Radius.medium))
    }
}
