import AppKit
import PDFKit

/// Page toolbox (headless, shared by the app and papyr-mcp): page size normalisation, header/footer and page numbers,
/// watermarks, N-up / booklet / halve layouts, blank page detection, split and image extraction.
///
/// Approach: a tool that changes how a page looks redraws the original page content as vectors into a new PDF page
/// (text stays text, searchable and selectable; images keep their data) and re-attaches the annotations, links and
/// form fields with transformed bounds. Header, footer and watermark text is burned into that new page content as
/// real vector text instead of being added as annotations: it prints everywhere, survives flattening and cannot be
/// dragged away by accident, and undo is a plain page swap.
///
/// Every tool first computes a `Plan` (new page order + where outline entries and links of replaced pages go) without
/// touching the document. `Plan.apply(to:)` performs it; `PDFFile.apply(_:name:)` does the same as ONE undo step.
/// The pure functions (`resize`, `stamp`, ...) work on a copy and never modify their input.
enum PageTools {
    static let mm: CGFloat = 72 / 25.4

    enum Failure: LocalizedError, Equatable {
        case locked, pendingRedactions, nothingToDo, invalid(String), unreadable
        var errorDescription: String? {
            switch self {
            case .locked: String(localized: "The PDF is password protected. Unlock it first.")
            case .pendingRedactions: String(localized: "Some pages have pending redactions. Apply the redactions first.")
            case .nothingToDo: String(localized: "No page needs this change.")
            case .invalid(let s): s
            case .unreadable: String(localized: "A page could not be rebuilt.")
            }
        }
    }

    // MARK: Plan

    /// A computed change: the complete new page order (kept pages and new ones) and where outline entries and links
    /// that pointed at a replaced page go.
    struct Plan {
        var order: [PDFPage]
        var moves: [(from: PDFPage, to: PDFPage)]
        /// Pages created (for the UI: "12 pages changed").
        var changed: Int

        /// Performs the plan on `doc` (no undo; see PDFFile.apply(_:name:)).
        func apply(to doc: PDFDocument) {
            // Indexed before any page leaves: PDFKit resolves targets lazily and loses them once the page is gone.
            let index = PageLinks.Index(doc)
            PageTools.arrange(doc, to: order)
            var seen = Set<ObjectIdentifier>()
            for m in moves where seen.insert(ObjectIdentifier(m.to)).inserted { index.add(linksOn: m.to) }
            index.retarget(moves)
        }

        /// The same plan with other page objects.
        func mapped(_ page: (PDFPage) -> PDFPage) -> Plan {
            Plan(order: order.map(page), moves: moves.map { (page($0.from), page($0.to)) }, changed: changed)
        }

        /// The inverse plan for `doc` in its current state (undo).
        func inverse(of doc: PDFDocument) -> Plan {
            Plan(order: PageTools.pages(of: doc), moves: moves.map { ($0.to, $0.from) }, changed: changed)
        }
    }

    static func pages(of doc: PDFDocument) -> [PDFPage] { (0..<doc.pageCount).compactMap { doc.page(at: $0) } }

    /// Brings `doc` to exactly `order`: new pages are added first (a document never runs empty), dropped ones removed,
    /// then out-of-place pages moved. Pages already in order are not touched.
    static func arrange(_ doc: PDFDocument, to order: [PDFPage]) {
        let wanted = Set(order.map(ObjectIdentifier.init))
        for p in order where doc.index(for: p) == NSNotFound { doc.insert(p, at: doc.pageCount) }
        for i in stride(from: doc.pageCount - 1, through: 0, by: -1) {
            if let p = doc.page(at: i), !wanted.contains(ObjectIdentifier(p)) { doc.removePage(at: i) }
        }
        for (k, p) in order.enumerated() {
            let i = doc.index(for: p)
            if i != k, i != NSNotFound { doc.removePage(at: i); doc.insert(p, at: k) }
        }
    }

    /// Unencrypted working copy (pages, annotations, outline, links, Info) for the pure functions; refuses locked files.
    static func editableCopy(_ doc: PDFDocument) throws -> PDFDocument {
        guard !doc.isLocked else { throw Failure.locked }
        guard let c = Importer.pageCopy(doc) else { throw Failure.unreadable }
        return c
    }

    /// Runs `plan` on an editable copy of `doc`.
    static func applied(_ doc: PDFDocument, _ make: (PDFDocument) throws -> Plan) throws -> PDFDocument {
        let work = try editableCopy(doc)
        try make(work).apply(to: work)
        return work
    }

    static func checkReadable(_ doc: PDFDocument) throws {
        guard !doc.isLocked else { throw Failure.locked }
    }

    /// Tools that flatten pages (layouts, image extraction) would expose what a pending redaction mark hides.
    static func refusePendingRedactions(_ doc: PDFDocument, pages: [Int]) throws {
        for i in pages { if let p = doc.page(at: i), !Redactor.marks(on: p).isEmpty { throw Failure.pendingRedactions } }
    }

    static func indices(_ pages: [Int]?, in doc: PDFDocument) throws -> [Int] {
        guard let pages else { return Array(0..<doc.pageCount) }
        let bad = pages.filter { $0 < 0 || $0 >= doc.pageCount }
        guard bad.isEmpty else { throw Failure.invalid(String(localized: "Page \(bad[0] + 1) does not exist.")) }
        var seen = Set<Int>()
        return pages.filter { seen.insert($0).inserted }.sorted()
    }

    // MARK: Drawing

    /// Maps the page's crop box (page space) to the upright, origin-zero space the reader sees (/Rotate applied);
    /// the same mapping as PageGeometry.toDisplay.
    static func displayTransform(_ page: PDFPage) -> CGAffineTransform {
        let b = page.bounds(for: .cropBox)
        let shift = CGAffineTransform(translationX: -b.minX, y: -b.minY)
        let r: CGAffineTransform
        switch ((page.rotation % 360) + 360) % 360 {
        case 90: r = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: b.width)
        case 180: r = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: b.width, ty: b.height)
        case 270: r = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: b.height, ty: 0)
        default: r = .identity
        }
        return shift.concatenating(r)
    }

    /// Draws the page as the reader sees it (crop box, rotation) with its lower-left corner at the context origin.
    /// The content goes in as vectors. Annotations are drawn (flattened) only when `annotations`; pending redaction
    /// marks never are (callers refuse such pages first).
    static func drawPage(_ page: PDFPage, in ctx: CGContext, annotations: Bool) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if let ref = page.pageRef {
            ctx.concatenate(displayTransform(page))
            ctx.clip(to: page.bounds(for: .cropBox))
            ctx.drawPDFPage(ref)
            if annotations {
                for a in page.annotations where a.shouldDisplay && !Annotate.isRedactionMark(a) { a.draw(with: .cropBox, in: ctx) }
            }
        } else {
            // A page made in memory without a page reference: let PDFKit draw it, annotations hidden as needed.
            let hide = page.annotations.filter { !annotations || Annotate.isRedactionMark($0) }
            let shown = hide.map(\.shouldDisplay)
            hide.forEach { $0.shouldDisplay = false }
            page.draw(with: .cropBox, to: ctx)
            zip(hide, shown).forEach { $0.shouldDisplay = $1 }
        }
    }

    /// Renders pages into one new PDF (one context, so shared fonts and images are written once); page by page with
    /// an autorelease pool, so long documents do not pile up memory.
    static func build(count: Int, size: (Int) -> CGSize, draw: (Int, CGContext) -> Void) throws -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: count > 0 ? size(0) : Importer.a4.size)
        guard let consumer = CGDataConsumer(data: data as CFMutableData), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw Failure.unreadable
        }
        for i in 0..<count {
            autoreleasepool {
                var media = CGRect(origin: .zero, size: size(i))
                let info = [kCGPDFContextMediaBox as String: Data(bytes: &media, count: MemoryLayout<CGRect>.size)] as CFDictionary
                ctx.beginPDFPage(info)
                draw(i, ctx)
                ctx.endPDFPage()
            }
        }
        ctx.closePDF()
        guard let doc = PDFDocument(data: data as Data), doc.pageCount == count else { throw Failure.unreadable }
        return doc
    }

    /// How one source page becomes one new page.
    struct Rebuild {
        var source: Int
        var size: CGSize
        /// Display space of the source page -> new page.
        var place: CGAffineTransform = .identity
        var clip: CGRect?
        var background: NSColor?
        var under: ((CGContext) -> Void)?
        var over: ((CGContext) -> Void)?
        /// Annotations whose display-space bounds fail this test are left behind (halve).
        var keep: ((CGRect) -> Bool)?
    }

    /// New pages for `items` (annotations, links and form fields re-attached); the doc is not modified.
    static func rebuilt(_ doc: PDFDocument, _ items: [Rebuild]) throws -> [(old: PDFPage, new: PDFPage)] {
        let sources = items.compactMap { doc.page(at: $0.source) }
        guard sources.count == items.count else { throw Failure.unreadable }
        let out = try build(count: items.count, size: { items[$0].size }) { i, ctx in
            let it = items[i]
            if let bg = it.background {
                ctx.setFillColor(bg.cgColor)
                ctx.fill(CGRect(origin: .zero, size: it.size))
            }
            it.under?(ctx)
            ctx.saveGState()
            if let c = it.clip { ctx.clip(to: c) }
            ctx.concatenate(it.place)
            drawPage(sources[i], in: ctx, annotations: false)
            ctx.restoreGState()
            it.over?(ctx)
        }
        return try items.indices.map { i in
            guard let new = out.page(at: i) else { throw Failure.unreadable }
            reattach(from: sources[i], to: new, place: items[i].place, keep: items[i].keep)
            return (sources[i], new)
        }
    }

    /// Copies the annotations of `old` onto `new`. All geometry goes through the same map as the content (page space
    /// of `old` -> display space (/Rotate, crop box origin) -> `place`): bounds of every type (links and form fields
    /// included), ink paths, line end points and the quad points of highlight/underline/strikeout/squiggly marks.
    /// Free-text font sizes follow the scale. Not turned with a /Rotate: the text of free-text notes, form field
    /// contents and annotations drawn only from their own appearance stream (stamps, signatures); their box is mapped,
    /// their drawing stays upright.
    static func reattach(from old: PDFPage, to new: PDFPage, place: CGAffineTransform = .identity, keep: ((CGRect) -> Bool)? = nil,
                         only: ((PDFAnnotation) -> Bool)? = nil) {
        let full = displayTransform(old).concatenating(place)
        let k = min(hypot(place.a, place.b), hypot(place.c, place.d))
        for a in old.annotations {
            if let keep, !keep(PageGeometry.toDisplay(a.bounds, on: old)) { continue }
            if let only, !only(a) { continue }
            guard let c = Annotate.clone(a) else { continue }
            if let text = c as? TextLineAnnotation {                     // our own text turns with the page
                text.angle = ((text.angle + Int((atan2(full.b, full.a) * 2 / .pi).rounded()) * 90) % 360 + 360) % 360
            }
            let nb = a.bounds.applying(full)
            // ink, line and quad points are relative to the bounds origin: old local -> page -> new page -> new local
            let local = CGAffineTransform(translationX: a.bounds.minX, y: a.bounds.minY).concatenating(full)
                .concatenating(CGAffineTransform(translationX: -nb.minX, y: -nb.minY))
            c.bounds = nb
            let moved = abs(local.a - 1) > 1e-9 || abs(local.d - 1) > 1e-9 || abs(local.b) > 1e-9 || abs(local.c) > 1e-9
                || abs(local.tx) > 1e-6 || abs(local.ty) > 1e-6
            if moved {
                if let paths = c.paths, !paths.isEmpty {
                    let m = AffineTransform(m11: local.a, m12: local.b, m21: local.c, m22: local.d, tX: local.tx, tY: local.ty)
                    for p in paths {
                        c.remove(p)
                        guard let q = p.copy() as? NSBezierPath else { continue }
                        q.transform(using: m)
                        c.add(q)
                    }
                }
                if c.type == "Line" {
                    c.startPoint = c.startPoint.applying(local)
                    c.endPoint = c.endPoint.applying(local)
                }
                if let quads = c.quadrilateralPoints, !quads.isEmpty {
                    c.quadrilateralPoints = quads.map { NSValue(point: $0.pointValue.applying(local)) }
                }
                // a loaded annotation keeps drawing its saved appearance (old geometry stretched into the new box);
                // PDFKit redraws these types from the mapped geometry once it is gone
                if ["Ink", "Line", "Highlight", "Underline", "StrikeOut", "Squiggly"].contains(c.type ?? "") {
                    c.removeValue(forAnnotationKey: .appearanceDictionary)
                }
            }
            if abs(k - 1) > 1e-9, c.type == "FreeText", let f = c.font { c.font = NSFont(descriptor: f.fontDescriptor, size: f.pointSize * k) }
            new.addAnnotation(c)
        }
    }

    /// Small preview image of a page (for option sheets).
    static func thumbnail(_ page: PDFPage, maxSide: CGFloat = 320) -> NSImage {
        let s = PageGeometry.displaySize(page)
        let k = maxSide / max(s.width, s.height, 1)
        return page.thumbnail(of: CGSize(width: s.width * k, height: s.height * k), for: .cropBox)
    }

    // MARK: Paper sizes

    struct Paper: Hashable {
        let name: String
        /// Portrait size in points.
        let size: CGSize

        static func mm(_ w: CGFloat, _ h: CGFloat) -> CGSize { CGSize(width: w * PageTools.mm, height: h * PageTools.mm) }
        static func inch(_ w: CGFloat, _ h: CGFloat) -> CGSize { CGSize(width: w * 72, height: h * 72) }

        static let a0 = Paper(name: "A0", size: mm(841, 1189)), a1 = Paper(name: "A1", size: mm(594, 841))
        static let a2 = Paper(name: "A2", size: mm(420, 594)), a3 = Paper(name: "A3", size: mm(297, 420))
        static let a4 = Paper(name: "A4", size: mm(210, 297)), a5 = Paper(name: "A5", size: mm(148, 210))
        static let a6 = Paper(name: "A6", size: mm(105, 148))
        static let b4 = Paper(name: "B4", size: mm(250, 353)), b5 = Paper(name: "B5", size: mm(176, 250))
        static let letter = Paper(name: "Letter", size: inch(8.5, 11)), legal = Paper(name: "Legal", size: inch(8.5, 14))
        static let tabloid = Paper(name: "Tabloid", size: inch(11, 17)), executive = Paper(name: "Executive", size: inch(7.25, 10.5))
        static let presets: [Paper] = [a0, a1, a2, a3, a4, a5, a6, b4, b5, letter, legal, tabloid, executive]

        /// Preset by name, case-insensitive ("a4", "Letter").
        static func named(_ name: String) -> Paper? { presets.first { $0.name.lowercased() == name.lowercased() } }

        /// The preset a size matches within `tolerance` points, in either orientation.
        static func match(_ size: CGSize, tolerance: CGFloat = PageTools.mm) -> (paper: Paper, landscape: Bool)? {
            for p in presets {
                if abs(p.size.width - size.width) <= tolerance && abs(p.size.height - size.height) <= tolerance { return (p, false) }
                if abs(p.size.height - size.width) <= tolerance && abs(p.size.width - size.height) <= tolerance { return (p, true) }
            }
            return nil
        }
    }

    enum Unit: String, CaseIterable {
        case mm, inch, pt
        var points: CGFloat { switch self { case .mm: PageTools.mm; case .inch: 72; case .pt: 1 } }
    }

    /// "A4", "A4 landscape", "Letter" or "210 × 420 mm".
    static func describe(_ size: CGSize) -> String {
        if let m = Paper.match(size) { return m.landscape ? "\(m.paper.name) landscape" : m.paper.name }
        let w = PageGeometry.pixels((size.width / mm).rounded(), lo: 0, hi: 1 << 30), h = PageGeometry.pixels((size.height / mm).rounded(), lo: 0, hi: 1 << 30)
        return "\(w) × \(h) mm"
    }

    struct SizeGroup {
        let size: CGSize          // displayed size of the first page in the group
        let name: String          // describe(size)
        let pages: [Int]          // 0-based
        var count: Int { pages.count }
    }

    /// Distinct displayed page sizes (1 mm tolerance), most common first.
    static func sizes(of doc: PDFDocument) -> [SizeGroup] {
        var groups: [(size: CGSize, pages: [Int])] = []
        for i in 0..<doc.pageCount {
            guard let p = doc.page(at: i) else { continue }
            let s = PageGeometry.displaySize(p)
            if let k = groups.firstIndex(where: { same($0.size, s) }) { groups[k].pages.append(i) } else { groups.append((s, [i])) }
        }
        return groups.map { SizeGroup(size: $0.size, name: describe($0.size), pages: $0.pages) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.pages[0] < $1.pages[0] }
    }

    /// "12 × A4, 3 × Letter, 1 × 210 × 420 mm".
    static func summary(of doc: PDFDocument) -> String {
        sizes(of: doc).map { "\($0.count) × \($0.name)" }.joined(separator: ", ")
    }

    /// The most used preset size (portrait), else A4; orientation auto.
    static func suggestTarget(for doc: PDFDocument) -> ResizeOptions.Target {
        for g in sizes(of: doc) { if let m = Paper.match(g.size) { return .paper(m.paper) } }
        return .paper(.a4)
    }

    static func same(_ a: CGSize, _ b: CGSize, tolerance: CGFloat = PageTools.mm) -> Bool {
        abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    // MARK: Resize

    struct ResizeOptions {
        enum Target: Hashable {
            case paper(Paper)
            /// Custom size in points (width × height as given).
            case size(CGSize)
            /// Size of this page (0-based), as displayed.
            case pageOf(Int)
            /// The most common page size of the document.
            case mostCommon
        }
        enum Orientation: String, CaseIterable {
            /// Each page keeps its own orientation (portrait pages get the portrait target, landscape ones landscape).
            case auto
            /// The target exactly as given.
            case asTarget
            case portrait, landscape
        }
        enum Scaling: String, CaseIterable {
            /// Uniform, whole page visible, centred (margins where the aspect differs).
            case fit
            /// Uniform, fills the page, overflow cropped.
            case fill
            /// Non-uniform to the exact page box (distorts).
            case stretch
            /// Content keeps its size, centred; only the page box changes.
            case none
        }
        var target: Target = .paper(.a4)
        var orientation: Orientation = .auto
        var scaling: Scaling = .fit
        /// Inner margin in points (fit, fill, stretch).
        var margin: CGFloat = 0
        /// Paper colour of the new pages; nil keeps them transparent (white).
        var background: NSColor?
        /// 0-based pages; nil = all.
        var pages: [Int]?
        /// Only pages whose size differs from the target by more than 1 mm.
        var onlyDiffering = false

        init(target: Target = .paper(.a4), orientation: Orientation = .auto, scaling: Scaling = .fit, margin: CGFloat = 0,
             background: NSColor? = nil, pages: [Int]? = nil, onlyDiffering: Bool = false) {
            self.target = target; self.orientation = orientation; self.scaling = scaling; self.margin = margin
            self.background = background; self.pages = pages; self.onlyDiffering = onlyDiffering
        }
    }

    static func targetSize(_ t: ResizeOptions.Target, in doc: PDFDocument) throws -> CGSize {
        let s: CGSize
        switch t {
        case .paper(let p): s = p.size
        case .size(let c): s = c
        case .pageOf(let i):
            guard let p = doc.page(at: i) else { throw Failure.invalid(String(localized: "Page \(i + 1) does not exist.")) }
            s = PageGeometry.displaySize(p)
        case .mostCommon:
            guard let g = sizes(of: doc).first else { throw Failure.nothingToDo }
            s = g.size
        }
        guard s.width >= 36, s.height >= 36, s.width <= 14_400, s.height <= 14_400 else {
            throw Failure.invalid(String(localized: "The page size must be between 0.5 and 200 inches per side."))
        }
        return s
    }

    /// The target as it applies to a page shown at `display` size.
    static func oriented(_ t: CGSize, for display: CGSize, _ o: ResizeOptions.Orientation) -> CGSize {
        let portrait = CGSize(width: min(t.width, t.height), height: max(t.width, t.height))
        let landscape = CGSize(width: portrait.height, height: portrait.width)
        switch o {
        case .asTarget: return t
        case .portrait: return portrait
        case .landscape: return landscape
        case .auto: return display.width > display.height ? landscape : portrait
        }
    }

    /// Display space of a `content`-sized page -> `box` for the scaling mode.
    static func placement(_ content: CGSize, in box: CGRect, _ s: ResizeOptions.Scaling) -> CGAffineTransform {
        let fx = box.width / max(content.width, 1), fy = box.height / max(content.height, 1)
        let (kx, ky): (CGFloat, CGFloat)
        switch s {
        case .fit: kx = min(fx, fy); ky = kx
        case .fill: kx = max(fx, fy); ky = kx
        case .stretch: kx = fx; ky = fy
        case .none: kx = 1; ky = 1
        }
        let x = box.midX - content.width * kx / 2, y = box.midY - content.height * ky / 2
        return CGAffineTransform(a: kx, b: 0, c: 0, d: ky, tx: x, ty: y)
    }

    static func resizePlan(_ doc: PDFDocument, _ o: ResizeOptions) throws -> Plan {
        try checkReadable(doc)
        let target = try targetSize(o.target, in: doc)
        var items: [Rebuild] = []
        for i in try indices(o.pages, in: doc) {
            guard let page = doc.page(at: i) else { continue }
            let d = PageGeometry.displaySize(page)
            let t = oriented(target, for: d, o.orientation)
            if o.onlyDiffering && same(d, t) { continue }
            let full = CGRect(origin: .zero, size: t)
            let m = o.scaling == .none ? 0 : min(max(o.margin, 0), min(t.width, t.height) / 2 - 9)
            let inner = full.insetBy(dx: m, dy: m)
            items.append(Rebuild(source: i, size: t, place: placement(d, in: inner, o.scaling),
                                 clip: o.scaling == .none ? full : inner, background: o.background))
        }
        return try plan(doc, items)
    }

    /// Plan that swaps every rebuilt page in place.
    static func plan(_ doc: PDFDocument, _ items: [Rebuild]) throws -> Plan {
        guard !items.isEmpty else { return Plan(order: pages(of: doc), moves: [], changed: 0) }
        let pairs = try rebuilt(doc, items)
        var swap = [ObjectIdentifier: PDFPage]()
        for p in pairs { swap[ObjectIdentifier(p.old)] = p.new }
        let order = pages(of: doc).map { swap[ObjectIdentifier($0)] ?? $0 }
        return Plan(order: order, moves: pairs.map { ($0.old, $0.new) }, changed: pairs.count)
    }

    /// Resized copy of `doc`.
    static func resize(_ doc: PDFDocument, _ o: ResizeOptions) throws -> PDFDocument {
        try applied(doc) { try resizePlan($0, o) }
    }

    /// One resized page (0-based `page`) as a small image, for a live preview.
    static func previewResize(_ doc: PDFDocument, page: Int, _ o: ResizeOptions, maxSide: CGFloat = 320) -> NSImage? {
        var one = o
        one.pages = [page]; one.onlyDiffering = false
        return preview(try? resizePlan(doc, one), page: page, maxSide: maxSide)
    }

    static func preview(_ plan: Plan?, page: Int, maxSide: CGFloat) -> NSImage? {
        guard let plan, plan.order.indices.contains(page) else { return nil }
        return thumbnail(plan.order[page], maxSide: maxSide)
    }
}
