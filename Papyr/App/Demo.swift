import AppKit
import PDFKit
import ScreenCaptureKit

extension Notification.Name {
    /// Demo only: a view with `openWindow` opens the window id in `object`.
    static let papyrDemoOpenWindow = Notification.Name("papyr.demo.openWindow")
    static let papyrDemoCreatePDF = Notification.Name("papyr.demo.createPDF")
}

/// Demo and benchmark mode (`PAPYR_DEMO=<scene>` / `PAPYR_BENCH=1`). Inert without the variables.
/// Runs only with `CFFIXED_USER_HOME` set, so settings, signatures and the library never touch the real home folder.
@MainActor
enum Demo {
    static let env = ProcessInfo.processInfo.environment
    static var scene: String? { env["PAPYR_DEMO"] }
    static var active: Bool { scene != nil || env["PAPYR_BENCH"] != nil }
    static var out: URL { URL(fileURLWithPath: env["PAPYR_DEMO_OUT"] ?? "build/media/raw", isDirectory: true) }
    static var dark: Bool { env["PAPYR_APPEARANCE"] == "dark" }
    static var docsFolder: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents/Acme", isDirectory: true) }
    static var docs: [String: URL] = [:]
    static var recents: [URL] = []

    /// applicationWillFinishLaunching: never take focus, fixed appearance, isolated home.
    static func prepare() {
        guard active else { return }
        let fake = env["CFFIXED_USER_HOME"].map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].standardizedFileURL.path
        guard let fake, NSHomeDirectory() == fake, support.hasPrefix(fake) else {
            print("demo: refusing to run without an isolated CFFIXED_USER_HOME"); exit(2)
        }
        // Sample files and the fake Recent list exist before any window draws.
        do { docs = try DemoDocs.write(to: docsFolder) } catch { print("demo: cannot write samples \(error)"); exit(2) }
        recents = ["report", "form", "scan"].compactMap { docs[$0] }
        isolateRecents()
        NSApp.setActivationPolicy(.accessory)
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        PDFLibrary.fixedItems = libraryItems
    }

    static func start() {
        guard active else { return }
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { @MainActor in
            var code: Int32 = 0
            do {
                guard NSDocumentController.shared.recentDocumentURLs == recents else { print("demo: recents not isolated"); exit(2) }
                if env["PAPYR_BENCH"] != nil { try await Bench.run() }
                else { try await DemoScenes.run(scene ?? "") }
            } catch {
                print("demo: FAILED \(error)"); code = 1
            }
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            print("demo: focus stolen = \(front)")
            exit(front ? 3 : code)
        }
    }

    /// Invented library entries: sample files in the fake home with fixed dates.
    static func libraryItems() -> [PDFItem] {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let extra: [(String, String, Int)] = [
            ("Documents/Acme", "Price List 2026.pdf", 3), ("Documents/Acme", "Meeting Notes Q1.pdf", 2), ("Downloads", "Travel Itinerary.pdf", 1),
            ("Downloads", "Warranty Card.pdf", 2), ("Desktop", "Kitchen Manual.pdf", 6), ("Documents/Home", "Lease Agreement.pdf", 4),
            ("Documents/Home", "Utility Bill March.pdf", 1), ("Desktop", "Concert Tickets.pdf", 1), ("Documents/Acme", "Product Catalogue.pdf", 6),
        ]
        var urls = Array(docs.values)
        for (dir, name, pages) in extra {
            let folder = home.appendingPathComponent(dir, isDirectory: true)
            let url = folder.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? DemoDocs.sample(title: (name as NSString).deletingPathExtension, pages: pages).write(to: url)
            }
            urls.append(url)
        }
        let now = Date(timeIntervalSince1970: 1_773_000_000)
        return urls.sorted { $0.path < $1.path }.enumerated().map { i, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return PDFItem(path: url.path, size: Int64(size), modified: now.addingTimeInterval(-Double(i) * 86400 * 3),
                           lastUsed: i % 3 == 0 ? now.addingTimeInterval(-Double(i) * 3600) : nil,
                           added: now.addingTimeInterval(-Double(i) * 7200))
        }
    }
}

extension Demo {
    /// Keeps demo files out of the real Recent Documents list and shows the sample files instead.
    /// (SwiftUI installs its own document controller, so the two methods are exchanged at runtime.)
    static func isolateRecents() {
        let cls: AnyClass = NSDocumentController.self
        for (a, b) in [(#selector(NSDocumentController.noteNewRecentDocumentURL(_:)), #selector(NSDocumentController.papyrDemoNoteRecent(_:))),
                       (#selector(getter: NSDocumentController.recentDocumentURLs), #selector(getter: NSDocumentController.papyrDemoRecents))] {
            if let m1 = class_getInstanceMethod(cls, a), let m2 = class_getInstanceMethod(cls, b) { method_exchangeImplementations(m1, m2) }
        }
    }
}

extension NSDocumentController {
    @objc func papyrDemoNoteRecent(_ url: URL) {}
    @objc var papyrDemoRecents: [URL] { MainActor.assumeIsolated { Demo.recents } }
}

// MARK: - Recorder

/// Captures our own windows (never other apps) into numbered PNGs and writes frames.json: per frame the raw window image
/// (transparent rounded corners, no shadow), pointer position and click state in window points, and the caption.
/// scripts/compose.swift places them on a desktop with menu bar, shadow, pointer and caption pill.
@MainActor
final class DemoRecorder {
    let dir: URL
    var window: NSWindow
    var cursor: CGPoint?
    var caption: String?
    private var pulse = 0
    private var rawName: String?
    private var frames: [[String: Any]] = []
    private var count = 0
    let scale: CGFloat = 2
    static let fps = 15.0
    private static let clear = CGColor(gray: 0, alpha: 0)

    init(dir: URL, window: NSWindow) {
        self.dir = dir; self.window = window
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// Titles of the app's real menus (without the app menu), for the composed menu bar.
    static var menuTitles: [String] { (NSApp.mainMenu?.items ?? []).dropFirst().filter { !$0.isHidden }.map(\.title) }

    /// Our visible windows that overlap the recorded one (the window itself, sheets, popovers).
    private func grab() async -> CGImage? {
        guard let screen = window.screen ?? NSScreen.main,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.displayID == number }) else { return nil }
        let pid = ProcessInfo.processInfo.processIdentifier
        let mine = content.windows.filter { $0.owningApplication?.processID == pid && $0.frame.intersects(topLeft(window.frame)) && $0.isOnScreen }
        guard !mine.isEmpty else { return nil }
        let filter = SCContentFilter(display: display, including: mine)
        let cfg = SCStreamConfiguration()
        let r = topLeft(window.frame)
        cfg.sourceRect = CGRect(x: r.minX - display.frame.minX, y: r.minY - display.frame.minY, width: r.width, height: r.height)
        cfg.width = Int(r.width * scale); cfg.height = Int(r.height * scale)
        cfg.showsCursor = false
        cfg.backgroundColor = Self.clear
        cfg.captureResolution = .best
        do { return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) } catch { print("demo: capture failed \(error)"); return nil }
    }

    /// Global top-left coordinates (ScreenCaptureKit) of an AppKit frame.
    private func topLeft(_ r: CGRect) -> CGRect {
        let h = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }

    static func settle(_ s: Double = 0.12) async { try? await Task.sleep(for: .seconds(s)) }

    /// One frame shown for `duration` seconds; `fresh: false` reuses the last capture (pointer-only changes).
    func frame(_ duration: Double = 1.0 / 15, fresh: Bool = true) async {
        if fresh || rawName == nil, let img = await grab() {
            count += 1
            let name = String(format: "w%04d.png", count)
            try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name))
            rawName = name
        }
        guard let rawName else { return }
        var f: [String: Any] = ["file": rawName, "duration": duration, "pulse": pulse, "caption": caption ?? ""]
        if let c = cursor { f["cursor"] = [Double(c.x), Double(c.y)] }
        f["buttons"] = Self.buttons(window)
        frames.append(f)
        if pulse > 0 { pulse -= 1 }
    }

    /// A held result: the click ripple is over by then.
    func hold(_ seconds: Double) async {
        pulse = 0
        await Self.settle()
        await frame(seconds)
    }

    /// Records real time for animations (sheets, progress), about `fps` frames per second.
    func record(_ seconds: Double) async {
        let n = max(Int(seconds * Self.fps), 1)
        for _ in 0..<n {
            let t = Date()
            await frame()
            let left = 1 / Self.fps - Date().timeIntervalSince(t)
            if left > 0 { await Self.settle(left) }
        }
    }

    func glide(to p: CGPoint, _ seconds: Double = 0.6, during: ((Double) -> Void)? = nil) async {
        let from = cursor ?? CGPoint(x: window.frame.width * 0.6, y: window.frame.height * 0.7)
        let n = max(Int(seconds * Self.fps), 2)
        for i in 1...n {
            let t = Double(i) / Double(n), e = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
            cursor = CGPoint(x: from.x + (p.x - from.x) * e, y: from.y + (p.y - from.y) * e)
            during?(e)
            await frame(fresh: during != nil)
        }
    }

    /// Close, minimize and zoom button rects in window points (top-left origin): the demo app never becomes active,
    /// so the composer paints them in their active colours.
    static func buttons(_ w: NSWindow) -> [[Double]] {
        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { type in
            guard let b = w.standardWindowButton(type), !b.isHidden, b.window === w else { return nil }
            let r = b.convert(b.bounds, to: nil)
            return [Double(r.minX), Double(w.frame.height - r.maxY), Double(r.width), Double(r.height)]
        }
    }

    func click() { pulse = 5 }

    func say(_ text: String?) { caption = text }

    func finish() throws {
        let data = try JSONSerialization.data(withJSONObject: ["fps": Self.fps, "scale": Double(scale), "dark": Demo.dark,
                                                               "menus": Self.menuTitles, "frames": frames], options: .prettyPrinted)
        try data.write(to: dir.appendingPathComponent("frames.json"))
    }

    /// Still image of the window alone (transparent corners); the composer adds desktop and shadow.
    func still(_ url: URL) async {
        await Self.settle(0.3)
        guard let img = await grab() else { print("demo: no capture for \(url.lastPathComponent)"); return }
        try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: url)
        try? JSONSerialization.data(withJSONObject: Self.buttons(window)).write(to: url.deletingPathExtension().appendingPathExtension("json"))
    }
}
