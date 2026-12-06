import CloudLogins
import Darwin
import Foundation
import Testing

private actor MockProcessRunner: ProcessRunning {
    struct Call: Sendable {
        let executable: URL
        let arguments: [String]
        let environment: [String: String]
        let timeout: Duration
        let discardsStdout: Bool
    }

    private var calls: [Call] = []
    private let handler: @Sendable (Call) async -> ProcessOutcome

    init(handler: @escaping @Sendable (Call) async -> ProcessOutcome) {
        self.handler = handler
    }

    func run(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        timeout: Duration
    ) async -> ProcessOutcome {
        let call = Call(
            executable: executable, arguments: arguments, environment: environment,
            timeout: timeout, discardsStdout: false)
        calls.append(call)
        return await handler(call)
    }

    func runDiscardingStandardOutput(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        timeout: Duration
    ) async -> ProcessOutcome {
        let call = Call(
            executable: executable, arguments: arguments, environment: environment,
            timeout: timeout, discardsStdout: true)
        calls.append(call)
        return await handler(call)
    }

    func recordedCalls() -> [Call] { calls }
}

@Suite("ProcessRunner and ShellPath")
struct ProcessRunnerAndShellPathTests {
    @Test func posixRunnerCapturesExitCodeAndOutput() async {
        let runner = PosixProcessRunner()
        let outcome = await runner.run(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf 'out'; printf 'err' >&2; exit 3"],
            environment: [:],
            timeout: .seconds(5))
        guard case .exited(let code, let output) = outcome else {
            Issue.record("Expected .exited, got \(outcome)")
            return
        }
        #expect(code == 3)
        #expect(output.contains("out"))
        #expect(output.contains("err"))
    }

    @Test func posixRunnerDiscardsStdoutWhenRequested() async {
        let runner = PosixProcessRunner()
        let outcome = await runner.runDiscardingStandardOutput(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf 'secret-token'; printf 'stderr-msg' >&2"],
            environment: [:],
            timeout: .seconds(5))
        guard case .exited(let code, let output) = outcome else {
            Issue.record("Expected .exited, got \(outcome)")
            return
        }
        #expect(code == 0)
        #expect(!output.contains("secret-token"))
        #expect(output == "stderr-msg")
    }

    @Test func posixRunnerCapsOutputTo64KiBTail() async {
        let runner = PosixProcessRunner()
        let outcome = await runner.run(
            executable: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "printf 'HEAD'; head -c 70000 /dev/zero | tr '\\0' 'A'; printf 'TAIL'"],
            environment: [:],
            timeout: .seconds(5))
        guard case .exited(0, let output) = outcome else {
            Issue.record("Expected .exited(0), got \(outcome)")
            return
        }
        #expect(output.utf8.count == 64 * 1024)
        #expect(!output.contains("HEAD"))
        #expect(output.hasSuffix("TAIL"))
    }

    @Test func posixRunnerTimeoutAndCancellation() async {
        let runner = PosixProcessRunner()
        let timedOut = await runner.run(
            executable: URL(fileURLWithPath: "/bin/sleep"),
            arguments: ["10"],
            environment: [:],
            timeout: .milliseconds(150))
        if case .timedOut = timedOut {
            // Expected
        } else {
            Issue.record("Expected .timedOut, got \(timedOut)")
        }

        let task = Task {
            await runner.run(
                executable: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["10"],
                environment: [:],
                timeout: .seconds(10))
        }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        let cancelled = await task.value
        #expect(cancelled == .cancelled)
    }

    @Test func posixRunnerLaunchFailure() async {
        let runner = PosixProcessRunner()
        let outcome = await runner.run(
            executable: URL(fileURLWithPath: "/nonexistent/binary-for-test"),
            arguments: [],
            environment: [:],
            timeout: .seconds(5))
        if case .launchFailed(let message) = outcome {
            #expect(message.contains("binary-for-test"))
        } else {
            Issue.record("Expected .launchFailed, got \(outcome)")
        }
    }

    @Test func posixRunnerKillAllTerminatesRunningProcess() async {
        let runner = PosixProcessRunner()
        let marker = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdt-killall-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }
        let task = Task {
            await runner.run(
                executable: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "touch \"$1\"; exec /bin/sleep 30", "sh", marker.path],
                environment: [:],
                timeout: .seconds(30))
        }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: marker.path) {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(FileManager.default.fileExists(atPath: marker.path))
        runner.killAll()
        let outcome = await task.value
        if case .signalled(let signal, _) = outcome {
            #expect(signal == SIGKILL)
        } else {
            Issue.record("Expected .signalled(SIGKILL), got \(outcome)")
        }
    }

    @Test func posixRunnerTimeoutTerminatesBackgroundGrandchildProcess() async {
        let runner = PosixProcessRunner()
        let pidFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdt-grandchild-\(UUID().uuidString).pid")
        let tmpPidFile = pidFile.appendingPathExtension("tmp")
        defer {
            try? FileManager.default.removeItem(at: pidFile)
            try? FileManager.default.removeItem(at: tmpPidFile)
        }

        let task = Task {
            await runner.run(
                executable: URL(fileURLWithPath: "/bin/sh"),
                arguments: ["-c", "/bin/sleep 30 & echo $! > \"$1.tmp\" && mv \"$1.tmp\" \"$1\"; wait", "sh", pidFile.path],
                environment: [:],
                timeout: .milliseconds(500))
        }

        var grandchildPID: pid_t?
        var terminated = false
        defer {
            if !terminated, let pid = grandchildPID {
                _ = Darwin.kill(pid, SIGKILL)
            }
        }
        for _ in 0..<100 {
            if let text = try? String(contentsOf: pidFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
               let parsed = pid_t(text), parsed > 0
            {
                grandchildPID = parsed
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }

        let outcome = await task.value
        if case .timedOut = outcome {
            // Expected
        } else {
            Issue.record("Expected .timedOut, got \(outcome)")
        }
        guard let pid = grandchildPID else {
            Issue.record("Grandchild PID file was never written")
            return
        }
        // Poll briefly for the OS to reap the SIGTERM'd grandchild process in the process group.
        for _ in 0..<50 {
            if Darwin.kill(pid, 0) != 0 && errno == ESRCH {
                terminated = true
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(terminated)
    }

    @Test func shellPathRejectsNonAllowlistedShells() async {
        let runner = MockProcessRunner { _ in .exited(code: 0, output: "") }
        let fakeZsh = ShellPathResolver(
            runner: runner, shell: URL(fileURLWithPath: "/tmp/zsh"), environment: [:])
        let resolved = await fakeZsh.resolvePath()
        #expect(!resolved.fromShell)
        #expect(await runner.recordedCalls().isEmpty)
    }

    @Test func shellPathExtractsUniqueSentinelAndSanitizesDirectories() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pdt-shellpath-\(UUID().uuidString)", isDirectory: true)
        let safeDir = tempDir.appendingPathComponent("safe-bin", isDirectory: true)
        let worldWritableDir = tempDir.appendingPathComponent("ww-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: safeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: worldWritableDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        _ = chmod(safeDir.path, 0o755)
        _ = chmod(worldWritableDir.path, 0o777)

        let runner = MockProcessRunner { call in
            // Extract the unique markers from the generated script.
            let script = call.arguments.last ?? ""
            guard let startRange = script.range(of: "__PDT_PATH_"),
                  let startEnd = script.range(of: "__", range: startRange.upperBound..<script.endIndex),
                  let endRange = script.range(of: "__PDT_END_"),
                  let endEnd = script.range(of: "__", range: endRange.upperBound..<script.endIndex)
            else {
                return .exited(code: 1, output: "")
            }
            let startMarker = String(script[startRange.lowerBound..<startEnd.upperBound])
            let endMarker = String(script[endRange.lowerBound..<endEnd.upperBound])
            let rawPath = ":\(safeDir.path):relative/bin:\(worldWritableDir.path):/nonexistent/path/xyz"
            return .exited(code: 0, output: "banner noise\n\(startMarker)\(rawPath)\(endMarker)\ntrailer\n")
        }

        let resolver = ShellPathResolver(
            runner: runner, shell: URL(fileURLWithPath: "/bin/zsh"), environment: [:])
        let first = await resolver.resolvePath()
        let second = await resolver.resolvePath()
        #expect(first.fromShell)
        #expect(first.directories.map(\.path) == [safeDir.path])
        #expect(second == first)
        #expect(await runner.recordedCalls().count == 1)
    }

    @Test func shellPathCachesFallbackUntilForceRetry() async {
        let attempt = LockedCounter()
        let runner = MockProcessRunner { call in
            let count = attempt.increment()
            if count == 1 {
                return .timedOut(output: "")
            }
            let script = call.arguments.last ?? ""
            guard let startRange = script.range(of: "__PDT_PATH_"),
                  let startEnd = script.range(of: "__", range: startRange.upperBound..<script.endIndex),
                  let endRange = script.range(of: "__PDT_END_"),
                  let endEnd = script.range(of: "__", range: endRange.upperBound..<script.endIndex)
            else { return .exited(code: 1, output: "") }
            let startMarker = String(script[startRange.lowerBound..<startEnd.upperBound])
            let endMarker = String(script[endRange.lowerBound..<endEnd.upperBound])
            return .exited(code: 0, output: "\(startMarker)/usr/bin\(endMarker)")
        }

        let resolver = ShellPathResolver(
            runner: runner, shell: URL(fileURLWithPath: "/bin/bash"), environment: [:],
            directoryCheck: { _ in true })
        let first = await resolver.resolvePath()
        #expect(!first.fromShell)
        let second = await resolver.resolvePath()
        #expect(!second.fromShell)
        #expect(await runner.recordedCalls().count == 1)

        let retried = await resolver.resolvePath(forceRetry: true)
        #expect(retried.fromShell)
        #expect(retried.directories.map(\.path) == ["/usr/bin"])
        #expect(await runner.recordedCalls().count == 2)
    }

    @Test func shellPathHandlesXtraceEchoedCommand() async {
        let runner = MockProcessRunner { call in
            let script = call.arguments.last ?? ""
            guard let startRange = script.range(of: "__PDT_PATH_"),
                  let startEnd = script.range(of: "__", range: startRange.upperBound..<script.endIndex),
                  let endRange = script.range(of: "__PDT_END_"),
                  let endEnd = script.range(of: "__", range: endRange.upperBound..<script.endIndex)
            else { return .exited(code: 1, output: "") }
            let startMarker = String(script[startRange.lowerBound..<startEnd.upperBound])
            let endMarker = String(script[endRange.lowerBound..<endEnd.upperBound])
            // Simulate `set -x` echoing the printf command before its actual output.
            let xtrace = "+ printf '\\n\(startMarker)%s\(endMarker)\\n' /usr/bin:/bin\n\(startMarker)/usr/bin:/bin\(endMarker)\n"
            return .exited(code: 0, output: xtrace)
        }
        let resolver = ShellPathResolver(
            runner: runner, shell: URL(fileURLWithPath: "/bin/zsh"), environment: [:],
            directoryCheck: { _ in true })
        let resolved = await resolver.resolvePath()
        #expect(resolved.fromShell)
        #expect(resolved.directories.map(\.path) == ["/usr/bin", "/bin"])
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func increment() -> Int {
        lock.withLock {
            value += 1
            return value
        }
    }
}
