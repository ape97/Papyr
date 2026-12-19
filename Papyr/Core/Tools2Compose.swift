import AppKit
import PDFKit

/// Flatten (form fields and annotations burned into the page content as vectors), overlay / letterhead (a page of
/// another PDF behind or over the pages) and poster (one page enlarged over several sheets with overlap and marks).
extension PageTools {
    // MARK: Flatten

    struct FlattenOptions {
        enum Scope: String, CaseIterable { case forms, annotations, both }
        var scope: Scope = .both
        var pages: [Int]?

        init(scope: Scope = .both, pages: [Int]? = nil) { self.scope = scope; self.pages = pages }
    }

    /// Whether flattening with `scope` burns in (and removes) this annotation. Links stay links; popups of notes go.
    static func flattens(_ a: PDFAnnotation, _ scope: FlattenOptions.Scope) -> Bool {
        let t = a.type ?? ""
        if t == "Link" || Annotate.isRedactionMark(a) { return false }
        let widget = t == "Widget"
        switch scope {
        case .forms: return widget
        case .annotations: return !widget
        case .both: return true
        }
    }

    /// Pages carrying anything to flatten are redrawn: content + visible appearances of the chosen annotations, as
    /// vectors; those annotations are removed, the rest (links, the other kind) re-attached. Pending redaction marks
    /// are refused.
    static func flattenPlan(_ doc: PDFDocument, _ o: FlattenOptions = FlattenOptions()) throws -> Plan {
        try checkReadable(doc)
        let list = try indices(o.pages, in: doc).filter { i in doc.page(at: i)?.annotations.contains { flattens($0, o.scope) } ?? false }
        try refusePendingRedactions(doc, pages: list)
        guard !list.isEmpty else { return Plan(order: pages(of: doc), moves: [], changed: 0) }
        let sources = list.compactMap { doc.page(at: $0) }
        let out = try build(count: sources.count, size: { PageGeometry.displaySize(sources[$0]) }) { k, ctx in
            let page = sources[k]
            drawPage(page, in: ctx, annotations: false)
            ctx.saveGState()
            ctx.concatenate(displayTransform(page))
            for a in page.annotations where flattens(a, o.scope) && a.shouldDisplay && a.type != "Popup" {
                a.draw(with: .cropBox, in: ctx)
            }
            ctx.restoreGState()
        }
        var pairs: [(old: PDFPage, new: PDFPage)] = []
        for (k, old) in sources.enumerated() {
            guard let new = out.page(at: k) else { throw Failure.unreadable }
            // Keep what was not drawn (hidden ones); popups go with their flattened parents.
            copyAnnotations(from: old, to: new) { !(flattens($0, o.scope) && ($0.shouldDisplay || $0.type == "Popup")) }
            pairs.append((old, new))
        }
        return swapPlan(doc, pairs)
    }

    static func flatten(_ doc: PDFDocument, _ o: FlattenOptions = FlattenOptions()) throws -> PDFDocument {
        try applied(doc) { try flattenPlan($0, o) }
    }

    // MARK: Overlay

    struct OverlayOptions {
        enum Mode: String, CaseIterable {
            /// The overlay's first page on every page.
            case firstPage
            /// Overlay page k on page k; pages beyond the overlay stay as they are.
            case pageByPage
            /// Page by page, then the overlay's last page for the rest.
            case repeatLast
        }
        /// The letterhead / stationery document (unlocked).
        var overlay: PDFDocument
        var mode: Mode = .firstPage
        /// Behind the content (letterhead) or over it (stamp).
        var behind = true
        /// fit (default), fill, stretch or none (original size, centred).
        var scaling: ResizeOptions.Scaling = .fit
        var opacity: CGFloat = 1
        /// 0-based pages of the document; nil = all.
        var pages: [Int]?

        init(overlay: PDFDocument, mode: Mode = .firstPage, behind: Bool = true, scaling: ResizeOptions.Scaling = .fit,
             opacity: CGFloat = 1, pages: [Int]? = nil) {
            self.overlay = overlay; self.mode = mode; self.behind = behind; self.scaling = scaling; self.opacity = opacity; self.pages = pages
        }
    }

    /// Overlay page index for the k-th chosen page (nil = none).
    static func overlayIndex(_ k: Int, count: Int, mode: OverlayOptions.Mode) -> Int? {
        guard count > 0 else { return nil }
        switch mode {
        case .firstPage: return 0
        case .pageByPage: return k < count ? k : nil
        case .repeatLast: return min(k, count - 1)
        }
    }

    static func overlayPlan(_ doc: PDFDocument, _ o: OverlayOptions) throws -> Plan {
        try checkReadable(doc)
        guard !o.overlay.isLocked else { throw Failure.locked }
        guard o.overlay.pageCount > 0 else { throw Failure.invalid(String(localized: "The overlay document has no pages.")) }
        let list = try indices(o.pages, in: doc)
        let ov = o.overlay
        let items: [Rebuild] = list.enumerated().compactMap { k, i in
            guard let page = doc.page(at: i), let j = overlayIndex(k, count: ov.pageCount, mode: o.mode), let sheet = ov.page(at: j) else { return nil }
            let size = PageGeometry.displaySize(page)
            let t = placement(PageGeometry.displaySize(sheet), in: CGRect(origin: .zero, size: size), o.scaling)
            let draw: (CGContext) -> Void = { ctx in
                ctx.saveGState()
                ctx.clip(to: CGRect(origin: .zero, size: size))
                ctx.setAlpha(min(max(o.opacity, 0), 1))
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                ctx.concatenate(t)
                drawPage(sheet, in: ctx, annotations: false)
                ctx.endTransparencyLayer()
                ctx.restoreGState()
            }
            return Rebuild(source: i, size: size, under: o.behind ? draw : nil, over: o.behind ? nil : draw)
        }
        return try plan(doc, items)
    }

    static func overlay(_ doc: PDFDocument, _ o: OverlayOptions) throws -> PDFDocument {
        try applied(doc) { try overlayPlan($0, o) }
    }

    static func previewOverlay(_ doc: PDFDocument, page: Int, _ o: OverlayOptions, maxSide: CGFloat = 320) -> NSImage? {
        var one = o
        let list = (try? indices(o.pages, in: doc)) ?? []
        guard let k = list.firstIndex(of: page) else { return nil }
        // Keep the overlay page the full run would use for this page.
        if let j = overlayIndex(k, count: o.overlay.pageCount, mode: o.mode), let single = o.overlay.page(at: j), let d = PDFDocument(data: pageData(single)) {
            one.overlay = d; one.mode = .firstPage
        } else { return thumbnail(doc.page(at: page)!, maxSide: maxSide) }
        one.pages = [page]
        return preview(try? overlayPlan(doc, one), page: page, maxSide: maxSide)
    }

    /// One page as its own small PDF (vector).
    static func pageData(_ page: PDFPage) -> Data {
        (try? build(count: 1, size: { _ in PageGeometry.displaySize(page) }) { _, ctx in drawPage(page, in: ctx, annotations: false) })?.dataRepresentation() ?? Data()
    }

    // MARK: Poster

    struct PosterOptions {
        /// 0-based page to enlarge.
        var page = 0
        /// Paper of each sheet (portrait size); `landscape` turns it.
        var sheet: CGSize = Paper.a4.size
        var landscape = false
        var columns = 2
        var rows = 2
        /// Strip printed on both neighbouring sheets, for gluing (points).
        var overlap: CGFloat = 10 * PageTools.mm
        /// Unprinted border of each sheet (printer margin; crop marks go here), points.
        var margin: CGFloat = 10 * PageTools.mm
        var cropMarks = true
        /// "Row 1, column 2" in the margin.
        var labels = true

        init(page: Int = 0, sheet: CGSize = Paper.a4.size, landscape: Bool = false, columns: Int = 2, rows: Int = 2,
             overlap: CGFloat = 10 * PageTools.mm, margin: CGFloat = 10 * PageTools.mm, cropMarks: Bool = true, labels: Bool = true) {
            self.page = page; self.sheet = sheet; self.landscape = landscape; self.columns = columns; self.rows = rows
            self.overlap = overlap; self.margin = margin; self.cropMarks = cropMarks; self.labels = labels
        }
    }

    struct PosterTile: Equatable {
        /// 0-based, row 0 = top.
        var row: Int
        var column: Int
        /// Source page display space -> sheet.
        var place: CGAffineTransform
        /// Printed area of the sheet.
        var printable: CGRect
        /// Part of the source page (display space) this sheet shows.
        var shows: CGRect
    }

    struct PosterLayout {
        var sheet: CGSize
        /// Enlargement of the page (e.g. 2.0 = 200 %).
        var scale: CGFloat
        /// Row by row, top-left first.
        var tiles: [PosterTile]
        /// Finished poster size (glued, overlaps counted once), points.
        var size: CGSize
    }

    /// Columns and rows needed to print `page` at `scale` on `sheet` (pure helper for a "by size" UI).
    static func posterGrid(page: CGSize, scale: CGFloat, sheet: CGSize, overlap: CGFloat, margin: CGFloat) -> (columns: Int, rows: Int) {
        let pw = sheet.width - 2 * margin, ph = sheet.height - 2 * margin
        func n(_ total: CGFloat, _ cell: CGFloat) -> Int { cell - overlap <= 1 ? 1 : max(1, Int(((total - overlap) / (cell - overlap)).rounded(.up))) }
        return (n(page.width * scale, pw), n(page.height * scale, ph))
    }

    static func posterLayout(_ doc: PDFDocument, _ o: PosterOptions) throws -> PosterLayout {
        try checkReadable(doc)
        guard let page = doc.page(at: o.page) else { throw Failure.invalid(String(localized: "Page \(o.page + 1) does not exist.")) }
        guard (1...20).contains(o.columns), (1...20).contains(o.rows), o.columns * o.rows >= 2 else {
            throw Failure.invalid(String(localized: "Use 1–20 columns and rows, at least 2 sheets."))
        }
        let sheet = o.landscape ? CGSize(width: max(o.sheet.width, o.sheet.height), height: min(o.sheet.width, o.sheet.height))
            : CGSize(width: min(o.sheet.width, o.sheet.height), height: max(o.sheet.width, o.sheet.height))
        let m = max(o.margin, 0), ov = max(o.overlap, 0)
        let pw = sheet.width - 2 * m, ph = sheet.height - 2 * m
        guard pw >= 72, ph >= 72, ov <= min(pw, ph) / 2 else {
            throw Failure.invalid(String(localized: "Margin and overlap leave too little of each sheet."))
        }
        let total = CGSize(width: CGFloat(o.columns) * pw - CGFloat(o.columns - 1) * ov, height: CGFloat(o.rows) * ph - CGFloat(o.rows - 1) * ov)
        let d = PageGeometry.displaySize(page)
        let scale = min(total.width / d.width, total.height / d.height)
        let content = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: (total.width - d.width * scale) / 2, ty: (total.height - d.height * scale) / 2)
        var tiles: [PosterTile] = []
        for r in 0..<o.rows {
            for c in 0..<o.columns {
                // Area of the finished poster (origin bottom-left) this sheet prints.
                let x0 = CGFloat(c) * (pw - ov), y0 = total.height - CGFloat(r) * (ph - ov) - ph
                let place = content.concatenating(CGAffineTransform(translationX: m - x0, y: m - y0))
                let printable = CGRect(x: m, y: m, width: pw, height: ph)
                let shows = printable.applying(place.inverted()).intersection(CGRect(origin: .zero, size: d))
                tiles.append(PosterTile(row: r, column: c, place: place, printable: printable, shows: shows.isNull ? .zero : shows))
            }
        }
        return PosterLayout(sheet: sheet, scale: scale, tiles: tiles, size: CGSize(width: d.width * scale, height: d.height * scale))
    }

    static func drawPosterMarks(_ t: PosterTile, _ o: PosterOptions, layout: PosterLayout, in ctx: CGContext) {
        let r = t.printable, m = r.minX
        ctx.saveGState()
        if o.cropMarks && m >= 6 {
            let len = min(m - 3, 18)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(0.5)
            var seg: [CGPoint] = []
            for x in [r.minX, r.maxX] {
                seg += [CGPoint(x: x, y: r.minY - 3), CGPoint(x: x, y: r.minY - 3 - len), CGPoint(x: x, y: r.maxY + 3), CGPoint(x: x, y: r.maxY + 3 + len)]
            }
            for y in [r.minY, r.maxY] {
                seg += [CGPoint(x: r.minX - 3, y: y), CGPoint(x: r.minX - 3 - len, y: y), CGPoint(x: r.maxX + 3, y: y), CGPoint(x: r.maxX + 3 + len, y: y)]
            }
            // Where the next sheet's picture begins (glue line): dashed marks in the margin.
            let ov = max(o.overlap, 0)
            if ov > 0, t.column < o.columns - 1 {
                let x = r.maxX - ov
                seg += [CGPoint(x: x, y: r.minY - 3), CGPoint(x: x, y: r.minY - 3 - len), CGPoint(x: x, y: r.maxY + 3), CGPoint(x: x, y: r.maxY + 3 + len)]
            }
            if ov > 0, t.row < o.rows - 1 {
                let y = r.minY + ov
                seg += [CGPoint(x: r.minX - 3, y: y), CGPoint(x: r.minX - 3 - len, y: y), CGPoint(x: r.maxX + 3, y: y), CGPoint(x: r.maxX + 3 + len, y: y)]
            }
            ctx.strokeLineSegments(between: seg)
        }
        if o.labels && m >= 10 {
            let text = String(localized: "Row \(t.row + 1), column \(t.column + 1) of \(o.rows) × \(o.columns)")
            let f = font("Helvetica", size: min(7, m / 2))
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: r.minX + 20, y: max(m / 2 - 3, 1))
            CTLineDraw(line(text, font: f, color: NSColor(white: 0.35, alpha: 1)), ctx)
        }
        ctx.restoreGState()
    }

    /// Replaces the page with its poster sheets (annotations go to the sheets that show them).
    static func posterPlan(_ doc: PDFDocument, _ o: PosterOptions) throws -> (plan: Plan, layout: PosterLayout) {
        let l = try posterLayout(doc, o)
        let items = l.tiles.map { t in
            Rebuild(source: o.page, size: l.sheet, place: t.place, clip: t.printable, background: nil,
                    over: { drawPosterMarks(t, o, layout: l, in: $0) }, keep: { $0.applying(t.place).intersects(t.printable) })
        }
        let pairs = try rebuilt(doc, items)
        guard let old = doc.page(at: o.page) else { throw Failure.unreadable }
        var order: [PDFPage] = []
        for p in pages(of: doc) {
            if p === old { order += pairs.map(\.new) } else { order.append(p) }
        }
        return (Plan(order: order, moves: [(old, pairs[0].new)], changed: pairs.count), l)
    }

    /// The poster sheets alone, as a new document (for printing).
    static func poster(_ doc: PDFDocument, _ o: PosterOptions) throws -> (document: PDFDocument, layout: PosterLayout) {
        let work = try editableCopy(doc)
        let r = try posterPlan(work, o)
        r.plan.apply(to: work)
        let tiles = (o.page..<(o.page + r.layout.tiles.count)).compactMap { work.page(at: $0) }
        arrange(work, to: tiles)
        work.outlineRoot = nil
        return (work, r.layout)
    }
}
