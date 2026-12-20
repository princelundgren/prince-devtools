import Foundation
import Testing
@testable import SessionRestore

@Suite("SessionSnapshotStore")
struct SessionSnapshotStoreTests {
    @Test func partialPostRebootScanMergesIntoSavedSnapshotAndUpdatesRestoredMetadata() {
        let (dir, url) = makeTempSnapshotURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sA = makeSession("1", agent: .claude, title: "Old A", handle: "o1")
        let sB = makeSession("2", agent: .kiro, title: "B", handle: "o2")
        let sC = makeSession("3", agent: .antigravity, title: "C", handle: "t1")
        let sD = makeSession("4", agent: .claude, title: "D", handle: "t2")
        let sE = makeSession("5", agent: .kiro, title: "E", handle: "o3")

        let beforeReboot = SessionSnapshotStore(fileURL: url, bootID: "boot-1")
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        beforeReboot.recordSnapshot(sessions: [sA, sB, sC, sD, sE], now: t1)

        let afterReboot = SessionSnapshotStore(fileURL: url, bootID: "boot-2")
        let restoredA = makeSession("1", agent: .claude, title: "Restored A", handle: "o9")
        let t2 = Date(timeIntervalSince1970: 1_700_001_000)
        let merged = afterReboot.recordSnapshot(sessions: [restoredA], now: t2)

        #expect(merged?.savedAt == t2)
        #expect(merged?.bootID == "boot-2")
        #expect(merged?.sessions == [restoredA, sB, sC, sD, sE])
        #expect(merged?.pendingPriorBootIDs == [sB.id, sC.id, sD.id, sE.id])
        #expect(afterReboot.load() == merged)
    }

    @Test func freshPostRebootSessionMergesAlongsideAllPriorBootSessions() {
        let (dir, url) = makeTempSnapshotURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let prior = [
            makeSession("1", agent: .claude, title: "A", handle: "o1"),
            makeSession("2", agent: .kiro, title: "B", handle: "o2"),
            makeSession("3", agent: .antigravity, title: "C", handle: "t1"),
            makeSession("4", agent: .claude, title: "D", handle: "t2"),
            makeSession("5", agent: .kiro, title: "E", handle: "o3"),
        ]
        let fresh = makeSession("6", agent: .claude, title: "F", handle: "o4")

        SessionSnapshotStore(fileURL: url, bootID: "boot-1")
            .recordSnapshot(sessions: prior, now: Date(timeIntervalSince1970: 1_700_000_000))

        let afterReboot = SessionSnapshotStore(fileURL: url, bootID: "boot-2")
        let merged = afterReboot.recordSnapshot(
            sessions: [fresh],
            now: Date(timeIntervalSince1970: 1_700_001_000))

        #expect(merged?.bootID == "boot-2")
        #expect(merged?.sessions == prior + [fresh])
        #expect(merged?.pendingPriorBootIDs == prior.map(\.id))
    }

    @Test func closingPostRebootSessionDropsItWhileKeepingUnrestoredPriorBootSessions() {
        let (dir, url) = makeTempSnapshotURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sA = makeSession("1", agent: .claude, title: "A", handle: "o1")
        let sB = makeSession("2", agent: .kiro, title: "B", handle: "o2")
        let sC = makeSession("3", agent: .antigravity, title: "C", handle: "t1")
        let sF = makeSession("6", agent: .claude, title: "F", handle: "o4")
        let sG = makeSession("7", agent: .kiro, title: "G", handle: "o5")

        SessionSnapshotStore(fileURL: url, bootID: "boot-1")
            .recordSnapshot(sessions: [sA, sB, sC], now: Date(timeIntervalSince1970: 1_700_000_000))

        let afterReboot = SessionSnapshotStore(fileURL: url, bootID: "boot-2")
        let restoredA = makeSession("1", agent: .claude, title: "A live", handle: "o10")
        afterReboot.recordSnapshot(
            sessions: [restoredA, sF],
            now: Date(timeIntervalSince1970: 1_700_001_000))

        // Both the new post-reboot session F and the already-restored session A are closed;
        // B and C have still never been seen live on boot-2 and must stay protected.
        let next = afterReboot.recordSnapshot(
            sessions: [sG],
            now: Date(timeIntervalSince1970: 1_700_002_000))

        #expect(next?.bootID == "boot-2")
        #expect(next?.sessions == [sB, sC, sG])
        #expect(next?.pendingPriorBootIDs == [sB.id, sC.id])
    }

    @Test func sameBootReplaceResumesOnceAllPriorBootSessionsAreLive() {
        let (dir, url) = makeTempSnapshotURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sA = makeSession("1", agent: .claude, title: "A", handle: "o1")
        let sB = makeSession("2", agent: .kiro, title: "B", handle: "o2")
        let sC = makeSession("3", agent: .antigravity, title: "C", handle: "t1")

        SessionSnapshotStore(fileURL: url, bootID: "boot-1")
            .recordSnapshot(sessions: [sA, sB], now: Date(timeIntervalSince1970: 1_700_000_000))

        let afterReboot = SessionSnapshotStore(fileURL: url, bootID: "boot-2")
        let step1 = afterReboot.recordSnapshot(
            sessions: [sC],
            now: Date(timeIntervalSince1970: 1_700_001_000))
        #expect(step1?.pendingPriorBootIDs == [sA.id, sB.id])

        // Once both A and B are live, pendingPriorBootIDs clears.
        let step2 = afterReboot.recordSnapshot(
            sessions: [sA, sB, sC],
            now: Date(timeIntervalSince1970: 1_700_002_000))
        #expect(step2?.sessions == [sA, sB, sC])
        #expect(step2?.pendingPriorBootIDs == nil)

        // Closing C now drops it normally without accumulating.
        let step3 = afterReboot.recordSnapshot(
            sessions: [sA, sB],
            now: Date(timeIntervalSince1970: 1_700_003_000))
        #expect(step3?.sessions == [sA, sB])
        #expect(step3?.pendingPriorBootIDs == nil)
    }

    @Test func sameBootAutomaticSnapshotReplacesNormallyWithoutAccumulation() {
        let (dir, url) = makeTempSnapshotURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sA = makeSession("1", agent: .claude, title: "A", handle: "o1")
        let sB = makeSession("2", agent: .kiro, title: "B", handle: "o2")
        let sC = makeSession("3", agent: .antigravity, title: "C", handle: "t1")

        let store = SessionSnapshotStore(fileURL: url, bootID: "boot-1")
        let first = store.recordSnapshot(sessions: [sA, sB], now: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(first?.bootID == "boot-1")
        #expect(first?.pendingPriorBootIDs == nil)

        let second = store.recordSnapshot(sessions: [sA, sC], now: Date(timeIntervalSince1970: 1_700_000_300))
        #expect(second?.bootID == "boot-1")
        #expect(second?.sessions == [sA, sC])
        #expect(second?.pendingPriorBootIDs == nil)
    }

    @Test func emptyScanPreservesExistingSnapshotSameBootAndPostReboot() {
        let (dir, url) = makeTempSnapshotURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sA = makeSession("1", agent: .claude, title: "A", handle: "o1")
        let sB = makeSession("2", agent: .kiro, title: "B", handle: "o2")
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)

        let boot1 = SessionSnapshotStore(fileURL: url, bootID: "boot-1")
        boot1.recordSnapshot(sessions: [sA, sB], now: t1)

        let sameBootEmpty = boot1.recordSnapshot(sessions: [], now: Date(timeIntervalSince1970: 1_700_000_300))
        #expect(sameBootEmpty?.savedAt == t1)
        #expect(sameBootEmpty?.sessions == [sA, sB])
        #expect(sameBootEmpty?.bootID == "boot-1")

        let boot2 = SessionSnapshotStore(fileURL: url, bootID: "boot-2")
        let postRebootEmpty = boot2.recordSnapshot(sessions: [], now: Date(timeIntervalSince1970: 1_700_000_600))
        #expect(postRebootEmpty?.savedAt == t1)
        #expect(postRebootEmpty?.sessions == [sA, sB])
        #expect(postRebootEmpty?.bootID == "boot-1")
        #expect(postRebootEmpty?.pendingPriorBootIDs == nil)
    }

    @Test func backToBackRebootPreservesPendingAndNewlyRunningSessions() {
        let (dir, url) = makeTempSnapshotURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sA = makeSession("1", agent: .claude, title: "A", handle: "o1")
        let sB = makeSession("2", agent: .kiro, title: "B", handle: "o2")
        let sC = makeSession("3", agent: .antigravity, title: "C", handle: "t1")
        let sD = makeSession("4", agent: .claude, title: "D", handle: "o3")

        SessionSnapshotStore(fileURL: url, bootID: "boot-1")
            .recordSnapshot(sessions: [sA, sB], now: Date(timeIntervalSince1970: 1_700_000_000))

        let boot2 = SessionSnapshotStore(fileURL: url, bootID: "boot-2")
            .recordSnapshot(sessions: [sC], now: Date(timeIntervalSince1970: 1_700_001_000))
        #expect(boot2?.sessions == [sA, sB, sC])
        #expect(boot2?.pendingPriorBootIDs == [sA.id, sB.id])

        // Reboot again before A or B were restored: A, B, and C must all survive.
        let boot3 = SessionSnapshotStore(fileURL: url, bootID: "boot-3")
            .recordSnapshot(sessions: [sD], now: Date(timeIntervalSince1970: 1_700_002_000))
        #expect(boot3?.bootID == "boot-3")
        #expect(boot3?.sessions == [sA, sB, sC, sD])
        #expect(boot3?.pendingPriorBootIDs == [sA.id, sB.id, sC.id])
    }

    @Test func legacyJSONWithoutBootMetadataDecodesCleanlyAndProtectsAcrossUpgrade() throws {
        let (dir, url) = makeTempSnapshotURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sA = makeSession("1", agent: .claude, title: "A", handle: "o1")
        let sB = makeSession("2", agent: .kiro, title: "B", handle: "o2")
        let sC = makeSession("3", agent: .antigravity, title: "C", handle: "t1")

        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let legacyJSON = """
        {
          "savedAt": "2026-12-08T10:00:00Z",
          "sessions": [
            {
              "agent": "claude",
              "cwd": "/Users/dev/project-1",
              "sessionID": "11111111-1111-4111-8111-111111111111",
              "terminal": "orca",
              "terminalHandle": "o1",
              "title": "A",
              "trustAllTools": false
            },
            {
              "agent": "kiro",
              "cwd": "/Users/dev/project-2",
              "sessionID": "sess_2",
              "terminal": "orca",
              "terminalHandle": "o2",
              "title": "B",
              "trustAllTools": false
            }
          ]
        }
        """
        try Data(legacyJSON.utf8).write(to: url)

        let store = SessionSnapshotStore(fileURL: url, bootID: "boot-2")
        let loaded = try #require(store.load())
        #expect(loaded.bootID == nil)
        #expect(loaded.pendingPriorBootIDs == nil)
        #expect(loaded.sessions == [sA, sB])

        // Partial live set protects the legacy snapshot sessions across the upgrade.
        let merged = store.recordSnapshot(
            sessions: [sC],
            now: Date(timeIntervalSince1970: 1_700_001_000))
        #expect(merged?.bootID == "boot-2")
        #expect(merged?.sessions == [sA, sB, sC])
        #expect(merged?.pendingPriorBootIDs == [sA.id, sB.id])

        // When all legacy sessions are already live, upgrade resolves immediately with no pending IDs.
        let urlAllLive = dir.appendingPathComponent("legacy-all-live.json")
        try Data(legacyJSON.utf8).write(to: urlAllLive)
        let storeAllLive = SessionSnapshotStore(fileURL: urlAllLive, bootID: "boot-2")
        let upgraded = storeAllLive.recordSnapshot(
            sessions: [sA, sB],
            now: Date(timeIntervalSince1970: 1_700_002_000))
        #expect(upgraded?.bootID == "boot-2")
        #expect(upgraded?.sessions == [sA, sB])
        #expect(upgraded?.pendingPriorBootIDs == nil)
    }

    @Test func replaceSnapshotStampsCurrentBootAndClearsPendingPriorBootIDs() {
        let (dir, url) = makeTempSnapshotURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sA = makeSession("1", agent: .claude, title: "A", handle: "o1")
        let sB = makeSession("2", agent: .kiro, title: "B", handle: "o2")
        let sF = makeSession("6", agent: .antigravity, title: "F", handle: "t1")
        let sG = makeSession("7", agent: .claude, title: "G", handle: "o3")

        SessionSnapshotStore(fileURL: url, bootID: "boot-1")
            .recordSnapshot(sessions: [sA, sB], now: Date(timeIntervalSince1970: 1_700_000_000))

        let afterReboot = SessionSnapshotStore(fileURL: url, bootID: "boot-2")
        afterReboot.recordSnapshot(sessions: [sF], now: Date(timeIntervalSince1970: 1_700_001_000))

        // Empty replaceSnapshot refuses to wipe disk.
        #expect(afterReboot.replaceSnapshot(sessions: [], now: Date(timeIntervalSince1970: 1_700_001_500)) == nil)
        #expect(afterReboot.load()?.sessions == [sA, sB, sF])

        // Explicit Save Now replaces with live sessions for boot-2 and exits merge mode.
        let tReplace = Date(timeIntervalSince1970: 1_700_002_000)
        let replaced = afterReboot.replaceSnapshot(sessions: [sF], now: tReplace)
        #expect(replaced?.savedAt == tReplace)
        #expect(replaced?.bootID == "boot-2")
        #expect(replaced?.sessions == [sF])
        #expect(replaced?.pendingPriorBootIDs == nil)

        // Subsequent automatic snapshot on boot-2 replaces cleanly.
        let next = afterReboot.recordSnapshot(sessions: [sG], now: Date(timeIntervalSince1970: 1_700_003_000))
        #expect(next?.bootID == "boot-2")
        #expect(next?.sessions == [sG])
        #expect(next?.pendingPriorBootIDs == nil)
    }

    @Test func clearResetsPendingPriorBootState() {
        let (dir, url) = makeTempSnapshotURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sA = makeSession("1", agent: .claude, title: "A", handle: "o1")
        let sF = makeSession("6", agent: .antigravity, title: "F", handle: "t1")

        SessionSnapshotStore(fileURL: url, bootID: "boot-1")
            .recordSnapshot(sessions: [sA], now: Date(timeIntervalSince1970: 1_700_000_000))

        let afterReboot = SessionSnapshotStore(fileURL: url, bootID: "boot-2")
        afterReboot.clear()
        #expect(afterReboot.load() == nil)

        let fresh = afterReboot.recordSnapshot(sessions: [sF], now: Date(timeIntervalSince1970: 1_700_001_000))
        #expect(fresh?.bootID == "boot-2")
        #expect(fresh?.sessions == [sF])
        #expect(fresh?.pendingPriorBootIDs == nil)
    }

    @Test func nilBootIDFailSafePreservesExistingBootedSnapshotWithoutAccumulating() {
        let (dir, url) = makeTempSnapshotURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sA = makeSession("1", agent: .claude, title: "A", handle: "o1")
        let sC = makeSession("3", agent: .antigravity, title: "C", handle: "t1")
        let sD = makeSession("4", agent: .kiro, title: "D", handle: "o2")

        SessionSnapshotStore(fileURL: url, bootID: "boot-1")
            .recordSnapshot(sessions: [sA], now: Date(timeIntervalSince1970: 1_700_000_000))

        let unknownBoot = SessionSnapshotStore(fileURL: url, bootID: nil)
        let first = unknownBoot.recordSnapshot(sessions: [sC], now: Date(timeIntervalSince1970: 1_700_001_000))
        #expect(first?.bootID == nil)
        #expect(first?.sessions == [sA, sC])
        #expect(first?.pendingPriorBootIDs == [sA.id])

        // Closing C while bootID remains nil drops C while continuing to protect A.
        let second = unknownBoot.recordSnapshot(sessions: [sD], now: Date(timeIntervalSince1970: 1_700_002_000))
        #expect(second?.bootID == nil)
        #expect(second?.sessions == [sA, sD])
        #expect(second?.pendingPriorBootIDs == [sA.id])
    }

    @Test func seenLiveIDsAllowsClosedRestoredPriorBootSessionToDropAndExitMerge() {
        let (dir, url) = makeTempSnapshotURL()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sA = makeSession("1", agent: .claude, title: "A", handle: "o1")
        let sB = makeSession("2", agent: .kiro, title: "B", handle: "o2")
        let sC = makeSession("3", agent: .antigravity, title: "C", handle: "t1")

        SessionSnapshotStore(fileURL: url, bootID: "boot-1")
            .recordSnapshot(sessions: [sA, sB], now: Date(timeIntervalSince1970: 1_700_000_000))

        let afterReboot = SessionSnapshotStore(fileURL: url, bootID: "boot-2")
        let partial = afterReboot.recordSnapshot(
            sessions: [sC],
            seenLiveIDs: [sA.id, sC.id],
            now: Date(timeIntervalSince1970: 1_700_001_000))
        #expect(partial?.sessions == [sB, sC])
        #expect(partial?.pendingPriorBootIDs == [sB.id])

        let finished = afterReboot.recordSnapshot(
            sessions: [sC],
            seenLiveIDs: [sA.id, sB.id, sC.id],
            now: Date(timeIntervalSince1970: 1_700_002_000))
        #expect(finished?.sessions == [sC])
        #expect(finished?.pendingPriorBootIDs == nil)
    }

    @Test func currentBootSessionIDReturnsStableUUID() throws {
        let first = try #require(SessionSnapshotStore.currentBootSessionID())
        let second = try #require(SessionSnapshotStore.currentBootSessionID())
        #expect(UUID(uuidString: first) != nil)
        #expect(first == second)
    }

    // MARK: - Helpers

    private func makeTempSnapshotURL() -> (dir: URL, file: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("session-snapshot-store-\(UUID().uuidString)", isDirectory: true)
        return (dir, dir.appendingPathComponent("session-snapshot.json"))
    }

    private func makeSession(
        _ suffix: String,
        agent: AgentKind,
        title: String,
        handle: String
    ) -> SavedSession {
        let sessionID: String
        switch agent {
        case .claude, .antigravity:
            let d = String(suffix.prefix(1))
            sessionID = "\(String(repeating: d, count: 8))-\(String(repeating: d, count: 4))-4\(String(repeating: d, count: 3))-8\(String(repeating: d, count: 3))-\(String(repeating: d, count: 12))"
        case .kiro:
            sessionID = "sess_\(suffix)"
        }
        return SavedSession(
            agent: agent,
            sessionID: sessionID,
            cwd: "/Users/dev/project-\(suffix)",
            title: title,
            terminal: handle.hasPrefix("t") ? .herdr : .orca,
            terminalHandle: handle)
    }
}
