import AppKit
import PDFKit

/// Checks for AES-256 protection, re-encryption on save and the redaction save guard.
@MainActor
enum SelfTestSecurity {
    static func run(_ check: (Bool, String) -> Void) {
        let user = "correct horse 7"
        let doc = fixture()
        let src = doc.dataRepresentation() ?? Data()
        let pageCount = doc.pageCount
        let annots = (0..<pageCount).map { doc.page(at: $0)?.annotations.count ?? -1 }
        let sizes = (0..<pageCount).map { doc.page(at: $0)?.bounds(for: .mediaBox) ?? .zero }
        check(contains(src, "ANNOTMARK-7Q") && contains(src, "/DCTDecode"), "encrypt: fixture has plaintext marker and a JPEG image")

        // Owner-restricted PDFs (no password to open) must stay fully editable in Papyr
        if let r = try? PDFEncryptor.encrypt(doc, userPassword: "", ownerPassword: "owner pass 9",
                                             permissions: .init(printing: true, copying: false, modifying: false, annotating: false)),
           let locked = PDFDocument(data: r), !locked.isLocked {
            check(!locked.allowsCommenting, "restricted: fixture forbids annotating")
            if let open = Importer.unrestricted(locked), let pg = open.page(at: 0) {
                let mark = Annotate.redactionMark(CGRect(x: 10, y: 10, width: 40, height: 20))
                pg.addAnnotation(mark)
                check(open.pageCount == locked.pageCount && pg.annotations.contains { $0 === mark }, "restricted: unrestricted copy accepts annotations")
            } else { check(false, "restricted: unrestricted copy created") }
        } else { check(false, "restricted: fixture") }

        // (a)–(c)
        guard let out = try? PDFEncryptor.encrypt(doc, userPassword: user, ownerPassword: "owner pass 9",
                                                  permissions: .init(printing: true, copying: false)) else {
            check(false, "encrypt: AES-256 encryption ran"); return
        }
        check(contains(out, "/V 5") && contains(out, "/R 6") && contains(out, "/AESV3"), "encrypt: /V 5 /R 6 /AESV3 written")
        check(!contains(out, "ANNOTMARK-7Q") && !contains(out, "TITLEMARK-9Z"), "encrypt: no plaintext strings left")
        check(contains(out, "/DCTDecode"), "encrypt: JPEG stream kept with its filter")
        let e = PDFDocument(data: out)
        check(e?.isLocked == true && e?.unlock(withPassword: "wrong") == false, "encrypt: opens locked, wrong password fails")
        check(e?.unlock(withPassword: user) == true, "encrypt: user password unlocks")
        if let e {
            check(e.pageCount == pageCount && e.string?.contains("SECRET123") == true, "encrypt: pages and text match")
            check((0..<pageCount).map { e.page(at: $0)?.annotations.count ?? -1 } == annots, "encrypt: annotation counts match \(annots)")
            check((0..<pageCount).map { e.page(at: $0)?.bounds(for: .mediaBox) ?? .zero } == sizes && e.page(at: 2)?.rotation == 90,
                  "encrypt: page sizes and rotation match")
            check(e.page(at: 0)?.annotations.contains { $0.contents == "ANNOTMARK-7Q" } == true
                  && e.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "TITLEMARK-9Z", "encrypt: strings decrypt to the originals")
            check(e.allowsPrinting && !e.allowsCopying, "encrypt: permissions print yes / copy no")
        }
        if let o = try? PDFEncryptor.encrypt(doc, userPassword: user, ownerPassword: nil, permissions: .init(printing: false, copying: true)),
           let d = PDFDocument(data: o), d.unlock(withPassword: user) {
            check(!d.allowsPrinting && d.allowsCopying && !d.allowsCommenting && d.permissionsStatus == .user, "encrypt: permissions print no / copy yes / comment no")
        } else { check(false, "encrypt: second permission set") }
        if let d = PDFDocument(data: out), d.unlock(withPassword: "owner pass 9") {
            check(d.permissionsStatus == .owner && d.allowsCopying && d.allowsCommenting, "encrypt: owner password grants full access")
        } else { check(false, "encrypt: owner password unlocks") }

        // (e) Core Graphics opens it too.
        if let cg = CGDataProvider(data: out as CFData).flatMap(CGPDFDocument.init) {
            check(cg.isEncrypted && !cg.isUnlocked && !cg.unlockWithPassword("nope") && cg.unlockWithPassword(user) && cg.numberOfPages == pageCount,
                  "encrypt: CGPDFDocument unlocks with the user password")
        } else { check(false, "encrypt: CGPDFDocument opens the file") }

        var refused = false
        do { _ = try PDFEncryptor.encrypt(doc, userPassword: "pässwort", ownerPassword: nil, permissions: .init()) }
        catch PDFEncryptor.Failure.unsupportedPassword { refused = true } catch {}
        check(refused, "encrypt: non-ASCII password refused before writing")

        // (d) 300 pages
        let big = textDocument(pages: 300)
        let t = Date()
        let bigOut = try? PDFEncryptor.encrypt(big, userPassword: user, ownerPassword: nil, permissions: .init())
        let seconds = Date().timeIntervalSince(t)
        let bigDoc = bigOut.flatMap { PDFDocument(data: $0) }
        check(bigDoc?.unlock(withPassword: user) == true && bigDoc?.pageCount == 300 && seconds < 5,
              "encrypt: 300 pages in \(String(format: "%.2f", seconds)) s")

        saveChecks(check)
    }

    private static func saveChecks(_ check: (Bool, String) -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("papyr-sec-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Protected source (PDFKit RC4) stays protected, upgraded to AES-256.
        let pw = "open sesame"
        let plain = fixture()
        if let rc4 = plain.dataRepresentation(options: [PDFDocumentWriteOption.userPasswordOption: pw, PDFDocumentWriteOption.ownerPasswordOption: pw]),
           let locked = PDFDocument(data: rc4) {
            let f = PDFFile(document: locked)
            if f.pdf.unlock(withPassword: pw) { f.unlockPassword = pw }
            f.add(PDFAnnotation(bounds: CGRect(x: 50, y: 50, width: 40, height: 40), forType: .square, withProperties: nil), to: f.pdf.page(at: 0)!)
            let before = f.pdf.page(at: 0)!.annotations.count
            let target = dir.appendingPathComponent("protected.pdf")
            let saved = try? SaveService.save(f, choice: .copyElsewhere, askName: { target })
            let raw = (try? Data(contentsOf: target)) ?? Data()
            let back = PDFDocument(data: raw)
            check(saved == target && contains(raw, "/AESV3") && back?.isLocked == true, "save: protected source is saved AES-256 encrypted")
            check(back?.unlock(withPassword: pw) == true && back?.page(at: 0)?.annotations.count == before, "save: same password opens the saved edit")
        } else { check(false, "save: RC4 fixture") }

        // A redaction that cannot be burned in must stop the save before anything is written.
        let f = PDFFile(document: SelfTest.makeSamplePDF())
        let page = f.pdf.page(at: 0)!
        f.add(Annotate.redactionMark(CGRect(x: 70, y: 595, width: 200, height: 26)), to: page)
        f.redactionRender = { _, _, _, _ in nil }
        let target = dir.appendingPathComponent("redacted.pdf")
        var stopped = false
        do { _ = try SaveService.save(f, choice: .copyElsewhere, askName: { target }) } catch is RedactionError { stopped = true } catch {}
        check(stopped && !FileManager.default.fileExists(atPath: target.path), "save: failed redaction render writes nothing")
        check(!Redactor.pending(in: f.pdf).isEmpty, "save: unredacted marks stay for a retry")
    }

    // MARK: Fixtures

    private static func contains(_ data: Data, _ s: String) -> Bool { data.range(of: Data(s.utf8)) != nil }

    /// Page 1 text + FreeText, Square and image stamp; page 2 a JPEG image; page 3 rotated.
    private static func fixture() -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "SECRET123 keep private", attributes: [.font: NSFont(name: "Helvetica", size: 18)!]))
        ctx.textPosition = CGPoint(x: 72, y: 600); CTLineDraw(line, ctx)
        ctx.endPDFPage()
        var small = CGRect(x: 0, y: 0, width: 400, height: 300)
        ctx.beginPDFPage([kCGPDFContextMediaBox as String: Data(bytes: &small, count: MemoryLayout<CGRect>.size)] as CFDictionary)
        if let jpeg = jpegImage() { ctx.draw(jpeg, in: CGRect(x: 20, y: 20, width: 360, height: 260)) }
        ctx.endPDFPage()
        ctx.beginPDFPage(nil); ctx.endPDFPage()
        ctx.closePDF()
        let doc = PDFDocument(data: data as Data)!
        let p = doc.page(at: 0)!
        let text = PDFAnnotation(bounds: CGRect(x: 72, y: 500, width: 200, height: 30), forType: .freeText, withProperties: nil)
        text.contents = "ANNOTMARK-7Q"
        p.addAnnotation(text)
        p.addAnnotation(PDFAnnotation(bounds: CGRect(x: 72, y: 400, width: 80, height: 60), forType: .square, withProperties: nil))
        if let stamp = jpegImage() { p.addAnnotation(Annotate.imageStamp(stamp, center: CGPoint(x: 300, y: 300), width: 120, on: p)) }
        doc.page(at: 2)!.rotation = 90
        doc.documentAttributes = [PDFDocumentAttribute.titleAttribute: "TITLEMARK-9Z"]
        return doc
    }

    /// A CGImage decoded from JPEG data, so Core Graphics embeds it as DCT.
    private static func jpegImage() -> CGImage? {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 48, bitsPerSample: 8, samplesPerPixel: 3,
                                   hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        for x in 0..<64 { for y in 0..<48 { rep.setColor(NSColor(red: CGFloat(x) / 64, green: CGFloat(y) / 48, blue: 0.5, alpha: 1), atX: x, y: y) } }
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]),
              let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func textDocument(pages: Int) -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        let font = NSFont(name: "Helvetica", size: 11)!
        for n in 0..<pages {
            ctx.beginPDFPage(nil)
            for row in 0..<40 {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Page \(n + 1) line \(row) – the quick brown fox jumps over the lazy dog", attributes: [.font: font]))
                ctx.textPosition = CGPoint(x: 50, y: 800 - CGFloat(row) * 18); CTLineDraw(line, ctx)
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return PDFDocument(data: data as Data)!
    }
}
