import AppKit
import PDFKit
import Darwin
import UniformTypeIdentifiers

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
        printAndCopyGuard(check)
        swapPathsKeepLinks(check)
        linkRetargetSpeed(check)
        reducedCopyKeepsTarget(check)
        htmlEncodings(check)
        htmlRemoteForms(check)
        htmlLocalFiles(check)
        metaLeftovers(check)
        liftedNotice(check)
        reviewFix3(check)
        dragOut(check)
    }

    // MARK: Drag out

    private static func dragOut(_ check: (Bool, String) -> Void) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PapyrDragTest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let f = PDFFile(document: textDoc(pages: 5, xmp: true))
        f.sourceURL = URL(fileURLWithPath: "/tmp/Report.pdf")
        let p = (0..<5).map { f.pdf.page(at: $0)! }
        f.add(Redactor.marksForSearch("SECRETWORD", in: f.pdf).filter { $0.0 === p[2] }, name: "Mark")
        f.stripMetadata()
        let me = NSFullUserName()
        guard let url = try? DragOut.fileForPages(file: f, pages: [p[3], p[2]], root: root),
              let bytes = try? Data(contentsOf: url), let out = PDFDocument(data: bytes) else { check(false, "drag: pages file built"); return }
        check(url.lastPathComponent == "Report – pages 3-4.pdf" && url.path.hasPrefix(root.path), "drag: file named after document and pages, in its own folder")
        let t = (0..<out.pageCount).map { out.page(at: $0)?.string ?? "" }
        check(out.pageCount == 2 && t[0].contains("Page 3") && t[1].contains("Page 4"), "drag: exactly the selected pages in document order")
        check(Redactor.pending(in: out).isEmpty && !t[0].contains("SECRETWORD"), "drag: pending redaction burned in")
        check(!has(bytes, "<x:xmpmeta") && (me.isEmpty || !has(bytes, me)), "drag: no XMP, no account name")
        let lazy = DragOut.providerForPages(file: f, pages: [p[0]])
        check(lazy.hasItemConformingToTypeIdentifier("com.adobe.pdf") && lazy.suggestedName == "Report – page 1", "drag: provider offers a lazy PDF file")
        check(DragOut.fileName(base: ".hidden/x:y", numbers: Array(1...40)).hasPrefix("hidden-x-y – pages ") && DragOut.fileName(base: String(repeating: "a", count: 300), numbers: [1, 3, 5, 7, 9, 11, 13, 15, 17, 19, 21, 23, 25, 27, 29, 31]).utf8.count < 200,
              "drag: file names are safe (no separators, no dot prefix, bounded length)")
        let old = root.appendingPathComponent("old"), fresh = root.appendingPathComponent("fresh")
        for d in [old, fresh] { try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: old.path)
        DragOut.cleanup(root: root, olderThan: 600)
        check(!FileManager.default.fileExists(atPath: old.path) && FileManager.default.fileExists(atPath: fresh.path), "drag: cleanup removes only old folders")
        let orig = root.appendingPathComponent("Orig.pdf")
        try? f.pdf.dataRepresentation()?.write(to: orig)
        let before = (try? Data(contentsOf: orig), (try? orig.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate)
        let lib = DragOut.providerForFile(orig)
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var got: URL?
        _ = lib.loadFileRepresentation(forTypeIdentifier: UTType.pdf.identifier) { u, _ in
            if let u { let c = FileManager.default.temporaryDirectory.appendingPathComponent("drag-\(UUID().uuidString).pdf"); try? FileManager.default.copyItem(at: u, to: c); got = c }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 5)
        let same = got.flatMap { try? Data(contentsOf: $0) } == before.0
        if let g = got { try? FileManager.default.removeItem(at: g) }
        let after = (try? Data(contentsOf: orig), (try? orig.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate)
        check(same && after.0 == before.0 && after.1 == before.1, "drag: library provider delivers the original bytes, file untouched")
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
        if let enc = try? PDFEncryptor.encrypt(imageDoc(), userPassword: "red pw 5", ownerPassword: nil, permissions: .init()),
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
            check(outcome.map { $0.after < $0.before } == true && written?.isLocked == true && written?.unlock(withPassword: "red pw 5") == true,
                  "fix5: reduced copy of a protected PDF is smaller and encrypted with its password")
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

    // MARK: R2-1 Print and copy never show text under pending marks

    private static func printAndCopyGuard(_ check: (Bool, String) -> Void) {
        let f = PDFFile(document: textDoc(pages: 2))
        f.add(Redactor.marksForSearch("SECRETWORD", in: f.pdf).filter { f.pdf.index(for: $0.0) == 0 }, name: "Mark")
        let printed = try? Actions.printCopy(of: f)
        check(printed?.pageCount == 2 && printed.map { Redactor.pending(in: $0).isEmpty } == true
              && printed?.page(at: 0)?.string?.contains("SECRETWORD") == false && printed?.page(at: 1)?.string?.contains("SECRETWORD") == true,
              "r2-1: print view shows the burned-in copy (marked text gone, rest intact)")
        check(printed !== f.pdf && Redactor.pending(in: f.pdf).count == 1, "r2-1: print leaves the open document and its marks alone")
        let g = PDFFile(document: textDoc(pages: 1))
        g.add(Redactor.marksForSearch("SECRETWORD", in: g.pdf), name: "Mark")
        g.redactionRender = { _, _, _, _ in nil }
        var threw = false
        do { _ = try Actions.printCopy(of: g) } catch { threw = true }
        check(threw, "r2-1: print refuses when a mark cannot be burned in")
        let p0 = f.pdf.page(at: 0)!
        let secret = f.pdf.findString("SECRETWORD", withOptions: []).first { $0.pages.first === p0 }
        let plain = f.pdf.findString("Page 1", withOptions: []).first
        check(secret.map(Redactor.covers) == true && plain.map(Redactor.covers) == false,
              "r2-1: copy guard blocks a selection under a mark, allows other text")
        let markRect = Redactor.marks(on: p0).first?.bounds ?? .zero
        check(Redactor.covers(markRect.insetBy(dx: 2, dy: 2), on: p0) && !Redactor.covers(CGRect(x: 10, y: 10, width: 40, height: 40), on: p0),
              "r2-1: region copy detects marks in the region")
    }

    // MARK: Review fix 3: wide CJK encodings, utf-16 label, style quotes, mark cache, iCloud placeholders

    private static func reviewFix3(_ check: (Bool, String) -> Void) {
        let ext = "日本語①㈱の注文"
        let sjis = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)))
        if let bytes = "<html><head><meta charset=\"shift_jis\"></head><body><p>\(ext)</p></body></html>".data(using: sjis) {
            let made = OfflineHTML.make(bytes)
            check(String(data: made.data, encoding: made.encoding)?.contains(ext) == true, "fix3: shift_jis page with ① and ㈱ round-trips")
        } else { check(false, "fix3: shift_jis fixture could not be encoded") }
        let u8 = Data("<html><head><meta charset=\"utf-16\"></head><body><p>Zażółć \(ext)</p></body></html>".utf8)
        let made16 = OfflineHTML.make(u8)
        check(made16.encoding == .utf8 && String(data: made16.data, encoding: .utf8)?.contains("Zażółć \(ext)") == true,
              "fix3: BOM-less utf-16 label on UTF-8 bytes stays readable")
        let styled = OfflineHTML.rewrite("<p style='background:url(&quot;http://x.example/a.png&quot;); font-family:&#39;Arial&#39;'>t</p>", base: nil, inside: nil)
        if let r = styled.range(of: "style='"), let e = styled[r.upperBound...].firstIndex(of: "'") {
            let value = String(styled[r.upperBound..<e])
            check(!value.contains("x.example") && !value.contains("'") && styled.hasSuffix(">t</p>"), "fix3: single-quoted style stays well-formed (\(styled))")
        } else { check(false, "fix3: style attribute lost its quotes (\(styled))") }
        check(!CloudFile.needsDownload(nil) && !CloudFile.needsDownload(.current) && CloudFile.needsDownload(.notDownloaded) && !CloudFile.needsDownload(.downloaded),
              "fix3: iCloud status mapping (local/current need nothing, placeholders download)")
        // Stub: placeholder becomes current on the third poll; a never-current one times out.
        final class Counter: @unchecked Sendable { var n = 0, started = 0 }
        let c = Counter(), url = URL(fileURLWithPath: "/tmp/placeholder.pdf")
        var ok = false, timedOut = false
        let sem = DispatchSemaphore(value: 0)
        let box = Box()
        Task.detached {
            do {
                _ = try await CloudFile.materialize(url, timeout: 5, interval: 0.01,
                    status: { _ in c.n += 1; return c.n > 3 ? .current : .notDownloaded }, start: { _ in c.started += 1 })
                box.ok = true
            } catch {}
            do {
                _ = try await CloudFile.materialize(url, timeout: 0.1, interval: 0.01, status: { _ in .notDownloaded }, start: { _ in })
            } catch is CloudFile.TimedOut { box.timedOut = true } catch {}
            sem.signal()
        }
        sem.wait()
        ok = box.ok; timedOut = box.timedOut
        check(ok && c.started == 1 && timedOut, "fix3: materialize starts the download once, waits, and times out clearly")
        // Copy guard scans each page once.
        let f = PDFFile(document: textDoc(pages: 2))
        check(f.pdf.findString("Page 1", withOptions: []).first.map(Redactor.covers) == false, "fix3: copy guard without marks allows the selection")
    }

    private final class Box: @unchecked Sendable { var ok = false, timedOut = false }

    // MARK: R2-2 Every page swap path keeps outline and link targets

    private static func swapPathsKeepLinks(_ check: (Bool, String) -> Void) {
        let f = PDFFile(document: textDoc(pages: 4))
        let um = UndoManager(); um.groupsByEvent = false; f.undoManager = um
        let p0 = f.pdf.page(at: 0)!, p2 = f.pdf.page(at: 2)!
        let root = PDFOutline(), entry = PDFOutline()
        entry.label = "Chapter R2"
        entry.destination = PDFDestination(page: p2, at: CGPoint(x: 0, y: 500))
        root.insertChild(entry, at: 0)
        f.pdf.outlineRoot = root
        let link = PDFAnnotation(bounds: CGRect(x: 50, y: 50, width: 100, height: 20), forType: .link, withProperties: nil)
        link.destination = PDFDestination(page: p2, at: CGPoint(x: 0, y: 400))
        p0.addAnnotation(link)
        func targets(_ doc: PDFDocument) -> (Int?, Int?) {
            let o = doc.outlineRoot?.child(at: 0)?.destination?.page.map(doc.index(for:))
            let l = doc.page(at: 0)?.annotations.first { $0.type == "Link" }
            let ld = l?.destination ?? (l?.action as? PDFActionGoTo)?.destination
            return (o, ld?.page.map(doc.index(for:)))
        }
        um.beginUndoGrouping()
        f.add(Redactor.marksForSearch("SECRETWORD", in: f.pdf).filter { $0.0 === p2 }, name: "Mark")
        um.endUndoGrouping()
        um.beginUndoGrouping()
        _ = try? f.applyRedactionsNow(dpi: 72)
        um.endUndoGrouping()
        check(f.pdf.page(at: 2) !== p2 && targets(f.pdf) == (2, 2), "r2-2: redaction swap moves outline and link to the new page 3")
        let back = (try? f.saveData()).flatMap(PDFDocument.init(data:))
        check(back.map(targets) ?? (nil, nil) == (2, 2), "r2-2: outline and link point to page 3 after redact + save + reload")
        um.undo()
        let o = f.pdf.outlineRoot?.child(at: 0)?.destination?.page
        check(f.pdf.page(at: 2) === p2 && o === p2 && link.destination?.page === p2, "r2-2: undo points them back to the original page")
        um.redo()
        check(f.pdf.page(at: 2) !== p2 && targets(f.pdf) == (2, 2) && f.pdf.outlineRoot?.child(at: 0)?.destination?.page === f.pdf.page(at: 2),
              "r2-2: redo points them at the rebuilt page again")
        let copy = try? f.detachedCopy()
        let cb = (try? copy?.saveData()).flatMap(PDFDocument.init(data:))
        check(cb.map(targets) ?? (nil, nil) == (2, 2), "r2-2: detached copy keeps the targets")
    }

    // MARK: R2-3 Link retargeting is one pass per batch

    private static func linkRetargetSpeed(_ check: (Bool, String) -> Void) {
        let n = 1500
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        for _ in 0..<n { ctx.beginPDFPage(nil); ctx.endPDFPage() }
        ctx.closePDF()
        guard let gen = PDFDocument(data: data as Data) else { check(false, "r2-3: fixture"); return }
        let root = PDFOutline()
        for i in 0..<n {
            let page = gen.page(at: i)!
            for k in 0..<30 {
                let a = PDFAnnotation(bounds: CGRect(x: 20, y: 20 + k * 25, width: 80, height: 20), forType: .link, withProperties: nil)
                a.destination = PDFDestination(page: gen.page(at: (i * 7 + k * 53) % n)!, at: CGPoint(x: 0, y: 800))
                page.addAnnotation(a)
            }
            let e = PDFOutline()
            e.label = "Entry \(i)"
            e.destination = PDFDestination(page: page, at: CGPoint(x: 0, y: 700))
            root.insertChild(e, at: i)
        }
        gen.outlineRoot = root
        let last = gen.page(at: n - 1)!; gen.removePage(at: n - 1); gen.insert(last, at: n - 1)
        guard let bytes = gen.dataRepresentation(), let doc = PDFDocument(data: bytes), doc.pageCount == n else { check(false, "r2-3: fixture reload"); return }
        let f = PDFFile(document: doc)
        let um = UndoManager(); um.groupsByEvent = false; f.undoManager = um
        func batch(_ offset: Int) -> (pairs: [(old: PDFPage, new: PDFPage)], swapped: Int, ms: Int) {
            let pairs = stride(from: offset, to: n, by: n / 100).prefix(100).map { (old: doc.page(at: $0)!, new: Importer.blankPage(size: CGSize(width: 595, height: 842))) }
            let start = Date()
            um.beginUndoGrouping()
            let swapped = f.replace(pairs, name: "Swap")
            um.endUndoGrouping()
            return (pairs, swapped, Int(Date().timeIntervalSince(start) * 1000))
        }
        // First batch pays PDFKit's one-time lazy parse of all 45000 annotations and their targets.
        let cold = batch(0)
        let entry = doc.outlineRoot?.child(at: 15)?.destination?.page
        // link k = 1 on page 2 targets page (7 + 53) = 61, which was swapped
        let l = doc.page(at: 1)?.annotations.first { $0.type == "Link" && abs($0.bounds.minY - 45) < 1 }
        let ld = l?.destination ?? (l?.action as? PDFActionGoTo)?.destination
        check(cold.swapped == 100 && entry === doc.page(at: 15) && entry !== cold.pairs[1].old && ld?.page === cold.pairs[4].new,
              "r2-3: batch swap retargets outline and links (first batch \(cold.ms) ms incl. PDFKit's lazy annotation parse)")
        let warm = batch(7)
        let e22 = doc.outlineRoot?.child(at: 22)?.destination?.page
        check(warm.swapped == 100 && e22 === warm.pairs[1].new && warm.ms < 600,
              "r2-3: next swap of 100 pages in a 1500-page document with 45000 links: \(warm.ms) ms (< 600)")
    }

    // MARK: R2-7 Reduced copy never deletes an existing file

    private static func reducedCopyKeepsTarget(_ check: (Bool, String) -> Void) {
        let dir = tempDir("reduce2")
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent("keep.pdf")
        let keep = Data("KEEP R2-7".utf8)
        try? keep.write(to: target)
        let o = Compression.writeReducedCopy(of: textDoc(pages: 1), to: target)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        check(o.map { $0.after >= $0.before } == true && (try? Data(contentsOf: target)) == keep && names == ["keep.pdf"],
              "r2-7: a copy that is not smaller leaves the existing file as it was, no temp file left")
        let o2 = Compression.writeReducedCopy(of: imageDoc(), to: target)
        let names2 = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        check(o2.map { $0.after < $0.before } == true && (try? Data(contentsOf: target)).flatMap(PDFDocument.init(data:))?.pageCount == 1 && names2 == ["keep.pdf"],
              "r2-7: a smaller copy replaces the file, no temp file left")
    }

    // MARK: R2-4 HTML import keeps the declared encoding and never loads remote resources

    private static func importHTML(_ s: String, _ enc: String.Encoding) -> PDFDocument? {
        s.data(using: enc).flatMap { try? Importer.document(from: $0, type: .html) }
    }

    private static func htmlEncodings(_ check: (Bool, String) -> Void) {
        let pl = "Zażółć gęślą jaźń"
        let a = importHTML("<html><head><meta charset=\"iso-8859-2\"></head><body><p>\(pl)</p></body></html>", .isoLatin2)
        check(a?.string?.contains(pl) == true, "r2-4: iso-8859-2 page keeps its characters")
        let jp = "日本語のテキスト"
        let b = importHTML("<html><head><meta http-equiv=\"Content-Type\" content=\"text/html; charset=shift_jis\"></head><body><p>\(jp)</p></body></html>", .shiftJIS)
        // PDF text extraction may return CJK radicals (U+2F47 for 日); compatibility mapping folds them back.
        let bt = (b?.string ?? "").precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace }
        check(bt.contains(jp), "r2-4: shift_jis page keeps its characters (\(bt.prefix(40)))")
        var bom = Data([0xFF, 0xFE]); bom.append("<html><body><p>BOM \(pl)</p></body></html>".data(using: .utf16LittleEndian)!)
        check((try? Importer.document(from: bom, type: .html))?.string?.contains("BOM \(pl)") == true, "r2-4: UTF-16 BOM page keeps its characters")
        let t = importHTML("<html><body><p>Note: src=http://x.example/a stays</p><pre>&lt;img src=\"http://y.example/b\"&gt; url(http://z.example/c)</pre></body></html>", .utf8)
        let text = t?.string ?? ""
        check(text.contains("src=http://x.example/a stays") && text.contains("<img src=\"http://y.example/b\"> url(http://z.example/c)"),
              "r2-4: URLs in text and <pre> are not rewritten")
    }

    private static func htmlRemoteForms(_ check: (Bool, String) -> Void) {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(s) }
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1"); a.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, len) } }
        _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
        guard bound == 0, listen(s, 64) == 0 else { check(false, "r2-4: listener"); return }
        _ = fcntl(s, F_SETFL, O_NONBLOCK)
        let h = "127.0.0.1:\(UInt16(bigEndian: a.sin_port))"
        let forms: [(String, String)] = [
            ("decimal entity scheme", "<img src=\"h&#116;tp://\(h)/a.png\">"),
            ("hex entity scheme", "<img src=\"&#x68;ttp://\(h)/b.png\">"),
            ("svg image href", "<svg width=\"20\" height=\"20\"><image href=\"http://\(h)/c.png\" width=\"20\" height=\"20\"/></svg>"),
            ("svg image xlink:href", "<svg width=\"20\" height=\"20\"><image xlink:href=\"http://\(h)/c2.png\" width=\"20\" height=\"20\"/></svg>"),
            ("image href", "<image href=\"http://\(h)/d.png\">"),
            ("protocol-relative", "<img src=\"//\(h)/e.png\"><img src=//\(h)/e2.png>"),
            ("entity stylesheet link", "<link rel=\"stylesheet\" href=\"ht&#x74;p://\(h)/f.css\">"),
            ("style attribute", "<p style=\"background: url(&quot;http://\(h)/g.png&quot;)\">x</p>"),
            ("style block", "<style>@import \"http://\(h)/h.css\"; body { background: url(http://\(h)/i.png) }</style>"),
            ("srcset", "<img srcset=\"http://\(h)/j.png 2x, data:, 1x\">"),
            ("base href", "<base href=\"http://\(h)/\"><img src=\"k.png\">"),
            ("css escape", "<div style=\"background:url(\\68 ttp://\(h)/l.png)\">y</div>"),
        ]
        for (name, body) in forms {
            let html = "<html><head></head><body><p>Form R2 text</p>\(body)</body></html>"
            let start = Date()
            let doc = try? Importer.document(from: Data(html.utf8), type: .html)
            let seconds = Date().timeIntervalSince(start)
            var hits = 0
            while true { let c = accept(s, nil, nil); if c < 0 { break }; close(c); hits += 1 }
            check(doc?.string?.contains("Form R2 text") == true && hits == 0 && seconds < 3,
                  "r2-4: \(name): \(hits) connections, \(String(format: "%.2f", seconds)) s")
        }
    }

    private static func htmlLocalFiles(_ check: (Bool, String) -> Void) {
        let dir = tempDir("html")
        defer { try? FileManager.default.removeItem(at: dir) }
        let book = dir.appendingPathComponent("book"), page = book.appendingPathComponent("text/page.html")
        let html = """
        <p>file text</p><img src="file:///etc/hosts"><img src="file://\(book.path)/img/ok.png"><img src="../img/ok2.png"><img src="../../secret.png"><img src="pic.png">
        """
        let out = String(decoding: OfflineHTML.make(Data(html.utf8), base: page, inside: book).data, as: UTF8.self)
        check(!out.contains("/etc/hosts") && out.contains("\(book.path)/img/ok.png") && out.contains("../img/ok2.png")
              && !out.contains("../../secret.png") && out.contains("\"pic.png\"") && out.contains("<p>file text</p>"),
              "r2-4: file: and relative URLs outside the document folder are blocked, inside ones kept")
        let noBase = String(decoding: OfflineHTML.make(Data(#"<img src="file:///etc/hosts">"#.utf8)).data, as: UTF8.self)
        check(!noBase.contains("/etc/hosts"), "r2-4: without a folder every file: URL is blocked")
    }

    // MARK: R2-6 Metadata check reads through the encryption

    private static func metaLeftovers(_ check: (Bool, String) -> Void) {
        let pw = "meta pw 6"
        guard let enc = try? PDFEncryptor.encrypt(textDoc(pages: 1, xmp: true), userPassword: pw, ownerPassword: nil, permissions: .init()),
              let clean = try? PDFEncryptor.encrypt(textDoc(pages: 1), userPassword: pw, ownerPassword: nil, permissions: .init()) else {
            check(false, "r2-6: fixture"); return
        }
        check(MetaScrub.leftovers(in: enc, password: pw)?.contains("XMP") == true, "r2-6: XMP found inside a protected file")
        check(MetaScrub.leftovers(in: enc, password: "wrong") == nil && MetaScrub.leftovers(in: enc, password: nil) == nil,
              "r2-6: no password, no verification")
        check(MetaScrub.leftovers(in: clean, password: pw) == [], "r2-6: clean protected file has no leftovers")
    }

    // MARK: R2-8 Copies of lifted owner-restricted PDFs say so

    private static func liftedNotice(_ check: (Bool, String) -> Void) {
        guard let enc = try? PDFEncryptor.encrypt(textDoc(pages: 1), userPassword: "", ownerPassword: "o r2-8",
                                                  permissions: .init(printing: true, copying: false, modifying: false, annotating: false)),
              let r = PDFDocument(data: enc) else { check(false, "r2-8: fixture"); return }
        check(ShareActions.liftedNotice(PDFFile(document: r)) == "Editing restrictions of the original were not carried over."
              && ShareActions.liftedNotice(PDFFile(document: textDoc(pages: 1))) == nil,
              "r2-8: share/export notice only for lifted owner restrictions")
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

    /// One page with a large noisy photo-like image (reduces well).
    static func imageDoc() -> PDFDocument {
        let w = 1600, h = 1200
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let px = ctx.data!.assumingMemoryBound(to: UInt8.self)
        var seed: UInt32 = 7
        for i in 0..<(ctx.bytesPerRow * h) { seed = seed &* 1_103_515_245 &+ 12345; px[i] = UInt8(truncatingIfNeeded: seed >> 16) }
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let pdf = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, nil)!
        pdf.beginPDFPage(nil)
        pdf.draw(ctx.makeImage()!, in: CGRect(x: 0, y: 200, width: 595, height: 446))
        pdf.endPDFPage()
        pdf.closePDF()
        return PDFDocument(data: data as Data)!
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
