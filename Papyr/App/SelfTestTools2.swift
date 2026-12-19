import AppKit
import PDFKit

/// Page tools round 2 (Core/Tools2*): compare, bookmarks, heading candidates, straighten, colours, flatten, overlay
/// and poster, with pixel and text checks that fail without the feature.
@MainActor
enum SelfTestTools2 {
    typealias Check = (Bool, String) -> Void
    typealias T = SelfTestTools
    static let a4 = PageTools.Paper.a4.size

    static func run(_ check: Check) {
        let t0 = Date()
        compare(check)
        outline(check)
        headings(check)
        deskew(check)
        colors(check)
        flatten(check)
        overlay(check)
        poster(check)
        print("info page tools 2 took \(String(format: "%.1f", Date().timeIntervalSince(t0))) s")
    }

    // MARK: Fixtures

    static func textPage(_ lines: [(String, CGPoint, CGFloat)], extra: ((CGContext) -> Void)? = nil) -> (CGContext, CGSize) -> Void {
        { ctx, _ in
            extra?(ctx)
            for (s, p, size) in lines { T.text(s, p, size: size, in: ctx) }
        }
    }

    /// Rows of dark pixels: variance of the per-row dark counts (higher = lines of text more level).
    static func rowVariance(_ page: PDFPage) -> Double {
        guard let g = PageTools.grayRaster(page, dpi: 100) else { return 0 }
        var rows = [Double](repeating: 0, count: g.height)
        for y in 0..<g.height { for x in 0..<g.width where g[x, y] < 128 { rows[y] += 1 } }
        let mean = rows.reduce(0, +) / Double(rows.count)
        return rows.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(rows.count)
    }

    static func image(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    static func grayPixels(_ img: CGImage) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: img.width * img.height)
        let ok = buf.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            return true
        }
        return ok ? buf : nil
    }

    // MARK: Compare

    static func compare(_ check: Check) {
        let lineA = "The quick brown fox jumps over the lazy dog"
        let lineB = "The quick red fox jumps over the lazy dog today"
        let same = "Second page stays exactly the same"
        let a = T.make([(a4, textPage([(lineA, CGPoint(x: 60, y: 700), 16)])), (a4, textPage([(same, CGPoint(x: 60, y: 600), 16)]))])
        let b = T.make([(a4, textPage([(lineB, CGPoint(x: 60, y: 700), 16)], extra: { c in c.setFillColor(gray: 0, alpha: 1); c.fill(CGRect(x: 400, y: 100, width: 80, height: 80)) })),
                        (a4, textPage([(same, CGPoint(x: 60, y: 600), 16)]))])
        guard let r = try? PageTools.compare(a, b) else { check(false, "compare runs"); return }
        let p1 = r.pages[0], p2 = r.pages[1]
        check(p1.removed.map(\.text) == ["brown"] && Set(p1.added.map(\.text)) == ["red", "today"], "compare: changed words (removed \(p1.removed.map(\.text)), added \(p1.added.map(\.text)))")
        check(!p2.changed && p2.regions.isEmpty && p2.added.isEmpty, "compare: unchanged page reported unchanged")
        let box = CGPoint(x: 440, y: 140)
        check(p1.regions.contains { $0.contains(box) && $0.width < 140 && $0.height < 140 }, "compare: visual region around the new box (\(p1.regions.map { $0.integral }))")
        check(p1.regions.contains { $0.minY < 720 && $0.maxY > 700 }, "compare: visual region on the changed line")
        check(p1.removed.first?.rect.map { $0.minY > 690 && $0.minY < 715 && $0.minX > 100 } == true, "compare: removed word located on the old page")
        check(r.summary.hasPrefix("1 page changed, 2 words added, 1 removed"), "compare summary (\(r.summary))")
        check((try? PageTools.compare(a, T.make([(a4, textPage([(lineA, CGPoint(x: 60, y: 700), 16)])), (a4, textPage([(same, CGPoint(x: 60, y: 600), 16)]))])))?.identical == true,
              "compare: identical documents")
        // Overlay page: the added word is tinted green, the removed one struck in red.
        if let ov = try? PageTools.compareOverlay(a, b, r), let page = ov.page(at: 0), let added = p1.added.first(where: { $0.text == "today" })?.rect {
            let tint = stride(from: added.minX + 1, to: added.maxX, by: 2).map { T.rgb(page, $0, added.minY + 1) }
            check(ov.pageCount == 1 && tint.contains { $0.g > $0.r + 25 && $0.g > $0.b + 20 }, "compare overlay marks the added word green")
            let rm = p1.removed[0].rect!
            check(stride(from: rm.minX + 1, to: rm.maxX, by: 2).contains { T.isRed(T.rgb(page, $0, rm.midY)) || T.rgb(page, $0, rm.midY).r > T.rgb(page, $0, rm.midY).g + 60 },
                  "compare overlay strikes the removed word red")
        } else { check(false, "compare overlay") }
        let marked = SelfTest.roundTrip(a)
        if let hit = T.found(marked, "brown") { marked.page(at: 0)!.addAnnotation(Annotate.redactionMark(hit.rect)) }
        check((try? PageTools.compare(marked, b)) == nil, "compare refuses pending redactions")
        // Extra page in the new version
        let longer = T.make([(a4, textPage([(lineA, CGPoint(x: 60, y: 700), 16)])), (a4, textPage([(same, CGPoint(x: 60, y: 600), 16)])), (a4, textPage([("Appendix", CGPoint(x: 60, y: 600), 16)]))])
        let r2 = try? PageTools.compare(a, longer)
        check(r2?.changedPages.count == 1 && r2?.changedPages.first?.pageA == nil && r2?.wordsAdded == 1, "compare: page only in the new version")
    }

    // MARK: Outline

    static func outline(_ check: Check) {
        let doc = T.make((1...5).map { i in (a4, textPage([("Page \(i)", CGPoint(x: 60, y: 700), 14)])) })
        typealias E = PageTools.OutlineEntry
        let tree = [E(title: "Part A", page: 0, top: 800, open: true, children: [E(title: "A.1", page: 1), E(title: "A.2", page: 2, children: [E(title: "A.2.a", page: 3, top: 400)])]),
                    E(title: "Part B", page: 4), E(title: "Web", url: "https://example.com/x")]
        let file = PDFFile(document: doc)
        let um = UndoManager(); um.groupsByEvent = false; file.undoManager = um
        um.beginUndoGrouping()
        do { try file.applyOutline(tree) } catch { check(false, "applyOutline: \(error)") }
        um.endUndoGrouping()
        check(PageTools.rows(file.outlineTree) == PageTools.rows(tree) && file.isDirty, "outline written (\(PageTools.rows(file.outlineTree).map(\.title)))")
        um.undo()
        check(file.pdf.outlineRoot == nil, "outline undo is one step")
        um.redo()
        check(PageTools.rows(file.outlineTree) == PageTools.rows(tree), "outline redo")
        // Saved and reopened: titles, pages, levels, open state, target height and web link survive.
        if let data = try? file.saveData(), let back = PDFDocument(data: data) {
            let t = PageTools.outline(of: back)
            check(PageTools.rows(t) == PageTools.rows(tree), "outline survives save + reopen (\(PageTools.rows(t).map { "\($0.title)@\($0.level)" }))")
            let deep = PageTools.outlineEntry(t, at: [0, 1, 0])
            check(deep?.page == 3 && abs((deep?.top ?? 0) - 400) < 1 && t[0].open && !t[1].open, "outline: nested target, height and open state after reopen")
            check(t.last?.url == "https://example.com/x" && t.last?.page == nil, "outline: web link entry after reopen")
        } else { check(false, "outline save") }
        // Rotated pages: the jump height survives get -> set -> save -> reopen (display height depends on x there).
        for rot in [90, 270] {
            let d = T.make((1...2).map { _ in (a4, textPage([("R", CGPoint(x: 60, y: 700), 14)])) })
            d.page(at: 0)?.rotation = rot
            let f = PDFFile(document: d)
            let want: [CGFloat] = [300, 500]
            do { try f.applyOutline(want.enumerated().map { E(title: "T\($0.offset)", page: 0, top: $0.element) }) } catch { check(false, "rotated outline apply: \(error)") }
            var cur = f
            var ok = true
            for _ in 0..<2 {
                guard let data = try? cur.saveData(), let back = PDFDocument(data: data) else { ok = false; break }
                let t = PageTools.outline(of: back)
                ok = ok && t.count == 2 && zip(t, want).allSatisfy { abs(($0.top ?? -9999) - $1) < 1 }
                let next = PDFFile(document: back)
                do { try next.applyOutline(t) } catch { ok = false }
                cur = next
            }
            check(ok, "outline: jump height kept on /Rotate \(rot) pages after get -> set -> save -> reopen (x2)")
        }
        // Pure editing
        let renamed = try? PageTools.outlineRename(tree, at: [0, 1], to: "A.2 renamed")
        check(PageTools.outlineEntry(renamed ?? [], at: [0, 1])?.title == "A.2 renamed" && PageTools.outlineEntry(renamed ?? [], at: [0, 1])?.children.count == 1, "outline rename keeps children")
        let deleted = try? PageTools.outlineDelete(tree, at: [0, 1])
        check(deleted.map { PageTools.rows($0).map(\.title) } == ["Part A", "A.1", "Part B", "Web"], "outline delete removes the subtree")
        let moved = try? PageTools.outlineMove(tree, from: [1], to: [0])
        check(moved.map { PageTools.rows($0).map(\.title) } == ["Part B", "Part A", "A.1", "A.2", "A.2.a", "Web"], "outline move to the top")
        let down = try? PageTools.outlineMove(tree, from: [0], to: [2])
        check(down.map { PageTools.rows($0).map(\.title) } == ["Part B", "Part A", "A.1", "A.2", "A.2.a", "Web"], "outline move down past a sibling")
        let ind = try? PageTools.outlineIndent(tree, at: [1])
        check(ind.map { PageTools.rows($0.tree).map { "\($0.title)@\($0.level)" } } == ["Part A@0", "A.1@1", "A.2@1", "A.2.a@2", "Part B@1", "Web@0"] && ind?.path == [0, 2],
              "outline indent")
        let out = try? PageTools.outlineOutdent(tree, at: [0, 1, 0])
        check(out.map { PageTools.rows($0.tree).map { "\($0.title)@\($0.level)" } } == ["Part A@0", "A.1@1", "A.2@1", "A.2.a@1", "Part B@0", "Web@0"] && out?.path == [0, 2],
              "outline outdent")
        check((try? PageTools.outlineIndent(tree, at: [0])) == nil && (try? PageTools.outlineOutdent(tree, at: [1])) == nil
              && (try? PageTools.outlineMove(tree, from: [0], to: [0, 0])) == nil, "outline refuses impossible edits")
        let rows = PageTools.rows(tree)
        check((try? PageTools.tree(rows)).map(PageTools.rows) == rows, "outline rows -> tree round trip")
        check((try? PageTools.makeOutline([E(title: "x", page: 9)], for: doc)) == nil, "outline refuses a missing page")
        // Page tools swap pages: the outline follows them into the saved file.
        let mixed = SelfTestTools.mixed()
        let rf = PDFFile(document: mixed)
        _ = try? rf.applyResize(.init(target: .paper(.a4)))
        if let data = try? rf.saveData(), let back = PDFDocument(data: data) {
            check(PageTools.outline(of: back).map(\.page) == [1, 4], "outline follows resized pages into the saved file (\(PageTools.outline(of: back).map(\.page)))")
        } else { check(false, "resize + save") }
        try? PageTools.setOutline(doc, [])
        check((doc.outlineRoot?.numberOfChildren ?? 0) == 0, "empty tree removes the outline")
        // A file loaded with bookmarks: removing them all must reach the bytes (PDFKit alone keeps the loaded ones).
        if let data = try? file.saveData(), let loaded = PDFDocument(data: data) {
            try? PageTools.setOutline(loaded, [])
            let again = OutlineWriter.data(loaded).flatMap { PDFDocument(data: $0) }
            check(again.map { PageTools.outline(of: $0).isEmpty } == true, "removing all bookmarks of a loaded file survives saving")
        }
    }

    // MARK: Headings

    static func headings(_ check: Check) {
        let body = "Body text line with ordinary words that runs across the page width"
        func page(_ heads: [(String, CGFloat, Bool, CGFloat)]) -> (CGContext, CGSize) -> Void {
            { ctx, _ in
                T.text("Quarterly Report", CGPoint(x: 60, y: 810), size: 9, in: ctx)   // running header
                for (s, size, bold, y) in heads {
                    SelfTestText.draw(s, font: NSFont(name: bold ? "Helvetica-Bold" : "Helvetica", size: size)!, at: CGPoint(x: 60, y: y), angle: 0, scale: 1, in: ctx)
                }
                for k in 0..<14 { T.text(body, CGPoint(x: 60, y: 560 - CGFloat(k) * 16), size: 11, in: ctx) }
                SelfTestText.draw("Bold words inside a sentence end with a full stop.", font: NSFont(name: "Helvetica-Bold", size: 11)!,
                                  at: CGPoint(x: 60, y: 300), angle: 0, scale: 1, in: ctx)
            }
        }
        let doc = T.make([(a4, page([("Introduction", 24, true, 740), ("Background", 16, false, 640)])),
                          (a4, page([("Methods", 24, true, 740), ("Sampling", 11, true, 640)])),
                          (a4, page([("Results", 24, true, 740)]))])
        guard let c = try? PageTools.headingCandidates(doc) else { check(false, "heading candidates run"); return }
        let got = c.map { "\($0.title)@\($0.level)" }
        check(got == ["Introduction@0", "Background@1", "Methods@0", "Sampling@2", "Results@0"], "heading candidates by size and weight (\(got))")
        let t = PageTools.outline(from: c)
        check(PageTools.rows(t).map { "\($0.title)@\($0.level)" } == ["Introduction@0", "Background@1", "Methods@0", "Sampling@1", "Results@0"]
              && t[1].children.first?.page == 1, "candidates -> outline tree (levels clamped)")
        check(doc.outlineRoot == nil, "heading detection applies nothing")
    }

    // MARK: Deskew

    /// A4 scan of text lines turned by `degrees` (counter-clockwise), with an invisible text layer like OCR leaves.
    static func skewedScan(_ degrees: CGFloat) -> PDFPage? {
        let w = 1240, h = 1754
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 0.98, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2); ctx.rotate(by: degrees * .pi / 180); ctx.translateBy(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2)
        let font = CTFontCreateWithName("Helvetica" as CFString, 30, nil)
        for n in 0..<24 {
            let s = n == 0 ? "Straighten this scanned letter please" : "Line \(n) of a scanned page with several ordinary words on it"
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: CGColor(gray: 0.1, alpha: 1)]))
            ctx.textPosition = CGPoint(x: 150, y: CGFloat(h) - 220 - CGFloat(n) * 55)
            CTLineDraw(line, ctx)
        }
        guard let img = ctx.makeImage() else { return nil }
        let lines = [OCRLine(text: "Straighten this scanned letter please", rect: CGRect(x: 72, y: 730, width: 300, height: 16))]
        return OCR.rasterPage(image: img, size: a4, lines: lines)
    }

    /// A scan of evenly scattered dots (no lines to align).
    static func noiseScan() -> PDFPage? {
        let w = 620, h = 877
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        var state: UInt64 = 0x9E3779B97F4A7C15
        func rnd() -> CGFloat { state = state &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(state >> 40) / CGFloat(1 << 24) }
        ctx.setFillColor(CGColor(gray: 0.05, alpha: 1))
        for _ in 0..<12_000 { ctx.fill(CGRect(x: rnd() * CGFloat(w), y: rnd() * CGFloat(h), width: 2, height: 2)) }
        guard let img = ctx.makeImage() else { return nil }
        return OCR.rasterPage(image: img, size: a4, lines: [])
    }

    static func deskew(_ check: Check) {
        guard let skewed = skewedScan(3.2), let noise = noiseScan() else { check(false, "deskew fixtures"); return }
        let doc = PDFDocument()
        doc.insert(skewed, at: 0); doc.insert(noise, at: 1)
        let vector = T.make([(a4, textPage((0..<20).map { ("Vector text line \($0) with words", CGPoint(x: 60, y: 760 - CGFloat($0) * 30), 14) }))])
        doc.insert(vector.page(at: 0)!, at: 2)
        let src = SelfTest.roundTrip(doc)
        guard let est = try? PageTools.deskewEstimates(src) else { check(false, "deskew estimates"); return }
        check(abs(est[0].angle - 3.2) < 0.5 && est[0].skip == nil, "deskew: angle recovered (\(est[0].angle)° for 3.2°, confidence \(est[0].confidence))")
        check(est[1].skip == .lowConfidence || est[1].skip == .empty, "deskew: page without lines skipped (\(est[1].skip?.rawValue ?? "none"), confidence \(est[1].confidence))")
        check(est[2].skip == .noImage, "deskew: vector page skipped (no scan)")
        let file = PDFFile(document: src)
        let um = UndoManager(); um.groupsByEvent = false; file.undoManager = um
        let before = file.pdf.page(at: 0)!
        um.beginUndoGrouping()
        let n = (try? file.applyDeskew())?.changed ?? -1
        um.endUndoGrouping()
        guard n == 1, let after = file.pdf.page(at: 0) else { check(false, "deskew applies to one page (\(n))"); return }
        check(file.pdf.page(at: 1) === src.page(at: 1) && PageTools.same(PageGeometry.displaySize(after), a4, tolerance: 0.5), "deskew keeps other pages and the page size")
        let again = PageTools.estimateSkew(after)
        let v0 = rowVariance(before), v1 = rowVariance(after)
        check(again.map { abs($0.angle) < 0.5 } == true && v1 > v0 * 1.5, "deskew: result straight (\(again?.angle ?? 99)°), row variance \(Int(v0)) -> \(Int(v1))")
        check(T.isWhite(T.rgb(after, 3, 3)) && T.isWhite(T.rgb(after, 592, 839)), "deskew: white corners")
        check(T.found(file.pdf, "Straighten")?.page == 0, "deskew: text layer still searchable")
        um.undo()
        check(file.pdf.page(at: 0) === before, "deskew undo is one step")
        check(PageTools.previewDeskew(src, page: 0, angle: 3.2) != nil, "deskew preview")
    }

    // MARK: Colours

    static func colorDoc() -> PDFDocument {
        let d = T.make([(a4, textPage([("Searchable colour words", CGPoint(x: 60, y: 700), 18)], extra: { c in
            c.setFillColor(CGColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1)); c.fill(CGRect(x: 100, y: 300, width: 150, height: 150))
            c.setFillColor(CGColor(srgbRed: 0.1, green: 0.3, blue: 0.9, alpha: 1)); c.fill(CGRect(x: 300, y: 300, width: 150, height: 150))
            c.setFillColor(CGColor(srgbRed: 0.6, green: 0.6, blue: 0.6, alpha: 1)); c.fill(CGRect(x: 100, y: 100, width: 150, height: 100))
        }))])
        let link = PDFAnnotation(bounds: CGRect(x: 60, y: 690, width: 200, height: 30), forType: .link, withProperties: nil)
        link.url = URL(string: "https://example.com")
        d.page(at: 0)!.addAnnotation(link)
        return d
    }

    static func colors(_ check: Check) {
        let src = colorDoc()
        let o = PageTools.ColorOptions(mode: .grayscale, dpi: 100, textLayer: .keep)
        if let g = try? PageTools.recolor(src, o).document, let p = g.page(at: 0) {
            let red = T.rgb(p, 175, 375), blue = T.rgb(p, 375, 375)
            check(abs(red.r - red.g) <= 2 && abs(red.g - red.b) <= 2 && red.r < 200 && abs(blue.r - blue.b) <= 2 && blue.r < 200,
                  "grayscale: neutral pixels (red \(red), blue \(blue))")
            check(T.found(g, "Searchable")?.page == 0, "grayscale: text still searchable")
            check(p.annotations.contains { $0.type == "Link" && $0.url?.host == "example.com" }, "grayscale: link kept")
            check(p.pageRef.map { !PageTools.imageStreams($0).isEmpty } == true, "grayscale: page became an image")
        } else { check(false, "grayscale") }
        if let inv = try? PageTools.recolor(src, .init(mode: .invert, dpi: 100, textLayer: .keep)).document, let p = inv.page(at: 0) {
            let bg = T.rgb(p, 500, 50), red = T.rgb(p, 175, 375)
            check(bg.r < 15 && bg.g < 15 && bg.b < 15 && red.r < 60 && red.g > 200 && red.b > 200, "invert: white -> black, red -> cyan (\(bg), \(red))")
        } else { check(false, "invert") }
        if let bw = try? PageTools.recolor(src, .init(mode: .blackWhite(threshold: 128), dpi: 100, textLayer: .keep)).document,
           let imgs = try? PageTools.extractImages(bw), let data = imgs.images.first?.data, let img = image(data),
           let px = grayPixels(img) {
            let levels = Set(px)
            check(imgs.images.count == 1 && levels == [0, 255], "black and white: exactly two grey levels in the image (\(levels.count))")
            let p = bw.page(at: 0)!
            check(T.rgb(p, 175, 175).r > 240 && T.rgb(p, 175, 375).r < 15, "black and white: light grey -> white, red -> black")
            check(T.found(bw, "Searchable") != nil, "black and white: text still searchable")
        } else { check(false, "black and white") }
        if let adj = try? PageTools.recolor(src, .init(mode: .adjust(brightness: 0.2, contrast: 1, saturation: 0), dpi: 72, textLayer: .none)).document,
           let p = adj.page(at: 0) {
            let gray = T.rgb(p, 175, 150), was = T.rgb(src.page(at: 0)!, 175, 150)
            check(abs(gray.r - was.r - 51) <= 8 && abs(gray.r - gray.b) <= 3 && T.found(adj, "Searchable") == nil, "adjust: brightness +0.2, saturation 0, no text layer (\(gray))")
        } else { check(false, "adjust") }
        // Image-only page: the text layer comes from OCR.
        if let scan = SelfTestOCR.scanPage([("Invoice number 4711", 160), ("Total amount due", 160)], seed: 3) {
            let doc = PDFDocument(); doc.insert(scan, at: 0)
            let r = try? PageTools.recolor(SelfTest.roundTrip(doc), .init(mode: .grayscale, dpi: 150))
            check(r?.ocrPages == [0] && r.flatMap { T.found($0.document, "Invoice") } != nil, "grayscale of a scan: OCR text layer added")
        } else { check(false, "scan fixture") }
        let marked = colorDoc()
        marked.page(at: 0)!.addAnnotation(Annotate.redactionMark(CGRect(x: 100, y: 300, width: 50, height: 50)))
        check((try? PageTools.recolor(marked, o)) == nil, "colours refuse pending redactions")
        // In the app: one undo step; rasterise burns a square annotation into the image and keeps the link.
        let withNote = colorDoc()
        let sq = PDFAnnotation(bounds: CGRect(x: 400, y: 600, width: 100, height: 100), forType: .square, withProperties: nil)
        sq.color = .systemGreen; sq.border = PDFBorder(); sq.border?.lineWidth = 6
        withNote.page(at: 0)!.addAnnotation(sq)
        let file = PDFFile(document: withNote)
        let um = UndoManager(); um.groupsByEvent = false; file.undoManager = um
        let before = file.pdf.page(at: 0)
        um.beginUndoGrouping()
        let r = try? file.applyColors(.init(mode: .keep, dpi: 100, textLayer: .keep, burnAnnotations: true))
        um.endUndoGrouping()
        let p = file.pdf.page(at: 0)!
        check(r?.plan.changed == 1 && p.annotations.map { $0.type ?? "" } == ["Link"] && T.rgb(p, 403, 650).g > 120 && T.rgb(p, 403, 650).r < 120,
              "rasterise: annotation burned in, link kept")
        um.undo()
        check(file.pdf.page(at: 0) === before, "colours undo is one step")
        check(PageTools.previewColor(src, page: 0, .invert) != nil, "colour preview")
    }

    // MARK: Flatten

    static func formDoc() -> PDFDocument {
        let d = T.make([(a4, textPage([("Form page", CGPoint(x: 60, y: 760), 16)]))])
        let page = d.page(at: 0)!
        let field = PDFAnnotation(bounds: CGRect(x: 100, y: 600, width: 300, height: 30), forType: .widget, withProperties: nil)
        field.widgetFieldType = .text
        field.fieldName = "full_name"
        field.font = NSFont(name: "Helvetica", size: 18)
        field.widgetStringValue = "Flattened Value"
        page.addAnnotation(field)
        let sq = PDFAnnotation(bounds: CGRect(x: 100, y: 300, width: 120, height: 120), forType: .square, withProperties: nil)
        sq.color = NSColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1); sq.border = PDFBorder(); sq.border?.lineWidth = 6
        page.addAnnotation(sq)
        let link = PDFAnnotation(bounds: CGRect(x: 60, y: 750, width: 100, height: 30), forType: .link, withProperties: nil)
        link.url = URL(string: "https://example.com")
        page.addAnnotation(link)
        return SelfTest.roundTrip(d)
    }

    static func flatten(_ check: Check) {
        let src = formDoc()
        guard let flat = try? PageTools.flatten(src), let p = Optional(SelfTest.roundTrip(flat).page(at: 0)!) else { check(false, "flatten runs"); return }
        let types = p.annotations.map { $0.type ?? "" }
        check(types == ["Link"], "flatten: form field and square gone, link kept (\(types))")
        var dark = 0
        for x in stride(from: 102, to: 300, by: 1) { for y in stride(from: 604, to: 626, by: 2) where T.rgb(p, CGFloat(x), CGFloat(y)).r < 100 { dark += 1 } }
        check(dark > 40, "flatten: field value visible in the page pixels (\(dark) dark samples)")
        check(T.isRed(T.rgb(p, 102, 360)), "flatten: square annotation burned in")
        check(p.pageRef.map { PageTools.imageStreams($0).isEmpty } == true, "flatten: vectors, no image")
        let extractable = (p.string ?? "").contains("Flattened Value")
        print("info flatten: form value extractable as text = \(extractable)")
        check(extractable, "flatten: form value is real text (extractable)")
        // Displayed-but-not-printed annotations are drawn and removed; hidden ones are neither drawn nor removed.
        let vis = formDoc()
        let vp = vis.page(at: 0)!
        vp.annotations.first { $0.type == "Square" }?.shouldPrint = false
        let hid = PDFAnnotation(bounds: CGRect(x: 300, y: 300, width: 120, height: 120), forType: .square, withProperties: nil)
        hid.color = NSColor(srgbRed: 0.1, green: 0.1, blue: 0.9, alpha: 1); hid.border = PDFBorder(); hid.border?.lineWidth = 6
        hid.shouldDisplay = false
        vp.addAnnotation(hid)
        if let r = try? PageTools.flatten(vis, .init(scope: .annotations)), let rp = Optional(SelfTest.roundTrip(r).page(at: 0)!) {
            check(T.isRed(T.rgb(rp, 102, 360)) && !rp.annotations.contains { $0.type == "Square" && $0.shouldDisplay },
                  "flatten: non-printing displayed annotation is drawn and removed")
            check(!T.isRed(T.rgb(rp, 302, 360)) && rp.annotations.contains { $0.type == "Square" && !$0.shouldDisplay },
                  "flatten: hidden annotation is neither drawn nor removed")
        } else { check(false, "flatten: visibility flags") }
        // Encrypting an unlocked encrypted document keeps edited bookmarks (alreadyEncrypted fallback).
        let enc0 = T.make([(a4, textPage([("A", CGPoint(x: 60, y: 700), 14)])), (a4, textPage([("B", CGPoint(x: 60, y: 700), 14)]))])
        if let first = try? PDFEncryptor.encrypt(enc0, userPassword: "pw 1", ownerPassword: nil, permissions: .init()),
           let opened = PDFDocument(data: first), opened.unlock(withPassword: "pw 1"),
           (try? PageTools.setOutline(opened, [PageTools.OutlineEntry(title: "Kept", page: 1)])) != nil,
           let again = try? PDFEncryptor.encrypt(opened, userPassword: "pw 2", ownerPassword: nil, permissions: .init()),
           let back = PDFDocument(data: again), back.unlock(withPassword: "pw 2") {
            check(PageTools.outline(of: back).map(\.title) == ["Kept"], "encrypt: edited bookmarks survive re-encrypting an unlocked encrypted document")
        } else { check(false, "encrypt: re-encrypt fixture") }
        let forms = try? PageTools.flatten(src, .init(scope: .forms))
        check(forms?.page(at: 0)?.annotations.map { $0.type ?? "" }.sorted() == ["Link", "Square"], "flatten forms only keeps annotations")
        let notes = try? PageTools.flatten(src, .init(scope: .annotations))
        check(notes?.page(at: 0)?.annotations.map { $0.type ?? "" }.sorted() == ["Link", "Widget"], "flatten annotations only keeps the form field")
        let file = PDFFile(document: src)
        let um = UndoManager(); um.groupsByEvent = false; file.undoManager = um
        let before = file.pdf.page(at: 0)
        um.beginUndoGrouping()
        let n = (try? file.applyFlatten()) ?? -1
        um.endUndoGrouping()
        check(n == 1 && (try? file.applyFlatten()) == 0, "flatten in the app: one page, then nothing left")
        um.undo()
        check(file.pdf.page(at: 0) === before && file.pdf.page(at: 0)!.annotations.count == 3, "flatten undo is one step")
    }

    // MARK: Overlay

    static func overlay(_ check: Check) {
        let blueBand = CGColor(srgbRed: 0.1, green: 0.3, blue: 0.9, alpha: 1), green = CGColor(srgbRed: 0.1, green: 0.7, blue: 0.2, alpha: 1)
        let letterhead = T.make([(a4, { c, s in c.setFillColor(blueBand); c.fill(CGRect(x: 0, y: s.height - 100, width: s.width, height: 100))
                                       c.fill(CGRect(x: 60, y: 480, width: 300, height: 60)) }),
                                 (a4, { c, s in c.setFillColor(green); c.fill(CGRect(x: 0, y: s.height - 100, width: s.width, height: 100)) })])
        let doc = T.make((1...3).map { i in (a4, textPage([("Letter body \(i)", CGPoint(x: 80, y: 500), 18)], extra: { c in
            c.setFillColor(gray: 0, alpha: 1); c.fill(CGRect(x: 400, y: 480, width: 40, height: 40)) })) })
        if let r = try? PageTools.overlay(doc, .init(overlay: letterhead)), let p = r.page(at: 0) {
            check(T.isBlue(T.rgb(p, 300, 800)) && T.isBlue(T.rgb(r.page(at: 2)!, 300, 800)), "overlay behind: letterhead band on every page")
            check(T.found(r, "Letter body 1")?.page == 0, "overlay: text still searchable")
            let px = T.rgb(p, 420, 500)
            check(px.r < 40 && px.b < 40, "overlay behind: content stays on top")
        } else { check(false, "overlay behind") }
        if let r = try? PageTools.overlay(doc, .init(overlay: letterhead, behind: false)), let p = r.page(at: 0) {
            check(T.isBlue(T.rgb(p, 70, 500)), "overlay over: letterhead covers the content")
        } else { check(false, "overlay over") }
        let byPage = try? PageTools.overlayPlan(SelfTest.roundTrip(doc), .init(overlay: letterhead, mode: .pageByPage))
        check(byPage?.changed == 2, "overlay page by page: page 3 left alone")
        if let r = try? PageTools.overlay(doc, .init(overlay: letterhead, mode: .repeatLast)) {
            check(T.isBlue(T.rgb(r.page(at: 0)!, 300, 800)) && T.rgb(r.page(at: 2)!, 300, 800).g > 150 && T.rgb(r.page(at: 2)!, 300, 800).b < 100,
                  "overlay repeat last: page 3 gets the last letterhead page")
        } else { check(false, "overlay repeat last") }
        check(PageTools.previewOverlay(doc, page: 1, .init(overlay: letterhead)) != nil, "overlay preview")
    }

    // MARK: Poster

    static let posterColors: [CGColor] = [CGColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1), CGColor(srgbRed: 0.1, green: 0.7, blue: 0.2, alpha: 1),
                                          CGColor(srgbRed: 0.1, green: 0.3, blue: 0.9, alpha: 1), CGColor(srgbRed: 0.95, green: 0.8, blue: 0.1, alpha: 1)]

    static func poster(_ check: Check) {
        // 4 × 4 blocks of colour, so every sample point has a known colour.
        let src = T.make([(a4, { c, s in
            for i in 0..<4 { for j in 0..<4 {
                c.setFillColor(posterColors[(i + 2 * j) % 4])
                c.fill(CGRect(x: CGFloat(i) * s.width / 4, y: CGFloat(j) * s.height / 4, width: s.width / 4, height: s.height / 4))
            } }
        }), (a4, textPage([("After", CGPoint(x: 60, y: 600), 14)]))])
        let o = PageTools.PosterOptions(page: 0, columns: 2, rows: 2)
        guard let r = try? PageTools.poster(src, o) else { check(false, "poster runs"); return }
        let doc = r.document, l = r.layout
        check(doc.pageCount == 4 && (0..<4).allSatisfy { PageTools.same(PageGeometry.displaySize(doc.page(at: $0)!), a4, tolerance: 0.5) },
              "poster: 4 A4 sheets")
        let s = l.scale
        check(abs(s - min((2 * (a4.width - 2 * o.margin) - o.overlap) / a4.width, (2 * (a4.height - 2 * o.margin) - o.overlap) / a4.height)) < 0.001 && s > 1.7,
              "poster: enlargement \(Int(s * 100)) %")
        let t0 = l.tiles[0], t1 = l.tiles[1]
        check(abs((t0.shows.maxX - t1.shows.minX) * s - o.overlap) < 0.5 && t0.row == 0 && t1.column == 1, "poster: neighbours overlap by the strip")
        // Continuity: every block centre shows its source colour on every sheet that prints it.
        var hits = 0, misses = 0
        for i in 0..<4 { for j in 0..<4 {
            let pt = CGPoint(x: (CGFloat(i) + 0.5) * a4.width / 4, y: (CGFloat(j) + 0.5) * a4.height / 4)
            let want = T.rgb(src.page(at: 0)!, pt.x, pt.y)
            for (k, t) in l.tiles.enumerated() {
                let q = pt.applying(t.place)
                guard t.printable.insetBy(dx: 2, dy: 2).contains(q) else { continue }
                let got = T.rgb(doc.page(at: k)!, q.x, q.y)
                if abs(got.r - want.r) < 20 && abs(got.g - want.g) < 20 && abs(got.b - want.b) < 20 { hits += 1 } else { misses += 1 }
            }
        } }
        check(hits >= 16 && misses == 0, "poster: content continuous across sheets (\(hits) hits, \(misses) misses)")
        let p0 = doc.page(at: 0)!
        check(T.isWhite(T.rgb(p0, 5, 5)) && T.rgb(p0, o.margin, o.margin - 10).r < 200, "poster: white margin with crop marks")
        let file = PDFFile(document: src)
        let um = UndoManager(); um.groupsByEvent = false; file.undoManager = um
        um.beginUndoGrouping()
        _ = try? file.applyPoster(o)
        um.endUndoGrouping()
        check(file.pdf.pageCount == 5 && T.found(file.pdf, "After")?.page == 4, "poster in the app: page replaced by its sheets")
        um.undo()
        check(file.pdf.pageCount == 2, "poster undo is one step")
        check((try? PageTools.posterLayout(src, .init(columns: 1, rows: 1))) == nil, "poster needs at least 2 sheets")
    }
}
