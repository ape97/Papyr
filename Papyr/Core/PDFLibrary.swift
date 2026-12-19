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

    /// Coarse location used by the library's folder list ("Downloads", "iCloud Drive" …).
    var location: String {
        let home = NSHomeDirectory() + "/"
        guard path.hasPrefix(home) else { return "Other volumes" }
        let parts = path.dropFirst(home.count).split(separator: "/").map(String.init)
        if parts.count > 1, parts[0] == "Library", parts[1] == "Mobile Documents" {
            return parts.count > 2 && parts[2] == "com~apple~CloudDocs" ? "iCloud Drive" : "iCloud (apps)"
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

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Papyr", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        cacheURL = dir.appendingPathComponent("library-cache.json")
        if let data = try? Data(contentsOf: cacheURL), let cached = try? JSONDecoder().decode([PDFItem].self, from: data) { items = cached }
    }

    func start() {
        guard !started else { return }
        started = true
        query.predicate = NSPredicate(format: "kMDItemContentType == 'com.adobe.pdf'")
        query.notificationBatchingInterval = 1
        let nc = NotificationCenter.default
        for name in [NSNotification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            observers.append(nc.addObserver(forName: name, object: query, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reload() }
            })
        }
        restart()
    }

    func restart() {
        query.stop()
        // Plain Spotlight scopes only: the iCloud scopes reject raw kMDItem predicates (and iCloud Drive lives under the home folder anyway).
        query.searchScopes = includeSystem ? [NSMetadataQueryLocalComputerScope] : [NSMetadataQueryUserHomeScope]
        isGathering = true
        query.start()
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
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: cacheURL, options: .atomic) }
    }

    /// Hides caches, app bundles, build output and other files nobody opens on purpose.
    nonisolated static func isRelevant(_ path: String, includeSystem: Bool) -> Bool {
        let always = ["/.Trash/", "/Library/Caches/", "/node_modules/", "/DerivedData/", "/.git/"]
        if always.contains(where: { path.contains($0) }) { return false }
        if includeSystem { return true }
        let noise = ["/Library/Containers/", "/Library/Group Containers/", "/Library/Application Support/", "/Library/Developer/",
                     "/Library/Mail/", "/Library/Logs/", "/Library/Saved Application State/", ".app/", "/build/", "/.build/", "/site-packages/", "/.venv/"]
        if noise.contains(where: { path.contains($0) }) { return false }
        if path.contains("/Library/"), !path.contains("/Library/Mobile Documents/") { return false }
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
