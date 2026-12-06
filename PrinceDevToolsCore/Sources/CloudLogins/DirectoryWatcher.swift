import CoreServices
import Foundation

/// Calls `onChange` on the main actor when something in a watched CLI config/cache directory
/// changes (AWS SSO cache, gcloud config, or Azure config), so external logins and logouts are
/// detected immediately rather than waiting for the next deadline tick.
/// Restarts its stream when the directory itself appears or is removed.
@MainActor
public final class DirectoryWatcher {
    /// How long File System Events coalesces changes before delivering a batch.
    private static let latency: CFTimeInterval = 1

    private let directory: URL
    private let fileNames: Set<String>?
    private let onChange: @MainActor () -> Void
    private var stream: FSEventStreamRef?

    /// With `fileNames`, only changes to those files directly in `directory` (plus root creation /
    /// removal or dropped-event rescans) trigger `onChange`. With `nil`, any change in `directory`
    /// triggers `onChange`.
    public init(directory: URL, fileNames: Set<String>? = nil, onChange: @escaping @MainActor () -> Void) {
        self.directory = directory
        self.fileNames = fileNames
        self.onChange = onChange
        start()
    }

    isolated deinit {
        stop()
    }

    private final class WeakBox {
        weak var watcher: DirectoryWatcher?
        init(_ watcher: DirectoryWatcher) { self.watcher = watcher }
    }

    private func start() {
        let box = WeakBox(self)
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passRetained(box).toOpaque(),
            retain: { ptr in
                guard let ptr else { return nil }
                _ = Unmanaged<WeakBox>.fromOpaque(ptr).retain()
                return UnsafeRawPointer(ptr)
            },
            release: { ptr in
                guard let ptr else { return }
                Unmanaged<WeakBox>.fromOpaque(ptr).release()
            },
            copyDescription: nil)
        var flags = kFSEventStreamCreateFlagWatchRoot
        if fileNames != nil {
            flags |= kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
        }
        guard let stream = FSEventStreamCreate(
            nil,
            Self.callback,
            &context,
            [directory.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            Self.latency,
            FSEventStreamCreateFlags(flags))
        else {
            Unmanaged.passUnretained(box).release()
            return
        }
        // FSEventStreamCreate retained `box` via context.retain; balance our initial passRetained.
        Unmanaged.passUnretained(box).release()
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }
        self.stream = stream
    }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func isRelevant(path: String, flags: FSEventStreamEventFlags) -> Bool {
        guard let fileNames else { return true }
        let rescan = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs
                | kFSEventStreamEventFlagUserDropped
                | kFSEventStreamEventFlagKernelDropped)
        if flags & rescan != 0 { return true }
        var dirs: Set<String> = [directory.standardizedFileURL.path]
        if let resolved = Darwin.realpath(directory.path, nil) {
            dirs.insert(String(cString: resolved))
            free(resolved)
        }
        let targets = Set(dirs.flatMap { dir in
            let base = dir.hasSuffix("/") ? dir : "\(dir)/"
            return fileNames.map { base + $0 }
        })
        return targets.contains(path)
    }

    private func handle(rootChanged: Bool, events: [(path: String, flags: FSEventStreamEventFlags)]) {
        if rootChanged {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.stream != nil else { return }
                self.stop()
                self.start()
            }
        }
        if rootChanged || events.contains(where: { isRelevant(path: $0.path, flags: $0.flags) }) {
            onChange()
        }
    }

    private static let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
        guard let info,
              let watcher = Unmanaged<WeakBox>.fromOpaque(info).takeUnretainedValue().watcher
        else { return }
        let rootChanged = (0..<count).contains {
            flags[$0] & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0
        }
        let names: [String] = watcher.fileNames == nil
            ? []
            : (Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? [])
        let events = (0..<count).map { (path: $0 < names.count ? names[$0] : "", flags: flags[$0]) }
        MainActor.assumeIsolated { watcher.handle(rootChanged: rootChanged, events: events) }
    }
}
