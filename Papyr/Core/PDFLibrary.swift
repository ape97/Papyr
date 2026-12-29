import AppKit
import QuickLookThumbnailing

struct PDFItem: Identifiable, Codable, Hashable {
    var path: String
    var size: Int64
    var modified: Date
    var lastUsed: Date?
    var added: Date?

    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var folder: String { ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath }
    var lastUsedSort: Date { lastUsed ?? .distantPast }
    var addedSort: Date { added ?? modified }

    /// Coarse location used by the library's folder list ("Downloads", "iCloud Drive", "Documents" …).
    var location: String {
        let home = NSHomeDirectory() + "/"
        guard path.hasPrefix(home) else { return "Other Volumes" }
        let parts = path.dropFirst(home.count).split(separator: "/").map(String.init)
        if parts.count > 1, parts[0] == "Library", parts[1] == "Mobile Documents" {
            return parts.count > 2 && parts[2] == "com~apple~CloudDocs" ? "iCloud Drive" : "iCloud Apps"
        }
        if parts.count <= 1 { return "Home" }
        return parts[0]
    }
    var url: URL { URL(fileURLWithPath: path) }
}

/// Every PDF on the Mac, straight from Spotlight's index (live, no own crawling) with a disk cache so the list is there instantly.
@MainActor @Observable
final class PDFLibrary {
    static let shared = PDFLibrary()

    private(set) var items: [PDFItem] = []
    private(set) var isGathering = false
    var includeSystem = false { didSet { if includeSystem != oldValue { restart() } } }

    @ObservationIgnored private let query = NSMetadataQuery()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private let cacheURL: URL
    @ObservationIgnored private var reloadTask: Task<Void, Never>?

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Papyr", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        cacheURL = dir.appendingPathComponent("library-cache.json")
        if let data = try? Data(contentsOf: cacheURL), let cached = try? JSONDecoder().decode([PDFItem].self, from: data) { items = cached }
    }

    /// Demo and benchmark runs list fixed files instead of the Mac's own PDFs.
    static var fixedItems: (() -> [PDFItem])?

    /// Starts (or resumes) the live query; called when the library window opens.
    func start() {
        if let fixed = Self.fixedItems { items = fixed(); return }
        guard !started else { return }
        started = true
        query.predicate = NSPredicate(format: "kMDItemContentType == 'com.adobe.pdf'")
        query.notificationBatchingInterval = 1
        let nc = NotificationCenter.default
        for name in [NSNotification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            observers.append(nc.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleReload() }
            })
        }
        restart()
    }

    /// Stops the Spotlight query (library window closed); `start()` resumes it.
    func stop() {
        guard started else { return }
        started = false
        reloadTask?.cancel()
        query.stop()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        isGathering = false
    }

    func restart() {
        query.stop()
        // Plain Spotlight scopes only: the iCloud scopes reject raw kMDItem predicates (and iCloud Drive lives under the home folder anyway).
        query.searchScopes = includeSystem ? [NSMetadataQueryLocalComputerScope] : [NSMetadataQueryUserHomeScope]
        isGathering = true
        query.start()
    }

    /// Spotlight can report in bursts: collapse them into one reload per second.
    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.reload() }
        }
    }

    private func reload() {
        query.disableUpdates()
        defer { query.enableUpdates() }
        var byPath: [String: PDFItem] = [:]
        for case let r as NSMetadataItem in query.results {
            guard let path = r.value(forAttribute: NSMetadataItemPathKey) as? String, Self.isRelevant(path, includeSystem: includeSystem) else { continue }
            byPath[path] = PDFItem(
                path: path,
                size: (r.value(forAttribute: NSMetadataItemFSSizeKey) as? NSNumber)?.int64Value ?? 0,
                modified: r.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date ?? .distantPast,
                lastUsed: r.value(forAttribute: NSMetadataItemLastUsedDateKey) as? Date,
                added: r.value(forAttribute: "kMDItemDateAdded") as? Date)
        }
        isGathering = false
        items = Array(byPath.values)
        let snapshot = items, url = cacheURL
        DispatchQueue.global(qos: .utility).async {
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
        }
    }

    /// Hides caches, app bundles, build output and other files nobody opens on purpose.
    nonisolated static func isRelevant(_ path: String, includeSystem: Bool) -> Bool {
        let always = ["/.Trash/", "/Library/Caches/", "/node_modules/", "/DerivedData/", "/.build/", "/.git/"]
        if always.contains(where: { path.contains($0) }) { return false }
        if includeSystem { return true }
        let noise = ["/Library/Containers/", "/Library/Group Containers/", "/Library/Application Support/", "/Library/Developer/",
                     "/Library/Mail/", "/Library/Logs/", "/Library/Saved Application State/", ".app/", "/site-packages/", "/.venv/"]
        if noise.contains(where: { path.contains($0) }) { return false }
        // Only the real ~/Library is skipped (iCloud Drive lives in it); a folder that is merely named "Library" stays.
        let homeLibrary = NSHomeDirectory() + "/Library/"
        if path.hasPrefix(homeLibrary), !path.hasPrefix(homeLibrary + "Mobile Documents/") { return false }
        return true
    }

    /// Files opened recently: Spotlight's last-used date plus what was opened in Papyr itself.
    func recent(limit: Int = 12) -> [PDFItem] {
        let own = NSDocumentController.shared.recentDocumentURLs.map(\.path)
        let boost = Dictionary(uniqueKeysWithValues: own.enumerated().map { ($1, Date().addingTimeInterval(-Double($0))) })
        return items.map { item -> PDFItem in
            var i = item
            if let b = boost[item.path] { i.lastUsed = max(b, item.lastUsed ?? .distantPast) }
            return i
        }
        .filter { $0.lastUsed != nil }
        .sorted { $0.lastUsedSort > $1.lastUsedSort }
        .prefix(limit).map { $0 }
    }

    /// Newest files by the date they arrived on this Mac (downloads, copies, saves).
    func recentlyAdded(limit: Int = 12) -> [PDFItem] {
        items.filter { $0.added != nil }.sorted { $0.addedSort > $1.addedSort }.prefix(limit).map { $0 }
    }
}

/// Small previews from the system's Quick Look thumbnail service (cached by macOS, plus a memory cache here).
enum Thumbnails {
    private static let cache = NSCache<NSString, NSImage>()

    static func image(for url: URL, size: CGSize) async -> NSImage? {
        let key = "\(url.path)-\(Int(size.width))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        guard let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return nil }
        let img = NSImage(cgImage: rep.cgImage, size: size)
        cache.setObject(img, forKey: key)
        return img
    }
}
