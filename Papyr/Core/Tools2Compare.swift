import AppKit
import PDFKit

/// Compare two documents (or a document and an older version): word-level text diff and visual change regions per
/// page pair (page k with page k), a summary, and overlay pages that mark the changes (red removed, green added,
/// orange visual change). Read-only: neither input is modified.
extension PageTools {
    struct CompareOptions {
        /// Render resolution of the visual diff (low is enough: 50 dpi = 0.5 mm per pixel).
        var dpi: CGFloat = 50
        /// Grey level difference (0-255) a pixel needs to count as changed.
        var threshold: Int = 48
        /// 0-based pages of the first document to compare (pairs with the same index); nil = all pages of both.
        var pages: [Int]?
        var text = true
        var visual = true

        init(dpi: CGFloat = 50, threshold: Int = 48, pages: [Int]? = nil, text: Bool = true, visual: Bool = true) {
            self.dpi = dpi; self.threshold = threshold; self.pages = pages; self.text = text; self.visual = visual
        }
    }

    struct WordChange: Equatable {
        var text: String
        /// Display space of the page the word is on (A for removed, B for added); nil when not located.
        var rect: CGRect?
    }

    struct PageDiff {
        /// 0-based page in A / B; nil when the page exists only in the other document.
        var pageA: Int?
        var pageB: Int?
        var added: [WordChange] = []
        var removed: [WordChange] = []
        /// Visually changed areas, display space of page B (A when B is missing).
        var regions: [CGRect] = []
        /// Share of pixels that differ clearly.
        var changedFraction: Double = 0
        var sizeChanged = false
        var changed: Bool { pageA == nil || pageB == nil || !added.isEmpty || !removed.isEmpty || !regions.isEmpty || sizeChanged }
    }

    struct CompareResult {
        var pages: [PageDiff]
        var pageCountA: Int
        var pageCountB: Int
        var changedPages: [PageDiff] { pages.filter(\.changed) }
        var wordsAdded: Int { pages.reduce(0) { $0 + $1.added.count } }
        var wordsRemoved: Int { pages.reduce(0) { $0 + $1.removed.count } }
        var identical: Bool { changedPages.isEmpty }
        /// "3 pages changed, 41 words added, 12 removed" (or "No differences").
        var summary: String {
            let n = changedPages.count
            guard n > 0 else { return String(localized: "No differences") }
            var s = n == 1 ? String(localized: "1 page changed") : String(localized: "\(n) pages changed")
            s += ", " + String(localized: "\(wordsAdded) words added, \(wordsRemoved) removed")
            if pageCountA != pageCountB { s += " (" + String(localized: "\(pageCountA) → \(pageCountB) pages") + ")" }
            return s
        }
    }

    /// Words of a page with their ranges in `page.string`; at most `limit`.
    static func words(_ page: PDFPage, limit: Int = 20_000) -> [(text: String, range: NSRange)] {
        guard let s = page.string, !s.isEmpty else { return [] }
        let ns = s as NSString
        var out: [(String, NSRange)] = []
        var i = 0
        let n = ns.length
        while i < n, out.count < limit {
            while i < n, let u = UnicodeScalar(ns.character(at: i)), CharacterSet.whitespacesAndNewlines.contains(u) { i += 1 }
            let start = i
            while i < n, !(UnicodeScalar(ns.character(at: i)).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false) { i += 1 }
            if i > start { let r = NSRange(location: start, length: i - start); out.append((ns.substring(with: r), r)) }
        }
        return out
    }

    static func wordRect(_ page: PDFPage, _ r: NSRange) -> CGRect? {
        guard let sel = page.selection(for: r) else { return nil }
        let b = sel.bounds(for: page)
        guard b.width > 0, b.height > 0 else { return nil }
        return PageGeometry.toDisplay(b, on: page)
    }

    /// Word-level diff (Myers, via CollectionDifference). At most `maxRects` changes per side get a rect.
    static func textDiff(_ a: PDFPage?, _ b: PDFPage?, maxRects: Int = 2000) -> (added: [WordChange], removed: [WordChange]) {
        let wa = a.map { words($0) } ?? [], wb = b.map { words($0) } ?? []
        let diff = wb.map(\.text).difference(from: wa.map(\.text))
        var added: [WordChange] = [], removed: [WordChange] = []
        for c in diff {
            switch c {
            case .remove(let k, let t, _):
                removed.append(WordChange(text: t, rect: removed.count < maxRects ? a.flatMap { wordRect($0, wa[k].range) } : nil))
            case .insert(let k, let t, _):
                added.append(WordChange(text: t, rect: added.count < maxRects ? b.flatMap { wordRect($0, wb[k].range) } : nil))
            }
        }
        return (added, removed)
    }

    /// Changed areas between two pages (display space of `b`'s size grid) and the changed pixel share. Both pages are
    /// rendered at `b`'s displayed size; content is not scaled (a size change is reported separately).
    static func visualDiff(_ a: PDFPage, _ b: PDFPage, dpi: CGFloat = 50, threshold: Int = 48, maxRegions: Int = 200) -> (regions: [CGRect], fraction: Double) {
        let size = PageGeometry.displaySize(b)
        guard let g1 = grayRaster(a, dpi: dpi, size: size), let g2 = grayRaster(b, dpi: dpi, size: size),
              g1.width == g2.width, g1.height == g2.height else { return ([], 0) }
        let w = g1.width, h = g1.height
        let cell = 6
        let cw = (w + cell - 1) / cell, ch = (h + cell - 1) / cell
        var hits = [Int](repeating: 0, count: cw * ch)
        var changed = 0
        for y in 0..<h {
            let row = y * w
            for x in 0..<w where abs(Int(g1.pixels[row + x]) - Int(g2.pixels[row + x])) > threshold {
                changed += 1
                hits[(y / cell) * cw + x / cell] += 1
            }
        }
        // Cells with at least 2 changed pixels, grouped with their neighbours (one empty cell bridged).
        let on = hits.map { $0 >= 2 }
        var seen = [Bool](repeating: false, count: cw * ch)
        var boxes: [(minX: Int, minY: Int, maxX: Int, maxY: Int, n: Int)] = []
        for start in 0..<(cw * ch) where on[start] && !seen[start] {
            var stack = [start]
            seen[start] = true
            var b = (minX: Int.max, minY: Int.max, maxX: 0, maxY: 0, n: 0)
            while let i = stack.popLast() {
                let x = i % cw, y = i / cw
                b = (min(b.minX, x), min(b.minY, y), max(b.maxX, x), max(b.maxY, y), b.n + 1)
                for dy in -2...2 {
                    for dx in -2...2 {
                        let nx = x + dx, ny = y + dy
                        guard nx >= 0, ny >= 0, nx < cw, ny < ch else { continue }
                        let j = ny * cw + nx
                        if on[j] && !seen[j] { seen[j] = true; stack.append(j) }
                    }
                }
            }
            boxes.append(b)
        }
        boxes.sort { $0.n > $1.n }
        let s = g1.scale
        let regions = boxes.prefix(maxRegions).map { b -> CGRect in
            let x0 = CGFloat(b.minX * cell) / s, x1 = CGFloat(min((b.maxX + 1) * cell, w)) / s
            let top = CGFloat(b.minY * cell) / s, bottom = CGFloat(min((b.maxY + 1) * cell, h)) / s
            return CGRect(x: x0, y: size.height - bottom, width: x1 - x0, height: bottom - top)
        }
        return (Array(regions), Double(changed) / Double(max(w * h, 1)))
    }

    /// Compares `a` (old) with `b` (new). Pages with pending redaction marks are refused (their text would leak).
    static func compare(_ a: PDFDocument, _ b: PDFDocument, _ o: CompareOptions = CompareOptions()) throws -> CompareResult {
        try checkReadable(a)
        try checkReadable(b)
        let list: [Int]
        if let p = o.pages { list = try indices(p, in: a) } else { list = Array(0..<max(a.pageCount, b.pageCount)) }
        try refusePendingRedactions(a, pages: list.filter { $0 < a.pageCount })
        try refusePendingRedactions(b, pages: list.filter { $0 < b.pageCount })
        let dpi = min(max(o.dpi, 18), 150)
        var out: [PageDiff] = []
        for i in list {
            autoreleasepool {
                let pa = i < a.pageCount ? a.page(at: i) : nil, pb = i < b.pageCount ? b.page(at: i) : nil
                var d = PageDiff(pageA: pa == nil ? nil : i, pageB: pb == nil ? nil : i)
                if o.text { (d.added, d.removed) = textDiff(pa, pb) }
                if let pa, let pb {
                    d.sizeChanged = !same(PageGeometry.displaySize(pa), PageGeometry.displaySize(pb), tolerance: 1)
                    if o.visual { (d.regions, d.changedFraction) = visualDiff(pa, pb, dpi: dpi, threshold: o.threshold) }
                } else if let only = pa ?? pb {
                    d.regions = [CGRect(origin: .zero, size: PageGeometry.displaySize(only))]
                    d.changedFraction = 1
                }
                out.append(d)
            }
        }
        return CompareResult(pages: out, pageCountA: a.pageCount, pageCountB: b.pageCount)
    }

    static let removedColor = NSColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1)
    static let addedColor = NSColor(srgbRed: 0.1, green: 0.7, blue: 0.2, alpha: 1)
    static let regionColor = NSColor(srgbRed: 1, green: 0.55, blue: 0, alpha: 1)

    /// Draws the change marks of `d` over the (already drawn) page of size `size`.
    static func drawChanges(_ d: PageDiff, size: CGSize, in ctx: CGContext) {
        ctx.saveGState()
        ctx.clip(to: CGRect(origin: .zero, size: size))
        ctx.setLineWidth(1.5)
        ctx.setStrokeColor(regionColor.cgColor)
        for r in d.regions { ctx.stroke(r.insetBy(dx: -2, dy: -2)) }
        for (list, removed) in [(d.removed, true), (d.added, false)] {
            let color = removed ? removedColor : addedColor
            for w in list {
                guard let r = w.rect else { continue }
                ctx.setFillColor(color.withAlphaComponent(0.3).cgColor)
                ctx.fill(r)
                if removed {
                    ctx.setStrokeColor(color.cgColor)
                    ctx.setLineWidth(1)
                    ctx.strokeLineSegments(between: [CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY)])
                }
            }
        }
        ctx.restoreGState()
    }

    /// One overlay page per changed page pair (or `pages`, 0-based indices into `result.pages`): the new page (the
    /// old one when it was removed) with the changes marked. Removed words are drawn at their old positions.
    static func compareOverlay(_ a: PDFDocument, _ b: PDFDocument, _ result: CompareResult, pages: [Int]? = nil) throws -> PDFDocument {
        let picked = pages.map { $0.compactMap { result.pages.indices.contains($0) ? result.pages[$0] : nil } } ?? result.changedPages
        guard !picked.isEmpty else { throw Failure.nothingToDo }
        let base: [PDFPage] = picked.compactMap { d in d.pageB.flatMap { b.page(at: $0) } ?? d.pageA.flatMap { a.page(at: $0) } }
        guard base.count == picked.count else { throw Failure.unreadable }
        return try build(count: picked.count, size: { PageGeometry.displaySize(base[$0]) }) { i, ctx in
            let size = PageGeometry.displaySize(base[i])
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(CGRect(origin: .zero, size: size))
            drawPage(base[i], in: ctx, annotations: false)
            drawChanges(picked[i], size: size, in: ctx)
        }
    }

    /// Overlay of one page pair as an image (for a UI preview or an MCP PNG).
    static func compareImage(_ a: PDFDocument, _ b: PDFDocument, _ d: PageDiff, maxSide: CGFloat = 1200) -> NSImage? {
        let one = CompareResult(pages: [d], pageCountA: a.pageCount, pageCountB: b.pageCount)
        guard let doc = try? compareOverlay(a, b, one, pages: [0]), let p = doc.page(at: 0) else { return nil }
        return thumbnail(p, maxSide: maxSide)
    }
}
