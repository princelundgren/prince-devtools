import CloudLogins
import SwiftUI
import SystemHealth

/// One pane of the Settings window's sidebar: app-wide panes and one row per tool that has settings.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general, about, systemHealth, cloudLogins, keepAwake, aiUsage, sessions, agents, gitWork, pullRequests

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .about: "About"
        case .systemHealth: "System Health"
        case .cloudLogins: "Cloud Logins"
        case .keepAwake: "Keep Awake"
        case .aiUsage: "AI Usage"
        case .sessions: "Sessions"
        case .agents: "Agents"
        case .gitWork: "Git Work"
        case .pullRequests: "Pull Requests"
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .about: "info.circle"
        case .systemHealth: "gauge.with.dots.needle.67percent"
        case .cloudLogins: "person.badge.key"
        case .keepAwake: "cup.and.saucer"
        case .aiUsage: "sparkles"
        case .sessions: "rectangle.stack.badge.play"
        case .agents: "bubble.left.and.exclamationmark.bubble.right"
        case .gitWork: "arrow.triangle.branch"
        case .pullRequests: "arrow.triangle.pull"
        }
    }

    static let appPanes: [Self] = [.general, .about]
    static let toolPanes: [Self] = [.systemHealth, .cloudLogins, .keepAwake, .aiUsage, .sessions, .agents, .gitWork, .pullRequests]
}

/// Sub-tabs inside the Cloud Logins settings pane.
enum CloudLoginsSettingsTab: String, CaseIterable, Identifiable {
    case logins, presets, notifications

    var id: Self { self }

    var title: String {
        switch self {
        case .logins: "Logins"
        case .presets: "Presets"
        case .notifications: "Notifications"
        }
    }
}

/// The Settings window's content: a sidebar grouped into App and Tools beside the chosen pane,
/// which is restored the next time the window opens.
struct SettingsView: View {
    static let minimumSize = CGSize(width: 620, height: 540)
    static let idealSize = CGSize(width: 760, height: 640)
    /// The user defaults key of the pane shown.
    static let paneKey = "settingsPane"

    let monitor: HealthMonitor
    let cloudLogins: CloudLoginsMonitor
    let keepAwake: KeepAwakeMonitor
    let aiUsage: AIUsageMonitor
    let sessions: SessionRestoreMonitor
    let agents: AgentWatcherMonitor
    let gitWork: GitWorkMonitor
    let pullRequests: PullRequestsMonitor
    let updater: Updater
    let loginsPaneRequest: LoginsPaneRequest
    @AppStorage(SettingsView.paneKey) private var pane: SettingsPane = .general

    var body: some View {
        NavigationSplitView {
            List(selection: paneSelection) {
                Section("App") {
                    ForEach(SettingsPane.appPanes) { pane in
                        Label(pane.title, systemImage: pane.symbolName)
                            .tag(pane)
                    }
                }
                Section("Tools") {
                    ForEach(SettingsPane.toolPanes) { pane in
                        Label(pane.title, systemImage: pane.symbolName)
                            .tag(pane)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 180)
        } detail: {
            switch pane {
            case .general: GeneralSettingsPane()
            case .about: AboutPane(updater: updater)
            case .systemHealth: SystemHealthSettingsPane(monitor: monitor)
            case .cloudLogins: CloudLoginsSettingsPane(cloudLogins: cloudLogins, request: loginsPaneRequest)
            case .keepAwake: KeepAwakeSettingsPane(keepAwake: keepAwake)
            case .aiUsage: AIUsageSettingsPane(aiUsage: aiUsage)
            case .sessions: SessionsSettingsPane(sessions: sessions)
            case .agents: AgentsSettingsPane(agents: agents)
            case .gitWork: GitWorkSettingsPane(gitWork: gitWork)
            case .pullRequests: PullRequestsSettingsPane(pullRequests: pullRequests)
            }
        }
        .frame(minWidth: Self.minimumSize.width, minHeight: Self.minimumSize.height)
    }

    /// The sidebar's selection, which can't be cleared, since a pane is always shown.
    private var paneSelection: Binding<SettingsPane?> {
        Binding(get: { pane }, set: { if let selected = $0 { pane = selected } })
    }
}

/// Cloud Logins' settings container: a segmented tab bar switching between Logins, Presets, and
/// Notifications inside one sidebar entry.
private struct CloudLoginsSettingsPane: View {
    static let tabKey = "cloudLoginsSettingsTab"

    let cloudLogins: CloudLoginsMonitor
    let request: LoginsPaneRequest
    @AppStorage(CloudLoginsSettingsPane.tabKey) private var tab: CloudLoginsSettingsTab = .logins

    var body: some View {
        VStack(spacing: 0) {
            Picker("Cloud Logins section", selection: $tab) {
                ForEach(CloudLoginsSettingsTab.allCases) { tab in
                    Text(tab.title).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 6)

            switch tab {
            case .logins: LoginsSettingsPane(cloudLogins: cloudLogins, request: request)
            case .presets: PresetsSettingsPane(coordinator: cloudLogins.coordinator) { tab = .logins }
            case .notifications: NotificationsSettingsPane(cloudLogins: cloudLogins)
            }
        }
        .onChange(of: request.isAddMenuPending, initial: true) { _, pending in
            if pending { tab = .logins }
        }
    }
}

/// A single-line text field that commits its trimmed text on submit, focus loss, or disappear.
struct CommitField: View {
    let title: String
    let text: String
    let prompt: String?
    let focusesOnAppear: Bool
    let commit: (String) -> Bool
    @State private var draft: String
    @FocusState private var isFocused: Bool

    init(
        _ title: String, text: String, prompt: String? = nil, focusesOnAppear: Bool = false,
        commit: @escaping (String) -> Bool
    ) {
        self.title = title
        self.text = text
        self.prompt = prompt
        self.focusesOnAppear = focusesOnAppear
        self.commit = commit
        _draft = State(initialValue: text)
    }

    var body: some View {
        TextField(title, text: $draft, prompt: prompt.map { Text($0) })
            .focused($isFocused)
            .onSubmit(save)
            .onChange(of: isFocused) { _, isFocused in
                if !isFocused { save() }
            }
            .onAppear { if focusesOnAppear { isFocused = true } }
            .onDisappear(perform: save)
            .onChange(of: text) { _, text in draft = text }
    }

    private func save() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == text {
            draft = text
        } else if !commit(trimmed) {
            draft = text
        } else {
            draft = trimmed
        }
    }
}

/// A multi-line untruncated text editor for custom commands that commits on focus loss or disappear,
/// never on every keystroke, so a command is approved and saved only once finished.
struct CommitCommandEditor: View {
    let title: String
    let text: String
    let prompt: String
    let commit: (String) -> Void
    @State private var draft: String
    @FocusState private var isFocused: Bool

    init(_ title: String, text: String, prompt: String = "Optional", commit: @escaping (String) -> Void) {
        self.title = title
        self.text = text
        self.prompt = prompt
        self.commit = commit
        _draft = State(initialValue: text)
    }

    var body: some View {
        LabeledContent(title) {
            TextField(title, text: $draft, prompt: Text(prompt), axis: .vertical)
                .labelsHidden()
                .lineLimit(3...6)
                .font(.body.monospaced())
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
        }
        .onChange(of: isFocused) { _, isFocused in
            if !isFocused { save() }
        }
        .onDisappear(perform: save)
        .onChange(of: text) { _, text in draft = text }
    }

    private func save() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = trimmed
        if trimmed != text {
            commit(trimmed)
        }
    }
}

/// A setting chosen from a short list of durations, stored in `CloudLoginsSettings` in seconds.
struct DurationPopUp: View {
    let title: String
    let listed: [TimeInterval]
    let value: WritableKeyPath<CloudLoginsSettings, TimeInterval>
    let coordinator: Coordinator

    var body: some View {
        let stored = coordinator.model.state.settings[keyPath: value]
        let selection = Binding<TimeInterval>(
            get: { stored },
            set: { duration in
                var settings = coordinator.model.state.settings
                settings[keyPath: value] = duration
                coordinator.updateSettings(settings)
            })
        Picker(title, selection: selection) {
            ForEach(durationOptions(listed, showing: stored), id: \.self) { duration in
                Text(sessionLengthText(duration)).tag(duration)
            }
        }
        .pickerStyle(.menu)
    }
}
