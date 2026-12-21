import PDFKit

/// Flowing text that fills some pages of an open document (the app's Write tool). The document only needs finished
/// pages from it and tells it about edits.
@MainActor
protocol PageBody: AnyObject {
    /// The document's pages that hold the text, in reading order.
    var pages: [PDFPage] { get }
    /// Nothing written and nothing placed: such a new document has nothing to save.
    var isBlank: Bool { get }
    /// File name from the first words, nil without text.
    var name: String? { get }
    /// An edit or undo step is about to run.
    func willEdit()
    /// Annotations or pages changed.
    func edited()
    /// Brings every page up to the current text.
    func finish()
    /// Finished pages, also while they are covered on screen by the text being written.
    func setVeiled(_ on: Bool)
    /// The text became plain page content.
    func detached()
}

/// A page that draws nothing on screen while its text is being written above it. Search, thumbnails and copies still
/// see the text. PDFKit builds its page objects itself, so the class is switched on the live object (no own storage).
final class VeiledPage: PDFPage {
    override func draw(with box: PDFDisplayBox, to context: CGContext) {}

    override func copy(with zone: NSZone? = nil) -> Any {
        let c = super.copy(with: zone)
        if let page = c as? VeiledPage { Self.set(false, on: page) }
        return c
    }

    static func set(_ on: Bool, on page: PDFPage) {
        if on, type(of: page) == PDFPage.self { object_setClass(page, VeiledPage.self) }
        if !on, page is VeiledPage { object_setClass(page, PDFPage.self) }
    }
}

/// Where a page stands whose object gets replaced (written text, background recognition); undo steps keep whichever object
/// they saw and find the present one here.
final class PageSpot {
    var page: PDFPage
    init(_ page: PDFPage) { self.page = page }
}

extension PDFFile {
    func onBody(_ act: @MainActor (PageBody) -> Void) {
        guard let body else { return }
        MainActor.assumeIsolated { act(body) }
    }

    /// The page object that now stands where `page` stood.
    func current(_ page: PDFPage) -> PDFPage { spots.object(forKey: page)?.page ?? page }

    /// `pages` ready for an edit that changes or drops them: written text is on them.
    func finished(_ pages: [PDFPage]) -> [PDFPage] {
        guard holdsBody(pages) else { return pages.map(current) }
        onBody { $0.finish() }
        return pages.map(current)
    }

    func holdsBody(_ pages: [PDFPage]) -> Bool {
        var found = false
        onBody { b in let ids = Set(b.pages.map(ObjectIdentifier.init)); found = pages.contains { ids.contains(ObjectIdentifier(current($0))) } }
        return found
    }

    /// Runs `work` with all text on its pages: everything that reads or writes the document as a whole.
    func withFinishedPages<T>(_ work: () throws -> T) rethrows -> T {
        guard body != nil else { return try work() }
        onBody { $0.finish(); $0.setVeiled(false) }
        defer { onBody { $0.setVeiled(true) } }
        return try work()
    }

    /// `new` stands for `old` from now on, with the very same annotation objects.
    func takeOver(_ old: PDFPage, _ new: PDFPage) {
        settle([new])
        for a in old.annotations { old.removeAnnotation(a); new.addAnnotation(a) }
        let spot = spots.object(forKey: old) ?? PageSpot(new)
        spot.page = new
        spots.setObject(spot, forKey: old); spots.setObject(spot, forKey: new)
    }

    /// Puts rebuilt pages of the text in place: no undo step, same annotation objects, links and outline follow.
    func renew(_ swaps: [(old: PDFPage, new: PDFPage)]) {
        guard !swaps.isEmpty else { return }
        let links = PageLinks.Index(pdf)
        for (old, new) in swaps {
            takeOver(old, new)
            let i = pdf.index(for: old)
            guard i != NSNotFound, i < pdf.pageCount else { continue }
            pdf.insert(new, at: i + 1)            // first in, then out: a document never runs empty
            pdf.removePage(at: i)
            links.add(linksOn: new)
        }
        links.retarget(swaps.map { ($0.old, $0.new) })
    }

    /// The text changed by typing (its undo step is already in `history`).
    func textEdited() { bumpChange() }
}
