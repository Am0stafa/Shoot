import CoreServices
import Foundation

/// Says when something in a folder, or in a folder inside it, has changed: a
/// file was added, renamed, removed or written to. Several changes in a row
/// are one.
nonisolated final class FolderWatcher: @unchecked Sendable {
    private final class Listener: Sendable {
        let onChange: @Sendable () -> Void
        init(_ onChange: @escaping @Sendable () -> Void) { self.onChange = onChange }
    }

    private let stream: FSEventStreamRef

    /// - Parameters:
    ///   - folder: It may also be created later.
    ///   - latency: How long changes are collected before they are reported.
    ///   - onChange: Called on a background queue.
    init?(_ folder: URL, latency: TimeInterval = 1, onChange: @escaping @Sendable () -> Void) {
        // The stream owns the listener: a last call may still be on its way
        // when the watcher is gone.
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passRetained(Listener(onChange)).toOpaque(), retain: nil,
                                           release: { $0.map { Unmanaged<Listener>.fromOpaque($0).release() } }, copyDescription: nil)
        guard let stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<Listener>.fromOpaque(info).takeUnretainedValue().onChange()
        }, &context, [folder.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
           FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "macshot.folder-watcher", qos: .utility))
        FSEventStreamStart(stream)
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
