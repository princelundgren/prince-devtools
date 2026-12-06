import CloudLogins
import CryptoKit
import Foundation
import Testing

@Suite("AWS cache, gcloud rowid, and Azure presence observation")
struct AWSCacheAndWatchObservationTests {
    @Test("AWS cache refuses symlinks and decodes refreshToken as SHA-256 hash only")
    func awsCacheRefusesSymlinkAndHashesToken() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "aws-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let realFile = dir.appending(path: "real.json")
        let payload = #"{"expiresAt":"2026-12-06T15:00:00Z","refreshToken":"tok-1"}"#
        try payload.write(to: realFile, atomically: true, encoding: .utf8)

        let state = try readCacheState(at: realFile, previous: .unread)
        guard case .present(let snapshot) = state else {
            Issue.record("Expected .present")
            return
        }
        #expect(snapshot.refreshTokenHash == Data(SHA256.hash(data: Data("tok-1".utf8))))

        let link = awsCacheFile(forSession: "dev", cacheDirectory: dir)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: realFile)
        #expect(throws: AWSCacheError.self) {
            _ = try readCacheState(at: link, previous: .unread)
        }
    }

    @Test("AWS cache observation distinguishes renewal, new login, possible login, and logout")
    func awsCacheObservationHeuristics() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let hashA = Data([1, 2, 3])
        let hashB = Data([4, 5, 6])

        let prevWithHash = AWSCacheState.present(
            AWSCacheSnapshot(modified: t0, expiresAt: t0.addingTimeInterval(3600), refreshTokenHash: hashA))
        let renewedSameHash = AWSCacheState.present(
            AWSCacheSnapshot(modified: t0.addingTimeInterval(3000), expiresAt: t0.addingTimeInterval(6600), refreshTokenHash: hashA))
        let newLoginDiffHash = AWSCacheState.present(
            AWSCacheSnapshot(modified: t0.addingTimeInterval(3000), expiresAt: t0.addingTimeInterval(6600), refreshTokenHash: hashB))

        #expect(observe(previous: prevWithHash, current: renewedSameHash, timerExpiry: t0.addingTimeInterval(8 * 3600), leadTime: 1800) == .renewed)
        #expect(observe(previous: prevWithHash, current: newLoginDiffHash, timerExpiry: t0.addingTimeInterval(8 * 3600), leadTime: 1800) == .newLogin(at: t0.addingTimeInterval(3000)))
        #expect(observe(previous: prevWithHash, current: .missing, timerExpiry: nil, leadTime: 1800) == .loggedOut)

        // Without hash (after relaunch): rewrite >15 min before expiresAt is a new login
        let prevNoHash = AWSCacheState.present(AWSCacheSnapshot(modified: t0, expiresAt: t0.addingTimeInterval(3600)))
        let earlyRewrite = AWSCacheState.present(AWSCacheSnapshot(modified: t0.addingTimeInterval(1200), expiresAt: t0.addingTimeInterval(4800)))
        #expect(observe(previous: prevNoHash, current: earlyRewrite, timerExpiry: t0.addingTimeInterval(8 * 3600), leadTime: 1800) == .newLogin(at: t0.addingTimeInterval(1200)))

        // Without hash, inside 15-min window and inside warning lead time: ambiguous -> possibleLogin
        let lateRewrite = AWSCacheState.present(AWSCacheSnapshot(modified: t0.addingTimeInterval(3000), expiresAt: t0.addingTimeInterval(6600)))
        #expect(observe(previous: prevNoHash, current: lateRewrite, timerExpiry: t0.addingTimeInterval(3600), leadTime: 1800) == .possibleLogin(at: t0.addingTimeInterval(3000)))
    }

    @Test("gcloud rowid and Azure presence detect login and logout")
    func gcloudAndAzureObservations() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(observe(previous: nil, current: .present(rowID: 1), modified: now) == .noChange)
        #expect(observe(previous: .present(rowID: 1), current: .present(rowID: 2), modified: now) == .newLogin(at: now))
        #expect(observe(previous: .present(rowID: 2), current: .missing, modified: now) == .loggedOut)

        #expect(observeAzurePresence(previous: .missing, current: .present, modified: now) == .newLogin(at: now))
        #expect(observeAzurePresence(previous: .present, current: .missing, modified: now) == .loggedOut)
        #expect(observeAzurePresence(previous: .present, current: .present, modified: now) == .noChange)
    }
}
