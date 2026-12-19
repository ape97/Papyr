import Foundation

/// iCloud Drive files that are only placeholders ("evicted") must be downloaded before a plain read, or the read
/// blocks. Documents opened through NSDocument rely on the system's coordinated download instead.
enum CloudFile {
    struct TimedOut: LocalizedError {
        let name: String
        var errorDescription: String? { String(localized: "“\(name)” did not finish downloading from iCloud. Try again later.") }
    }

    /// Only a file with no local data waits for a download; a stale but readable local copy (`.downloaded`, e.g.
    /// offline) is read as is, and non-iCloud files (nil) need nothing.
    static func needsDownload(_ status: URLUbiquitousItemDownloadingStatus?) -> Bool { status == .notDownloaded }

    static func needsDownload(_ url: URL) -> Bool { needsDownload(status(of: url)) }

    static func status(of url: URL) -> URLUbiquitousItemDownloadingStatus? {
        (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus
    }

    /// Starts the download if needed and waits (bounded, off the main thread) until the file is current.
    /// `status` and `start` are injectable for tests.
    static func materialize(_ url: URL, timeout: TimeInterval = 120, interval: TimeInterval = 0.5,
                            status: @Sendable (URL) -> URLUbiquitousItemDownloadingStatus? = { CloudFile.status(of: $0) },
                            start: @Sendable (URL) throws -> Void = { try FileManager.default.startDownloadingUbiquitousItem(at: $0) }) async throws -> URL {
        guard needsDownload(status(url)) else { return url }
        try start(url)
        let deadline = Date().addingTimeInterval(timeout)
        while needsDownload(status(url)) {
            if Date() >= deadline { throw TimedOut(name: url.lastPathComponent) }
            try await Task.sleep(for: .seconds(interval))
        }
        return url
    }
}
