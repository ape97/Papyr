import AppKit
import PDFKit

/// Silent text recognition for scanned pages: finds pages without a text layer, recognises them in the background
/// (visible page first, then its neighbours, then the rest) and swaps them in without touching undo or the dirty state.
@MainActor
final class AutoOCR {
    static let defaultsKey = "autoOCR"
    static var enabled: Bool { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true }

    /// Documents above this size are only handled around the visible page, as pages come into view.
    static let wholeDocumentLimit = 150
    static let lazyReach = 12
    static let maxConcurrent = 2
    nonisolated static let dpi: CGFloat = 200
    nonisolated static let fastAbovePixels = 4_000_000

    let file: PDFFile
    var currentPage: () -> Int = { 0 }
    var isPaused: () -> Bool = { false }
    /// A page with an open editor is not swapped: what is being typed would land on the old page object.
    var isEditing: (PDFPage) -> Bool = { _ in false }
    /// (done, total) while work is pending, nil when finished.
    var onProgress: ((Int, Int)?) -> Void = { _ in }
    var swap: (PDFPage, PDFPage) -> Bool
    /// Page indices in the order work started (tests, diagnostics).
    private(set) var startOrder: [Int] = []
    private(set) var recognizedPages = 0

    private var handled = Set<ObjectIdentifier>()
    private var retries = [ObjectIdentifier: Int]()
    private var total = 0, finished = 0
    private var task: Task<Void, Never>?
    private var running = false
    /// `task` was made but has not begun.
    private var waiting = false
    /// Asked to go on while a pass was just ending: that pass may have looked at the pages already.
    private var again = false

    init(file: PDFFile) {
        self.file = file
        swap = { [unowned file] old, new in file.replaceSilently(old, with: new) }
    }

    /// Starts (or continues) the background pass; cheap to call whenever the visible page or the page list changes.
    func kick() {
        guard Self.enabled, !file.pdf.isLocked else { return }
        if running { again = true; return }
        if waiting { return }
        waiting = true
        task = Task(priority: .utility) { [weak self] in
            guard !Task.isCancelled else { return }       // a newer task may be waiting by now
            self?.waiting = false
            await self?.drain()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        waiting = false
        again = false
    }

    private struct Result: @unchecked Sendable {
        var page: PDFPage
        var ref: CGPDFPage
        var size: CGSize
        /// The whole page; a crop is only set on the result, so undoing one made in this session can widen it again.
        var box: CGRect
        var crop: CGRect, toDisplay: CGAffineTransform, rotation: Int
        var data: Data?
    }

    /// Runs until nothing is left in reach. Returns when done or cancelled.
    func drain() async {
        guard !running else { return }
        running = true
        repeat {
            again = false
            await pass()
        } while again && !Task.isCancelled
        running = false
        if again { again = false; kick() }         // cancelled and started anew meanwhile
        if finished >= total { total = 0; finished = 0; onProgress(nil) }
    }

    private func pass() async {
        await withTaskGroup(of: Result.self) { group in
            var inflight = 0
            while !Task.isCancelled {
                while inflight < Self.maxConcurrent, Self.enabled, !isPaused(), let page = await nextPage() {
                    guard let ref = page.pageRef else { finished += 1; continue }
                    let size = PageGeometry.displaySize(page)
                    let wrapped = Result(page: page, ref: ref, size: size, box: ref.getBoxRect(.mediaBox), crop: page.bounds(for: .cropBox), toDisplay: page.transform(for: .cropBox), rotation: page.rotation, data: nil)
                    startOrder.append(file.pdf.index(for: page))
                    inflight += 1
                    publish()
                    group.addTask(priority: .utility) {
                        var out = wrapped
                        guard let image = OCR.render(ref: out.ref, size: out.size, toDisplay: out.toDisplay, dpi: AutoOCR.dpi) else { return out }
                        let fast = image.width * image.height > AutoOCR.fastAbovePixels
                        let lines = OCR.recognize(image, pageSize: out.size, fast: fast)
                        if !lines.isEmpty { out.data = OCR.searchablePageData(ref: out.ref, crop: out.box, toDisplay: out.toDisplay, lines: lines) }
                        return out
                    }
                }
                if inflight == 0 {
                    if !Self.enabled { break }
                    if isPaused() { try? await Task.sleep(for: .milliseconds(400)); continue }
                    break
                }
                guard let result = await group.next() else { break }
                inflight -= 1
                apply(result)
                publish()
            }
            group.cancelAll()
            // Results of a cancelled pass are dropped; those pages are read again by the next one.
            while let r = await group.next() { handled.remove(ObjectIdentifier(r.page)); total -= 1 }
        }
    }

    private func publish() { if total > 0 { onProgress((finished, total)) } }

    private func apply(_ r: Result) {
        let id = ObjectIdentifier(r.page)
        defer { finished += 1 }
        guard let data = r.data, let new = PDFDocument(data: data)?.page(at: 0) else { return }
        // Recognized again once the editor is closed (the canvas kicks then).
        if isEditing(r.page) { handled.remove(id); return }
        // The user turned or cropped the page meanwhile: drop the result and look at the page again later.
        if r.page.bounds(for: .cropBox) != r.crop || r.page.rotation != r.rotation || isPaused() {
            if retries[id, default: 0] < 2 { retries[id, default: 0] += 1; handled.remove(id) }
            return
        }
        new.rotation = r.page.rotation
        if r.box != r.crop { new.setBounds(r.crop, for: .cropBox) }
        if swap(r.page, new) { recognizedPages += 1 }
        else if file.pdf.index(for: r.page) == NSNotFound { handled.remove(id) }   // deleted meanwhile; undo may bring it back
    }

    /// Nearest page that still needs recognition: visible page, then forward/backward neighbours.
    private func nextPage() async -> PDFPage? {
        let pdf = file.pdf
        let n = pdf.pageCount
        guard n > 0 else { return nil }
        let c = min(max(currentPage(), 0), n - 1)
        let reach = n > Self.wholeDocumentLimit ? Self.lazyReach : n
        var checks = 0
        for d in 0...reach {
            for index in d == 0 ? [c] : [c + d, c - d] where index >= 0 && index < n {
                guard let page = pdf.page(at: index) else { continue }
                let id = ObjectIdentifier(page)
                if handled.contains(id) || isEditing(page) { continue }
                handled.insert(id)
                if file.isSettled(page) || OCR.hasText(page) { continue }
                total += 1
                return page
            }
            checks += 1
            if checks % 6 == 0 { await Task.yield(); if Task.isCancelled { return nil } }
        }
        return nil
    }
}
