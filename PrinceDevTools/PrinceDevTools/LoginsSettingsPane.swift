import AppKit
import CloudLogins
import Observation
import PanelKit
import SwiftUI

/// Settings → Logins: tracked logins (drag-to-reorder), + and −, Import from PrinceClockIn when
/// zero logins are tracked, Setup Guide link, Login timeout, and the selected login's detail form
/// (including multi-line untruncated custom command editing and explicit Approve Command).
struct LoginsSettingsPane: View {
    let cloudLogins: CloudLoginsMonitor
    let request: LoginsPaneRequest
    @State private var selection: UUID?
    /// What discovery found that isn't tracked; `nil` while the config files are read.
    @State private var candidates: DiscoveredLogins?
    @State private var isAddingCustomLogin = false
    @State private var addMenu = AddMenuPresenter()
    /// What − asks before removing a login that is in a preset, while it asks.
    @State private var removal: RemoveLoginConfirmation?
    /// Inline error shown if Import from PrinceClockIn fails.
    @State private var importError: String?
    /// Cached result of checking for a readable non-empty `PrinceClockIn/state.json`.
    @State private var canImportFromPrinceClockIn = false

    private var coordinator: Coordinator { cloudLogins.coordinator }
    private var logins: [Login] { coordinator.model.state.logins }
    private var selected: Login? { logins.first { $0.id == selection } }

    var body: some View {
        Form {
            Section {
                List(selection: $selection) {
                    ForEach(logins) { login in
                        LoginRow(login: login, coordinator: coordinator)
                            .tag(login.id)
                    }
                    .onMove { offsets, destination in
                        var order = ListOrder(logins.map(\.id))
                        order.move(fromOffsets: offsets, toOffset: destination)
                        coordinator.setLoginOrder(order.ids)
                    }
                }
                .frame(minHeight: 160)
                .accessibilityLabel("Logins")
                VStack(alignment: .leading, spacing: 4) {
                    listButtons
                    if logins.isEmpty, let importError {
                        SettingsNote(importError)
                    }
                    if coordinator.didImportFromPrinceClockIn {
                        HStack(alignment: .firstTextBaseline) {
                            SettingsNote(EmptyPanel.importReminderNote)
                            Spacer()
                            Button("Dismiss") { coordinator.dismissImportReminder() }
                                .controlSize(.small)
                        }
                    }
                    SettingsNote(addLoginsNote)
                    Link("Setup Guide", destination: LoginsLinks.setupGuide)
                        .font(.caption)
                        .foregroundStyle(PanelColor.link)
                }
                VStack(alignment: .leading, spacing: 4) {
                    DurationPopUp(
                        title: "Login timeout", listed: listedLoginTimeouts, value: \.loginTimeout,
                        coordinator: coordinator)
                    SettingsNote("A login that takes longer than the login timeout is stopped and marked failed.")
                }
            } header: {
                header
            }
            if isAddingCustomLogin {
                NewCustomLoginForm(onClose: closeNewCustomLogin)
            } else if let selected {
                LoginForm(login: selected, cloudLogins: cloudLogins)
                    .id(selected.id)
            }
        }
        .formStyle(.grouped)
        .alert(removal?.title ?? "", isPresented: isAskingToRemove, presenting: removal) { removal in
            Button("Remove", role: .destructive) { remove(removal.loginID) }
            Button("Cancel", role: .cancel) {}
        } message: { removal in
            Text(removal.message)
        }
        .onChange(of: selection) { _, new in
            if new != nil { isAddingCustomLogin = false }
        }
        .task(id: TrackedConfigNames(logins: logins)) { await discover() }
        .onChange(of: request.isAddMenuPending, initial: true) { openRequestedAddMenu() }
        .onDisappear { request.isAddMenuPending = false }
    }

    private var header: some View {
        HStack {
            Text("Logins")
            Spacer()
            Button("Check Now") {
                Task { await coordinator.checkNow() }
            }
            .controlSize(.small)
            .disabled(!coordinator.canCheckNow)
            .help(coordinator.checkNowHelp)
        }
    }

    private var listButtons: some View {
        HStack(spacing: 4) {
            Button("Add Login", systemImage: "plus") { addMenu.show(addMenuItems, choose: choose) }
                .labelStyle(.iconOnly)
                .background(AddMenuAnchor(presenter: addMenu, onAttachToWindow: openRequestedAddMenu))
                .help("Add a login.")
            Button("Remove Login", systemImage: "minus", action: removeSelected)
                .labelStyle(.iconOnly)
                .disabled(selected == nil)
                .help(removeLoginHelp(for: selected))
            Spacer()
            if logins.isEmpty, canImportFromPrinceClockIn {
                Button(EmptyPanel.importButtonTitle) {
                    importFromPrinceClockIn()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .buttonStyle(.borderless)
    }

    private var addMenuItems: [AddMenuItem] {
        CloudLogins.addMenu(found: candidates)
    }

    private func importFromPrinceClockIn() {
        do {
            try coordinator.importFromPrinceClockIn()
            importError = nil
            canImportFromPrinceClockIn = false
            selection = coordinator.model.state.logins.first?.id
        } catch {
            importError = error.errorDescription ?? error.localizedDescription
        }
    }

    private func discover() async {
        candidates = nil
        canImportFromPrinceClockIn = logins.isEmpty && coordinator.canOfferPrinceClockInImport
        let found = await coordinator.discoverCandidates()
        guard !Task.isCancelled else { return }
        candidates = found
        openRequestedAddMenu()
    }

    private func openRequestedAddMenu() {
        guard request.isAddMenuPending, candidates != nil, addMenu.anchor?.window != nil else { return }
        request.isAddMenuPending = false
        Task { addMenu.show(addMenuItems, choose: choose) }
    }

    private func choose(_ item: AddMenuItem) {
        switch item {
        case .found(let candidate):
            let login = candidate.login()
            coordinator.addLogin(login)
            selection = login.id
        case .customLogin:
            selection = nil
            isAddingCustomLogin = true
        case .header, .note:
            break
        }
    }

    private func removeSelected() {
        guard let selected else { return }
        if let confirmation = removeLoginConfirmation(
            for: selected, presets: coordinator.model.state.presets, locale: .current) {
            removal = confirmation
        } else {
            remove(selected.id)
        }
    }

    private func remove(_ id: UUID) {
        coordinator.removeLogin(id: id)
        if selection == id { selection = nil }
    }

    private var isAskingToRemove: Binding<Bool> {
        Binding(get: { removal != nil }, set: { if !$0 { removal = nil } })
    }

    private func closeNewCustomLogin(adding login: Login?) {
        guard isAddingCustomLogin else { return }
        isAddingCustomLogin = false
        guard let login else { return }
        coordinator.addLogin(login)
        selection = login.id
    }
}

/// Deep-link request for Settings → Logins (popping open `+` from Empty state's Add Logins…).
@MainActor
@Observable
final class LoginsPaneRequest {
    var isAddMenuPending = false
}

private struct LoginRow: View {
    let login: Login
    let coordinator: Coordinator

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: loginKindSymbolName(login.kind))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(login.displayName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(loginRowSubtitle(for: login, now: coordinator.now, locale: .current, calendar: .current))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct LoginForm: View {
    let login: Login
    let cloudLogins: CloudLoginsMonitor
    @FocusState private var focus: PanelFocus?
    @State private var sessionLengthDraft: SessionLengthFieldDraft?
    @State private var isCustomChosen = false

    private var coordinator: Coordinator { cloudLogins.coordinator }

    private var showsCustomLength: Bool {
        isCustomChosen || CloudLogins.sessionLengthChoice(for: login.sessionLength) == .custom
    }

    private var sessionLengthChoice: Binding<SessionLengthChoice> {
        Binding(
            get: { showsCustomLength ? .custom : CloudLogins.sessionLengthChoice(for: login.sessionLength) },
            set: { choice in
                switch choice {
                case .length(let length): store(length)
                case .custom: isCustomChosen = true
                case .noTimer: store(nil)
                }
            })
    }

    private func store(_ length: TimeInterval?) {
        isCustomChosen = false
        sessionLengthDraft = nil
        try? coordinator.setSessionLength(id: login.id, to: length)
    }

    private func showInFinder(_ url: URL) {
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    var body: some View {
        let form = loginSettingsForm(
            for: login, paths: coordinator.configPaths, home: cloudLogins.homeDirectory, now: coordinator.now,
            locale: .current, calendar: .current)
        Section {
            VStack(alignment: .leading, spacing: 4) {
                CommitField("Name", text: login.displayName) { name in
                    guard !name.isEmpty else { return false }
                    coordinator.rename(id: login.id, to: name)
                    return true
                }
                .textFieldStyle(.roundedBorder)
                if let nameNote = form.nameNote { SettingsNote(nameNote) }
            }
            if let source = form.source {
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent(source.label, value: source.value)
                    HStack(alignment: .firstTextBaseline) {
                        SettingsNote(source.note)
                        Button("Show in Finder…") { showInFinder(source.file) }
                            .buttonStyle(.link)
                            .font(.caption)
                            .foregroundStyle(PanelColor.link)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                SessionLengthPopUp(selection: sessionLengthChoice)
                SettingsNote(sessionLengthNote(for: login.kind, choice: sessionLengthChoice.wrappedValue))
            }
            if showsCustomLength {
                SessionLengthField(
                    login: login, coordinator: coordinator, focus: $focus, draft: $sessionLengthDraft,
                    title: "Custom length")
            }
            if let lastCheck = form.lastCheck {
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("Last check", value: lastCheck.text)
                    if let checkNote = lastCheck.note { SettingsNote(checkNote) }
                }
            }
            if case .custom(let command) = login.kind, let commandNote = form.commandNote {
                VStack(alignment: .leading, spacing: 6) {
                    CommitCommandEditor("Command", text: command ?? "") { updated in
                        coordinator.setCommand(id: login.id, to: updated.isEmpty ? nil : updated)
                    }
                    SettingsNote(commandNote)
                    if let command, !command.isEmpty, coordinator.needsApproval(id: login.id) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Not yet approved on this Mac:")
                                .font(.callout.weight(.medium))
                            ScrollView {
                                Text(escapeCommandForReview(command))
                                    .font(.body.monospaced())
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 100)
                            Button("Approve Command") {
                                coordinator.approveCommand(id: login.id)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(8)
                        .background(.quinary, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
        } header: {
            HStack(spacing: 10) {
                Image(systemName: loginKindSymbolName(login.kind))
                    .font(.title2)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(login.displayName)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(loginKindName(login.kind))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
        .onChange(of: login.sessionLength) { _, length in
            if length == nil { isCustomChosen = false }
        }
        .onChange(of: sessionLengthDraft == nil) { _, isStored in
            if isStored, login.sessionLength == nil { isCustomChosen = false }
        }
    }
}

private struct NewCustomLoginForm: View {
    let onClose: (_ adding: Login?) -> Void
    @State private var draft = NewCustomLoginDraft()
    @State private var refusal: SessionLengthRefusal?
    @FocusState private var isNameFocused: Bool

    var body: some View {
        Section("New custom login") {
            TextField("Name", text: $draft.name)
                .focused($isNameFocused)
                .onSubmit(add)
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("Command") {
                    TextField("Command", text: $draft.command, prompt: Text("Optional"), axis: .vertical)
                        .labelsHidden()
                        .lineLimit(3...6)
                        .font(.body.monospaced())
                        .textFieldStyle(.roundedBorder)
                }
                SettingsNote(customCommandNote)
                if let noCommandNote = draft.noCommandNote {
                    SettingsNote(noCommandNote)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                SessionLengthPopUp(selection: $draft.sessionLength)
                SettingsNote(sessionLengthNote(for: .custom(command: nil), choice: draft.sessionLength))
            }
            if draft.sessionLength == .custom {
                VStack(alignment: .leading, spacing: 2) {
                    LabeledContent("Custom length") {
                        HStack(spacing: 4) {
                            NumberField(label: "Session length in hours", text: $draft.customHours, prompt: "Hours")
                                .onSubmit(add)
                            Text("hours")
                        }
                    }
                    if let refusal {
                        Text(refusal.message)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { onClose(nil) }
                    .keyboardShortcut(.cancelAction)
                Button("Add", action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.check(locale: .current) == .needsName)
            }
        }
        .onChange(of: draft.customHours) { refusal = nil }
        .onChange(of: draft.sessionLength) { refusal = nil }
        .onAppear { isNameFocused = true }
    }

    private func add() {
        switch draft.check(locale: .current) {
        case .needsName: break
        case .refused(let refusal): self.refusal = refusal
        case .ready(let login): onClose(login)
        }
    }
}

/// Pops up the + menu below the view it is anchored to (AppKit `NSMenu` so it can be opened from code).
@MainActor
final class AddMenuPresenter: NSObject {
    weak var anchor: NSView?
    private var items: [AddMenuItem] = []
    private var choose: (AddMenuItem) -> Void = { _ in }

    func show(_ items: [AddMenuItem], choose: @escaping (AddMenuItem) -> Void) {
        guard let anchor, anchor.window != nil else { return }
        self.items = items
        self.choose = choose
        let menu = NSMenu()
        for (index, item) in items.enumerated() {
            if item == .customLogin, index > 0 { menu.addItem(.separator()) }
            menu.addItem(menuItem(for: item, tag: index))
        }
        let bottom = anchor.isFlipped ? anchor.bounds.maxY : anchor.bounds.minY
        if !menu.popUp(positioning: nil, at: NSPoint(x: anchor.bounds.minX, y: bottom), in: anchor) {
            release()
        }
    }

    private func release() {
        items = []
        choose = { _ in }
    }

    private func menuItem(for item: AddMenuItem, tag: Int) -> NSMenuItem {
        switch item {
        case .header(let title):
            return .sectionHeader(title: title)
        case .note(let title):
            return NSMenuItem(title: title, action: nil, keyEquivalent: "")
        case .found, .customLogin:
            let menuItem = NSMenuItem(title: item.title, action: #selector(chosen), keyEquivalent: "")
            menuItem.target = self
            menuItem.tag = tag
            if let kind = item.kind {
                let font = NSFont.menuFont(ofSize: 0)
                let title = NSMutableAttributedString(string: item.title, attributes: [.font: font])
                title.append(NSAttributedString(
                    string: "  \(kind)", attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
                menuItem.attributedTitle = title
            }
            return menuItem
        }
    }

    @objc private func chosen(_ sender: NSMenuItem) {
        guard items.indices.contains(sender.tag) else {
            release()
            return
        }
        let choose = choose
        let item = items[sender.tag]
        release()
        choose(item)
    }
}

private struct AddMenuAnchor: NSViewRepresentable {
    let presenter: AddMenuPresenter
    let onAttachToWindow: () -> Void

    func makeNSView(context: Context) -> NSView {
        let view = AnchorView()
        view.onAttachToWindow = onAttachToWindow
        presenter.anchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? AnchorView)?.onAttachToWindow = onAttachToWindow
    }

    private final class AnchorView: NSView {
        var onAttachToWindow: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { onAttachToWindow?() }
        }
    }
}
