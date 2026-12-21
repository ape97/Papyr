import AppKit
import PDFKit

/// In-app entry points of the round-2 page tools; each change is ONE undo step (see PDFFile+PageTools).
extension PDFFile {
    /// Current bookmarks as a value tree.
    var outlineTree: [PageTools.OutlineEntry] { PageTools.outline(of: pdf) }

    /// Replaces the bookmarks (one undo step; undo puts the previous outline object back).
    func applyOutline(_ tree: [PageTools.OutlineEntry]) throws {
        try PageTools.checkReadable(pdf)
        let new = try PageTools.makeOutline(tree, for: pdf)
        let old = pdf.outlineRoot
        let doc = pdf
        // Pages may be replaced while an outline is out of the document: it holds on to the pages it named.
        let a = PageLinks.targets(new), b = PageLinks.targets(old)
        perform(String(localized: "Edit Bookmarks"), redo: { [unowned self] in follow(new, a); doc.outlineRoot = new },
                undo: { [unowned self] in follow(old, b); doc.outlineRoot = old })
    }

    /// Points an outline that was out of the document at the pages standing there now (`held`: its pages, kept alive).
    private func follow(_ root: PDFOutline?, _ held: [PDFPage]) {
        withExtendedLifetime(held) {
            PageLinks.retarget(outline: root) { p in let now = current(p); return now === p ? nil : now }
        }
    }

    /// Heading lines that could become bookmarks (nothing applied).
    func headingCandidates(pages: [Int]? = nil) throws -> [PageTools.HeadingCandidate] {
        try PageTools.headingCandidates(pdf, pages: pages)
    }

    /// Straightens the pages the estimates allow (nil: estimated now). Returns the estimates and the pages changed.
    @discardableResult
    func applyDeskew(_ o: PageTools.DeskewOptions = PageTools.DeskewOptions(), estimates: [PageTools.DeskewEstimate]? = nil) throws -> (changed: Int, estimates: [PageTools.DeskewEstimate]) {
        let r = try PageTools.deskewPlan(pdf, o, estimates: estimates)
        return (apply(r.plan, name: String(localized: "Straighten Pages")), r.estimates)
    }

    /// Recolours or rasterises pages (they become images with an invisible text layer).
    @discardableResult
    func applyColors(_ o: PageTools.ColorOptions) throws -> PageTools.ColorResult {
        let r = try PageTools.colorPlan(pdf, o)
        let name = o.mode == .keep ? String(localized: "Rasterize Pages") : String(localized: "Page Colors")
        apply(r.plan, name: name)
        return r
    }

    /// Burns form fields and/or annotations into the pages. Returns the pages changed.
    @discardableResult
    func applyFlatten(_ o: PageTools.FlattenOptions = PageTools.FlattenOptions()) throws -> Int {
        try apply(PageTools.flattenPlan(pdf, o), name: String(localized: "Flatten"))
    }

    /// Letterhead / overlay from another PDF. Returns the pages changed.
    @discardableResult
    func applyOverlay(_ o: PageTools.OverlayOptions) throws -> Int {
        try apply(PageTools.overlayPlan(pdf, o), name: String(localized: "Overlay"))
    }

    /// Replaces one page with its poster sheets. Returns the layout.
    @discardableResult
    func applyPoster(_ o: PageTools.PosterOptions) throws -> PageTools.PosterLayout {
        let r = try PageTools.posterPlan(pdf, o)
        apply(r.plan, name: String(localized: "Poster"))
        return r.layout
    }

    /// Compares `other` (the older version, A) with this document (B). Pages with pending redactions are refused.
    func compare(with other: PDFDocument, _ o: PageTools.CompareOptions = PageTools.CompareOptions()) throws -> PageTools.CompareResult {
        try PageTools.compare(other, pdf, o)
    }
}
