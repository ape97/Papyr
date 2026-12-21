import AppKit
import PDFKit

/// In-app entry points of PageTools: each change is ONE undo step; everything that leaves the app as bytes goes
/// through exportData (pending redactions burned in on a copy, metadata scrubbed and protection kept like a save).
extension PDFFile {
    /// Performs a PageTools plan as one undo step (outline entries and links follow the replaced pages, both ways).
    /// Returns the number of pages created.
    @discardableResult
    func apply(_ plan: PageTools.Plan, name: String) -> Int {
        guard plan.changed > 0 else { return 0 }
        let doc = pdf
        let back = plan.inverse(of: doc)
        touch(back.order + plan.order)
        let kept = Set(plan.order.map(ObjectIdentifier.init))
        perform(name, redo: { [unowned self] in plan.mapped(current).apply(to: doc) },
                undo: { [unowned self] in back.mapped(current).apply(to: doc) }, pages: true,
                fixing: back.order.filter { !kept.contains(ObjectIdentifier($0)) })
        return plan.changed
    }

    /// Normalises page sizes. Returns the number of pages changed (0: all pages already match).
    @discardableResult
    func applyResize(_ o: PageTools.ResizeOptions) throws -> Int {
        try apply(PageTools.resizePlan(pdf, o), name: String(localized: "Resize Pages"))
    }

    /// Header, footer, page numbers. `fileName` defaults to the document's name.
    @discardableResult
    func applyStamp(_ o: PageTools.StampOptions) throws -> Int {
        var o = o
        if o.fileName.isEmpty { o.fileName = sourceURL?.deletingPathExtension().lastPathComponent ?? "" }
        return apply(try PageTools.stampPlan(pdf, o), name: String(localized: "Header and Footer"))
    }

    @discardableResult
    func applyWatermark(_ o: PageTools.WatermarkOptions) throws -> Int {
        try apply(PageTools.watermarkPlan(pdf, o), name: String(localized: "Watermark"))
    }

    /// Replaces the pages with N-up sheets. Returns the number of sheets.
    @discardableResult
    func applyNUp(_ o: PageTools.NUpOptions) throws -> Int {
        try apply(PageTools.nupPlan(pdf, o).plan, name: String(localized: "Pages per Sheet"))
    }

    /// Replaces the pages with booklet sheets (print double-sided, flip on the short edge). Returns the sheet count.
    @discardableResult
    func applyBooklet(_ o: PageTools.BookletOptions) throws -> Int {
        try apply(PageTools.bookletPlan(pdf, o).plan, name: String(localized: "Booklet"))
    }

    /// Splits double pages into two. Returns the number of new pages.
    @discardableResult
    func applyHalve(_ o: PageTools.HalveOptions) throws -> Int {
        try apply(PageTools.halvePlan(pdf, o), name: String(localized: "Split Double Pages"))
    }

    /// Deletes the pages PageTools.blankPages finds (one undo step); at least one page stays. Returns the count.
    @discardableResult
    func removeBlankPages(threshold: Double = 0.0005, keepAnnotated: Bool = true) throws -> Int {
        let blank = try PageTools.blankPages(in: pdf, threshold: threshold, keepAnnotated: keepAnnotated)
        guard !blank.isEmpty else { return 0 }
        guard blank.count < pdf.pageCount else { throw PageTools.Failure.invalid(String(localized: "Every page looks blank; nothing was removed.")) }
        delete(blank.compactMap { pdf.page(at: $0) })
        return blank.count
    }

    /// File bytes per split part, named "<base> (part 1)" etc. (no extension). Each part is written like an export.
    func exportSplit(_ mode: PageTools.SplitMode, baseName: String? = nil) throws -> [(name: String, data: Data)] {
        guard !pdf.isLocked else { throw ExportError.locked }
        let base = baseName ?? sourceURL?.deletingPathExtension().lastPathComponent ?? String(localized: "Document")
        return try PageTools.splitParts(pdf, mode, baseName: base).map { part in
            try autoreleasepool { (part.name, try exportData(pages: part.pages.compactMap { pdf.page(at: $0) })) }
        }
    }

    /// Embedded images of `pages` (0-based, nil = all), read from the export copy (pending redactions burned in).
    func extractImages(pages: [Int]? = nil, stripMetadata: Bool = true) throws -> (images: [PageTools.ExtractedImage], skipped: Int, inline: Int) {
        let list = try PageTools.indices(pages, in: pdf)
        let copy = try detachedCopy(pages: list.compactMap { pdf.page(at: $0) })
        let r = try PageTools.extractImages(copy.pdf, stripMetadata: stripMetadata)
        let images = r.images.map {
            PageTools.ExtractedImage(page: list[$0.page], number: $0.number, data: $0.data, isJPEG: $0.isJPEG,
                                     pixelWidth: $0.pixelWidth, pixelHeight: $0.pixelHeight, alphaDropped: $0.alphaDropped)
        }
        return (images, r.skipped, r.inline)
    }
}
