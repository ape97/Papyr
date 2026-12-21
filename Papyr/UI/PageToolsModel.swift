import AppKit
import PDFKit

/// The page tools behind the toolbar's Tools button: one descriptor per tile (a new tool = one entry here plus its
/// sheet in PageToolSheets), page scopes, the size check after inserting pages and the off-main apply runner.
enum PageTool: String, CaseIterable, Identifiable {
    case pageSize, removeBlank, halve, stamp, watermark, nup, booklet, split, extractImages
    var id: String { rawValue }
}

struct PageToolInfo: Identifiable {
    enum Group: String, CaseIterable {
        case pages, add, layout, extract
        var title: String {
            switch self {
            case .pages: String(localized: "Pages")
            case .add: String(localized: "Add")
            case .layout: String(localized: "Layout")
            case .extract: String(localized: "Split & Extract")
            }
        }
    }
    let tool: PageTool
    let group: Group
    let title: String
    let detail: String
    let symbol: String
    /// Changes the document (one undo step); false: writes files and leaves the document alone.
    let edits: Bool
    var id: PageTool { tool }

    static let all: [PageToolInfo] = [
        PageToolInfo(tool: .pageSize, group: .pages, title: String(localized: "Page Size"),
                     detail: String(localized: "Make every page A4, Letter or any size."), symbol: "arrow.up.left.and.arrow.down.right", edits: true),
        PageToolInfo(tool: .removeBlank, group: .pages, title: String(localized: "Remove Blank Pages"),
                     detail: String(localized: "Find empty pages and delete them."), symbol: "doc.badge.ellipsis", edits: true),
        PageToolInfo(tool: .halve, group: .pages, title: String(localized: "Halve Pages"),
                     detail: String(localized: "Split scanned double pages in two."), symbol: "rectangle.split.2x1", edits: true),
        PageToolInfo(tool: .stamp, group: .add, title: String(localized: "Page Numbers"),
                     detail: String(localized: "Add page numbers, header and footer."), symbol: "number", edits: true),
        PageToolInfo(tool: .watermark, group: .add, title: String(localized: "Watermark"),
                     detail: String(localized: "Stamp text or a picture on pages."), symbol: "drop", edits: true),
        PageToolInfo(tool: .nup, group: .layout, title: String(localized: "Pages per Sheet"),
                     detail: String(localized: "Put 2, 4 or more pages on one sheet."), symbol: "square.grid.2x2", edits: true),
        PageToolInfo(tool: .booklet, group: .layout, title: String(localized: "Booklet"),
                     detail: String(localized: "Arrange pages to print and fold."), symbol: "book", edits: true),
        PageToolInfo(tool: .split, group: .extract, title: String(localized: "Split PDF"),
                     detail: String(localized: "Save parts of the PDF as new files."), symbol: "scissors", edits: false),
        PageToolInfo(tool: .extractImages, group: .extract, title: String(localized: "Extract Images"),
                     detail: String(localized: "Save the pictures inside the PDF."), symbol: "photo.on.rectangle.angled", edits: false),
    ]

    static func info(_ tool: PageTool) -> PageToolInfo { all.first { $0.tool == tool }! }

    /// Why the tools cannot run on this document right now; nil = they can.
    @MainActor static func blocker(_ file: PDFFile) -> String? {
        if file.pdf.isLocked { return String(localized: "Unlock the PDF to use the page tools.") }
        if file.pdf.pageCount == 0 { return String(localized: "Add pages first.") }
        return nil
    }
}

// MARK: Scope

enum PageScope: String, CaseIterable, Identifiable {
    case all, current, selected, range
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: String(localized: "All Pages")
        case .current: String(localized: "This Page")
        case .selected: String(localized: "Selected")
        case .range: String(localized: "Range")
        }
    }

    /// "1-3, 5, 8-" (1-based, open end = last page) as sorted 0-based pages; nil when empty or out of range.
    static func parseRange(_ text: String, count: Int) -> [Int]? {
        var out = Set<Int>()
        for part in text.split(whereSeparator: { $0 == "," || $0 == ";" }) {
            let s = part.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "–", with: "-")
            guard !s.isEmpty else { continue }
            let ends = s.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard ends.count <= 2, let a = ends[0].isEmpty ? 1 : Int(ends[0]) else { return nil }
            let b = ends.count == 1 ? a : (ends[1].isEmpty ? count : Int(ends[1]) ?? -1)
            guard a >= 1, b >= a, b <= count else { return nil }
            out.formUnion((a - 1)...(b - 1))
        }
        return out.isEmpty ? nil : out.sorted()
    }

    /// Pages the scope means (0-based, sorted); nil = all pages. Throws a plain message for an unusable range.
    func pages(range: String, current: Int, selected: [Int], count: Int) throws -> [Int]? {
        switch self {
        case .all: return nil
        case .current: return [min(max(current, 0), max(count - 1, 0))]
        case .selected: return selected.isEmpty ? [min(max(current, 0), max(count - 1, 0))] : selected.sorted()
        case .range:
            guard let list = PageScope.parseRange(range, count: count) else {
                throw PageTools.Failure.invalid(String(localized: "Enter pages like 1-3, 5 (this PDF has \(count) pages)."))
            }
            return list
        }
    }
}

// MARK: Size check after inserting pages

enum SizeMatch {
    /// A chip offer: resize `pages` to `target` (orientation auto, fit).
    struct Suggestion {
        let pages: [PDFPage]
        let target: PageTools.ResizeOptions.Target
        /// "A4" or "210 × 420 mm".
        let label: String
        /// Pages came from images opened as a document: fit with a margin, any paper may be chosen.
        let images: Bool
    }

    /// Paper for new pages: Letter in regions that use it, else A4.
    static var defaultPaper: PageTools.Paper {
        let letter: Set<String> = ["US", "CA", "MX", "PH", "CL", "CO", "VE", "PR", "GT", "CR", "PA", "DO", "SV", "NI", "BO"]
        return letter.contains(Locale.current.region?.identifier ?? "") ? .letter : .a4
    }

    /// Papers offered for image pages and new documents.
    static let papers: [PageTools.Paper] = [.a4, .letter, .a5, .legal, .a3]

    static func portrait(_ s: CGSize) -> CGSize { CGSize(width: min(s.width, s.height), height: max(s.width, s.height)) }

    static func target(for size: CGSize) -> (PageTools.ResizeOptions.Target, String) {
        let p = portrait(size)
        if let m = PageTools.Paper.match(p) { return (.paper(m.paper), m.paper.name) }
        return (.size(p), PageTools.describe(p))
    }

    /// True when `page` would change if fitted to `target` (portrait or landscape like the page; 1 mm tolerance).
    static func differs(_ page: PDFPage, from target: CGSize) -> Bool {
        let d = PageGeometry.displaySize(page)
        return !PageTools.same(d, PageTools.oriented(target, for: d, .auto))
    }

    /// Offer after `inserted` landed in `doc`: when an inserted page differs from the size most other pages share.
    static func afterInsert(_ doc: PDFDocument, inserted: [PDFPage]) -> Suggestion? {
        let fresh = Set(inserted.map(ObjectIdentifier.init))
        var counts: [(size: CGSize, n: Int)] = []
        for i in 0..<doc.pageCount {
            guard let p = doc.page(at: i), !fresh.contains(ObjectIdentifier(p)) else { continue }
            let s = portrait(PageGeometry.displaySize(p))
            if let k = counts.firstIndex(where: { PageTools.same($0.size, s) }) { counts[k].n += 1 } else { counts.append((s, 1)) }
        }
        guard let major = counts.max(by: { $0.n < $1.n })?.size else { return nil }
        let odd = inserted.filter { doc.index(for: $0) != NSNotFound && differs($0, from: major) }
        guard !odd.isEmpty else { return nil }
        let t = target(for: major)
        return Suggestion(pages: odd, target: t.0, label: t.1, images: false)
    }

    /// Offer for a document converted from images: its pages are not on a paper size yet.
    static func forImages(_ doc: PDFDocument) -> Suggestion? {
        let pages = PageTools.pages(of: doc)
        guard !pages.isEmpty, pages.contains(where: { PageTools.Paper.match(PageGeometry.displaySize($0)) == nil }) else { return nil }
        let paper = defaultPaper
        return Suggestion(pages: pages, target: .paper(paper), label: paper.name, images: true)
    }

    /// Resize options the chip applies (pages as indices in `doc`; picture documents: all pages, since background
    /// text recognition may have swapped the page objects meanwhile).
    static func options(_ s: Suggestion, in doc: PDFDocument, paper: PageTools.Paper? = nil) -> PageTools.ResizeOptions {
        let list = s.images ? nil : s.pages.map { doc.index(for: $0) }.filter { $0 != NSNotFound }
        return PageTools.ResizeOptions(target: paper.map { .paper($0) } ?? s.target, orientation: .auto, scaling: .fit,
                                       margin: s.images ? 10 * PageTools.mm : 0, pages: list, onlyDiffering: true)
    }
}

// MARK: Running

/// Hands plain data (file bytes) to a background task. PDFKit objects stay on the main thread.
struct Unchecked<T>: @unchecked Sendable { let value: T }

@MainActor
enum PageToolRunner {
    /// Computes the plan, then performs it as ONE undo step. Returns the number of pages created. Runs on the main
    /// thread: PDFKit raised exceptions when pages were rebuilt off it (the task then never finished).
    static func run(_ file: PDFFile, name: String, plan make: (PDFDocument) throws -> PageTools.Plan) async throws -> Int {
        file.onBody { $0.finish() }
        let plan = try await soon { try make(file.pdf) }
        guard plan.changed > 0 else { throw PageTools.Failure.nothingToDo }
        return file.apply(plan, name: name)
    }

    /// Runs `work` on the main actor once the current frame (spinner, "Working…") has drawn.
    static func soon<T>(_ work: () throws -> T) async throws -> T {
        try? await Task.sleep(for: .milliseconds(30))
        return try work()
    }

    /// Runs plain work without PDFKit objects (writing files) off the main thread.
    static func background<T>(_ work: @escaping () throws -> T) async throws -> T {
        let job = Unchecked(value: work)
        return try await Task.detached(priority: .userInitiated) { Unchecked(value: Result { try job.value() }) }.value.value.get()
    }

    /// Resizes as the "Match" chip does; returns the pages changed.
    static func match(_ file: PDFFile, _ s: SizeMatch.Suggestion, paper: PageTools.Paper? = nil) async throws -> Int {
        let o = SizeMatch.options(s, in: file.pdf, paper: paper)
        return try await run(file, name: String(localized: "Match Page Sizes")) { try PageTools.resizePlan($0, o) }
    }
}

// MARK: Output folders

@MainActor
enum OutputFolder {
    static let key = "pageToolsFolder"

    /// Directory chooser starting at the last folder used.
    static func choose(prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = prompt
        if let last = UserDefaults.standard.string(forKey: key) { panel.directoryURL = URL(fileURLWithPath: last, isDirectory: true) }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        UserDefaults.standard.set(url.path, forKey: key)
        return url
    }

    /// `name.ext` in `dir`, or "name 2.ext", "name 3.ext"... so nothing is overwritten.
    nonisolated static func free(_ name: String, ext: String, in dir: URL) -> URL {
        let fm = FileManager.default
        var url = dir.appendingPathComponent(name).appendingPathExtension(ext)
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(name) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return url
    }
}

// MARK: Saving to a folder (Split PDF, Extract Images)

extension ToolSheetState {
    /// Writes the split parts as new PDF files in `dir` (never overwriting), then shows the result in the sheet.
    func saveSplit(_ ws: Workspace, _ mode: PageTools.SplitMode, base: String, into dir: URL) async {
        error = nil; working = true
        defer { working = false }
        try? await Task.sleep(for: .milliseconds(30))   // let the spinner show before the export runs
        do {
            let files = try ws.file.exportSplit(mode, baseName: base)
            let job = Unchecked(value: files)
            try await PageToolRunner.background {
                for f in job.value { try f.data.write(to: OutputFolder.free(f.name, ext: "pdf", in: dir), options: .withoutOverwriting) }
            }
            doneFolder = dir
            doneText = String(localized: "Saved \(plural(files.count, "file")).")
            if let note = ShareActions.liftedNotice(ws.file) { ws.show(note) }
        } catch { self.error = Self.explain(error) }
    }

    /// Writes the pictures of `pages` (nil = all) as JPEG/PNG files in `dir` (never overwriting).
    func saveImages(_ ws: Workspace, pages: [Int]?, into dir: URL) async {
        error = nil; working = true
        defer { working = false }
        try? await Task.sleep(for: .milliseconds(30))
        do {
            let r = try ws.file.extractImages(pages: pages)
            guard !r.images.isEmpty else {
                error = r.skipped > 0 ? String(localized: "These pages hold \(plural(r.skipped, "picture")) in a format Papyr cannot save.")
                                      : String(localized: "These pages hold no pictures.")
                return
            }
            let job = Unchecked(value: r.images)
            try await PageToolRunner.background {
                for img in job.value {
                    let url = URL(fileURLWithPath: img.fileName)
                    try img.data.write(to: OutputFolder.free(url.deletingPathExtension().lastPathComponent, ext: url.pathExtension, in: dir),
                                       options: .withoutOverwriting)
                }
            }
            doneFolder = dir
            doneText = String(localized: "Saved \(plural(r.images.count, "picture"))") + (r.skipped > 0 ? String(localized: ", \(r.skipped) skipped.") : ".")
        } catch { self.error = Self.explain(error) }
    }
}
