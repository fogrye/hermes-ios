import HermesCore
import SwiftUI
import UIKit

/// "Connect to existing Hermes": gateway URL, then whichever sign-in methods the gateway offers.
struct LoginView: View {
    @Bindable var model: LoginViewModel
    @FocusState private var focus: Field?
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var position = ScrollPosition()
    @State private var probe = RevealProbe()

    private enum Field: Hashable {
        case url, username, password, token
    }

    /// What `LoginReveal` looks for on screen: the fields, and the controls that submit them.
    private enum Landmark: Hashable {
        case field(Field), continueButton, signIn, tokenSignIn
    }

    /// A phone on its side: the keyboard takes more than half of the height, so the form is laid out tighter (the title is
    /// one line, the fields and buttons are shorter) and the field that has the keyboard is shown together with the button
    /// that submits it.
    private var isCompact: Bool { verticalSizeClass == .compact }

    /// What the reveal needs and nothing the body reads: written by geometry callbacks (every frame of a scroll), so it is a
    /// plain reference that never invalidates the view.
    private final class RevealProbe {
        var scrollFrame = CGRect.zero
        var offset: CGFloat = 0
        var contentHeight: CGFloat = 0
        var containerHeight: CGFloat = 0
        var insets = EdgeInsets()
        var frames: [Landmark: CGRect] = [:]
        /// The keyboard's top edge in window coordinates while it is up.
        var keyboardTop: CGFloat?
        /// The scroll that is waiting for the keyboard to settle: a newer trigger replaces it instead of racing it.
        var pending: Task<Void, Never>?
        /// How many times a scroll that ended somewhere else may be put right. The system scrolls to a field on its own
        /// schedule, which on a busy phone is after ours: the offset it comes to rest at is not the one that was asked for.
        var settles = 0
        /// The reader dragged the form since the keyboard came up: it stays where they left it.
        var readerScrolled = false
    }

    var body: some View {
        ScrollView {
            VStack(spacing: isCompact ? Theme.Spacing.m : Theme.Spacing.xl) {
                header
                VStack(spacing: isCompact ? Theme.Spacing.m : Theme.Spacing.l) {
                    addressField.modifier(Tracked(landmark: .field(.url), probe: probe))
                    stageContent
                    if let message = model.errorMessage {
                        errorBanner(message)
                    }
                }
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, Theme.Spacing.xl)
            .padding(.top, isCompact ? Theme.Spacing.m : Theme.Spacing.xxl)
            .padding(.bottom, isCompact ? Theme.Spacing.m : Theme.Spacing.xl)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($position)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { probe.scrollFrame = $0 }
        .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
            ScrollMetrics(
                offset: geometry.contentOffset.y, content: geometry.contentSize.height, container: geometry.containerSize.height,
                insets: geometry.contentInsets
            )
        } action: { _, metrics in
            probe.offset = metrics.offset
            probe.contentHeight = metrics.content
            probe.containerHeight = metrics.container
            probe.insets = metrics.insets
        }
        .onScrollPhaseChange { _, phase in scrollPhaseChanged(to: phase) }
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.basedOnSize)
        // Keeps the end of the form (the Sign in button) in view as the keyboard shrinks the scroll view. On its side the
        // reveal below decides where the form rests, and an anchor would be a second opinion.
        .defaultScrollAnchor(isCompact ? nil : .bottom, for: .sizeChanges)
        // A phone on its side has the keyboard over most of the screen: the field that has the focus is brought into the part
        // of the form the keyboard leaves visible, with the button that submits it (a phone held upright has room for the
        // form and keeps the anchor above). The focus can already be on the username field when the keyboard first comes up
        // (it is set when the sign-in methods arrive, before any tap), so the keyboard itself is the trigger as well as a
        // change of field.
        .onChange(of: focus) { scheduleReveal() }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
            probe.keyboardTop = frame.isEmpty ? nil : frame.minY
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            probe.keyboardTop = nil
            probe.pending?.cancel()
            probe.settles = 0
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in scheduleReveal() }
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

    private struct ScrollMetrics: Equatable {
        var offset: CGFloat
        var content: CGFloat
        var container: CGFloat
        var insets: EdgeInsets
    }

    // MARK: Reveal

    /// What goes with a field on screen: the control above it that gives it context, and the one that submits it.
    private static func companions(of field: Field) -> (leading: Landmark?, through: Landmark?) {
        switch field {
        case .url: (nil, .continueButton)
        case .username: (nil, .signIn)
        case .password: (.field(.username), .signIn)
        case .token: (nil, .tokenSignIn)
        }
    }

    /// After the keyboard's own animation, puts the focused field (with what goes with it) into the part of the scroll view
    /// the keyboard leaves visible.
    private func scheduleReveal() {
        guard isCompact else { return }
        probe.pending?.cancel()
        probe.readerScrolled = false
        probe.settles = 3
        probe.pending = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            placeFocusedField()
        }
    }

    /// A scroll that ends is checked against the plan: the system's own scroll to the field (its animation is not ours to
    /// time) must not leave the form somewhere else than the reveal put it. A drag of the reader's ends the checking.
    private func scrollPhaseChanged(to phase: ScrollPhase) {
        switch phase {
        case .interacting:
            probe.readerScrolled = true
        case .idle:
            guard probe.settles > 0, !probe.readerScrolled, placeFocusedField() else { return }
            probe.settles -= 1
        default:
            break
        }
    }

    /// Scrolls to where `LoginReveal` puts the focused field: keyboard top and scroll frame in the same window coordinates.
    /// Returns whether it had to scroll.
    @discardableResult
    private func placeFocusedField() -> Bool {
        guard isCompact, let field = focus, let frame = probe.frames[.field(field)], let keyboardTop = probe.keyboardTop else {
            return false
        }
        let top = probe.scrollFrame.minY
        let bottom = min(probe.scrollFrame.maxY, keyboardTop)
        guard bottom > top else { return false }
        // The container is what the insets leave of the scroll view: its content ends `container` below the offset's end.
        let lowest = -probe.insets.top
        let highest = max(lowest, probe.contentHeight - probe.containerHeight - probe.insets.top)
        let companions = Self.companions(of: field)
        let offset = LoginReveal.offset(
            current: probe.offset, visible: top...bottom, focus: frame,
            leading: companions.leading.flatMap { probe.frames[$0] }, through: companions.through.flatMap { probe.frames[$0] },
            limits: lowest...highest
        )
        guard abs(offset - probe.offset) > 1 else { return false }
        withAnimation(.smooth(duration: 0.25)) { position.scrollTo(y: offset) }
        return true
    }

    /// Notes where a landmark is (window coordinates) for the reveal.
    private struct Tracked: ViewModifier {
        let landmark: Landmark
        let probe: RevealProbe

        func body(content: Content) -> some View {
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { probe.frames[landmark] = $0 }
                .onDisappear { probe.frames[landmark] = nil }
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

    @ViewBuilder private var header: some View {
        if isCompact {
            HStack(spacing: Theme.Spacing.m) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular, in: .rect(cornerRadius: 14))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Hermes")
                        .font(.system(.title2, design: .rounded, weight: .bold))
                    Text("Connect to existing Hermes")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        } else {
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
    }

    private var addressField: some View {
        VStack(alignment: .leading, spacing: isCompact ? Theme.Spacing.xs : Theme.Spacing.s) {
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
            .controlSize(isCompact ? .regular : .large)
            .disabled(!model.canContinue)
            .accessibilityIdentifier("login.continue")
            .modifier(Tracked(landmark: .continueButton, probe: probe))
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
        VStack(spacing: isCompact ? Theme.Spacing.m : Theme.Spacing.l) {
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
        VStack(spacing: isCompact ? Theme.Spacing.s : Theme.Spacing.m) {
            TextField("Username", text: $model.username)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($focus, equals: .username)
                .onSubmit { focus = .password }
                .field()
                .accessibilityIdentifier("login.username")
                .modifier(Tracked(landmark: .field(.username), probe: probe))
            SecureField("Password", text: $model.password)
                .textContentType(.password)
                .submitLabel(.go)
                .focused($focus, equals: .password)
                .onSubmit { Task { await model.signInWithPassword() } }
                .field()
                .accessibilityIdentifier("login.password")
                .modifier(Tracked(landmark: .field(.password), probe: probe))
            Button {
                focus = nil
                Task { await model.signInWithPassword() }
            } label: {
                busyLabel("Sign in", busy: model.activity == .password).onAccentLabel()
            }
            .buttonStyle(.glassProminent)
            .controlSize(isCompact ? .regular : .large)
            .disabled(!model.canSignInWithPassword)
            .accessibilityIdentifier("login.signIn")
            .modifier(Tracked(landmark: .signIn, probe: probe))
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
                    .modifier(Tracked(landmark: .field(.token), probe: probe))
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
                .modifier(Tracked(landmark: .tokenSignIn, probe: probe))
            }
            .padding(.top, Theme.Spacing.m)
        } label: {
            Text("Use a session token")
                .font(.subheadline.weight(.medium))
        }
        .tint(.secondary)
        .padding(isCompact ? Theme.Spacing.m : Theme.Spacing.l)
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

/// The rounded text-field surface shared by every input on this screen; on a phone on its side its rows are shorter.
private struct FieldSurface: ViewModifier {
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Theme.Spacing.l)
            .padding(.vertical, verticalSizeClass == .compact ? Theme.Spacing.s + 2 : Theme.Spacing.m + 2)
            .background(Theme.cardBackground, in: .rect(cornerRadius: Theme.Radius.medium))
    }
}

private extension View {
    func field() -> some View { modifier(FieldSurface()) }
}
