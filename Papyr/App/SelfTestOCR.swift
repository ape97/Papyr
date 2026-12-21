import AppKit
import PDFKit

/// Headless checks of the automatic background text recognition.
@MainActor
enum SelfTestOCR {
    static func run(_ check: (Bool, String) -> Void) async {
        let pageCount = 6
        func lines(_ i: Int) -> [(String, CGFloat)] {
            switch i {
            case 2: return [("Müller und Söhne", 100), ("Größe der Straße", 100), ("Second column text", 700), ("Omega delivery schedule", 700)]
            default: return [("Invoice number \(1000 + i)", 100), ("Quarterly summary for the northern region", 100),
                             ("Total amount due within thirty days", 100), ("Warehouse inventory and shipping", 100)]
            }
        }
        let doc = PDFDocument()
        for i in 0..<pageCount {
            guard let p = scanPage(lines(i), seed: UInt64(i + 1)) else { check(false, "ocr: fixture page \(i)"); return }
            doc.insert(p, at: i)
        }
        check((0..<pageCount).allSatisfy { !OCR.hasText(doc.page(at: $0)!) }, "ocr: scan fixture has no text layer")

        let file = PDFFile(document: doc)
        let auto = AutoOCR(file: file)
        auto.currentPage = { 3 }
        let clock = ContinuousClock()
        let t0 = clock.now
        await auto.drain()
        let secs = Double((clock.now - t0).components.seconds) + Double((clock.now - t0).components.attoseconds) / 1e18
        print(String(format: "ocr: %d pages in %.2f s = %.2f pages/s (200 dpi, 2 at a time)", pageCount, secs, Double(pageCount) / secs))

        let texts = (0..<pageCount).map { file.pdf.page(at: $0)?.string ?? "" }
        check(auto.recognizedPages == pageCount && texts.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).count > 12 }, "ocr: auto pass recognized every page (\(auto.recognizedPages)/\(pageCount))")
        func has(_ i: Int, _ word: String) -> Bool { texts[i].range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        check(has(0, "Quarterly") && has(0, "Invoice") && has(4, "inventory"), "ocr: plain words found on rotated, noisy scans")
        check(has(2, "Omega") && has(2, "Second column") && has(2, "Muller"), "ocr: two-column page, both columns read")
        let exact = texts[2].contains("Müller") && texts[2].contains("Größe") && texts[2].contains("Straße")
        check(has(2, "Grosse") || has(2, "Groesse") || has(2, "Große"), "ocr: umlaut line read (exact umlauts: \(exact))")
        check(auto.startOrder.first == 3, "ocr: visible page first (order \(auto.startOrder))")
        check(!file.isDirty && file.changeCount == 0 && !file.history.canUndo, "ocr: document stays clean, no undo step")
        check(!file.pdf.findString("quarterly", withOptions: .caseInsensitive).isEmpty, "ocr: search finds recognized text")
        let saved = file.pdf.dataRepresentation().flatMap { PDFDocument(data: $0) }
        check(saved?.page(at: 1)?.string?.localizedCaseInsensitiveContains("Quarterly") == true, "ocr: text layer is written on save")

        // pages with text are left alone, edited ones are recognized
        let mixed = PDFDocument()
        mixed.insert(SelfTest.makeSamplePDF().page(at: 0)!, at: 0)
        mixed.insert(scanPage(lines(0), seed: 9)!, at: 1)
        mixed.insert(scanPage(lines(1), seed: 10)!, at: 2)
        let mf = PDFFile(document: mixed)
        let textPage = mixed.page(at: 0)!, edited = mixed.page(at: 2)!
        let mark = Annotate.redactionMark(CGRect(x: 10, y: 10, width: 40, height: 20))
        mf.history.groupsByEvent = false
        func step(_ act: () -> Void) { mf.history.beginUndoGrouping(); act(); mf.history.endUndoGrouping() }
        step { mf.add(mark, to: edited) }
        step { mf.move(mark, from: mark.bounds, to: mark.bounds.offsetBy(dx: 100, dy: 0)) }
        step { mf.rotate([edited], by: 90) }
        let full = edited.bounds(for: .cropBox), cut = full.insetBy(dx: 20, dy: 20)
        step { mf.crop([edited], to: cut) }
        step { mf.insert([scanPage(lines(2), seed: 11)!], at: 3) }
        let ma = AutoOCR(file: mf)
        await ma.drain()
        let seen = mixed.page(at: 2)!
        check(mixed.page(at: 0) === textPage && ma.recognizedPages == 3 && (1..<4).allSatisfy { OCR.hasText(mixed.page(at: $0)!) },
              "ocr: pages with text are skipped, edited and inserted ones recognized (\(ma.recognizedPages))")
        check(seen !== edited && seen.rotation == 90 && seen.bounds(for: .cropBox) == cut && seen.annotations.count == 1 && seen.annotations.first === mark,
              "ocr: a recognized page keeps turn, crop and the very same objects")
        // undo and redo act on the page that now stands there
        mf.history.undo(); check(mixed.pageCount == 3, "ocr: undo takes the inserted page out")
        mf.history.redo(); check(mixed.pageCount == 4 && OCR.hasText(mixed.page(at: 3)!), "ocr: redo brings it back with its text")
        mf.history.undo(); mf.history.undo()
        // the scan is light gray up to its edges: nothing of the part that was cropped away is missing
        let edge = SelfTestGeometry.image(seen), corner = NSBitmapImageRep(cgImage: edge).colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB)?.redComponent ?? 1
        check(seen.bounds(for: .cropBox) == full && corner < 0.99, "ocr: undo widens the crop again (\(seen.bounds(for: .cropBox)), \(corner))")
        mf.history.undo(); check(seen.rotation == 0, "ocr: undo turns the page back")
        mf.history.undo(); check(mark.bounds.minX < 20 && mark.page === seen, "ocr: undo moves the object back")
        mf.history.undo(); check(seen.annotations.isEmpty && mixed.page(at: 2) === seen && OCR.hasText(seen), "ocr: undo removes the object, the text stays")
        mf.history.redo(); check(seen.annotations.first === mark, "ocr: redo puts it on the page in the document")

        // a redacted page gets no second reading
        let rf = PDFFile(document: PDFDocument())
        rf.pdf.insert(scanPage(lines(0), seed: 12)!, at: 0)
        rf.add(Annotate.redactionMark(CGRect(x: 0, y: 0, width: 595, height: 842)), to: rf.pdf.page(at: 0)!)
        _ = try? rf.applyRedactionsNow(dpi: 72)
        let ra = AutoOCR(file: rf)
        await ra.drain()
        check(ra.startOrder.isEmpty && rf.isSettled(rf.pdf.page(at: 0)!), "ocr: a redacted page is not read again")

        // asked again while a pass runs, before it begins, and right after a cancel
        let kdoc = PDFDocument(); kdoc.insert(scanPage(lines(0), seed: 13)!, at: 0)
        let kf = PDFFile(document: kdoc), ka = AutoOCR(file: kf)
        var added = false
        ka.onProgress = { p in
            guard p != nil, !added else { return }
            added = true
            kf.insert([scanPage(lines(1), seed: 14)!], at: 1); ka.kick()
        }
        ka.kick(); ka.kick(); ka.cancel()
        try? await Task.sleep(for: .milliseconds(50))
        check(ka.startOrder.isEmpty, "ocr: cancel stops a pass that has not begun")
        ka.kick(); ka.cancel(); ka.kick()
        for _ in 0..<100 where ka.recognizedPages < 2 { try? await Task.sleep(for: .milliseconds(100)) }
        check(ka.recognizedPages == 2, "ocr: a page added during a pass is read as well (\(ka.recognizedPages))")

        // cancelled while pages are being read: the next pass reads them, the count ends
        let cdoc = PDFDocument(); for i in 0..<2 { cdoc.insert(scanPage(lines(i), seed: UInt64(16 + i))!, at: i) }
        let cf = PDFFile(document: cdoc), ca = AutoOCR(file: cf)
        var cut1 = false, last: (Int, Int)? = (0, 0)
        ca.onProgress = { p in
            last = p
            if p != nil, !cut1 { cut1 = true; Task { ca.cancel(); ca.kick() } }
        }
        ca.kick()
        for _ in 0..<100 where ca.recognizedPages < 2 || last != nil { try? await Task.sleep(for: .milliseconds(100)) }
        check(cut1 && ca.recognizedPages == 2 && last == nil && ca.startOrder.count > 2, "ocr: pages of a cancelled pass are read by the next (\(ca.recognizedPages), \(ca.startOrder))")

        // deleted while being read, brought back by undo
        let ddoc = PDFDocument(); for i in 0..<2 { ddoc.insert(scanPage(lines(i), seed: UInt64(18 + i))!, at: i) }
        let df = PDFFile(document: ddoc), da = AutoOCR(file: df)
        var gone = false
        da.onProgress = { if $0 != nil, !gone { gone = true; df.delete([ddoc.page(at: 0)!]) } }
        await da.drain()
        df.history.undo()
        await da.drain()
        check(ddoc.pageCount == 2 && (0..<2).allSatisfy { OCR.hasText(ddoc.page(at: $0)!) }, "ocr: a page deleted meanwhile is read once it is back")

        // bookmarks edited before the swap: undo and redo name the pages now in the document
        let bdoc = PDFDocument(); for i in 0..<2 { bdoc.insert(scanPage(lines(i), seed: UInt64(40 + i))!, at: i) }
        let bf = PDFFile(document: bdoc)
        bf.history.groupsByEvent = false
        typealias Entry = PageTools.OutlineEntry
        for t in ["One", "Two"] {
            bf.history.beginUndoGrouping()
            try? bf.applyOutline([Entry(title: t, page: 1)])
            bf.history.endUndoGrouping()
        }
        await AutoOCR(file: bf).drain()
        func entry(_ t: String) -> Bool { bdoc.outlineRoot?.child(at: 0)?.label == t && bdoc.outlineRoot?.child(at: 0)?.destination?.page === bdoc.page(at: 1) }
        check(OCR.hasText(bdoc.page(at: 1)!) && entry("Two"), "ocr: bookmarks follow the swap")
        bf.history.undo(); check(entry("One"), "ocr: undone bookmarks name the present pages")
        bf.history.redo(); check(entry("Two"), "ocr: redone bookmarks too")

        // an open editor holds the swap back until it is closed
        let edoc = PDFDocument(); edoc.insert(scanPage(lines(0), seed: 15)!, at: 0)
        let ef = PDFFile(document: edoc), ea = AutoOCR(file: ef), typing = edoc.page(at: 0)!
        var open = false
        ea.onProgress = { if $0 != nil { open = true } }
        ea.isEditing = { _ in open }
        await ea.drain()
        check(edoc.page(at: 0) === typing, "ocr: no swap under an open editor")
        ea.onProgress = { _ in }; open = false
        await ea.drain()
        check(OCR.hasText(edoc.page(at: 0)!), "ocr: read once the editor is closed")
        check(PDFView().responds(to: NSSelectorFromString("setDocumentAnalysisEnabled:")), "ocr: the system's own reading can still be switched off")

        // switched off: nothing happens
        UserDefaults.standard.set(false, forKey: AutoOCR.defaultsKey)
        let offDoc = PDFDocument(); offDoc.insert(scanPage(lines(0), seed: 30)!, at: 0)
        let off = PDFFile(document: offDoc)
        let oa = AutoOCR(file: off)
        await oa.drain()
        UserDefaults.standard.removeObject(forKey: AutoOCR.defaultsKey)
        check(oa.recognizedPages == 0, "ocr: setting off disables the pass")

        // wired into a workspace with a view: progress chip clears, still clean, same page in view
        let wdoc = PDFDocument()
        for i in 0..<4 { wdoc.insert(scanPage(lines(i), seed: UInt64(20 + i))!, at: i) }
        let wf = PDFFile(document: wdoc)
        let ws = Workspace(file: wf)
        let view = CanvasView()
        view.workspace = ws; ws.canvas = view
        view.document = wf.pdf
        view.configure()
        view.frame = CGRect(x: 0, y: 0, width: 700, height: 800)
        view.layoutDocumentView()
        if let p = wdoc.page(at: 2) { view.go(to: p); ws.currentPage = 2 }
        let dragged = wdoc.page(at: 1)!
        ws.selectedPages = [ObjectIdentifier(dragged), ObjectIdentifier(wdoc.page(at: 3)!)]
        ws.sizeHint = SizeMatch.Suggestion(pages: [wdoc.page(at: 3)!], target: .paper(.a4), label: "A4", images: false)
        ws.startAutoOCR()
        await ws.autoOCR?.drain()
        check(wdoc.page(at: 1) !== dragged && ws.selectedIndices == [1, 3], "ocr: the page selection survives the swap (\(ws.selectedIndices))")
        check(ws.sizeHint.map { SizeMatch.options($0, in: wdoc).pages } == [3], "ocr: the size offer still knows its page")
        let out = try? DragOut.fileForPages(file: wf, pages: [dragged])
        check(out.flatMap { PDFDocument(url: $0) }?.pageCount == 1, "ocr: a page replaced during a drag still comes out")
        if let out { try? FileManager.default.removeItem(at: out.deletingLastPathComponent()) }
        check(ws.autoOCR?.recognizedPages == 4 && ws.ocrProgress == nil && !ws.dirty && !wf.isDirty, "ocr: workspace pass finishes, chip cleared, not dirty")
        check(view.currentPage.map { wf.pdf.index(for: $0) } == 2, "ocr: reader stays on the same page after swaps")
        ws.stopAutoOCR()

        await probeCorpus(check)
    }

    /// Speed/quality probe on private scans (env PAPYR_OCR_PROBE=<dir>): prints counts and timings only, never text.
    private static func probeCorpus(_ check: (Bool, String) -> Void) async {
        guard let dir = ProcessInfo.processInfo.environment["PAPYR_OCR_PROBE"] else { return }
        let urls = ((try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "pdf" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        var pagesDone = 0, chars = 0, secsTotal = 0.0, files = 0
        let clock = ContinuousClock()
        for url in urls where pagesDone < 40 {
            guard let d = PDFDocument(url: url), !d.isLocked, d.pageCount <= 150 else { continue }
            let todo = (0..<d.pageCount).filter { !OCR.hasText(d.page(at: $0)!) }
            guard !todo.isEmpty else { continue }
            let f = PDFFile(document: d)
            let a = AutoOCR(file: f)
            let t = clock.now
            await a.drain()
            let dt = Double((clock.now - t).components.seconds) + Double((clock.now - t).components.attoseconds) / 1e18
            let got = (0..<d.pageCount).reduce(0) { $0 + (d.page(at: $1)?.string?.count ?? 0) }
            files += 1; pagesDone += a.recognizedPages; secsTotal += dt; chars += got
            print(String(format: "ocr-probe: %@ pages-without-text=%d recognized=%d %.2f s %d chars", url.lastPathComponent, todo.count, a.recognizedPages, dt, got))
        }
        print(String(format: "ocr-probe: %d files, %d pages, %.2f pages/s", files, pagesDone, secsTotal > 0 ? Double(pagesDone) / secsTotal : 0))
        check(true, "ocr: corpus probe ran")
    }

    // MARK: Fixture

    /// A4 page that is only a slightly rotated, noisy JPEG-backed picture of the given lines (text, x in px at 2x).
    static func scanPage(_ lines: [(String, CGFloat)], seed: UInt64) -> PDFPage? {
        guard let image = scanImage(lines, seed: seed) else { return nil }
        let doc = PDFDocument()
        guard let page = OCR.rasterPage(image: image, size: CGSize(width: 595, height: 842), lines: []) else { return nil }
        doc.insert(page, at: 0)
        return doc.page(at: 0)
    }

    static func scanImage(_ lines: [(String, CGFloat)], seed: UInt64) -> CGImage? {
        let w = 1190, h = 1684
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 0.97, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.saveGState()
        ctx.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2); ctx.rotate(by: 0.016); ctx.translateBy(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2)
        let font = CTFontCreateWithName("Helvetica" as CFString, 34, nil)
        for (n, (text, x)) in lines.enumerated() {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: CGColor(gray: 0.08, alpha: 1)]))
            ctx.textPosition = CGPoint(x: x, y: CGFloat(h) - 200 - CGFloat(n) * 70)
            CTLineDraw(line, ctx)
        }
        ctx.restoreGState()
        var state = seed &* 6364136223846793005 &+ 1442695040888963407
        func rnd() -> CGFloat { state = state &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(state >> 40) / CGFloat(1 << 24) }
        for _ in 0..<2500 {
            ctx.setFillColor(CGColor(gray: 0.55 + rnd() * 0.3, alpha: 0.7))
            ctx.fill(CGRect(x: rnd() * CGFloat(w), y: rnd() * CGFloat(h), width: 1 + rnd() * 2, height: 1 + rnd() * 2))
        }
        return ctx.makeImage()
    }
}
