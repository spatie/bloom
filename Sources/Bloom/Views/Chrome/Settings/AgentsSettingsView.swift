import AppKit
import SwiftUI
import BloomCore

extension Notification.Name {
    static let bloomAgentProfilesChanged = Notification.Name("bloom.agentProfilesChanged")
}

/// Connects Bloom to the agent CLIs installed on the machine.
///
/// The screen is deliberately read-mostly. Detection, version reading and account facts all come
/// from `AgentCatalog`, which owns both the parsing and the rule that no credential ever leaves
/// those files. This view renders whatever ordered label/value pairs it is handed and never looks
/// at a config file itself, so there is exactly one place where that rule has to hold.
struct AgentsSettingsView: View {
    @Environment(AppModel.self) private var app

    @State private var selection: AgentKind = .claudeCode
    @State private var statuses: [AgentKind: AgentStatus] = [:]
    @State private var overrides: [AgentKind: String] = [:]
    @State private var catalog: AgentCatalog?
    @State private var isLoading = true
    @State private var isRefreshing = false
    @State private var saveFailure: String?
    @State private var loginRequest: AgentSignInSheet.Request?
    @State private var accountProfiles: [AgentAccountProfile] = []
    @State private var accountName = ""
    @State private var accountError: String?
    @State private var accountToRemove: AgentAccountProfile?
    @State private var showsRemoveConfirmation = false
    @State private var accountToRename: AgentAccountProfile?
    @State private var renameDraft = ""
    @State private var showsRenamePrompt = false
    @State private var pathDraft = ""
    /// Which agent `pathDraft` belongs to. `selection` has already moved on by the time the
    /// change handler runs, so committing against it would file one agent's path under another.
    @State private var draftKind: AgentKind = .claudeCode
    @FocusState private var isEditingPath: Bool
    /// Whether a click lands on the path field itself, which must keep its focus.
    @State private var isPointerOnPathField = false

    private var status: AgentStatus? { statuses[selection] }

    var body: some View {
        Form {
            ProviderIdleSettingsSection()
            Section {
                // Plain labels. A segmented control paints its own text colour and takes either a
                // title or an image per segment, so a coloured state dot cannot ride along inside
                // it; the mark that used to be prefixed here came out as black debris on every
                // segment. The state of the chosen agent is spelled out in the section below.
                Picker("Agent", selection: $selection) {
                    ForEach(AgentKind.allCases) { kind in
                        Text(kind.label)
                            .tag(kind)
                            .accessibilityValue(
                                statuses[kind].map { stateTitle($0.connection) } ?? "Checking"
                            )
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            if let saveFailure {
                Section {
                    ErrorBanner(title: "Could not save", message: saveFailure) {
                        self.saveFailure = nil
                    }
                }
            }

            if isLoading {
                Section {
                    LoadingView("Looking for agent CLIs")
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, Metrics.gutter)
                }
            } else if let status {
                statusSection(status)

                if selection.canRunWorkspaces {
                    accountsSection(status)
                }

                capabilitySection

                if status.connection == .notInstalled {
                    notInstalledSection
                }

                Section {
                    DisclosureGroup("Advanced configuration") {
                        executableSection(status)
                        configurationSection(status)
                    }
                }
            }
        }
        .settingsForm()
        .task { await bootstrap() }
        .sheet(item: $loginRequest, onDismiss: { Task { await refresh() } }) { request in
            AgentSignInSheet(request: request) {
                Task { await refresh() }
            }
        }
        .alert("Remove account?", isPresented: $showsRemoveConfirmation) {
            Button("Remove Account", role: .destructive) {
                guard let accountToRemove else { return }
                Task { await removeAccount(accountToRemove) }
            }
            Button("Cancel", role: .cancel) { accountToRemove = nil }
        } message: {
            Text("Bloom will delete the local sign-in files for \(accountToRemove?.name ?? "this account"). This cannot be undone.")
        }
        .alert("Rename account", isPresented: $showsRenamePrompt) {
            TextField("Account name", text: $renameDraft)
            Button("Rename") {
                guard let accountToRename else { return }
                Task { await renameAccount(accountToRename) }
            }
            .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) { accountToRename = nil }
        }
        // A click on the pane's empty space does not take the focus on macOS, so the path was
        // applied only on Return or on leaving the tab. Any click outside the field ends editing,
        // which commits it through `isEditingPath`.
        .simultaneousGesture(TapGesture().onEnded {
            if !isPointerOnPathField { isEditingPath = false }
        })
        .onDisappear { commitPathDraft() }
        .onChange(of: selection) { _, kind in
            commitPathDraft()
            draftKind = kind
            pathDraft = overrides[kind] ?? ""
        }
    }

    // MARK: - Sections

    private func statusSection(_ status: AgentStatus) -> some View {
        Section {
            HStack(spacing: Metrics.gutter) {
                StateDot(connection: status.connection)

                Text(stateTitle(status.connection))
                    .font(Typo.bodyEmphasis)

                if let version = status.version {
                    Chip(text: version, monospaced: true)
                }

                Spacer()

                if isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                }

                Button("Refresh") {
                    Task { await refresh() }
                }
                .disabled(isRefreshing)
                .accessibilityLabel("Refresh \(selection.label)")
            }

            ForEach(status.details.filter { $0.label != "Version" || $0.value != status.version }) { detail in
                SettingsRow(detail.label) {
                    Text(detail.value)
                        .foregroundStyle(Palette.textSecondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(detail.value)
                }
            }

            if status.connection != .notInstalled {
                Button(status.connection == .connected ? "Sign in with another account…" : "Sign in…", action: runLogin)
                    .help("Sign in to \(selection.label) in Bloom.")
            }
        } header: {
            Text(selection.label)
        }
    }

    private func accountsSection(_ status: AgentStatus) -> some View {
        Section("Additional accounts") {
            ForEach(accountProfiles.filter { $0.kind == selection }) { profile in
                HStack {
                    Text(profile.name)
                    Spacer()
                    Button("Sign in…") { signIn(profile, status: status) }
                        .disabled(status.executablePath == nil)
                    Button("Rename…") {
                        accountToRename = profile
                        renameDraft = profile.name
                        showsRenamePrompt = true
                    }
                    Button("Remove…", role: .destructive) {
                        accountToRemove = profile
                        showsRemoveConfirmation = true
                    }
                }
            }

            HStack {
                TextField("Account name", text: $accountName)
                    .textFieldStyle(.roundedBorder)
                Button("Add Account") { Task { await addAccount(status: status) } }
                    .disabled(accountName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let accountError {
                Text(accountError).foregroundStyle(Palette.warning).settingsFootnote()
            }

            Text("Each account has its own CLI sign-in. Choose one for a project in Project Settings.")
                .settingsFootnote()
        }
    }

    /// A missing CLI is the normal state on a fresh machine, so it is stated in one row rather
    /// than given the full `ContentUnavailableView` treatment, which centres a large glyph in
    /// whatever height it is offered and ate most of the window for one sentence. The section
    /// below stays visible, because pointing Bloom at a binary outside PATH is the one repair
    /// the user can make from here.
    private var notInstalledSection: some View {
        Section {
            Label {
                Text("Bloom looked for \(selection.executableName) on your PATH and did not find it. Install the CLI, or point Bloom at the executable below.")
                    .settingsFootnote()
            } icon: {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Palette.textTertiary)
            }
        }
    }

    private func executableSection(_ status: AgentStatus) -> some View {
        VStack(alignment: .leading, spacing: Metrics.gutter) {
            SettingsRow("Executable") {
                if let path = status.executablePath {
                    Text(path)
                        .font(Typo.codeSmall)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .help(path)
                } else {
                    // Prose, so it does not read as a path that happens to be spelled oddly.
                    Text("Not found on your PATH")
                        .font(Typo.label)
                        .foregroundStyle(Palette.textTertiary)
                }
            }

            SettingsRow("Custom path") {
                HStack(spacing: Metrics.spacing) {
                    // `prompt:` and `labelsHidden()`, because on macOS the first argument of a
                    // `TextField` is a visible label, not a placeholder. Passing the path there
                    // is what drew it as loose centred text beside the field, wrapped mid-path.
                    TextField(
                        "Custom path",
                        text: $pathDraft,
                        prompt: Text("Leave empty to use your PATH")
                    )
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(Typo.codeSmall)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .focused($isEditingPath)
                    .onHover { isPointerOnPathField = $0 }
                    .onSubmit { commitPathDraft() }
                    .onChange(of: isEditingPath) { wasEditing, editing in
                        if wasEditing && !editing { commitPathDraft() }
                    }

                    Button("Choose executable", systemImage: "folder", action: chooseExecutable)
                        .labelStyle(.iconOnly)
                        .help("Choose the \(selection.executableName) executable")
                }
            }

            // Only offered when there is something to undo. Shown always, it was a permanently
            // dimmed button that read as a broken label rather than as a control.
            if overrides[selection] != nil {
                Button("Use system \(selection.executableName)") {
                    pathDraft = ""
                    commitPathDraft()
                }
                .help("Clears the custom path and goes back to whatever is first on your PATH.")
            }
        }
        .padding(.top, Metrics.gutter)
    }

    @ViewBuilder
    private func configurationSection(_ status: AgentStatus) -> some View {
        if let path = status.configPath, let isDirectory = existenceKind(of: path) {
            VStack(alignment: .leading, spacing: Metrics.gutter) {
                SettingsRow(isDirectory ? "Config folder" : "Config file") {
                    HStack(spacing: Metrics.gutter) {
                        Text(path)
                            .font(Typo.codeSmall)
                            .foregroundStyle(Palette.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        // Two peer actions on one row, so they are the same kind of button. One
                        // of them used to be a link, which read as a different sort of thing.
                        Button("Open") { Reveal.inEditor(path) }

                        Button("Reveal in Finder") { Reveal.inFinder(path) }
                    }
                }
            }
        }
    }

    /// Detecting a CLI and being able to drive a workspace with it are two different things, and
    /// only the ones with a runner behind them can do the second. Saying so here is cheaper than
    /// letting someone find out when a workspace refuses to start. It reads the answer off
    /// `AgentKind.canRunWorkspaces` rather than naming a backend, so a CLI that grows a runner
    /// stops showing this note without anybody having to remember the sentence exists.
    @ViewBuilder
    private var capabilitySection: some View {
        if !selection.canRunWorkspaces {
            Section {
                Label {
                    Text("\(selection.label) cannot run workspaces in Bloom yet. Use \(AgentKind.runnableSentence).")
                        .settingsFootnote()
                } icon: {
                    Image(systemName: "info.circle")
                        .foregroundStyle(Palette.textTertiary)
                }
            }
        }
    }

    /// Nil when the path is gone, otherwise whether it is a directory. Cursor and OpenCode point
    /// at a config directory rather than a file, and the row should not call it a file.
    private func existenceKind(of path: String) -> Bool? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return nil }
        return isDirectory.boolValue
    }

    // MARK: - Presentation

    private func stateTitle(_ connection: AgentStatus.Connection) -> String {
        switch connection {
        case .connected: "Connected"
        case .installed: "Installed"
        case .notInstalled: "Not installed"
        }
    }

    // MARK: - Actions

    /// Capture the detected binary and agent together so a settings change cannot redirect a login.
    private func runLogin() {
        guard let executable = status?.executablePath else { return }
        loginRequest = AgentSignInSheet.Request(
            kind: selection,
            executable: executable,
            isSwitchingAccount: status?.connection == .connected
        )
    }

    private func signIn(_ profile: AgentAccountProfile, status: AgentStatus) {
        guard let executable = status.executablePath, let store = app.store else { return }
        loginRequest = AgentSignInSheet.Request(
            kind: profile.kind, executable: executable, isSwitchingAccount: false,
            profile: profile, accountHome: store.agentAccountHome(profile)
        )
    }

    private func addAccount(status: AgentStatus) async {
        guard let store = app.store else { return }
        do {
            let profile = try await store.createAgentAccountProfile(kind: selection, name: accountName)
            accountProfiles = try await store.agentAccountProfiles()
            accountName = ""
            accountError = nil
            signIn(profile, status: status)
            NotificationCenter.default.post(name: .bloomAgentProfilesChanged, object: nil)
        } catch AgentAccountProfileError.duplicateName {
            accountError = "An account with that name already exists."
        } catch {
            accountError = "Could not create the account."
        }
    }

    private func renameAccount(_ profile: AgentAccountProfile) async {
        defer { accountToRename = nil }
        guard let store = app.store else { return }
        do {
            _ = try await store.renameAgentAccountProfile(id: profile.id, to: renameDraft)
            accountProfiles = try await store.agentAccountProfiles()
            accountError = nil
            NotificationCenter.default.post(name: .bloomAgentProfilesChanged, object: nil)
        } catch AgentAccountProfileError.duplicateName {
            accountError = "An account with that name already exists."
        } catch {
            accountError = "Could not rename the account."
        }
    }

    private func removeAccount(_ profile: AgentAccountProfile) async {
        defer { accountToRemove = nil }
        guard let store = app.store else { return }
        do {
            try await store.removeAgentAccountProfile(id: profile.id)
            accountProfiles = try await store.agentAccountProfiles()
            accountError = nil
            NotificationCenter.default.post(name: .bloomAgentProfilesChanged, object: nil)
        } catch AgentAccountProfileError.inUse(let count) {
            accountError = "This account is used by \(count) saved conversations. Remove those conversations first."
        } catch AgentAccountProfileError.cleanupFailed(let path) {
            accountProfiles = (try? await store.agentAccountProfiles()) ?? []
            accountError = "Account removed, but Bloom could not delete its files at \(path)."
            NotificationCenter.default.post(name: .bloomAgentProfilesChanged, object: nil)
        } catch {
            accountError = "Could not remove the account."
        }
    }

    private func chooseExecutable() {
        Task { await pickExecutable() }
    }

    /// A sheet rather than an application-modal panel, for the reason `NSSavePanel.present` gives:
    /// `runModal()` would stop every other workspace's transcript from streaming for as long as
    /// this window is asking for a file.
    private func pickExecutable() async {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = "Use Executable"
        panel.message = "Choose the \(selection.executableName) executable"
        guard await panel.present() == .OK, let url = panel.url else { return }
        pathDraft = url.path
        commitPathDraft()
    }

    // MARK: - Loading

    private func bootstrap() async {
        accountProfiles = (try? await app.store?.agentAccountProfiles()) ?? []
        let loaded = await loadOverrides()
        overrides = loaded
        draftKind = selection
        pathDraft = loaded[selection] ?? ""

        let catalog = AgentCatalog(overrides: loaded)
        self.catalog = catalog
        await read(from: catalog)
        isLoading = false
    }

    private func refresh() async {
        guard let catalog else { return }
        isRefreshing = true
        await catalog.invalidate()
        await read(from: catalog)
        isRefreshing = false
    }

    private func read(from catalog: AgentCatalog) async {
        let found = await catalog.statuses()
        statuses = Dictionary(found.map { ($0.kind, $0) }, uniquingKeysWith: { _, latest in latest })
        // A sign in, sign out or new path seen here is what the router should believe too.
        AgentAvailability.shared.adopt(statuses: found, overrides: overrides)
    }

    private func loadOverrides() async -> [AgentKind: String] {
        await AgentCatalog.executablePathOverrides(in: app.store)
    }

    /// Committing on submit and on focus loss rather than on every keystroke keeps a half-typed
    /// path out of the database and out of the detection run.
    private func commitPathDraft() {
        let kind = draftKind
        let trimmed = pathDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let value: String? = trimmed.isEmpty ? nil : trimmed
        guard value != overrides[kind] else { return }

        if let value {
            overrides[kind] = value
        } else {
            overrides.removeValue(forKey: kind)
        }

        let updated = overrides
        Task {
            if let store = app.store {
                do {
                    try await store.setSetting(AgentCatalog.executablePathSettingKey(kind), value)
                    if kind == .grok { ComposerModelCatalog.shared.refresh() }
                    saveFailure = nil
                } catch {
                    saveFailure = "The executable path for \(kind.label) could not be stored."
                }
            } else {
                saveFailure = "The executable path for \(kind.label) could not be stored."
            }

            // A new override changes what detection resolves, so the catalog is rebuilt rather
            // than invalidated: its overrides are fixed at init.
            let catalog = AgentCatalog(overrides: updated)
            self.catalog = catalog
            await read(from: catalog)
        }
    }
}

/// The status dot, the same mark and the same size as the one beside a running workspace.
private struct StateDot: View {
    let connection: AgentStatus.Connection

    var body: some View {
        Circle()
            .fill(tint)
            .frame(width: Metrics.dot, height: Metrics.dot)
            .accessibilityHidden(true)
    }

    private var tint: Color {
        switch connection {
        case .connected: Palette.positive
        case .installed: Palette.warning
        case .notInstalled: Palette.textTertiary
        }
    }
}
