@testable import CloudLogins
import Darwin
import Foundation
import Testing

@Suite("Store safety and CommandApproval")
struct StoreAndApprovalTests {
    @Test("Store creates 0700 dir and 0600 file, survives leftover temp file, and cleans only cloud-logins temp files")
    func storeAtomicPermissionsAndTempCleanup() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "store-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CloudLoginsStore(directory: dir)
        let login = Login(displayName: "dev", kind: .awsSSOSession(name: "dev"), sessionLength: 8 * 3600)
        try store.save(CloudLoginsState(logins: [login]))

        // Verify 0700 dir and 0600 file permissions
        var dirStat = stat()
        #expect(stat(dir.path, &dirStat) == 0)
        #expect((dirStat.st_mode & 0o777) == 0o700)

        var fileStat = stat()
        #expect(stat(store.fileURL.path, &fileStat) == 0)
        #expect((fileStat.st_mode & 0o777) == 0o600)

        // Leftover temp file for cloud-logins and another tool's .tmp file
        let staleTemp = dir.appending(path: "cloud-logins.json.deadbeef.tmp")
        let otherToolTemp = dir.appending(path: "other-tool.tmp")
        try Data("stale".utf8).write(to: staleTemp)
        try Data("keep".utf8).write(to: otherToolTemp)

        // Saving with a leftover temp file succeeds (unique random temp name)
        try store.save(CloudLoginsState(logins: [login]))
        #expect(FileManager.default.fileExists(atPath: otherToolTemp.path))

        // Load cleans stale cloud-logins.json.*.tmp but leaves other-tool.tmp untouched
        let loaded = store.load()
        guard case .loaded(let state) = loaded else {
            Issue.record("Expected .loaded")
            return
        }
        #expect(state.logins.count == 1)
        #expect(!FileManager.default.fileExists(atPath: staleTemp.path))
        #expect(FileManager.default.fileExists(atPath: otherToolTemp.path))
    }

    @Test("Store load rejects symlink, directory, foreign-owner, and oversized files by setting aside")
    func storeLoadSecurityRejections() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "store-sec-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Symlink rejected and set aside without mutating symlink target permissions
        let target = dir.appending(path: "target.json")
        try Data("{}".utf8).write(to: target)
        _ = chmod(target.path, 0o644)
        let store = CloudLoginsStore(directory: dir)
        try FileManager.default.createSymbolicLink(at: store.fileURL, withDestinationURL: target)
        if case .setAside(let backup) = store.load() {
            #expect(FileManager.default.fileExists(atPath: backup.path))
        } else {
            Issue.record("Expected symlink to be set aside")
        }
        var targetStat = stat()
        #expect(stat(target.path, &targetStat) == 0)
        #expect((targetStat.st_mode & 0o777) == 0o644)

        // 2. Oversized (> maxBytes) rejected and set aside
        let smallStore = CloudLoginsStore(directory: dir, maxBytes: 16)
        try Data(repeating: 0x20, count: 64).write(to: smallStore.fileURL)
        if case .setAside = smallStore.load() {} else {
            Issue.record("Expected oversized file to be set aside")
        }

        // 3. Foreign owner rejected and set aside
        let foreignStore = CloudLoginsStore(directory: dir, expectedUID: getuid() + 1)
        try Data(#"{"version":2,"logins":[],"presets":[],"settings":{"notificationLeadTime":1800,"loginTimeout":300}}"#.utf8)
            .write(to: foreignStore.fileURL)
        if case .setAside = foreignStore.load() {} else {
            Issue.record("Expected foreign-owned file to be set aside")
        }

        // 4. Non-regular file (directory at cloud-logins.json) rejected and set aside
        try FileManager.default.createDirectory(at: store.fileURL, withIntermediateDirectories: true)
        if case .setAside = store.load() {} else {
            Issue.record("Expected directory at state path to be set aside")
        }

        // 5. Unsupported versions (v1 and newer) rejected and set aside
        for version in [1, 99] {
            let json = #"{"version":\#(version),"logins":[],"presets":[],"settings":{"notificationLeadTime":1800,"loginTimeout":300}}"#
            try Data(json.utf8).write(to: store.fileURL)
            if case .setAside = store.load() {} else {
                Issue.record("Expected unsupported version \(version) to be set aside")
            }
        }
    }

    @Test("Store reports unreadable file when set-aside fails and refuses to overwrite it on save")
    func storeUnreadableWhenSetAsideFailsDoesNotOverwrite() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "store-no-setaside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = CloudLoginsStore(directory: dir)
        let original = Data("corrupt-state-not-json".utf8)
        try original.write(to: store.fileURL)
        defer {
            _ = chflags(store.fileURL.path, 0)
            try? FileManager.default.removeItem(at: dir)
        }

        // Prevent renamex_np from moving the unreadable file aside.
        try #require(chflags(store.fileURL.path, UInt32(UF_IMMUTABLE)) == 0)

        let result = store.load()
        #expect(result == .unreadableNotSetAside(file: store.fileURL))

        // Even once the file becomes writable again in the same session, save must not overwrite it.
        try #require(chflags(store.fileURL.path, 0) == 0)
        let login = Login(displayName: "dev", kind: .awsSSOSession(name: "dev"), sessionLength: 8 * 3600)
        #expect(throws: CloudLoginsStoreError.unreadableFileNotSetAside(file: store.fileURL)) {
            try store.save(CloudLoginsState(logins: [login]))
        }
        #expect(try Data(contentsOf: store.fileURL) == original)

        // A later load once the file can be set aside clears write protection and moves it to a backup.
        if case .setAside(let backup) = store.load() {
            #expect(try Data(contentsOf: backup) == original)
        } else {
            Issue.record("Expected .setAside once file became movable")
        }
        try store.save(CloudLoginsState(logins: [login]))
        if case .loaded(let reloaded) = store.load() {
            #expect(reloaded.logins.map(\.id) == [login.id])
        } else {
            Issue.record("Expected .loaded after set-aside and save")
        }
    }

    @Test("writeAtomicPrivateFile flushes open temp file before rename and cleans up on sync failure")
    func writeAtomicPrivateFileFlushesBeforeRenameAndPreservesDestinationOnSyncFailure() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "store-fsync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let destination = dir.appending(path: "cloud-logins.json")
        let original = Data("original-state".utf8)
        let updated = Data("updated-state-payload".utf8)
        try original.write(to: destination)

        var syncCalls = 0
        #expect(throws: POSIXError(.EIO)) {
            try writeAtomicPrivateFile(data: updated, to: destination, tempPrefix: "cloud-logins.json") { fd in
                syncCalls += 1
                var st = stat()
                #expect(fstat(fd, &st) == 0)
                #expect(st.st_size == Int64(updated.count))
                #expect(try Data(contentsOf: destination) == original)
                throw POSIXError(.EIO)
            }
        }
        #expect(syncCalls == 1)
        #expect(try Data(contentsOf: destination) == original)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(remaining == ["cloud-logins.json"])

        // When sync succeeds, it still runs after writeAll and before rename, and updates destination atomically.
        syncCalls = 0
        try writeAtomicPrivateFile(data: updated, to: destination, tempPrefix: "cloud-logins.json") { fd in
            syncCalls += 1
            var st = stat()
            #expect(fstat(fd, &st) == 0)
            #expect(st.st_size == Int64(updated.count))
            let onDisk = try Data(contentsOf: destination)
            #expect(onDisk == original)
        }
        #expect(syncCalls == 1)
        #expect(try Data(contentsOf: destination) == updated)
        var destStat = stat()
        #expect(stat(destination.path, &destStat) == 0)
        #expect((destStat.st_mode & 0o777) == 0o600)
    }

    @Test("syncFileDescriptor uses F_FULLFSYNC, retries EINTR, falls back to fsync only when unsupported, and propagates I/O errors")
    func syncFileDescriptorUsesFullFsyncWithUnsupportedFallback() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "store-sync-fd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Real F_FULLFSYNC on a temp file on APFS succeeds.
        let file = dir.appending(path: "real.tmp")
        let fd = open(file.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        try #require(fd >= 0)
        defer { _ = close(fd) }
        try syncFileDescriptor(fd)

        // Succeeding F_FULLFSYNC (after one EINTR) never invokes fsync fallback.
        var fullAttempts = 0
        var fallbackAttempts = 0
        try syncFileDescriptor(
            fd,
            fullSync: { _ in
                fullAttempts += 1
                if fullAttempts == 1 {
                    errno = EINTR
                    return -1
                }
                return 0
            },
            fallbackSync: { _ in
                fallbackAttempts += 1
                return 0
            })
        #expect(fullAttempts == 2)
        #expect(fallbackAttempts == 0)

        // Unsupported F_FULLFSYNC errnos fall back to fsync (which also retries EINTR).
        for unsupported in [ENOTSUP, EOPNOTSUPP, ENOTTY, EINVAL] {
            var fsyncCalls = 0
            try syncFileDescriptor(
                fd,
                fullSync: { _ in
                    errno = unsupported
                    return -1
                },
                fallbackSync: { _ in
                    fsyncCalls += 1
                    if fsyncCalls == 1 {
                        errno = EINTR
                        return -1
                    }
                    return 0
                })
            #expect(fsyncCalls == 2)
        }

        // Real I/O errors from F_FULLFSYNC throw without falling back to fsync.
        var ioFallbackCalls = 0
        #expect(throws: POSIXError(.EIO)) {
            try syncFileDescriptor(
                fd,
                fullSync: { _ in
                    errno = EIO
                    return -1
                },
                fallbackSync: { _ in
                    ioFallbackCalls += 1
                    return 0
                })
        }
        #expect(ioFallbackCalls == 0)

        // Fallback fsync errors propagate.
        #expect(throws: POSIXError(.EIO)) {
            try syncFileDescriptor(
                fd,
                fullSync: { _ in
                    errno = ENOTSUP
                    return -1
                },
                fallbackSync: { _ in
                    errno = EIO
                    return -1
                })
        }
    }

    @Test("Store clamps out-of-range lengths/timeouts, caps counts, deduplicates IDs, and drops dangling preset refs")
    func storeSanitization() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "store-san-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let dupID = UUID()
        let missingID = UUID()
        let logins = [
            Login(id: dupID, displayName: "first", kind: .awsSSOSession(name: "dev"), sessionLength: 10),
            Login(id: dupID, displayName: "duplicate", kind: .awsSSOSession(name: "dev2"), sessionLength: 999_999_999),
            Login(displayName: "bad", kind: .awsSSOSession(name: "-invalid"), sessionLength: 3600),
        ] + (0..<210).map { i in
            Login(displayName: "s\(i)", kind: .awsSSOSession(name: "s\(i)"), sessionLength: 999_999_999)
        }
        let presetID = UUID()
        let presets = [
            Preset(id: presetID, name: "Morning", loginIDs: [dupID, missingID, dupID]),
            Preset(id: presetID, name: "DupPreset", loginIDs: [dupID]),
        ]
        let rawState = CloudLoginsState(
            logins: logins,
            presets: presets,
            settings: CloudLoginsSettings(notificationLeadTime: 5, loginTimeout: 10)
        )
        let store = CloudLoginsStore(directory: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let rawEncoder = JSONEncoder()
        rawEncoder.dateEncodingStrategy = .iso8601
        try rawEncoder.encode(rawState).write(to: store.fileURL)

        guard case .loaded(let loaded) = store.load() else {
            Issue.record("Expected .loaded")
            return
        }
        #expect(loaded.logins.count == CloudLoginsState.maxLogins)
        #expect(loaded.logins[0].displayName == "first")
        #expect(loaded.logins[0].sessionLength == minimumSessionLength)
        #expect(loaded.logins[1].sessionLength == maximumSessionLength)
        #expect(loaded.presets.count == 1)
        #expect(loaded.presets[0].loginIDs == [dupID])
        #expect(loaded.settings.notificationLeadTime == CloudLoginsSettings.notificationLeadTimeRange.lowerBound)
        #expect(loaded.settings.loginTimeout == CloudLoginsSettings.loginTimeoutRange.lowerBound)
    }

    @Test("CommandApproval binds loginID to SHA-256 digest, enforces edit auto-approval, and escapes Cc/Cf")
    func commandApprovalSecurity() throws {
        let suiteName = "cloud-logins-approval-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let approvals = UserDefaultsApprovals(defaults: defaults)
        let id = UUID()
        let custom = Login(id: id, displayName: "vpn", kind: .custom(command: "vpn connect"))

        #expect(needsApproval(custom, approvals: approvals))
        approvals.approve(loginID: id, command: "vpn connect")
        #expect(!needsApproval(custom, approvals: approvals))
        approvals.revoke(loginID: id)
        #expect(needsApproval(custom, approvals: approvals))
        approvals.approve(loginID: id, command: "vpn connect")
        #expect(!needsApproval(custom, approvals: approvals))

        // Modifying the command on disk invalidates approval for the same UUID
        let tampered = Login(id: id, displayName: "vpn", kind: .custom(command: "vpn connect; rm -rf /"))
        #expect(needsApproval(tampered, approvals: approvals))

        // Different UUID with same command is not approved
        let otherID = Login(id: UUID(), displayName: "vpn2", kind: .custom(command: "vpn connect"))
        #expect(needsApproval(otherID, approvals: approvals))

        // Edit auto-approval rules
        #expect(shouldAutoApproveEditedCommand(isNewLogin: true, wasApproved: false, newCommand: "vpn connect"))
        #expect(shouldAutoApproveEditedCommand(isNewLogin: false, wasApproved: true, newCommand: "vpn\nconnect"))
        #expect(!shouldAutoApproveEditedCommand(isNewLogin: false, wasApproved: false, newCommand: "vpn connect"))
        #expect(!shouldAutoApproveEditedCommand(isNewLogin: true, wasApproved: false, newCommand: "vpn \u{202E}tce"))

        // Escaping Cc (except \n and \r) and every Cf (BiDi, zero-width, soft hyphen, tag chars)
        let tricky = "a\nb\rc\u{0000}\u{0007}\u{007F}\u{0085}\u{00AD}\u{061C}\u{200B}\u{200E}\u{200F}\u{202E}\u{2060}\u{2066}\u{FEFF}\u{E0001}\u{E0020}"
        let escaped = escapeCommandForReview(tricky)
        #expect(escaped.contains("a\nb\rc"))
        #expect(escaped.contains("\\u{0000}"))
        #expect(escaped.contains("\\u{0007}"))
        #expect(escaped.contains("\\u{007F}"))
        #expect(escaped.contains("\\u{0085}"))
        #expect(escaped.contains("\\u{00AD}"))
        #expect(escaped.contains("\\u{061C}"))
        #expect(escaped.contains("\\u{200B}"))
        #expect(escaped.contains("\\u{200E}"))
        #expect(escaped.contains("\\u{200F}"))
        #expect(escaped.contains("\\u{202E}"))
        #expect(escaped.contains("\\u{2060}"))
        #expect(escaped.contains("\\u{2066}"))
        #expect(escaped.contains("\\u{FEFF}"))
        #expect(escaped.contains("\\u{E0001}"))
        #expect(escaped.contains("\\u{E0020}"))
    }
}
