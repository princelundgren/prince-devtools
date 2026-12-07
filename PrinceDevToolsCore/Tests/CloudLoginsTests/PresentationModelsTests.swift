import CloudLogins
import Foundation
import Testing

@Suite("Settings, SetTimer, ListOrder, ProminentAction, PanelKeys, PanelListHeights, and RightClickMenu")
struct PresentationModelsTests {
    private let locale = Locale(identifier: "en_US")
    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    @Test func addLoginsMenuDraftAndRemoveConfirmation() {
        #expect(addMenu(found: nil) == [.customLogin])
        let emptyDiscovered = DiscoveredLogins(aws: [], databricks: [], gcloud: [], azure: [])
        #expect(addMenu(found: emptyDiscovered).count == 2)

        let discovered = DiscoveredLogins(
            aws: ["prod"],
            databricks: [
                DatabricksProfile(name: "acct", accountLevel: true),
                DatabricksProfile(name: "ws", accountLevel: false),
            ],
            gcloud: ["dev@example.com"],
            azure: [AzureTenant(
                account: AzureAccount(user: "u@example.com", tenant: "example.com"),
                displayName: "example.com")])
        let single = DiscoveredLogins(aws: ["prod"], databricks: [], gcloud: [], azure: [])
        #expect(addMenu(found: single).map(\.title) == [
            "Found in your config files", "prod", "Custom Login…",
        ])

        let items = addMenu(found: discovered)
        // Workspaces come before account profiles; multiple found adds an Add All item first.
        #expect(items.map(\.title) == [
            "Found in your config files", "Add All 5 Found", "prod", "ws", "acct", "dev@example.com", "example.com",
            "Custom Login…",
        ])
        let expectedCandidates: [AddLoginCandidate] = [
            .awsSSOSession(name: "prod"),
            .databricksProfile(DatabricksProfile(name: "ws", accountLevel: false)),
            .databricksProfile(DatabricksProfile(name: "acct", accountLevel: true)),
            .gcloudAccount(account: "dev@example.com"),
            .azureTenant(AzureTenant(
                account: AzureAccount(user: "u@example.com", tenant: "example.com"),
                displayName: "example.com")),
        ]
        #expect(items[1] == .addAll(expectedCandidates))

        var draft = NewCustomLoginDraft()
        #expect(draft.check(locale: locale) == .needsName)
        #expect(draft.noCommandNote != nil)

        draft.name = "  VPN  "
        draft.command = "  vpn up  "
        draft.sessionLength = .custom
        draft.customHours = ""
        #expect(draft.check(locale: locale) == .refused(.notANumberOfHours))
        #expect(draft.noCommandNote == nil)

        draft.customHours = "4"
        if case .ready(let login) = draft.check(locale: locale) {
            #expect(login.displayName == "VPN")
            #expect(login.kind == .custom(command: "vpn up"))
            #expect(login.sessionLength == TimeInterval(4 * 3600))
        } else {
            Issue.record("Expected .ready")
        }

        let login = Login(displayName: "vpn", kind: .custom(command: nil))
        let p1 = Preset(name: "Morning", loginIDs: [login.id])
        let p2 = Preset(name: "Evening", loginIDs: [login.id])
        #expect(removeLoginConfirmation(for: login, presets: [], locale: locale) == nil)
        let confirm = removeLoginConfirmation(for: login, presets: [p1, p2], locale: locale)
        #expect(confirm?.title == "Remove vpn?")
        #expect(confirm?.message == "It also leaves the presets Morning and Evening.")
    }

    @Test func setTimerAndSessionLengthText() throws {
        let now = utcCalendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 10, minute: 0))!
        #expect(try sessionLength(fieldText: "", locale: locale) == nil)
        #expect(try sessionLength(fieldText: "1.5", locale: locale) == 5400)
        #expect(sessionLengthHoursText(5400, locale: locale) == "1.5")
        #expect(throws: SessionLengthRefusal.tooShort) {
            try sessionLength(fieldText: "0.01", locale: locale)
        }
        #expect(throws: SessionLengthRefusal.tooLong) {
            try sessionLength(fieldText: "99999", locale: locale)
        }
        #expect(throws: SessionLengthRefusal.notANumberOfHours) {
            try sessionLength(fieldText: "1e308", locale: locale)
        }

        let login = Login(displayName: "prod", kind: .awsSSOSession(name: "prod"), sessionLength: 5 * 3600)
        var draft = SetTimerDraft(for: login, now: now, locale: locale)
        #expect(draft.sessionLength == .custom)
        #expect(draft.customHours == "5")
        let check = draft.check(now: now, locale: locale)
        if case .ready(let setting) = check {
            #expect(setting.sessionLength == 5 * 3600)
            #expect(setting.expiry == now.addingTimeInterval(3600))
        } else {
            Issue.record("Expected .ready, got \(check)")
        }
        let caption = setTimerCaption(for: check, now: now, locale: locale, calendar: utcCalendar)
        #expect(caption?.hasPrefix("Expires at ") == true)

        draft.sessionLength = .noTimer
        #expect(draft.check(now: now, locale: locale) == .noSessionLength)
        #expect(setTimerCaption(for: .noSessionLength, now: now, locale: locale, calendar: utcCalendar) == "Choose a session length")
    }

    @Test func loginSettingsAndSettingsText() {
        let now = utcCalendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 14, minute: 0))!
        let home = URL(fileURLWithPath: "/Users/example")
        let paths = ConfigPaths(
            awsConfig: home.appendingPathComponent(".aws/config"),
            databricksConfig: home.appendingPathComponent(".databrickscfg"),
            gcloudConfig: home.appendingPathComponent(".config/gcloud"),
            azureConfig: home.appendingPathComponent(".azure"))

        let dbxAccount = Login(
            displayName: "acct", kind: .databricksProfile(name: "acct", accountLevel: true), sessionLength: 72 * 3600)
        #expect(loginKindSymbolName(dbxAccount.kind) == "square.stack.3d.up")
        #expect(loginRowSubtitle(for: dbxAccount, now: now, locale: locale, calendar: utcCalendar)
            == "Databricks account profile · 3-day session · Not checked")

        let form = loginSettingsForm(
            for: dbxAccount, paths: paths, home: home, now: now, locale: locale, calendar: utcCalendar)
        #expect(form.nameNote == "Only changes the name in PrinceDevTools, not in your config.")
        #expect(form.source?.note == "In ~/.databrickscfg.")
        #expect(form.lastCheck?.text == "Not checked")
        #expect(sessionLengthNote(for: dbxAccount.kind, choice: .noTimer).contains("PrinceDevTools"))
        #expect(sessionLengthNote(for: dbxAccount.kind, choice: .noTimer).contains("With No timer"))

        #expect(newPresetName(existingNames: ["New preset", "New preset 2"]) == "New preset 3")
        #expect(presetLoginCount(0) == "No logins")
        #expect(presetLoginCount(1) == "1 login")
        #expect(presetLoginCount(3) == "3 logins")
        #expect(durationOptions(listedLoginTimeouts, showing: 20 * 60) == [2, 5, 10, 15, 20].map { $0 * 60 })
        #expect(notificationsSetting(areOff: true).state == "Off")
        #expect(notificationsSetting(areOff: false).state == "On")
    }

    @Test func listOrderProminentActionPanelKeysHeightsAndRightClickMenu() {
        let a = UUID(), b = UUID(), c = UUID()
        var order = ListOrder([a, b, c])
        order.move(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(order.ids == [c, a, b])
        order.add(c)
        #expect(order.ids == [c, a, b])
        order.remove(a)
        #expect(order.ids == [c, b])

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let expiredLogin = Login(
            id: a, displayName: "dev", kind: .awsSSOSession(name: "dev"),
            sessionLength: 3600, loginTime: now.addingTimeInterval(-7200))
        let dueTile = tilePresentation(
            for: expiredLogin, now: now, leadTime: 1800, facts: TileFacts(), locale: locale, calendar: utcCalendar)
        let failedDueTile = tilePresentation(
            for: expiredLogin, now: now, leadTime: 1800,
            facts: TileFacts(failure: .timedOut), locale: locale, calendar: utcCalendar)

        // Priority: openSetTimer > waitingForDone > logInToDue > due Log In / Try Again > addLogins.
        #expect(prominentAction(
            openSetTimer: a, waitingForDone: b, tiles: [dueTile], showsLogInToDue: true, isBatchRunning: false
        ) == .set(id: a))
        #expect(prominentAction(
            openSetTimer: nil, waitingForDone: b, tiles: [dueTile], showsLogInToDue: true, isBatchRunning: true
        ) == .done(id: b))
        #expect(prominentAction(
            openSetTimer: nil, waitingForDone: nil, tiles: [dueTile], showsLogInToDue: true, isBatchRunning: false
        ) == .logInToDue)
        #expect(prominentAction(
            openSetTimer: nil, waitingForDone: nil, tiles: [failedDueTile], showsLogInToDue: false, isBatchRunning: true
        ) == nil)
        #expect(prominentAction(
            openSetTimer: nil, waitingForDone: nil, tiles: [failedDueTile], showsLogInToDue: false, isBatchRunning: false
        ) == .tryAgain(id: a))
        #expect(prominentAction(
            openSetTimer: nil, waitingForDone: nil, tiles: [], showsLogInToDue: false, isBatchRunning: false
        ) == .addLogins)

        // PanelKeys & Escape.
        let ctx = PanelKeyContext(
            prominent: .logIn(id: a), isEditingText: false, tiles: [a, b], focusedTile: a)
        #expect(panelKeyResponse(to: .returnKey, in: ctx) == .perform(.logIn(id: a)))
        #expect(panelKeyResponse(to: .moveDown, in: ctx) == .focusTile(b))
        #expect(panelKeyResponse(to: .moveUp, in: ctx) == .passThrough)
        var editingCtx = ctx
        editingCtx.isEditingText = true
        #expect(panelKeyResponse(to: .returnKey, in: editingCtx) == .passThrough)
        #expect(escapeResponse(openSetTimer: a, tiles: [a, b]) == .cancelSetTimer(id: a))
        #expect(escapeResponse(openSetTimer: c, tiles: [a, b]) == .closePanel)

        // PanelListHeights: 9 logins -> 8 full + 8 gaps + half of 9th; short room preserves 3.5 presets.
        let full = panelListHeights(
            loginTiles: Array(repeating: 40, count: 9),
            presetTiles: Array(repeating: 30, count: 6),
            spacing: 6, room: nil)
        #expect(full.logins == 8 * 40 + 7 * 6 + 6 + 20)
        #expect(full.presets == 5 * 30 + 4 * 6 + 6 + 15)

        let tight = panelListHeights(
            loginTiles: Array(repeating: 40, count: 9),
            presetTiles: Array(repeating: 30, count: 6),
            spacing: 6, room: 200)
        let presetsFloor = 3 * 30.0 + 2 * 6.0 + 6.0 + 15.0 // 123
        #expect(tight.presets == presetsFloor)
        #expect(tight.logins == 200 - presetsFloor)

        // RightClickMenu: 0 hides Log In, 1 shows "Log In", 2+ shows "Log In to N Due"; no Report Issue.
        #expect(!showsLogInToDue(actionableDueCount: 0))
        #expect(!showsLogInToDue(actionableDueCount: 1))
        #expect(showsLogInToDue(actionableDueCount: 2))

        let menu0 = rightClickMenu(actionableDueCount: 0, updateVersion: nil, isRelaunchPostponed: false)
        #expect(menu0 == [.settings, .separator, .checkForUpdates, .separator, .quit])
        #expect(menu0.last?.title == "Quit PrinceDevTools")

        let menu1 = rightClickMenu(actionableDueCount: 1, updateVersion: "1.2.0", isRelaunchPostponed: false)
        #expect(menu1.first == .logInToDue(count: 1))
        #expect(menu1.first?.title == "Log In")
        #expect(menu1.contains(.installUpdate(version: "1.2.0")))

        let menu3Postponed = rightClickMenu(actionableDueCount: 3, updateVersion: "1.2.0", isRelaunchPostponed: true)
        #expect(menu3Postponed.first?.title == "Log In to 3 Due")
        #expect(!menu3Postponed.contains(.installUpdate(version: "1.2.0")))
    }
}
