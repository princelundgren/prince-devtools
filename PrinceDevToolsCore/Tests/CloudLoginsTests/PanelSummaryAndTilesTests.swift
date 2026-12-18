import CloudLogins
import Foundation
import Testing

@Suite("Main-panel summary, tiles, batch card, banners, presets, and empty state")
struct PanelSummaryAndTilesTests {
    private let locale = Locale(identifier: "en_US")
    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func makeLogin(
        name: String = "prod",
        kind: LoginKind = .awsSSOSession(name: "prod"),
        sessionLength: TimeInterval? = 8 * 3600,
        loginTime: Date? = nil,
        invalidatedAt: Date? = nil,
        invalidationReason: InvalidationReason? = nil,
        lastLiveCheck: LiveCheckRecord? = nil,
        lastLiveAnswer: LiveCheckRecord? = nil
    ) -> Login {
        Login(
            displayName: name,
            kind: kind,
            sessionLength: sessionLength,
            loginTime: loginTime,
            invalidatedAt: invalidatedAt,
            invalidationReason: invalidationReason,
            lastLiveCheck: lastLiveCheck,
            lastLiveAnswer: lastLiveAnswer)
    }

    // MARK: - Main-panel Logins card

    @Test func loginsCardCoversNotKnownEmptyNoTimersActiveExpiringExpiredFailedAndBatchTones() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let lead: TimeInterval = 30 * 60

        let notKnown = loginsCard(
            logins: [], isLoaded: false, now: now, leadTime: lead,
            batch: nil, runningID: nil, queuedIDs: [], failures: [:], locale: locale)
        #expect(notKnown.tone == .notKnown)
        #expect(notKnown.value == "Not known yet")
        #expect(notKnown.detail == nil)
        #expect(notKnown.accessibilityLabel == "Logins, Not known yet")

        let empty = loginsCard(
            logins: [], now: now, leadTime: lead,
            batch: nil, runningID: nil, queuedIDs: [], failures: [:], locale: locale)
        #expect(empty.tone == .info)
        #expect(empty.value == "None tracked")
        #expect(empty.detail == "Click to set up")

        let unknown1 = makeLogin(name: "dbx", kind: .databricksProfile(name: "dbx", accountLevel: false), sessionLength: nil)
        let unknown2 = makeLogin(name: "custom", kind: .custom(command: nil), sessionLength: nil)
        let noTimers = loginsCard(
            logins: [unknown1, unknown2], now: now, leadTime: lead,
            batch: nil, runningID: nil, queuedIDs: [], failures: [:], locale: locale)
        #expect(noTimers.tone == .info)
        #expect(noTimers.value == "No timers")
        #expect(noTimers.detail == "2 tracked")

        // Unknown logins do not pull .green down; stillValid counts toward active.
        let okLogin = makeLogin(name: "prod", sessionLength: 8 * 3600, loginTime: now.addingTimeInterval(-3600))
        let noExpiry = makeLogin(name: "notes", kind: .custom(command: nil), sessionLength: nil, loginTime: now.addingTimeInterval(-600))
        let stillValid = makeLogin(
            name: "ws", kind: .databricksProfile(name: "ws", accountLevel: false),
            sessionLength: 3600, loginTime: now.addingTimeInterval(-7200),
            lastLiveAnswer: LiveCheckRecord(at: now.addingTimeInterval(-60), result: .valid))
        let active = loginsCard(
            logins: [okLogin, noExpiry, stillValid, unknown1], now: now, leadTime: lead,
            batch: nil, runningID: nil, queuedIDs: [], failures: [:], locale: locale)
        #expect(active.tone == .green)
        #expect(active.value == "3 active")
        #expect(active.detail == "Next in 7h")

        // Failed non-due login turns card red.
        let failedCard = loginsCard(
            logins: [okLogin], now: now, leadTime: lead,
            batch: nil, runningID: nil, queuedIDs: [],
            failures: [okLogin.id: .timedOut], locale: locale)
        #expect(failedCard.tone == .red)
        #expect(failedCard.value == "1 failed")
        #expect(failedCard.detail == "prod")

        // Expiring login turns card yellow.
        let expiring = makeLogin(name: "staging", sessionLength: 3600, loginTime: now.addingTimeInterval(-42 * 60))
        let expiringCard = loginsCard(
            logins: [okLogin, expiring], now: now, leadTime: lead,
            batch: nil, runningID: nil, queuedIDs: [], failures: [:], locale: locale)
        #expect(expiringCard.tone == .yellow)
        #expect(expiringCard.value == "1 expiring")
        #expect(expiringCard.detail == "staging in 18m")

        // A failed expiring login is not double-counted in the trailing expiring count.
        let failedExpiringSolo = loginsCard(
            logins: [expiring], now: now, leadTime: lead,
            batch: nil, runningID: nil, queuedIDs: [],
            failures: [expiring.id: .timedOut], locale: locale)
        #expect(failedExpiringSolo.tone == .red)
        #expect(failedExpiringSolo.value == "1 failed")
        #expect(failedExpiringSolo.detail == "staging")

        let expiring2 = makeLogin(name: "qa", sessionLength: 3600, loginTime: now.addingTimeInterval(-50 * 60))
        let failedExpiringWithOther = loginsCard(
            logins: [expiring, expiring2], now: now, leadTime: lead,
            batch: nil, runningID: nil, queuedIDs: [],
            failures: [expiring.id: .timedOut], locale: locale)
        #expect(failedExpiringWithOther.tone == .red)
        #expect(failedExpiringWithOther.value == "1 failed")
        #expect(failedExpiringWithOther.detail == "staging, 1 expiring")

        // Expired + expiring turns card red with detail naming single expired + expiring count.
        let expired = makeLogin(name: "dev", sessionLength: 3600, loginTime: now.addingTimeInterval(-7200))
        let expiredCard = loginsCard(
            logins: [expired, expiring], now: now, leadTime: lead,
            batch: nil, runningID: nil, queuedIDs: [], failures: [:], locale: locale)
        #expect(expiredCard.tone == .red)
        #expect(expiredCard.value == "1 expired")
        #expect(expiredCard.detail == "dev, 1 expiring")

        // Batch running: when all due logins are running/queued, tone is .info; idle expiring -> .yellow; idle expired -> .red.
        let batch = BatchProgress(position: 1, total: 2)
        let batchAllCovered = loginsCard(
            logins: [expired, expiring], now: now, leadTime: lead,
            batch: batch, runningID: expired.id, queuedIDs: [expiring.id], failures: [:], locale: locale)
        #expect(batchAllCovered.tone == .info)
        #expect(batchAllCovered.value == "Logging in…")
        #expect(batchAllCovered.detail == "1 of 2")

        let batchIdleExpiring = loginsCard(
            logins: [expired, expiring], now: now, leadTime: lead,
            batch: batch, runningID: expired.id, queuedIDs: [], failures: [:], locale: locale)
        #expect(batchIdleExpiring.tone == .yellow)

        let batchIdleExpired = loginsCard(
            logins: [expired, expiring], now: now, leadTime: lead,
            batch: batch, runningID: expiring.id, queuedIDs: [], failures: [:], locale: locale)
        #expect(batchIdleExpired.tone == .red)

        let batchIdleFailed = loginsCard(
            logins: [okLogin, expiring], now: now, leadTime: lead,
            batch: batch, runningID: expiring.id, queuedIDs: [],
            failures: [okLogin.id: .timedOut], locale: locale)
        #expect(batchIdleFailed.tone == .red)
    }

    // MARK: - Main-panel MessageArea summary

    @Test func panelMessagesHandlesSingleAndMultipleDueTonesActionButtonAndSaveFailure() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let lead: TimeInterval = 30 * 60

        let ok = makeLogin(name: "ok", sessionLength: 8 * 3600, loginTime: now.addingTimeInterval(-60))
        #expect(cloudLoginsMessages(
            logins: [ok], now: now, leadTime: lead, runningID: nil, queuedIDs: [], saveFailure: nil, locale: locale
        ).isEmpty)

        // Single expiring login -> yellow tone, "Log In" action.
        let expiring1 = makeLogin(name: "prod", sessionLength: 3600, loginTime: now.addingTimeInterval(-42 * 60))
        let singleExpiring = cloudLoginsMessages(
            logins: [expiring1], now: now, leadTime: lead, runningID: nil, queuedIDs: [], saveFailure: nil, locale: locale)
        #expect(singleExpiring.count == 1)
        #expect(singleExpiring[0].tone == .yellow)
        #expect(singleExpiring[0].text == "prod expiring in 18m")
        #expect(singleExpiring[0].actionTitle == "Log In")
        #expect(singleExpiring[0].actionLoginIDs == [expiring1.id])

        // When the only due login is running, actionTitle is nil (button hidden when N == 0).
        let singleRunning = cloudLoginsMessages(
            logins: [expiring1], now: now, leadTime: lead, runningID: expiring1.id, queuedIDs: [], saveFailure: nil, locale: locale)
        #expect(singleRunning.count == 1)
        #expect(singleRunning[0].actionTitle == nil)
        #expect(singleRunning[0].actionLoginIDs.isEmpty)

        // Single logged-out login -> red tone, "<name> logged out".
        let loggedOut = makeLogin(
            name: "aws", sessionLength: 3600, loginTime: now.addingTimeInterval(-100),
            invalidatedAt: now.addingTimeInterval(-10), invalidationReason: .loggedOut)
        let singleLoggedOut = cloudLoginsMessages(
            logins: [loggedOut], now: now, leadTime: lead, runningID: nil, queuedIDs: [], saveFailure: nil, locale: locale)
        #expect(singleLoggedOut[0].tone == .red)
        #expect(singleLoggedOut[0].text == "aws logged out")

        // Mixed expired + expiring + save failure -> due summary first (.red, "Log In to 2 Due"), save failed second (.red).
        let mixed = cloudLoginsMessages(
            logins: [loggedOut, expiring1], now: now, leadTime: lead,
            runningID: nil, queuedIDs: [], saveFailure: "Disk full", locale: locale)
        #expect(mixed.count == 2)
        #expect(mixed[0].id == CloudLoginsMessage.dueID)
        #expect(mixed[0].tone == .red)
        #expect(mixed[0].text == "1 expired, 1 expiring")
        #expect(mixed[0].actionTitle == "Log In to 2 Due")
        #expect(mixed[0].actionLoginIDs == [loggedOut.id, expiring1.id])
        #expect(mixed[1].id == CloudLoginsMessage.saveFailedID)
        #expect(mixed[1].tone == .red)
        #expect(mixed[1].text == "Couldn't save cloud logins")
        #expect(mixed[1].detail == "Changes will be lost when PrinceDevTools quits.")
        #expect(mixed[1].actionTitle == nil)

        // Two expiring logins -> yellow tone, "2 cloud logins expiring".
        let expiring2 = makeLogin(name: "qa", sessionLength: 3600, loginTime: now.addingTimeInterval(-50 * 60))
        let twoExpiring = cloudLoginsMessages(
            logins: [expiring1, expiring2], now: now, leadTime: lead,
            runningID: expiring1.id, queuedIDs: [], saveFailure: nil, locale: locale)
        #expect(twoExpiring[0].tone == .yellow)
        #expect(twoExpiring[0].text == "2 cloud logins expiring")
        #expect(twoExpiring[0].actionTitle == "Log In")
        #expect(twoExpiring[0].actionLoginIDs == [expiring2.id])

        // Unreadable state file that couldn't be set aside -> red message explaining saves are disabled.
        let stateFile = URL(fileURLWithPath: "/tmp/cloud-logins.json")
        let notSetAsideMessages = cloudLoginsMessages(
            logins: [], now: now, leadTime: lead, runningID: nil, queuedIDs: [], saveFailure: nil,
            loadNotice: .notSetAside(file: stateFile), locale: locale)
        #expect(notSetAsideMessages.count == 1)
        #expect(notSetAsideMessages[0].id == CloudLoginsMessage.unreadableStateID)
        #expect(notSetAsideMessages[0].tone == .red)
        #expect(notSetAsideMessages[0].text == "Couldn't read cloud logins")
        #expect(notSetAsideMessages[0].detail == "Couldn't set the file aside; changes won't be saved in this session.")

        // A file that WAS set aside does not raise a main-panel red attention message.
        #expect(cloudLoginsMessages(
            logins: [], now: now, leadTime: lead, runningID: nil, queuedIDs: [], saveFailure: nil,
            loadNotice: .setAside(backup: stateFile), locale: locale).isEmpty)
    }

    // MARK: - Tiles

    @Test func tilePresentationCoversStatesEscapedApprovalSetTimerAndVoiceOver() {
        let now = utcCalendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 14, minute: 30))!
        let lead: TimeInterval = 30 * 60

        // Unapproved custom command escapes Cc/Cf characters and keeps Set Timer enabled.
        let sneaky = makeLogin(name: "deploy", kind: .custom(command: "echo hi\u{202E}bad\u{0007}\nline2"), sessionLength: 3600)
        let approvalTile = tilePresentation(
            for: sneaky, now: now, leadTime: lead,
            facts: TileFacts(activity: .idle, isAwaitingApproval: true),
            locale: locale, calendar: utcCalendar)
        #expect(approvalTile.canSetTimer)
        #expect(approvalTile.setTimerAccessibilityLabel == "Set timer for deploy")
        #expect(!approvalTile.clickLogsIn)
        #expect(approvalTile.trailing == .stateWord("Not yet approved"))
        #expect(approvalTile.detail == .notYetApproved(command: "echo hi\\u{202E}bad\\u{0007}\nline2"))

        // Running/queued disables Set Timer.
        let runningTile = tilePresentation(
            for: sneaky, now: now, leadTime: lead,
            facts: TileFacts(activity: .running),
            locale: locale, calendar: utcCalendar)
        #expect(!runningTile.canSetTimer)
        #expect(runningTile.symbol == .progress)
        #expect(runningTile.colour == .running)
        #expect(runningTile.trailing == .stateWord("Logging in"))

        // Terminal Automation denied sets offersAutomationSettings = true.
        let failedTile = tilePresentation(
            for: sneaky, now: now, leadTime: lead,
            facts: TileFacts(failure: .terminalNotPermitted),
            locale: locale, calendar: utcCalendar)
        #expect(failedTile.canSetTimer)
        #expect(failedTile.detail == .failed(
            message: LoginFailure.terminalNotPermitted.message, offersAutomationSettings: true))

        // Possible login on wake adds ", while this Mac slept".
        let possibleAt = utcCalendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 13, minute: 0))!
        let aws = makeLogin(name: "prod", sessionLength: 8 * 3600)
        let wakeTile = tilePresentation(
            for: aws, now: now, leadTime: lead,
            facts: TileFacts(possibleLoginAt: possibleAt, isPossibleLoginFoundOnWake: true),
            locale: locale, calendar: utcCalendar)
        if case .possibleLogin(let question, let confirmTitle) = wakeTile.detail {
            #expect(question.contains("while this Mac slept"))
            #expect(question.hasSuffix("Was that you?"))
            #expect(confirmTitle.hasPrefix("Mark as Logged In at "))
        } else {
            Issue.record("Expected .possibleLogin detail")
        }

        // Databricks logged in with no session length shows needsSessionLength; gcloud does not.
        let dbxNoLen = makeLogin(
            name: "ws", kind: .databricksProfile(name: "ws", accountLevel: false),
            sessionLength: nil, loginTime: now.addingTimeInterval(-60))
        let dbxTile = tilePresentation(
            for: dbxNoLen, now: now, leadTime: lead, facts: TileFacts(), locale: locale, calendar: utcCalendar)
        #expect(dbxTile.detail == .needsSessionLength(prompt: "Choose a session length"))

        let gcloudNoLen = makeLogin(
            name: "me@example.com", kind: .gcloudAccount(account: "me@example.com"),
            sessionLength: nil, loginTime: now.addingTimeInterval(-60))
        let gcloudTile = tilePresentation(
            for: gcloudNoLen, now: now, leadTime: lead, facts: TileFacts(), locale: locale, calendar: utcCalendar)
        #expect(gcloudTile.detail == nil)
        #expect(gcloudTile.trailing == .stateWord("Logged in"))

        // Still valid uses liveCheckText and CLI-specific wording.
        let azStillValid = makeLogin(
            name: "corp", kind: .azureTenant(user: "u@example.com", tenant: "example.com"),
            sessionLength: 3600, loginTime: now.addingTimeInterval(-7200),
            lastLiveAnswer: LiveCheckRecord(at: now.addingTimeInterval(-60), result: .valid))
        let azTile = tilePresentation(
            for: azStillValid, now: now, leadTime: lead, facts: TileFacts(), locale: locale, calendar: utcCalendar)
        #expect(!azTile.isDue)
        #expect(azTile.trailing == .stateWord("Still valid"))
        if case .stillValid(let message) = azTile.detail {
            #expect(message.contains("1-hour timer"))
            #expect(message.contains("the Azure CLI"))
        } else {
            Issue.record("Expected .stillValid detail")
        }
    }

    // MARK: - BatchCard, Banners, PresetTile, EmptyPanel

    @Test func batchCardAndBannersAndPresetTileAndEmptyPanel() {
        let aws = makeLogin(name: "prod", kind: .awsSSOSession(name: "prod"))
        let custom = makeLogin(name: "vpn", kind: .custom(command: "vpn-connect"))
        let customNoCmd = makeLogin(name: "manual", kind: .custom(command: nil))
        let progress = BatchProgress(position: 1, total: 2)

        let runningCard = batchCard(
            batch: progress, running: aws, next: custom,
            outcomes: [.failed(id: UUID(), reason: .timedOut)],
            waitingForDone: nil)
        #expect(runningCard == .running(
            title: "Logging in to prod",
            progress: "1 of 2",
            instruction: "Finish in your browser. Next: vpn",
            failures: "1 failed"))

        let waitingTerminal = batchCard(
            batch: progress, running: custom, next: nil, outcomes: [], waitingForDone: custom)
        #expect(waitingTerminal == .waitingForDone(
            id: custom.id, title: "vpn is waiting for you",
            instruction: "Finish the login in Terminal, then click Done."))

        let waitingManual = batchCard(
            batch: progress, running: customNoCmd, next: nil, outcomes: [], waitingForDone: customNoCmd)
        #expect(waitingManual == .waitingForDone(
            id: customNoCmd.id, title: "manual is waiting for you",
            instruction: "Log in your own way, then click Done."))

        // Banners: capped to 2, highest priority first, PrinceDevTools wording.
        let backup = URL(fileURLWithPath: "/tmp/backup.json")
        let two = panelBanners(
            loadNotice: .setAside(backup: backup), saveFailure: "No space",
            notificationsAreOff: true, isNotificationsBannerDismissed: false)
        #expect(two == [.stateSetAside(backup: backup), .saveFailed(reason: "No space")])
        #expect(two[0].lines[0].contains("PrinceDevTools"))
        #expect(two[1].lines[2].contains("PrinceDevTools"))

        let unreadable = URL(fileURLWithPath: "/tmp/cloud-logins.json")
        let notSetAside = panelBanners(
            loadNotice: .notSetAside(file: unreadable), saveFailure: nil,
            notificationsAreOff: false, isNotificationsBannerDismissed: false)
        #expect(notSetAside == [.stateNotSetAside(file: unreadable)])
        #expect(notSetAside[0].actions == [.showInFinder])
        #expect(notSetAside[0].lines[0].contains("PrinceDevTools"))
        #expect(notSetAside[0].lines[1].contains("overwritten"))

        // NotificationsBannerSighting only counts after permissionRefreshed.
        var sighting = NotificationsBannerSighting()
        sighting.panelOpened()
        sighting.panelShows([.notificationsOff])
        let closedBeforeRefresh = sighting.panelClosed()
        #expect(!closedBeforeRefresh)
        sighting.panelOpened()
        sighting.permissionRefreshed(showing: [.notificationsOff])
        let closedAfterRefresh = sighting.panelClosed()
        #expect(closedAfterRefresh)
        #expect(!notificationsBannerStaysDismissed(true, notificationsAreOff: false))
        #expect(notificationsBannerStaysDismissed(true, notificationsAreOff: true))

        // PresetTile: empty vs populated.
        let emptyPreset = presetTile(for: Preset(name: "Morning", loginIDs: []), logins: [], locale: locale)
        #expect(!emptyPreset.isEnabled)
        #expect(emptyPreset.subtitle == "No logins")
        #expect(emptyPreset.helpTag == "Add logins to it in Settings → Cloud Logins → Presets.")

        let populatedPreset = presetTile(
            for: Preset(name: "Morning", loginIDs: [aws.id, custom.id]), logins: [aws, custom], locale: locale)
        #expect(populatedPreset.isEnabled)
        #expect(populatedPreset.helpTag == "Logs in to prod and vpn")

        // EmptyPanel: discovery counts.
        let emptyNone = emptyPanel(
            aws: [], databricks: [], gcloud: [], azure: [], locale: locale)
        #expect(emptyNone.message.contains("No AWS SSO sessions"))

        let emptyFound = emptyPanel(
            aws: ["prod", "dev"],
            databricks: [DatabricksProfile(name: "ws", accountLevel: false)],
            gcloud: [],
            azure: [],
            locale: locale)
        #expect(emptyFound.message == "Found 2 AWS SSO sessions and 1 Databricks profile in your config files.")
    }
}
