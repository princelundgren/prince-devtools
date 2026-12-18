import Darwin
import Dispatch
import Foundation
import os

/// Drains a pipe's read `FileHandle` via a non-blocking `DispatchSourceRead` so reads can be
/// cancelled without blocking a worker thread or racing `FileHandle.close()`.
final class PipeReader: Sendable {
    static let defaultMaxBufferedBytes = 16 * 1024 * 1024
    private static let chunkSize = 8 * 1024
    private static let maxBytesPerPass = 64 * 1024

    private struct State: Sendable {
        var fd: Int32 = -1
        var source: (any DispatchSourceRead)?
        var data = Data()
        var closed = false
        var onEOF: (@Sendable () -> Void)?
    }

    private let handle: FileHandle
    private let maxBufferedBytes: Int
    private let lock = OSAllocatedUnfairLock(initialState: State())

    init(handle: FileHandle, maxBufferedBytes: Int = defaultMaxBufferedBytes) {
        self.handle = handle
        self.maxBufferedBytes = max(0, maxBufferedBytes)
    }

    deinit {
        close()
    }

    func start(onEOF: @escaping @Sendable () -> Void) {
        let failedToStart = lock.withLock { state -> Bool in
            guard !state.closed, state.source == nil else { return false }
            let descriptor = handle.fileDescriptor
            let flags = Darwin.fcntl(descriptor, F_GETFL)
            guard flags >= 0, Darwin.fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
                state.closed = true
                return true
            }
            state.fd = descriptor
            state.onEOF = onEOF

            let readSource = DispatchSource.makeReadSource(
                fileDescriptor: descriptor,
                queue: DispatchQueue.global(qos: .utility))
            readSource.setEventHandler { [weak self] in
                self?.drainAvailable()
            }
            // Close the handle only in the cancel handler, after libdispatch stops tracking the fd.
            let readHandle = handle
            readSource.setCancelHandler {
                try? readHandle.close()
            }
            state.source = readSource
            readSource.activate()
            return false
        }

        if failedToStart {
            try? handle.close()
            onEOF()
        }
    }

    func close() {
        enum CloseAction: Sendable {
            case none
            case cancelSource(any DispatchSourceRead)
            case closeHandle
        }

        let action = lock.withLock { state -> CloseAction in
            guard !state.closed else { return .none }
            state.closed = true
            state.onEOF = nil
            if let activeSource = state.source {
                state.source = nil
                return .cancelSource(activeSource)
            }
            return .closeHandle
        }

        switch action {
        case .none:
            break
        case .cancelSource(let activeSource):
            activeSource.cancel()
        case .closeHandle:
            try? handle.close()
        }
    }

    func collectedData() -> Data {
        lock.withLock { state in state.data }
    }

    private func drainAvailable() {
        var buffer = [UInt8](repeating: 0, count: Self.chunkSize)
        let completion = lock.withLockUnchecked { state -> (source: (any DispatchSourceRead)?, onEOF: (@Sendable () -> Void)?) in
            guard !state.closed else { return (nil, nil) }
            var bytesReadThisPass = 0
            while bytesReadThisPass < Self.maxBytesPerPass {
                let requestCount = min(buffer.count, Self.maxBytesPerPass - bytesReadThisPass)
                let count = Darwin.read(state.fd, &buffer, requestCount)
                if count > 0 {
                    bytesReadThisPass += count
                    let remainingCapacity = maxBufferedBytes - state.data.count
                    if remainingCapacity > 0 {
                        state.data.append(contentsOf: buffer[0..<min(count, remainingCapacity)])
                    }
                } else if count == 0 {
                    return Self.finishLocked(&state)
                } else if errno == EINTR {
                    continue
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    return (nil, nil)
                } else {
                    return Self.finishLocked(&state)
                }
            }
            return (nil, nil)
        }
        completion.source?.cancel()
        completion.onEOF?()
    }

    private static func finishLocked(
        _ state: inout State
    ) -> (source: (any DispatchSourceRead)?, onEOF: (@Sendable () -> Void)?) {
        state.closed = true
        let activeSource = state.source
        state.source = nil
        let callback = state.onEOF
        state.onEOF = nil
        return (activeSource, callback)
    }
}
