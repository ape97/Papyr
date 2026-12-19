import AppKit
import PDFKit

/// Print layouts: N-up sheets, booklets and halving double pages (see PageTools).
/// N-up and booklet sheets flatten the annotations (they are drawn into the sheet) and drop the links on the pages;
/// outline entries and links elsewhere move to the sheet that shows their page (undo: to the sheet's first page).
/// Pages with pending redaction marks are refused.
extension PageTools {
    struct NUpOptions {
        enum Order: String, CaseIterable {
            /// Rows: left to right, then top to bottom.
            case across
            /// Columns: top to bottom, then left to right.
            case down
        }
        static let counts = [2, 4, 6, 9, 16]
        var perSheet = 4
        /// Sheet size (portrait); `landscape` turns it.
        var sheet: CGSize = Paper.a4.size
        /// nil = the orientation that shows the pages larger.
        var landscape: Bool?
        var margin: CGFloat = 18
        var gutter: CGFloat = 12
        /// Thin frame around each page.
        var border = false
        var order: Order = .across
        /// 0-based pages to lay out; nil = all. The result holds only the sheets.
        var pages: [Int]?

        init(perSheet: Int = 4, sheet: CGSize = Paper.a4.size, landscape: Bool? = nil, margin: CGFloat = 18, gutter: CGFloat = 12,
             border: Bool = false, order: Order = .across, pages: [Int]? = nil) {
            self.perSheet = perSheet; self.sheet = sheet; self.landscape = landscape; self.margin = margin; self.gutter = gutter
            self.border = border; self.order = order; self.pages = pages
        }
    }

    /// Source pages (0-based, nil = empty slot) per output sheet, in slot order (see the options' order).
    typealias Sheets = [[Int?]]

    static func grid(_ n: Int, landscape: Bool) -> (cols: Int, rows: Int)? {
        let p: (Int, Int)
        switch n {
        case 2: p = (1, 2)
        case 4: p = (2, 2)
        case 6: p = (2, 3)
        case 9: p = (3, 3)
        case 16: p = (4, 4)
        default: return nil
        }
        return landscape ? (p.1, p.0) : p
    }

    /// Cell rects of a sheet, top-left first, in `order`.
    static func cells(sheet: CGSize, cols: Int, rows: Int, margin: CGFloat, gutter: CGFloat, order: NUpOptions.Order) -> [CGRect] {
        let cw = (sheet.width - 2 * margin - CGFloat(cols - 1) * gutter) / CGFloat(cols)
        let ch = (sheet.height - 2 * margin - CGFloat(rows - 1) * gutter) / CGFloat(rows)
        return (0..<(cols * rows)).map { k in
            let (col, row) = order == .across ? (k % cols, k / cols) : (k / rows, k % rows)
            return CGRect(x: margin + CGFloat(col) * (cw + gutter), y: sheet.height - margin - CGFloat(row + 1) * ch - CGFloat(row) * gutter,
                          width: cw, height: ch)
        }
    }

    /// Sheets with the source pages fitted and centred in their cells (annotations flattened).
    static func composePlan(_ doc: PDFDocument, sheet: CGSize, cells: [CGRect], sheets: Sheets, border: Bool) throws -> Plan {
        guard let small = cells.map({ min($0.width, $0.height) }).min(), small >= 18 else {
            throw Failure.invalid(String(localized: "Margins and gaps leave no room for the pages."))
        }
        let out = try build(count: sheets.count, size: { _ in sheet }) { s, ctx in
            for (slot, src) in sheets[s].enumerated() {
                guard let src, let page = doc.page(at: src), slot < cells.count else { continue }
                let d = PageGeometry.displaySize(page)
                let t = placement(d, in: cells[slot], .fit)
                ctx.saveGState()
                ctx.concatenate(t)
                drawPage(page, in: ctx, annotations: true)
                ctx.restoreGState()
                if border {
                    ctx.saveGState()
                    ctx.setStrokeColor(NSColor(white: 0.55, alpha: 1).cgColor)
                    ctx.setLineWidth(0.5)
                    ctx.stroke(CGRect(origin: .zero, size: d).applying(t))
                    ctx.restoreGState()
                }
            }
        }
        let order = pages(of: out)
        var moves: [(from: PDFPage, to: PDFPage)] = []
        for (s, list) in sheets.enumerated() {
            for src in list { if let src, let p = doc.page(at: src) { moves.append((p, order[s])) } }
        }
        return Plan(order: order, moves: moves, changed: order.count)
    }

    static func nupPlan(_ doc: PDFDocument, _ o: NUpOptions) throws -> (plan: Plan, sheets: Sheets) {
        try checkReadable(doc)
        guard NUpOptions.counts.contains(o.perSheet) else { throw Failure.invalid(String(localized: "Pages per sheet must be 2, 4, 6, 9 or 16.")) }
        let list = try indices(o.pages, in: doc)
        try refusePendingRedactions(doc, pages: list)
        guard let first = list.first.flatMap({ doc.page(at: $0) }) else { throw Failure.nothingToDo }
        let portrait = CGSize(width: min(o.sheet.width, o.sheet.height), height: max(o.sheet.width, o.sheet.height))
        let margin = max(o.margin, 0), gutter = max(o.gutter, 0)
        let d = PageGeometry.displaySize(first)
        func layout(_ land: Bool) -> (size: CGSize, cells: [CGRect], scale: CGFloat) {
            let size = land ? CGSize(width: portrait.height, height: portrait.width) : portrait
            let g = grid(o.perSheet, landscape: land)!
            let c = cells(sheet: size, cols: g.cols, rows: g.rows, margin: margin, gutter: gutter, order: o.order)
            return (size, c, min(c[0].width / d.width, c[0].height / d.height))
        }
        let l: (size: CGSize, cells: [CGRect], scale: CGFloat)
        if let land = o.landscape { l = layout(land) } else {
            let p = layout(false), q = layout(true)
            l = q.scale > p.scale + 0.001 ? q : p
        }
        let sheets: Sheets = stride(from: 0, to: list.count, by: o.perSheet).map { s in
            (0..<o.perSheet).map { k in s + k < list.count ? list[s + k] : nil }
        }
        return (try composePlan(doc, sheet: l.size, cells: l.cells, sheets: sheets, border: o.border), sheets)
    }

    static func nup(_ doc: PDFDocument, _ o: NUpOptions) throws -> (document: PDFDocument, sheets: Sheets) {
        var sheets: Sheets = []
        let d = try applied(doc) { let r = try nupPlan($0, o); sheets = r.sheets; return r.plan }
        return (d, sheets)
    }

    static func previewNUp(_ doc: PDFDocument, _ o: NUpOptions, maxSide: CGFloat = 320) -> NSImage? {
        var one = o
        one.pages = Array((try? indices(o.pages, in: doc))?.prefix(o.perSheet) ?? [])
        return preview((try? nupPlan(doc, one))?.plan, page: 0, maxSide: maxSide)
    }

    // MARK: Booklet

    struct BookletOptions {
        /// Paper the booklet is printed on (used landscape, two pages side by side).
        var sheet: CGSize = Paper.a4.size
        /// Right-to-left reading order (the binding is on the right).
        var rightToLeft = false
        var margin: CGFloat = 0
        /// Gap in the middle (the fold), points.
        var gutter: CGFloat = 0
        var border = false
        var pages: [Int]?

        init(sheet: CGSize = Paper.a4.size, rightToLeft: Bool = false, margin: CGFloat = 0, gutter: CGFloat = 0, border: Bool = false, pages: [Int]? = nil) {
            self.sheet = sheet; self.rightToLeft = rightToLeft; self.margin = margin; self.gutter = gutter; self.border = border; self.pages = pages
        }
    }

    /// Imposition for double-sided printing, folded in the middle: `count` pages padded with blanks to a multiple of
    /// 4; per output page [left, right] (positions in the page list, nil = blank). 8 pages: [8,1] [2,7] [6,3] [4,5].
    static func bookletOrder(_ count: Int, rightToLeft: Bool = false) -> [[Int?]] {
        let n = (count + 3) / 4 * 4
        func at(_ i: Int) -> Int? { i < count ? i : nil }
        var out: [[Int?]] = []
        for s in 0..<(n / 4) {
            out.append([at(n - 1 - 2 * s), at(2 * s)])
            out.append([at(2 * s + 1), at(n - 2 - 2 * s)])
        }
        return rightToLeft ? out.map { Array($0.reversed()) } : out
    }

    static func bookletPlan(_ doc: PDFDocument, _ o: BookletOptions) throws -> (plan: Plan, sheets: Sheets) {
        try checkReadable(doc)
        let list = try indices(o.pages, in: doc)
        try refusePendingRedactions(doc, pages: list)
        guard !list.isEmpty else { throw Failure.nothingToDo }
        let size = CGSize(width: max(o.sheet.width, o.sheet.height), height: min(o.sheet.width, o.sheet.height))
        let c = cells(sheet: size, cols: 2, rows: 1, margin: max(o.margin, 0), gutter: max(o.gutter, 0), order: .across)
        let sheets: Sheets = bookletOrder(list.count, rightToLeft: o.rightToLeft).map { $0.map { $0.map { list[$0] } } }
        return (try composePlan(doc, sheet: size, cells: c, sheets: sheets, border: o.border), sheets)
    }

    static func booklet(_ doc: PDFDocument, _ o: BookletOptions) throws -> (document: PDFDocument, sheets: Sheets) {
        var sheets: Sheets = []
        let d = try applied(doc) { let r = try bookletPlan($0, o); sheets = r.sheets; return r.plan }
        return (d, sheets)
    }

    // MARK: Halve

    struct HalveOptions {
        enum Cut: String, CaseIterable {
            /// Down the middle: left and right half.
            case vertical
            /// Across the middle: top and bottom half.
            case horizontal
        }
        var cut: Cut = .vertical
        /// Right (or bottom) half first, for right-to-left scans.
        var reverse = false
        var pages: [Int]?

        init(cut: Cut = .vertical, reverse: Bool = false, pages: [Int]? = nil) { self.cut = cut; self.reverse = reverse; self.pages = pages }
    }

    /// Each chosen page becomes two (content kept as vectors, annotations go with the half that holds their centre).
    static func halvePlan(_ doc: PDFDocument, _ o: HalveOptions) throws -> Plan {
        try checkReadable(doc)
        let list = try indices(o.pages, in: doc)
        try refusePendingRedactions(doc, pages: list)
        var items: [Rebuild] = []
        for i in list {
            guard let page = doc.page(at: i) else { continue }
            let d = PageGeometry.displaySize(page)
            var halves = o.cut == .vertical
                ? [CGRect(x: 0, y: 0, width: d.width / 2, height: d.height), CGRect(x: d.width / 2, y: 0, width: d.width / 2, height: d.height)]
                : [CGRect(x: 0, y: d.height / 2, width: d.width, height: d.height / 2), CGRect(x: 0, y: 0, width: d.width, height: d.height / 2)]
            if o.reverse { halves.reverse() }
            for h in halves {
                items.append(Rebuild(source: i, size: h.size, place: CGAffineTransform(translationX: -h.minX, y: -h.minY),
                                     clip: CGRect(origin: .zero, size: h.size), keep: { h.contains(CGPoint(x: $0.midX, y: $0.midY)) }))
            }
        }
        guard !items.isEmpty else { return Plan(order: pages(of: doc), moves: [], changed: 0) }
        let pairs = try rebuilt(doc, items)
        var halves = [ObjectIdentifier: [PDFPage]]()
        for p in pairs { halves[ObjectIdentifier(p.old), default: []].append(p.new) }
        let order = pages(of: doc).flatMap { halves[ObjectIdentifier($0)] ?? [$0] }
        var moves: [(from: PDFPage, to: PDFPage)] = []
        var seen = Set<ObjectIdentifier>()
        for p in pairs where seen.insert(ObjectIdentifier(p.old)).inserted { moves.append((p.old, p.new)) }   // to the first half
        return Plan(order: order, moves: moves, changed: pairs.count)
    }

    static func halve(_ doc: PDFDocument, _ o: HalveOptions) throws -> PDFDocument {
        try applied(doc) { try halvePlan($0, o) }
    }
}
