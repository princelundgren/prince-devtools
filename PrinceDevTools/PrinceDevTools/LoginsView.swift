import AppKit
import CloudLogins
import Observation
import SwiftUI

/// The Logins second view inside PrinceDevTools' widened panel (520 pt): Back + "Logins" + Check Now,
/// banners (max 2), running batch card, scrollable login tiles, Log In to N Due, scrollable presets,
/// and empty state with Add Logins… and Import from PrinceClockIn.
struct LoginsView: View {
    private static let tileSpacing: CGFloat = 6

    let cloudLogins: CloudLoginsMonitor
    let session: PanelSession
    /// Height occupied by `PanelView`'s footer, spacing and padding outside `LoginsView`.
    let chromeHeight: Double
    let addLogins: () -> Void
    @FocusState private var focus: PanelFocus?
    /// Each tile's height as last drawn, which sets how tall its list is.
    @State private var loginTileHeights: [UUID: CGFloat] = [:]
    @State private var presetTileHeights: [UUID: CGFloat] = [:]
    /// The view's height outside its two lists, as last drawn.
    @State private var heightOutsideLists: CGFloat = 0
    /// Inline error shown if Import from PrinceClockIn fails.
    @State private var importError: String?

    private var coordinator: Coordinator { cloudLogins.coordinator }
    private var logins: [Login] { coordinator.model.state.logins }

    /// Each login's tile, in the order the panel took when it opened (plus any newly added/imported logins).
    private var tilePresentations: [(login: Login, tile: TilePresentation)] {
        coordinator.model.logins(inOrder: session.order).compactMap { login in
            coordinator.tile(for: login.id, locale: .current, calendar: .current).map { (login, $0) }
        }
    }

    private var actionableDueIDs: [UUID] { coordinator.actionableDueLoginIDs }
    private var showsLogInToDue: Bool {
        CloudLogins.showsLogInToDue(actionableDueCount: actionableDueIDs.count)
    }

    /// The custom login whose Done the batch card shows.
    private var waitingForDone: UUID? {
        if case .waitingForDone(let id, _, _) = coordinator.batchCard { id } else { nil }
    }

    var body: some View {
        let tiles = tilePresentations
        let prominent = prominentAction(
            openSetTimer: session.openSetTimer, waitingForDone: waitingForDone, tiles: tiles.map(\.tile),
            showsLogInToDue: showsLogInToDue, isBatchRunning: coordinator.batch != nil)
        let keys = PanelKeyContext(
            prominent: prominent, isEditingText: focus?.isTextField ?? false,
            tiles: tiles.map(\.tile.id), focusedTile: focus?.tile)
        let defaults = PanelDefaults(keys: keys, openSetTimer: session.openSetTimer)
        let showsPresets = !logins.isEmpty && !coordinator.model.state.presets.isEmpty
        let listHeights = panelListHeights(
            loginTiles: tiles.map { Double(loginTileHeights[$0.tile.id] ?? 0) },
            presetTiles: showsPresets ? presetTiles.map { Double(presetTileHeights[$0.id] ?? 0) } : [],
            spacing: Self.tileSpacing,
            room: session.maximumHeight.map { $0 - chromeHeight - heightOutsideLists })
        VStack(alignment: .leading, spacing: 10) {
            header
            ForEach(cloudLogins.panelBanners, id: \.self) { banner in
                BannerView(banner: banner) { perform($0, on: banner) }
            }
            if coordinator.didImportFromPrinceClockIn {
                importReminderBanner
            }
            if let card = coordinator.batchCard {
                BatchCardView(card: card, coordinator: coordinator, defaults: defaults)
            }
            if logins.isEmpty {
                EmptyLoginsView(
                    empty: session.emptyPanel,
                    importError: importError,
                    defaults: defaults,
                    addLogins: addLogins,
                    importFromPrinceClockIn: importFromPrinceClockIn)
            } else {
                tileList(tiles, height: listHeights.logins, defaults: defaults, keys: keys)
            }
            if showsLogInToDue {
                let ids = actionableDueIDs
                Button("Log In to \(ids.count) Due") {
                    coordinator.logIn(ids)
                }
                .prominent(defaults.prominent == .logInToDue)
                .returnKey(defaults.onReturn == .logInToDue)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if showsPresets {
                Divider()
                presets(height: listHeights.presets)
                    .id(session.closings)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            heightOutsideLists = height - listHeights.logins - listHeights.presets
        }
        .onAppear { session.show(cloudLogins.panelBanners) }
        .onChange(of: cloudLogins.panelBanners) { _, banners in session.show(banners) }
        .onChange(of: session.showings, initial: true) { focus = tiles.first.map { .tile($0.tile.id) } }
        .onChange(of: session.openSetTimer) { old, new in
            if let old, new == nil { focus = .tile(old) }
        }
        .task(id: EmptyPanelTrigger(opening: session.openings, hasNoLogins: logins.isEmpty)) {
            await discoverForEmptyPanel()
        }
    }

    private var header: some View {
        ZStack {
            Text("Logins")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            HStack {
                Button(action: cloudLogins.hideView) {
                    Label("Back", systemImage: "chevron.backward")
                }
                .buttonStyle(BackButtonStyle())
                .padding(.leading, ListInset.row + ListInset.cell)
                Spacer()
                Button("Check Now") {
                    Task { await coordinator.checkNow() }
                }
                .controlSize(.small)
                .disabled(!coordinator.canCheckNow)
                .help(coordinator.checkNowHelp)
            }
        }
        .padding(.bottom, 4)
    }

    private var importReminderBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(EmptyPanel.importReminderNote)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "checkmark.circle")
            }
            HStack {
                Spacer()
                Button("Dismiss") { coordinator.dismissImportReminder() }
            }
        }
        .font(.callout)
    }

    private func importFromPrinceClockIn() {
        do {
            try coordinator.importFromPrinceClockIn()
            importError = nil
        } catch {
            importError = error.errorDescription ?? error.localizedDescription
        }
    }

    /// With no login tracked, what discovery finds in the config files, read again for each
    /// opening and whenever the last login goes.
    private func discoverForEmptyPanel() async {
        guard logins.isEmpty else { return }
        let opening = session.openings
        session.emptyPanelReadStarted()
        let found = await coordinator.discoverCandidates()
        guard !Task.isCancelled else { return }
        session.showEmptyPanel(
            emptyPanel(
                aws: found.aws,
                databricks: found.databricks,
                gcloud: found.gcloud,
                azure: found.azure,
                canImportFromPrinceClockIn: coordinator.canOfferPrinceClockInImport,
                locale: .current),
            forOpening: opening)
    }

    /// The tiles, new for each opening of the panel, so a form or output left open doesn't come back.
    private func tileList(
        _ tiles: [(login: Login, tile: TilePresentation)], height: Double, defaults: PanelDefaults,
        keys: PanelKeyContext
    ) -> some View {
        ScrollView {
            VStack(spacing: Self.tileSpacing) {
                ForEach(tiles, id: \.tile.id) { entry in
                    LoginsTileView(
                        login: entry.login, tile: entry.tile, coordinator: coordinator, session: session,
                        defaults: defaults, focus: $focus)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        loginTileHeights[entry.tile.id] = $0
                    }
                }
            }
            .onMoveCommand { move($0, keys: keys) }
        }
        .id(session.closings)
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: height)
    }

    /// The up and down arrows move focus between the tiles.
    private func move(_ direction: MoveCommandDirection, keys: PanelKeyContext) {
        let key: PanelKey
        switch direction {
        case .up: key = .moveUp
        case .down: key = .moveDown
        default: return
        }
        if case .focusTile(let id) = panelKeyResponse(to: key, in: keys) { focus = .tile(id) }
    }

    private func perform(_ action: BannerAction, on banner: Banner) {
        switch action {
        case .showInFinder:
            if case .stateSetAside(let backup) = banner { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
        case .dismiss: coordinator.dismissLoadNotice()
        case .tryAgain: coordinator.retrySave()
        case .openNotificationSettings: NSWorkspace.shared.open(LoginsLinks.notificationSettings)
        }
    }

    private func presets(height: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Presets")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: Self.tileSpacing) {
                    ForEach(presetTiles) { tile in
                        PresetTileView(tile: tile) { logIn(toPreset: tile.id) }
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                                presetTileHeights[tile.id] = $0
                            }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: height)
        }
    }

    private func logIn(toPreset id: UUID) {
        guard let preset = coordinator.model.state.presets.first(where: { $0.id == id }) else { return }
        coordinator.logIn(coordinator.model.logins(in: preset).map(\.id))
    }

    private var presetTiles: [PresetTile] {
        coordinator.model.state.presets.map { preset in
            presetTile(for: preset, logins: coordinator.model.logins(in: preset), locale: .current)
        }
    }
}

/// What the Logins view keeps for one opening of the popover.
@MainActor
@Observable
final class PanelSession {
    /// The line in Set Timer that says how long its draft is kept.
    static let setTimerNote = "This form is kept until the panel closes."

    private(set) var order: [UUID] = []
    /// The most height the panel can take on the screen it opens on, if known.
    private(set) var maximumHeight: Double?
    private(set) var emptyPanel: EmptyPanel?
    /// The login whose Set Timer is open; one at a time.
    private(set) var openSetTimer: UUID?
    /// Each login's Set Timer draft, kept until Cancel, Set, or closing the panel.
    var setTimerDrafts: [UUID: SetTimerDraft] = [:]
    /// Each login's session length field text while it is edited, until the panel closes.
    var sessionLengthDrafts: [UUID: SessionLengthFieldDraft] = [:]
    private(set) var openings = 0
    private(set) var showings = 0
    private(set) var closings = 0
    @ObservationIgnored private var notificationsBanner = NotificationsBannerSighting()

    func open(order: [UUID], maximumHeight: Double?) {
        self.order = order
        self.maximumHeight = maximumHeight
        openings += 1
        notificationsBanner.panelOpened()
    }

    /// The panel is on screen and its window key.
    func didShow() {
        showings += 1
    }

    /// A new discovery read for the empty panel started, so no earlier answer shows while it runs.
    func emptyPanelReadStarted() {
        emptyPanel = nil
    }

    /// Discovery's answer for the empty panel, dropping answers for earlier openings or after close.
    func showEmptyPanel(_ emptyPanel: EmptyPanel, forOpening opening: Int) {
        guard opening == openings, closings < openings else { return }
        self.emptyPanel = emptyPanel
    }

    /// This opening read the notification permission, and the panel shows `banners`.
    func permissionRefreshed(showing banners: [Banner]) {
        notificationsBanner.permissionRefreshed(showing: banners)
    }

    /// The panel's banners changed to `banners`.
    func show(_ banners: [Banner]) {
        notificationsBanner.panelShows(banners)
    }

    /// Opens Set Timer on login `id`, with its draft from earlier in this opening, else `newDraft`.
    func openSetTimer(for id: UUID, newDraft: () -> SetTimerDraft) {
        if setTimerDrafts[id] == nil { setTimerDrafts[id] = newDraft() }
        openSetTimer = id
    }

    /// Cancel or Set on login `id`'s Set Timer: closes it and discards its draft.
    func closeSetTimer(for id: UUID) {
        setTimerDrafts[id] = nil
        if openSetTimer == id { openSetTimer = nil }
    }

    /// Returns whether the Notifications off banner was on screen during this opening, once its
    /// permission was read.
    func close() -> Bool {
        openSetTimer = nil
        setTimerDrafts = [:]
        sessionLengthDrafts = [:]
        emptyPanel = nil
        closings += 1
        return notificationsBanner.panelClosed()
    }
}

/// When the Logins view discovers logins for its empty state: once per opening, and again when the
/// last login goes while it is open.
private struct EmptyPanelTrigger: Equatable {
    let opening: Int
    let hasNoLogins: Bool
}

/// No login tracked: the system's empty state, with what discovery found once it answers,
/// Add Logins…, and optionally Import from PrinceClockIn.
private struct EmptyLoginsView: View {
    let empty: EmptyPanel?
    let importError: String?
    let defaults: PanelDefaults
    let addLogins: () -> Void
    let importFromPrinceClockIn: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            ContentUnavailableView {
                Label(EmptyPanel.title, systemImage: "person.badge.key")
            } description: {
                if let empty { Text(empty.message) }
            } actions: {
                HStack(spacing: 8) {
                    Button("Add Logins…", action: addLogins)
                        .prominent(defaults.prominent == .addLogins)
                        .returnKey(defaults.onReturn == .addLogins)
                    if empty?.offersPrinceClockInImport == true {
                        Button(EmptyPanel.importButtonTitle, action: importFromPrinceClockIn)
                            .buttonStyle(.bordered)
                    }
                }
            }
            if let importError {
                Text(importError)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct BannerView: View {
    let banner: Banner
    let perform: (BannerAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(banner.lines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
            HStack {
                Spacer()
                ForEach(banner.actions, id: \.self) { action in
                    Button(action.title) { perform(action) }
                }
            }
        }
        .font(.callout)
    }
}

private struct PresetTileView: View {
    let tile: PresetTile
    let logIn: () -> Void
    @State private var isHovered = false

    var body: some View {
        let showsHover = isHovered && tile.isEnabled
        Button(action: logIn) {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.stack")
                    .imageScale(.large)
                    .foregroundStyle(Color.secondary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tile.title)
                    Text(tile.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .truncationMode(.tail)
                Spacer(minLength: 4)
                if showsHover {
                    LogInLabel(isProminent: false)
                        .fixedSize()
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TileButtonStyle())
        .disabled(!tile.isEnabled)
        .onHover { isHovered = $0 }
        .tileFrame(tileFill(colour: nil, isHovered: showsHover))
        .help(tile.helpTag)
        .accessibilityLabel(tile.accessibilityLabel)
    }
}

private struct BatchCardView: View {
    let card: BatchCard
    let coordinator: Coordinator
    let defaults: PanelDefaults

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch card {
            case .running(let title, let progress, let instruction, let failures):
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text(progress)
                        .monospacedDigit()
                        .fixedSize()
                }
                if let failures {
                    Text(failures)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                if let instruction {
                    Text(instruction)
                        .fixedSize(horizontal: false, vertical: true)
                }
                buttons(done: nil)
            case .waitingForDone(let id, let title, let instruction):
                Text(title)
                    .font(.headline)
                Text(instruction)
                    .fixedSize(horizontal: false, vertical: true)
                buttons(done: id)
            }
        }
        .font(.callout)
    }

    private func buttons(done: UUID?) -> some View {
        HStack {
            Spacer()
            Button("Cancel All") { coordinator.cancelBatch() }
            if let done {
                Button("Done") { coordinator.confirmCustomDone(id: done) }
                    .prominent(defaults.prominent == .done(id: done))
                    .returnKey(defaults.onReturn == .done(id: done))
            }
        }
        .buttonStyle(.bordered)
    }
}
