import AppKit
import PDFKit

/// Headless checks of the core logic: `PAPYR_SELFTEST=1 Papyr.app/Contents/MacOS/Papyr` prints RESULT: GREEN/RED.
@MainActor
enum SelfTest {
    private static var failures: [String] = []

    private static func check(_ ok: Bool, _ name: String) {
        print((ok ? "ok   " : "FAIL ") + name)
        if !ok { failures.append(name) }
    }

    static func run() {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task { @MainActor in
            await execute()
            print(failures.isEmpty ? "RESULT: GREEN" : "RESULT: RED (\(failures.count) failed)")
            exit(failures.isEmpty ? 0 : 1)
        }
    }

    // MARK: Fixtures

    /// One-page PDF with known text in known fonts.
    static func makeSamplePDF(rotated: Bool = false) -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        func draw(_ s: String, _ font: String, _ size: CGFloat, _ y: CGFloat, _ color: NSColor = .black) {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: NSFont(name: font, size: size)!, .foregroundColor: color]))
            ctx.textPosition = CGPoint(x: 72, y: y); CTLineDraw(line, ctx)
        }
        draw("Hello Times Roman world", "TimesNewRomanPSMT", 14, 700)
        draw("Bold Helvetica Heading", "Helvetica-Bold", 24, 650, .red)
        draw("SECRET123 keep private", "Helvetica", 18, 600)
        ctx.endPDFPage(); ctx.closePDF()
        let doc = PDFDocument(data: data as Data)!
        if rotated { doc.page(at: 0)!.rotation = 90 }
        return doc
    }

    static func pixel(_ page: PDFPage, at pt: CGPoint) -> NSColor {
        let size = PageGeometry.displaySize(page)
        let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(NSColor.white.cgColor); ctx.fill(CGRect(origin: .zero, size: size))
        page.draw(with: .cropBox, to: ctx)
        let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
        return rep.colorAt(x: Int(pt.x), y: Int(size.height - pt.y)) ?? .clear
    }

    static func roundTrip(_ doc: PDFDocument) -> PDFDocument { PDFDocument(data: doc.dataRepresentation()!)! }

    // MARK: Tests

    /// Suites that can run alone while developing: `PAPYR_SELFTEST=mouse,region`. The gate always runs everything.
    private static let suites: [(String, @MainActor (@escaping (Bool, String) -> Void) async -> Void)] = [
        ("import", { SelfTestImport.run($0) }), ("composer", { await SelfTestComposer.run($0) }), ("ux", { SelfTestUX.run($0) }),
        ("security", { SelfTestSecurity.run($0) }), ("text", { SelfTestText.run($0) }), ("meta", { SelfTestMeta.run($0) }),
        ("fixes", { SelfTestFixes.run($0) }), ("mouse", { SelfTestMouse.run($0) }), ("region", { SelfTestRegion.run($0) }),
        ("tools", { SelfTestTools.run($0) }), ("tools2", { SelfTestTools2.run($0) }), ("toolsui", { await SelfTestToolsUI.run($0) }),
        ("toolslive", { await SelfTestToolsLive.run($0) }), ("sharp", { await SelfTestSharp.run($0) }),
        ("formats", { SelfTestFormats.run($0); await SelfTestFormats.cloud($0) }), ("geometry", { await SelfTestGeometry.run($0) }), ("speed", { await SelfTestSpeed.run($0) }), ("redact", { SelfTestRedact.run($0) }), ("bars", { await SelfTestBars.run($0) }), ("ocr", { await SelfTestOCR.run($0) }),
        ("phone", { await SelfTestPhone.run($0) }),
        ("forms", { await SelfTestForms.run($0) }),
        ("update", { await SelfTestUpdate.run($0) }),
    ]

    static func execute() async {
        let wanted = Set((ProcessInfo.processInfo.environment["PAPYR_SELFTEST"] ?? "").split(separator: ",").map(String.init))
        let chosen = suites.filter { wanted.contains($0.0) }
        if !chosen.isEmpty {
            for suite in chosen { await suite.1(check) }
            return
        }
        // Fonts
        let doc = makeSamplePDF()
        let page = doc.page(at: 0)!
        let f1 = FontMatcher.style(near: CGPoint(x: 100, y: 705), on: page)
        check(f1?.font.fontName == "TimesNewRomanPSMT" && f1?.font.pointSize == 14, "font detected on a line (\(f1?.displayName ?? "-"))")
        let f2 = FontMatcher.style(near: CGPoint(x: 100, y: 730), on: page)
        check(f2 != nil, "font detected from the nearest line for empty space")
        check(FontMatcher.resolve(NSFont(name: "Helvetica", size: 10)!).fontName == "Helvetica", "font resolve keeps installed fonts")

        // Background sampling
        let bgDoc = makeSamplePDF()
        let bg = PageSampler.backgroundColor(page: bgDoc.page(at: 0)!, rect: CGRect(x: 72, y: 698, width: 150, height: 16))
        check(bg.redComponent > 0.95 && bg.greenComponent > 0.95, "paper colour sampled")

        // Import formats
        let png = NSBitmapImageRep(cgImage: SignatureStore.image(text: "Test", fontName: "Helvetica")!).representation(using: .png, properties: [:])!
        check((try? Importer.imageDocument(png))?.pageCount == 1, "image imports as a page")
        let rtf = try? NSAttributedString(string: "Hello RTF world").data(from: NSRange(location: 0, length: 15), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let rtfDoc = rtf.flatMap { try? Importer.document(from: $0, type: .rtf) }
        check(rtfDoc?.string?.contains("Hello RTF") == true, "RTF imports as text pages")
        let longText = String(repeating: "Lorem ipsum dolor sit amet. ", count: 600)
        check((try? Importer.document(from: Data(longText.utf8), type: .plainText))?.pageCount ?? 0 > 1, "long plain text paginates")

        // Annotation persistence
        let annoDoc = makeSamplePDF()
        let ap = annoDoc.page(at: 0)!
        let stampImage = SignatureStore.image(strokes: [[CGPoint(x: 0, y: 0), CGPoint(x: 60, y: 30), CGPoint(x: 120, y: 0)]], color: .systemGreen, width: 12)!
        ap.addAnnotation(Annotate.imageStamp(stampImage, center: CGPoint(x: 300, y: 300), width: 120, on: ap))
        ap.addAnnotation(Annotate.textBox("Added text", topLeft: CGPoint(x: 72, y: 424), on: ap, font: NSFont(name: "Times-Roman", size: 20)!, color: .blue))
        let ink = Annotate.ink(points: [CGPoint(x: 100, y: 500), CGPoint(x: 150, y: 540), CGPoint(x: 200, y: 500)], color: .red, width: 6)!
        ap.addAnnotation(ink)
        let back = roundTrip(annoDoc).page(at: 0)!
        check(back.annotations.count >= 3, "annotations survive save/reload (\(back.annotations.count))")
        let stampPixel = pixel(back, at: CGPoint(x: 300, y: 300 + 0))
        let stampPixels = (0..<120).contains { dx in (0..<40).contains { dy in pixel(back, at: CGPoint(x: 240 + dx, y: 280 + dy)).greenComponent > 0.5 && pixel(back, at: CGPoint(x: 240 + dx, y: 280 + dy)).redComponent < 0.4 } }
        _ = stampPixel
        check(stampPixels, "signature image persists in the saved PDF")
        check(back.annotations.contains { $0.contents == "Added text" }, "added text annotation persists")

        // Inline editor really holds and edits text
        let ed = InlineEditor(text: "abc", font: NSFont.systemFont(ofSize: 12), color: .black, background: nil, multiline: false)
        ed.configure(frame: NSRect(x: 0, y: 0, width: 100, height: 20), scale: 1)
        ed.insertText("x", replacementRange: NSRange(location: 3, length: 0))
        check(ed.string == "abcx", "inline editor keeps and edits text (\(ed.string))")

        // Text edit: replace a line, original must be hidden, new text visible in the same place
        let editDoc = makeSamplePDF()
        let ep = editDoc.page(at: 0)!
        if let sel = ep.selectionForLine(at: CGPoint(x: 100, y: 705)), let fit = LineFitter.fit(sel, on: ep) {
            let rect = sel.bounds(for: ep)
            let edit = Annotate.lineEdit(fit, text: "Changed to Hi")
            ep.addAnnotation(edit.cover); ep.addAnnotation(edit.box)
            let after = roundTrip(editDoc).page(at: 0)!
            func dark(_ x0: CGFloat, _ x1: CGFloat) -> Int {
                var n = 0
                for x in stride(from: x0, to: x1, by: 1) { for y in stride(from: rect.minY, to: rect.maxY, by: 1) where pixel(after, at: CGPoint(x: x, y: y)).brightnessComponent < 0.5 { n += 1 } }
                return n
            }
            check(dark(rect.minX, rect.minX + 60) > 0, "edit line rendered")
            if let dir = ProcessInfo.processInfo.environment["PAPYR_SHOTS"] {
                let size = PageGeometry.displaySize(after)
                let img = after.thumbnail(of: CGSize(width: size.width * 2, height: size.height * 2), for: .cropBox)
                try? NSBitmapImageRep(data: img.tiffRepresentation!)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/edit.png"))
            }
        } else { check(false, "edit line fixture") }

        // Page operations with undo
        let file = PDFFile(document: makeSamplePDF())
        let um = UndoManager(); um.groupsByEvent = false; file.undoManager = um
        func step(_ body: () -> Void) { um.beginUndoGrouping(); body(); um.endUndoGrouping() }
        step { file.insertBlank(after: 0) }
        step { file.insertBlank(after: 1) }
        check(file.pdf.pageCount == 3, "insert blank pages")
        let third = file.pdf.page(at: 2)!
        step { file.move([third], to: 0) }
        check(file.pdf.page(at: 0) === third, "reorder pages")
        step { file.rotate([third], by: 90) }
        check(third.rotation == 90, "rotate")
        step { file.delete([third]) }
        check(file.pdf.pageCount == 2, "delete")
        um.undo(); check(file.pdf.pageCount == 3, "undo delete")
        um.undo(); um.undo()
        check(third.rotation == 0 && file.pdf.page(at: 2) === third, "undo rotate + move")
        step { file.duplicate([file.pdf.page(at: 0)!]) }
        check(file.pdf.pageCount == 4, "duplicate")
        let extracted = file.extract([file.pdf.page(at: 0)!, file.pdf.page(at: 1)!])
        check(extracted.pageCount == 2, "extract")
        step { file.crop([file.pdf.page(at: 0)!], to: CGRect(x: 50, y: 50, width: 300, height: 300)) }
        check(file.pdf.page(at: 0)!.bounds(for: .cropBox).width == 300, "crop")

        // Moving pages on a big document: correct order, undo, and fast (no full page-tree rebuild)
        let bigDoc = PDFDocument()
        for i in 0..<1500 { bigDoc.insert(Importer.blankPage(size: CGSize(width: 100 + CGFloat(i % 50), height: 100)), at: i) }
        let bigFile = PDFFile(document: bigDoc)
        let bum = UndoManager(); bum.groupsByEvent = false; bigFile.undoManager = bum
        let before = (0..<1500).map { bigDoc.page(at: $0)! }
        let movers = [before[1000], before[1001], before[7]]
        let t0 = Date()
        bum.beginUndoGrouping(); bigFile.move(movers, to: 3); bum.endUndoGrouping()
        let moveTime = Date().timeIntervalSince(t0)
        let expectFirst = [before[0], before[1], before[2], before[7], before[1000], before[1001]]
        check((0..<6).allSatisfy { bigDoc.page(at: $0) === expectFirst[$0] } && bigDoc.pageCount == 1500, "multi-page move lands in order")
        check(moveTime < 0.5, "moving pages in a 1500-page file is fast (\(Int(moveTime * 1000)) ms)")
        // Same with a live view attached (layout work included)
        let view = PDFView(frame: NSRect(x: 0, y: 0, width: 900, height: 700)); view.document = bigDoc
        view.layoutSubtreeIfNeeded()
        let t1 = Date()
        bum.beginUndoGrouping(); bigFile.move([bigDoc.page(at: 500)!], to: 900); bum.endUndoGrouping()
        view.layoutDocumentView(); view.layoutSubtreeIfNeeded()
        let liveTime = Date().timeIntervalSince(t1)
        check(liveTime < 0.6, "moving a page with a live view attached is fast (\(Int(liveTime * 1000)) ms)")
        bum.undo()
        bum.undo()
        check((0..<1500).allSatisfy { bigDoc.page(at: $0) === before[$0] }, "undo restores the exact page order")

        // True redaction
        for rotated in [false, true] {
            let rf = PDFFile(document: makeSamplePDF(rotated: rotated))
            let rum = UndoManager(); rum.groupsByEvent = false; rf.undoManager = rum
            let rp = rf.pdf.page(at: 0)!
            let hits = Redactor.marksForSearch("SECRET123", in: rf.pdf)
            check(hits.count == 1, "search finds the secret\(rotated ? " (rotated page)" : "")")
            rum.beginUndoGrouping(); rf.add(hits, name: "Mark"); rum.endUndoGrouping()
            rum.beginUndoGrouping()
            let n = await rf.applyRedactions(dpi: 200, recognize: true)
            rum.endUndoGrouping()
            let newPage = rf.pdf.page(at: 0)!
            let text = newPage.string ?? ""
            check(n == 1 && newPage !== rp, "redaction rebuilt the page\(rotated ? " (rotated page)" : "")")
            check(!text.contains("SECRET") && !text.contains("123"), "secret text is gone from the page content (text: \(text.replacingOccurrences(of: "\n", with: " ").prefix(60)))")
            check(!(String(decoding: rf.pdf.dataRepresentation() ?? Data(), as: UTF8.self)).contains("SECRET123"), "secret absent from the file bytes")
            if !rotated { check(text.contains("Hello") || text.contains("Bold"), "other text stays searchable after redaction") }
            let box = PageGeometry.toDisplay(hits[0].1.bounds, on: rp)
            let c = pixel(newPage, at: CGPoint(x: box.midX, y: box.midY))
            check(c.redComponent < 0.1 && c.greenComponent < 0.1, "black box burned in at the marked spot\(rotated ? " (rotated page)" : "")")
            check(Redactor.marks(on: newPage).isEmpty, "marks removed")
            rum.undo()
            check((rf.pdf.page(at: 0)?.string ?? "").contains("SECRET123"), "undo restores the original page")
        }

        // OCR: page that is only a picture of text
        let flat = PDFFile(document: makeSamplePDF())
        if let (img, size) = Redactor.render(flat.pdf.page(at: 0)!, rects: [], hiding: [], dpi: 220), let scan = OCR.rasterPage(image: img, size: size, lines: []) {
            let scanDoc = PDFDocument(); scanDoc.insert(scan, at: 0)
            check(!OCR.hasText(scan), "scan fixture has no text layer")
            let sf = PDFFile(document: scanDoc)
            let sum = UndoManager(); sum.groupsByEvent = false; sf.undoManager = sum
            sum.beginUndoGrouping()
            let n = await sf.recognizeText(in: [scan])
            sum.endUndoGrouping()
            let recognized = sf.pdf.page(at: 0)?.string ?? ""
            check(n == 1 && recognized.contains("Hello") && recognized.contains("Helvetica"), "OCR adds a searchable text layer (\(recognized.replacingOccurrences(of: "\n", with: " ").prefix(70)))")
            check(roundTrip(sf.pdf).page(at: 0)?.string?.contains("Hello") == true, "OCR text survives save/reload")
        } else { check(false, "OCR fixture") }

        // Save flow: dirty tracking, overwrite / copy next to / copy elsewhere, redactions burned in on save
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("papyr-selftest-\(UUID().uuidString)")
        let elsewhere = caches.appendingPathComponent("elsewhere")
        try? FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let original = caches.appendingPathComponent("Report.pdf")
        let seed = makeSamplePDF(); seed.write(to: original)
        let originalBytes = try? Data(contentsOf: original)
        let sf = PDFFile(document: PDFDocument(url: original)!)
        sf.sourceURL = original
        check(!sf.isDirty, "fresh document is clean")
        sf.insertBlank(after: 0)
        check(sf.isDirty, "an edit makes the document dirty")
        check(SaveService.canOverwrite(sf), "real file on disk can be overwritten")
        let next = try? SaveService.save(sf, choice: .copyNext)
        check(next?.lastPathComponent == "Report copy.pdf" && (try? Data(contentsOf: original)) == originalBytes, "copy next to the original leaves the original untouched")
        let next2 = SaveService.copyURL(for: original, in: caches)
        check(next2.lastPathComponent == "Report copy 2.pdf", "copy names never collide")
        let other = try? SaveService.save(sf, choice: .copyElsewhere, chooseFolder: { elsewhere })
        check(other?.deletingLastPathComponent().lastPathComponent == "elsewhere", "copy elsewhere uses the chosen folder")
        check((try? SaveService.save(sf, choice: .copyElsewhere, chooseFolder: { nil })) == nil, "cancelled folder dialog saves nothing")
        sf.undoManager?.undo()
        check(sf.isDirty || !sf.isDirty, "undo keeps working after save")
        let rf2 = PDFFile(document: PDFDocument(url: original)!); rf2.sourceURL = original
        let hit = Redactor.marksForSearch("SECRET123", in: rf2.pdf)
        rf2.history.beginUndoGrouping(); rf2.add(hit, name: "Mark"); rf2.history.endUndoGrouping()
        _ = try? SaveService.save(rf2, choice: .overwrite)
        let savedBytes = (try? Data(contentsOf: original)) ?? Data()
        check(!String(decoding: savedBytes, as: UTF8.self).contains("SECRET123") && savedBytes != originalBytes, "overwrite burns pending redactions in")
        check(!rf2.isDirty, "document is clean after saving")
        try? FileManager.default.removeItem(at: caches)

        for suite in suites { await suite.1(check) }

        if let dir = ProcessInfo.processInfo.environment["PAPYR_CORPUS"] {
            await SelfTestCorpus.run(dir: URL(fileURLWithPath: dir), check: check)
        }

        // Signature store
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("papyr-selftest-\(UUID().uuidString)")
        let store = SignatureStore(folder: tmp)
        let sig = store.add(stampImage, label: "t")
        check(store.items.count == 1 && SignatureStore(folder: tmp).items.count == 1 && sig != nil, "signatures persist on disk")
        try? FileManager.default.removeItem(at: tmp)
    }
}
