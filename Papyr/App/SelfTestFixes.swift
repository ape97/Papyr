import AppKit
import PDFKit
import Darwin

/// Regression checks for the review fixes: redaction in every export path, links after page swaps, protected
/// sources (permissions, outline, forms, shares), locked inserts, offline HTML, EPUB symlinks.
@MainActor
enum SelfTestFixes {
    static func run(_ check: (Bool, String) -> Void) {
        swapKeepsLinks(check)
        redactionDropsXMP(check)
        snapshotBurnsMarks(check)
        protectedPermissions(check)
        liftedKeepsOutlineAndForms(check)
        protectedShare(check)
        lockedInsert(check)
        epubSymlink(check)
        exportsBurnMarks(check)
        protectedCopyScrubbed(check)
        offlineHTML(check)
    }

    // MARK: 1 Extract and page images carry burned-in redactions

    private static func exportsBurnMarks(_ check: (Bool, String) -> Void) {
        let f = PDFFile(document: textDoc(pages: 2, xmp: true))
        let p0 = f.pdf.page(at: 0)!
        let box = CGRect(x: 300, y: 300, width: 120, height: 80)
        f.add([(p0, Annotate.redactionMark(box))] + Redactor.marksForSearch("SECRETWORD", in: f.pdf).filter { $0.0 === p0 }, name: "Mark")
        f.stripMetadata()
        let me = NSFullUserName()
        let note = PDFAnnotation(bounds: CGRect(x: 40, y: 40, width: 30, height: 30), forType: .square, withProperties: nil)
        note.userName = me.isEmpty ? nil : me
        f.add(note, to: f.pdf.page(at: 1)!)
        let bytes = (try? f.exportData(pages: [p0, f.pdf.page(at: 1)!])) ?? Data()
        let out = PDFDocument(data: bytes)
        check(out?.pageCount == 2 && out.map { Redactor.pending(in: $0).isEmpty } == true && out?.page(at: 0)?.string?.contains("SECRETWORD") != true,
              "fix1: extracted pages have the marks burned in")
        check(!has(bytes, "<x:xmpmeta") && (me.isEmpty || !has(bytes, me)), "fix1: extract is scrubbed (no XMP, no account name)")
        check(Redactor.pending(in: f.pdf).count == 1, "fix1: open document keeps its marks")
        guard let images = try? f.exportImages([p0]), let png = images.first?.png, images.first?.number == 1,
              let rep = NSBitmapImageRep(data: png) else { check(false, "fix1: page image exported"); return }
        // Mark centre (450, 340 in page points, origin bottom left) at 3x, image rows top down.
        let c = rep.colorAt(x: 360 * 3 / 1, y: (842 - 340) * 3)?.usingColorSpace(.deviceRGB)
        check(rep.pixelsWide == 595 * 3 && (c?.redComponent ?? 1) < 0.1 && (c?.greenComponent ?? 1) < 0.1, "fix1: exported image shows the black box")
        f.redactionRender = { _, _, _, _ in nil }
        var threw = false
        do { _ = try f.exportImages([p0]) } catch { threw = true }
        check(threw, "fix1: image export refuses when a mark cannot be burned in")
    }

    // MARK: 3 Protected copy is scrubbed like a save

    private static func protectedCopyScrubbed(_ check: (Bool, String) -> Void) {
        let f = PDFFile(document: textDoc(pages: 1, xmp: true))
        f.pdf.documentAttributes = [PDFDocumentAttribute.titleAttribute: "TITLELEAK3"]
        let me = NSFullUserName()
        let note = PDFAnnotation(bounds: CGRect(x: 40, y: 40, width: 30, height: 30), forType: .square, withProperties: nil)
        note.userName = me.isEmpty ? "Somebody" : me
        f.add(note, to: f.pdf.page(at: 0)!)
        f.stripMetadata()
        let pw = "copy pw 3"
        guard let bytes = try? f.exportData(protect: .init(password: pw, permissions: .init())) else { check(false, "fix3: protected copy written"); return }
        let back = PDFDocument(data: bytes)
        check(back?.isLocked == true && back?.unlock(withPassword: pw) == true, "fix3: protected copy opens with its password")
        check(!hasXMP(bytes) && !has(bytes, "<x:xmpmeta"), "fix3: protected copy after strip has no XMP")
        check((back?.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String ?? "").isEmpty
              && back?.page(at: 0)?.annotations.allSatisfy { $0.userName == nil } == true, "fix3: protected copy has no title or annotation author")

        // 6a: restrictions of a no-password PDF are lifted and reported
        if let enc = try? PDFEncryptor.encrypt(textDoc(pages: 1), userPassword: "", ownerPassword: "o 6a",
                                               permissions: .init(printing: true, copying: false, modifying: false, annotating: false)),
           let r = PDFDocument(data: enc) {
            let lifted = PDFFile(document: r)
            check(lifted.restrictionsLifted && !lifted.wasEncrypted, "fix6a: restricted no-password PDF is lifted and flagged for the Save sheet")
            check(!PDFFile(document: textDoc(pages: 1)).restrictionsLifted, "fix6a: plain PDF is not flagged")
        } else { check(false, "fix6a: fixture") }

        // 5: reduced copy of a protected source stays protected; a locked one is refused
        if let enc = try? PDFEncryptor.encrypt(textDoc(pages: 1), userPassword: "red pw 5", ownerPassword: nil, permissions: .init()),
           let locked = PDFDocument(data: enc) {
            let dir = tempDir("red")
            defer { try? FileManager.default.removeItem(at: dir) }
            let target = dir.appendingPathComponent("r.pdf")
            let lf = PDFFile(document: locked)
            var refused = false
            do { _ = try Compression.writeReducedCopy(of: lf, to: target) } catch { refused = true }
            check(refused && !FileManager.default.fileExists(atPath: target.path), "fix5: reduce of a locked PDF is refused")
            _ = lf.pdf.unlock(withPassword: "red pw 5"); lf.unlockPassword = "red pw 5"; lf.liftRestrictionsAfterUnlock()
            let outcome = try? Compression.writeReducedCopy(of: lf, to: target)
            let written = (try? Data(contentsOf: target)).flatMap(PDFDocument.init(data:))
            check(outcome != nil && (written == nil || (written?.isLocked == true && written?.unlock(withPassword: "red pw 5") == true)),
                  "fix5: reduced copy of a protected PDF is encrypted (or not written)")
            // locked share: original bytes as they are
            let src = dir.appendingPathComponent("locked.pdf")
            try? enc.write(to: src)
            let lf2 = PDFFile(document: PDFDocument(data: enc)!)
            lf2.sourceURL = src
            check((try? Snapshot.data(of: lf2)) == enc, "fix5: still-locked document is shared as its original bytes")
        } else { check(false, "fix5: reduce fixture") }

        // 8: right password inserts real pages
        let dir = tempDir("ins2")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("locked.pdf")
        if let enc = try? PDFEncryptor.encrypt(textDoc(pages: 2), userPassword: "ins pw 8", ownerPassword: nil, permissions: .init()),
           (try? enc.write(to: url)) != nil {
            let t = PDFFile(document: textDoc(pages: 1))
            var wrong = false
            do { try t.insertFile(url, after: 0, password: "nope") } catch let e as LockedFile { wrong = e.triedPassword } catch {}
            check(wrong && t.pdf.pageCount == 1, "fix8: wrong password is refused")
            try? t.insertFile(url, after: 0, password: "ins pw 8")
            check(t.pdf.pageCount == 3 && t.pdf.page(at: 1)?.string?.contains("SECRETWORD") == true, "fix8: right password inserts the pages with text")
        } else { check(false, "fix8: fixture 2") }
    }

    // MARK: 9 HTML import never contacts the network

    private static func offlineHTML(_ check: (Bool, String) -> Void) {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(s) }
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1"); a.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, len) } }
        _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
        guard bound == 0, listen(s, 8) == 0 else { check(false, "fix9: listener"); return }
        _ = fcntl(s, F_SETFL, O_NONBLOCK)
        let host = "127.0.0.1:\(UInt16(bigEndian: a.sin_port))"
        let html = """
        <html><head><link rel="stylesheet" href="http://\(host)/s.css"><style>@import "http://\(host)/i.css"; p { background: url(http://\(host)/b.png) }</style></head>
        <body><p>Offline text Q9</p><img src="http://\(host)/x.png"><img srcset='//\(host)/y.png 2x'><a href="https://example.invalid/">link</a></body></html>
        """
        let start = Date()
        let doc = try? Importer.document(from: Data(html.utf8), type: .html)
        let seconds = Date().timeIntervalSince(start)
        var hits = 0
        while accept(s, nil, nil) >= 0 { hits += 1 }
        check(doc?.string?.contains("Offline text Q9") == true && seconds < 5, "fix9: HTML with remote resources imports in \(String(format: "%.2f", seconds)) s")
        check(hits == 0, "fix9: HTML import made no network connection (\(hits))")
    }

    // MARK: 2 Auto-OCR swap keeps outline and link targets

    private static func swapKeepsLinks(_ check: (Bool, String) -> Void) {
        let f = PDFFile(document: textDoc(pages: 4))
        let p0 = f.pdf.page(at: 0)!, p2 = f.pdf.page(at: 2)!
        let root = PDFOutline(), entry = PDFOutline()
        entry.label = "Chapter Q3"
        entry.destination = PDFDestination(page: p2, at: CGPoint(x: 0, y: 500))
        root.insertChild(entry, at: 0)
        f.pdf.outlineRoot = root
        let link = PDFAnnotation(bounds: CGRect(x: 50, y: 50, width: 100, height: 20), forType: .link, withProperties: nil)
        link.destination = PDFDestination(page: p2, at: CGPoint(x: 0, y: 400))
        p0.addAnnotation(link)
        let new = Importer.blankPage(size: CGSize(width: 595, height: 842))
        check(f.replaceSilently(p2, with: new), "fix2: silent swap ran")
        guard let back = (try? f.saveData()).flatMap(PDFDocument.init(data:)) else { check(false, "fix2: reload"); return }
        let d = back.outlineRoot?.child(at: 0)?.destination
        check(d?.page.map(back.index(for:)) == 2 && abs((d?.point.y ?? 0) - 500) < 2, "fix2: outline entry still points to page 3 after swap + save")
        let l = back.page(at: 0)?.annotations.first { $0.type == "Link" }
        let ld = l?.destination ?? (l?.action as? PDFActionGoTo)?.destination
        check(ld?.page.map(back.index(for:)) == 2, "fix2: link still points to page 3 after swap + save")
    }

    // MARK: 4 Redaction also removes XMP

    private static func redactionDropsXMP(_ check: (Bool, String) -> Void) {
        let f = PDFFile(document: textDoc(pages: 2, xmp: true))
        f.add(Redactor.marksForSearch("SECRETWORD", in: f.pdf).filter { f.pdf.index(for: $0.0) == 0 }, name: "Mark")
        _ = try? f.applyRedactionsNow(dpi: 72)
        let saved = (try? f.saveData()) ?? Data()
        check(!saved.isEmpty && !has(saved, "<x:xmpmeta") && !has(saved, "XMPLEAK") && !hasXMP(saved), "fix4: redacted save has no XMP packet")
    }

    // MARK: 7 System snapshot burns pending marks in

    private static func snapshotBurnsMarks(_ check: (Bool, String) -> Void) {
        let f = PDFFile(document: textDoc(pages: 1))
        f.add(Redactor.marksForSearch("SECRETWORD", in: f.pdf), name: "Mark")
        let snap = (try? f.snapshot(contentType: .pdf)).flatMap(PDFDocument.init(data:))
        check(snap != nil && snap?.string?.contains("SECRETWORD") == false && Redactor.pending(in: snap!).isEmpty, "fix7: snapshot has marks burned in")
        check(!Redactor.pending(in: f.pdf).isEmpty, "fix7: open document keeps its marks")
        f.redactionRender = { _, _, _, _ in nil }
        var threw = false
        do { _ = try f.snapshot(contentType: .pdf) } catch { threw = true }
        check(threw, "fix7: snapshot throws when a mark cannot be burned in")
    }

    // MARK: 6b User-password unlock keeps the original permissions

    private static func protectedPermissions(_ check: (Bool, String) -> Void) {
        let pw = "user pw 6"
        guard let enc = try? PDFEncryptor.encrypt(textDoc(pages: 1), userPassword: pw, ownerPassword: "owner pw 6",
                                                  permissions: .init(printing: true, copying: false, modifying: false, annotating: false)),
              let locked = PDFDocument(data: enc) else { check(false, "fix6b: fixture"); return }
        let f = PDFFile(document: locked)
        guard f.pdf.unlock(withPassword: pw) else { check(false, "fix6b: unlock"); return }
        f.unlockPassword = pw
        f.liftRestrictionsAfterUnlock()
        f.add(PDFAnnotation(bounds: CGRect(x: 40, y: 40, width: 30, height: 30), forType: .square, withProperties: nil), to: f.pdf.page(at: 0)!)
        let back = (try? f.saveData()).flatMap(PDFDocument.init(data:))
        check(back?.unlock(withPassword: pw) == true && back?.permissionsStatus == .user && back?.allowsCopying == false && back?.allowsCommenting == false,
              "fix6b: saved copy keeps the original no-copy/no-comment permissions")
    }

    // MARK: 6c Lifted copy keeps outline and form fields

    private static func liftedKeepsOutlineAndForms(_ check: (Bool, String) -> Void) {
        let doc = textDoc(pages: 2)
        let root = PDFOutline(), entry = PDFOutline()
        entry.label = "Part Q6"
        entry.destination = PDFDestination(page: doc.page(at: 1)!, at: CGPoint(x: 0, y: 700))
        root.insertChild(entry, at: 0)
        doc.outlineRoot = root
        let field = PDFAnnotation(bounds: CGRect(x: 60, y: 300, width: 200, height: 24), forType: .widget, withProperties: nil)
        field.widgetFieldType = .text
        field.fieldName = "nameQ6"
        doc.page(at: 0)!.addAnnotation(field)
        // PDFKit writes a newly set outline only when the page tree changed.
        let last = doc.page(at: 1)!; doc.removePage(at: 1); doc.insert(last, at: 1)
        guard let formBytes = doc.dataRepresentation(), let formDoc = PDFDocument(data: formBytes),
              let enc = try? PDFEncryptor.encrypt(formDoc, userPassword: "", ownerPassword: "owner q6",
                                                  permissions: .init(printing: true, copying: true, modifying: false, annotating: false)),
              let restricted = PDFDocument(data: enc), !restricted.isLocked else { check(false, "fix6c: fixture"); return }
        let f = PDFFile(document: restricted)
        check(f.pdf.outlineRoot?.numberOfChildren == 1 && f.pdf.outlineRoot?.child(at: 0)?.destination?.page.map(f.pdf.index(for:)) == 1,
              "fix6c: lifted copy keeps the outline")
        let w = f.pdf.page(at: 0)?.annotations.first { $0.fieldName == "nameQ6" }
        check(w != nil, "fix6c: lifted copy keeps the form field")
        w?.widgetStringValue = "FilledQ6"
        guard let back = (try? f.saveData()).flatMap(PDFDocument.init(data:)) else { check(false, "fix6c: save"); return }
        let bw = back.page(at: 0)?.annotations.first { $0.fieldName == "nameQ6" }
        check(bw?.widgetStringValue == "FilledQ6", "fix6c: filled form value survives save")
        check(back.outlineRoot?.child(at: 0)?.destination?.page.map(back.index(for:)) == 1, "fix6c: outline survives save")
    }

    // MARK: 5 Shared copy of a protected document stays protected

    private static func protectedShare(_ check: (Bool, String) -> Void) {
        let pw = "share pw 5"
        guard let enc = try? PDFEncryptor.encrypt(textDoc(pages: 1), userPassword: pw, ownerPassword: nil,
                                                  permissions: .init(printing: true, copying: true, modifying: false, annotating: false)),
              let locked = PDFDocument(data: enc) else { check(false, "fix5: fixture"); return }
        let f = PDFFile(document: locked)
        guard f.pdf.unlock(withPassword: pw) else { check(false, "fix5: unlock"); return }
        f.unlockPassword = pw
        f.liftRestrictionsAfterUnlock()
        let url = try? Snapshot.tempFile(of: f)
        let shared = url.flatMap { try? Data(contentsOf: $0) }.flatMap(PDFDocument.init(data:))
        check(shared?.isLocked == true && shared?.unlock(withPassword: pw) == true, "fix5: share file of a protected document is encrypted")
        if let url { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    }

    // MARK: 8 Locked PDF is never inserted as blank pages

    private static func lockedInsert(_ check: (Bool, String) -> Void) {
        let dir = tempDir("ins")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("locked.pdf")
        guard let enc = try? PDFEncryptor.encrypt(textDoc(pages: 2), userPassword: "ins pw 8", ownerPassword: nil, permissions: .init()),
              (try? enc.write(to: url)) != nil else { check(false, "fix8: fixture"); return }
        let f = PDFFile(document: textDoc(pages: 1))
        var threw = false
        do { try f.insertFile(url, after: 0) } catch { threw = true }
        check(threw && f.pdf.pageCount == 1, "fix8: locked PDF without password is refused, nothing inserted")
    }

    // MARK: 9 EPUB chapters behind symlinks outside the book are skipped

    private static func epubSymlink(_ check: (Bool, String) -> Void) {
        let dir = tempDir("epub")
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = dir.appendingPathComponent("book"), fm = FileManager.default
        try? fm.createDirectory(at: root.appendingPathComponent("META-INF"), withIntermediateDirectories: true)
        let outside = dir.appendingPathComponent("outside.xhtml")
        try? "<html><body><p>OUTSIDESECRET</p></body></html>".write(to: outside, atomically: true, encoding: .utf8)
        try? #"<container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>"#
            .write(to: root.appendingPathComponent("META-INF/container.xml"), atomically: true, encoding: .utf8)
        try? #"<package><manifest><item id="a" href="a.xhtml"/><item id="b" href="b.xhtml"/></manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>"#
            .write(to: root.appendingPathComponent("book.opf"), atomically: true, encoding: .utf8)
        try? "<html><body><p>Inside chapter</p></body></html>".write(to: root.appendingPathComponent("a.xhtml"), atomically: true, encoding: .utf8)
        try? fm.createSymbolicLink(at: root.appendingPathComponent("b.xhtml"), withDestinationURL: outside)
        let doc = try? EPUBImporter.document(unpacked: root)
        check(doc?.string?.contains("Inside chapter") == true && doc?.string?.contains("OUTSIDESECRET") == false, "fix9: EPUB symlink outside the book is skipped")
    }

    // MARK: Fixtures

    private static func has(_ data: Data, _ s: String) -> Bool { data.range(of: Data(s.utf8)) != nil }

    private static func hasXMP(_ data: Data) -> Bool {
        guard let p = CGDataProvider(data: data as CFData), let d = CGPDFDocument(p), let cat = d.catalog else { return false }
        var s: CGPDFStreamRef?
        return CGPDFDictionaryGetStream(cat, "Metadata", &s)
    }

    private static func tempDir(_ tag: String) -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("papyr-fix-\(tag)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Text pages ("Page n SECRETWORD"), optionally with an XMP packet.
    static func textDoc(pages: Int, xmp: Bool = false) -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        let font = NSFont(name: "Helvetica", size: 20)!
        for n in 0..<pages {
            ctx.beginPDFPage(nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Page \(n + 1) SECRETWORD here", attributes: [.font: font]))
            ctx.textPosition = CGPoint(x: 72, y: 600); CTLineDraw(line, ctx)
            ctx.endPDFPage()
        }
        if xmp {
            let packet = "<?xpacket begin='' id='W5M0MpCehiHzreSzNTczkc9d'?><x:xmpmeta xmlns:x='adobe:ns:meta/'><rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'><rdf:Description xmlns:dc='http://purl.org/dc/elements/1.1/'><dc:creator><rdf:Seq><rdf:li>XMPLEAK</rdf:li></rdf:Seq></dc:creator></rdf:Description></rdf:RDF></x:xmpmeta><?xpacket end='w'?>"
            ctx.addDocumentMetadata(Data(packet.utf8) as CFData)
        }
        ctx.closePDF()
        return PDFDocument(data: data as Data)!
    }
}
