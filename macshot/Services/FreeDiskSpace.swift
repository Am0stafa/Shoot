import Foundation

/// How much space is left on the disk a folder is on. A URL keeps the first
/// answer it gets, so every look asks a new one.
nonisolated enum FreeDiskSpace {
    /// What is free at this moment.
    static func now(at folder: URL) -> Int64? {
        values(.volumeAvailableCapacityKey, at: folder)?.volumeAvailableCapacity.map(Int64.init)
    }

    /// The same with what macOS clears away for something the user asked for,
    /// such as caches.
    static func afterClearing(at folder: URL) -> Int64? {
        values(.volumeAvailableCapacityForImportantUsageKey, at: folder)?.volumeAvailableCapacityForImportantUsage
    }

    private static func values(_ key: URLResourceKey, at folder: URL) -> URLResourceValues? {
        try? URL(fileURLWithPath: folder.path, isDirectory: true).resourceValues(forKeys: [key])
    }
}
