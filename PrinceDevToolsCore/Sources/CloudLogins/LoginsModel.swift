import Foundation

/// An AWS cache rewrite that could be a login or a renewal.
public struct PossibleLogin: Equatable, Sendable {
    public var time: Date
    public var isFoundOnWake: Bool

    public init(time: Date, isFoundOnWake: Bool) {
        self.time = time
        self.isFoundOnWake = isFoundOnWake
    }
}

/// The stored state plus transient in-memory state, updated one event at a time without I/O or
/// reading a clock directly.
public struct LoginsModel: Equatable, Sendable {
    public var state: CloudLoginsState
    /// AWS logins whose cache rewrite could be a login or a renewal.
    public var possibleLogins: [UUID: PossibleLogin] = [:]

    public init(state: CloudLoginsState) {
        self.state = state
    }

    /// A login that succeeded sets its login time. A failure or skip leaves the timer as it was.
    public mutating func apply(_ event: QueueEvent) {
        guard case .succeeded(let id, let time) = event else { return }
        changeLoginTime(of: id) { $0.loginTime = time.wholeSeconds }
    }

    /// Records what the AWS cache file showed for login `id`. A logout counts from `now`.
    public mutating func apply(
        _ observation: AWSCacheObservation,
        login id: UUID,
        now: Date,
        isFirstCheckAfterWake: Bool = false
    ) {
        switch observation {
        case .newLogin(let time):
            changeLoginTime(of: id) { $0.loginTime = time.wholeSeconds }
        case .possibleLogin(let time):
            guard index(of: id) != nil else { return }
            possibleLogins[id] = PossibleLogin(time: time.wholeSeconds, isFoundOnWake: isFirstCheckAfterWake)
        case .loggedOut:
            invalidate(id, at: now, reason: .loggedOut)
        case .noChange, .renewed:
            break
        }
    }

    /// Records what gcloud's credential store or the Azure CLI's profile showed for login `id`.
    public mutating func apply(_ observation: GcloudObservation, login id: UUID, now: Date) {
        switch observation {
        case .newLogin(let time):
            changeLoginTime(of: id) { $0.loginTime = time.wholeSeconds }
        case .loggedOut:
            invalidate(id, at: now, reason: .loggedOut)
        case .noChange:
            break
        }
    }

    /// The user's **Mark as Logged In** answering "Its login changed at <time>. Was that you?".
    public mutating func confirmPossibleLogin(id: UUID) {
        guard let possibleLogin = possibleLogins[id] else { return }
        setLoginTime(id: id, at: possibleLogin.time)
    }

    /// Records a Databricks, gcloud or Azure live check made at `now`. Invalid invalidates the
    /// login; valid after being invalidated records a new login at `now`.
    public mutating func apply(_ result: LiveCheckResult, login id: UUID, now: Date) {
        guard let index = index(of: id) else { return }
        let record = LiveCheckRecord(at: now, result: result)
        switch result {
        case .invalid:
            invalidate(id, at: now, reason: .foundInvalid)
        case .valid where isInvalidated(state.logins[index]):
            changeLoginTime(of: id) { $0.loginTime = now.wholeSeconds }
        case .valid, .couldntCheck:
            break
        }
        state.logins[index].lastLiveCheck = record
        if result != .couldntCheck {
            state.logins[index].lastLiveAnswer = record
        }
    }

    /// The logins due an expiry notification at `now`, in stored order, each marked as notified for
    /// its current expiry so a relaunch doesn't notify twice. Returns `[]` outside working hours.
    public mutating func takeExpiryNotifications(now: Date, calendar: Calendar) -> [UUID] {
        guard state.settings.workingHours.allowsNotifying(at: now, calendar: calendar) else { return [] }
        let due = expiryNotificationsDue(state.logins, now: now, leadTime: state.settings.notificationLeadTime)
        for login in due {
            guard let idx = index(of: login.id) else { continue }
            state.logins[idx].notifiedForExpiry = expiry(of: state.logins[idx])
        }
        return due.map(\.id)
    }

    /// The Databricks workspace, gcloud and Azure logins among `ids`, in the order of `ids`.
    public func checkedLogins(among ids: [UUID]) -> [Login] {
        trackedLogins(ids).filter { $0.kind.isCheckable }
    }

    /// Every tracked Databricks workspace, gcloud and Azure login, for **Check Now**.
    public func checkNowTargets() -> [Login] {
        state.logins.filter { $0.kind.isCheckable }
    }

    /// The logins due at `now`, in stored order.
    public func dueLogins(now: Date) -> [Login] {
        state.logins.filter { isDue($0, now: now, leadTime: state.settings.notificationLeadTime) }
    }

    public mutating func setLoginOrder(_ ids: [UUID]) {
        state.logins = ordered(state.logins, by: ids)
    }

    public mutating func setPresetOrder(_ ids: [UUID]) {
        state.presets = ordered(state.presets, by: ids)
    }

    public func logins(inOrder ids: [UUID]) -> [Login] {
        let placed = Set(ids)
        return trackedLogins(ids) + state.logins.filter { !placed.contains($0.id) }
    }

    public func logins(in preset: Preset) -> [Login] {
        trackedLogins(preset.loginIDs)
    }

    public mutating func removeLogin(id: UUID) {
        state.logins.removeAll { $0.id == id }
        for idx in state.presets.indices {
            state.presets[idx].loginIDs.removeAll { $0 == id }
        }
        possibleLogins[id] = nil
    }

    public mutating func setLoginTime(id: UUID, at time: Date) {
        changeLoginTime(of: id) { login in
            login.loginTime = time.wholeSeconds
            login.invalidatedAt = nil
            login.invalidationReason = nil
        }
    }

    public mutating func setTimer(id: UUID, _ entry: TimerEntry, now: Date) throws(TimerError) {
        let setting = try timerSetting(for: entry, now: now)
        guard let idx = index(of: id) else { return }
        state.logins[idx].sessionLength = setting.sessionLength
        setLoginTime(id: id, at: setting.loginTime)
    }

    private mutating func changeLoginTime(of id: UUID, _ change: (inout Login) -> Void) {
        guard let idx = index(of: id) else { return }
        change(&state.logins[idx])
        state.logins[idx].invalidatedAt = nil
        state.logins[idx].invalidationReason = nil
        possibleLogins[id] = nil
    }

    private mutating func invalidate(_ id: UUID, at now: Date, reason: InvalidationReason) {
        guard let idx = index(of: id) else { return }
        state.logins[idx].invalidatedAt = now.wholeSeconds
        state.logins[idx].invalidationReason = reason
        possibleLogins[id] = nil
    }

    private func index(of id: UUID) -> Int? {
        state.logins.firstIndex { $0.id == id }
    }

    private func trackedLogins(_ ids: [UUID]) -> [Login] {
        ids.compactMap { id in index(of: id).map { state.logins[$0] } }
    }
}

private func ordered<Item: Identifiable>(_ items: [Item], by ids: [UUID]) -> [Item] where Item.ID == UUID {
    let rank = Dictionary(ids.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
    return items.sorted { rank[$0.id, default: .max] < rank[$1.id, default: .max] }
}

extension LoginKind {
    var isCheckable: Bool {
        switch self {
        case .databricksProfile(_, accountLevel: false), .gcloudAccount, .azureTenant: true
        case .databricksProfile, .awsSSOSession, .custom: false
        }
    }
}
