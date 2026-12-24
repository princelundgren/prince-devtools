import Foundation
import os
import Testing
@testable import BuildFolders

/// Scans that finish when the test says so, and end without a result when cancelled.
@MainActor
private final class FakeScans {
    private var pending: [AsyncStream<BuildFolderScan>.Continuation] = []
    var made: Int { pending.count }

    func make() -> BuildFolderScans.Scan {
        let (stream, continuation) = AsyncStream.makeStream(of: BuildFolderScan.self)
        pending.append(continuation)
        return {
            var results = stream.makeAsyncIterator()
            guard let result = await results.next() else { throw CancellationError() }
            return result
        }
    }

    func finish(_ index: Int, _ scans: BuildFolderScans, with result: BuildFolderScan = sampleScan([])) async {
        pending[index].yield(result)
        // Ends the other scans, so that a wrongly started or uncancelled one can't hang the test.
        for continuation in pending { continuation.finish() }
        await scans.task?.value
    }
}

/// Lets a scan read the scans it belongs to.
@MainActor
private final class Subject {
    var scans: BuildFolderScans?
}

@MainActor
@Suite("Scan requests", .timeLimit(.minutes(1)))
struct BuildFolderScansTests {
    private let fake = FakeScans()

    private func scans(
        sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3_600)) }
    ) -> BuildFolderScans {
        BuildFolderScans(makeScan: fake.make, sleep: sleep)
    }

    @Test("opening the panel uses a running scan, and scans again once it is done")
    func join() async {
        let scans = scans()
        scans.scanForPanel()
        scans.scanForPanel()
        #expect(fake.made == 1)
        #expect(scans.isScanning)

        await fake.finish(0, scans, with: sampleScan([sampleFolder()]))
        #expect(!scans.isScanning)
        #expect(scans.latest == sampleScan([sampleFolder()]))
        scans.scanForPanel()
        #expect(fake.made == 2)
    }

    @Test("Refresh and a finished deletion start over", arguments: [false, true])
    func startOver(isDeletion: Bool) async throws {
        let scans = scans()
        scans.scanForPanel()
        let first = scans.task

        if isDeletion { scans.deletionFinished() } else { scans.refresh() }

        try #require(fake.made == 2)
        #expect(first?.isCancelled == true)
        await fake.finish(1, scans)
        #expect(scans.latest != nil)
    }

    @Test("closing the panel cancels a scan that only the panel asked for", arguments: [false, true])
    func close(isRefreshed: Bool) async {
        let scans = scans()
        scans.scanForPanel()
        if isRefreshed { scans.refresh() }

        scans.panelClosed()

        #expect(scans.task?.isCancelled == true)
        #expect(!scans.isScanning)
        await fake.finish(fake.made - 1, scans)
        #expect(scans.latest == nil)
    }

    @Test("closing the panel keeps a scan that follows a deletion, also after Refresh")
    func closeAfterDeletion() async {
        let scans = scans()
        scans.deletionFinished()
        scans.refresh()

        scans.panelClosed()

        #expect(scans.task?.isCancelled == false)
        await fake.finish(1, scans)
        #expect(scans.latest != nil)
        scans.scanForPanel()
        scans.panelClosed()
        #expect(scans.task?.isCancelled == true)
    }

    @Test("a scan started after another waits for it to end, and the first one's result is dropped")
    func oneAtATime() async throws {
        let log = OSAllocatedUnfairLock(initialState: [String]())
        let (release, releaser) = AsyncStream.makeStream(of: Void.self)
        let (started, starter) = AsyncStream.makeStream(of: Void.self)
        let latestAtSecondStart = OSAllocatedUnfairLock<BuildFolderScan?>(initialState: nil)
        var made = 0
        let subject = Subject()
        let scans = BuildFolderScans {
            made += 1
            let number = made
            let running = subject.scans
            return {
                if number == 2 {
                    let latest = await running?.latest
                    latestAtSecondStart.withLock { $0 = latest }
                }
                log.withLock { $0.append("start \(number)") }
                starter.yield()
                if number == 1 {
                    // Not cancellable, like a walk inside a system call.
                    await Task.detached { for await _ in release { break } }.value
                }
                log.withLock { $0.append("end \(number)") }
                return sampleScan([])
            }
        }
        subject.scans = scans
        scans.scanForPanel()
        for await _ in started { break }

        scans.refresh()
        // Only gives a wrongly parallel scan time to start: it can't make a correct one fail.
        try await Task.sleep(for: .milliseconds(200))
        releaser.yield()
        await scans.task?.value

        #expect(log.withLock { $0 } == ["start 1", "end 1", "start 2", "end 2"])
        #expect(latestAtSecondStart.withLock { $0 } == nil)
    }

    @Test("the notification gets the scan's folders when they arrive in time, once")
    func namesInTime() async {
        let scans = scans()
        var delivered: [BuildFolderScan?] = []

        scans.scanForNotification { delivered.append($0) }
        scans.panelClosed()
        await fake.finish(0, scans, with: sampleScan([sampleFolder()]))
        scans.refresh()
        await fake.finish(1, scans)

        #expect(delivered == [sampleScan([sampleFolder()])])
    }

    @Test("the notification goes without names after 10 s, and the scan finishes for the view")
    func lateScan() async {
        let waited = OSAllocatedUnfairLock(initialState: [Duration]())
        let scans = scans { duration in waited.withLock { $0.append(duration) } }
        let (deliveries, deliver) = AsyncStream.makeStream(of: BuildFolderScan?.self)
        var count = 0

        scans.scanForNotification { count += 1; deliver.yield($0) }
        for await delivered in deliveries {
            #expect(delivered == nil)
            break
        }
        scans.panelClosed()
        #expect(scans.task?.isCancelled == false)
        await fake.finish(0, scans, with: sampleScan([sampleFolder()]))

        #expect(scans.latest == sampleScan([sampleFolder()]))
        #expect(count == 1)
        #expect(waited.withLock { $0 } == [.seconds(10)])
    }

    @Test("Refresh carries a waiting notification over to the new scan")
    func refreshWhileWaiting() async {
        let scans = scans()
        var delivered: [BuildFolderScan?] = []

        scans.scanForNotification { delivered.append($0) }
        scans.refresh()
        scans.panelClosed()
        await fake.finish(1, scans, with: sampleScan([sampleFolder()]))

        #expect(delivered == [sampleScan([sampleFolder()])])
    }
}
