import AppKit
import PDFKit

/// Checks for the metadata editor: round trip, undo, dirty state, strip (Info, annotation authors, XMP).
@MainActor
enum SelfTestMeta {
    private static let xmp = "<?xpacket begin='' id='W5M0MpCehiHzreSzNTczkc9d'?><x:xmpmeta xmlns:x='adobe:ns:meta/'><rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'><rdf:Description xmlns:dc='http://purl.org/dc/elements/1.1/'><dc:creator><rdf:Seq><rdf:li>XMPSECRET</rdf:li></rdf:Seq></dc:creator></rdf:Description></rdf:RDF></x:xmpmeta><?xpacket end='w'?>"

    /// One page with Info fields and an XMP packet.
    private static func fixture() -> PDFFile? {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let info: [CFString: Any] = [kCGPDFContextTitle: "OldTitleQ7", kCGPDFContextAuthor: "OldAuthorQ7", kCGPDFContextKeywords: "kwq7a, kwq7b"]
        guard let ctx = CGContext(consumer: CGDataConsumer(data: data as CFMutableData)!, mediaBox: &box, info as CFDictionary) else { return nil }
        ctx.beginPDFPage(nil); ctx.endPDFPage()
        ctx.addDocumentMetadata(xmp.data(using: .utf8)! as CFData)
        ctx.closePDF()
        guard let doc = PDFDocument(data: data as Data) else { return nil }
        return PDFFile(document: doc)
    }

    private static func has(_ data: Data, _ s: String) -> Bool { data.range(of: Data(s.utf8)) != nil }

    private static func hasXMP(_ data: Data) -> Bool {
        guard let p = CGDataProvider(data: data as CFData), let d = CGPDFDocument(p), let cat = d.catalog else { return false }
        var s: CGPDFStreamRef?
        return CGPDFDictionaryGetStream(cat, "Metadata", &s)
    }

    private static func reload(_ data: Data) -> PDFFile? { PDFDocument(data: data).map { PDFFile(document: $0) } }

    static func run(_ check: (Bool, String) -> Void) {
        guard let file = fixture() else { check(false, "meta: fixture"); return }
        let first = DocumentMetadata.read(from: file)
        check(first.title == "OldTitleQ7" && first.author == "OldAuthorQ7" && first.keywords == ["kwq7a", "kwq7b"], "meta: read Info fields")
        check(first.pageCount == 1 && Int(first.pageSizeMM.width.rounded()) == 210 && Int(first.pageSizeMM.height.rounded()) == 297, "meta: page count and size (A4 in mm)")
        check(first.version.hasPrefix("1.") && !first.isEncrypted, "meta: PDF version and encryption")
        check(DocumentMetadata.parseKeywords(" a, b ;; c ,") == ["a", "b", "c"], "meta: keyword parsing")

        // Dirty only after a real change
        file.setMetadata(first)
        check(!file.isDirty && file.history.canUndo == false, "meta: unchanged values are not a change")
        var m = first
        m.title = "New Title"; m.author = "New Author"; m.subject = "Sub"; m.keywords = ["alpha", "beta"]; m.creator = "Maker"
        file.setMetadata(m)
        check(file.isDirty, "meta: edit marks dirty")
        let saved = (try? file.saveData()) ?? Data()
        check(has(saved, "New Title") && !has(saved, "OldTitleQ7"), "meta: saved bytes carry the new title only")
        let back = reload(saved).map(DocumentMetadata.read(from:))
        check(back?.title == m.title && back?.author == m.author && back?.subject == m.subject
              && back?.keywords == m.keywords && back?.creator == m.creator, "meta: round trip through save and reload")
        check(back?.created == first.created, "meta: creation date kept by an edit")
        check(hasXMP(saved) && reload(saved)?.pdf.pageCount == 1, "meta: XMP source stays readable after an edit")
        file.markSaved()
        check(!file.isDirty, "meta: saved is clean")
        file.history.undo()
        let undone = DocumentMetadata.read(from: file)
        check(undone.title == first.title && undone.author == first.author && undone.keywords == first.keywords && undone.subject.isEmpty, "meta: undo restores the old values")
        check(file.isDirty, "meta: undo after save is a change")
        file.history.redo()
        check(DocumentMetadata.read(from: file).title == "New Title", "meta: redo reapplies")

        // Account name and app default
        let me = NSFullUserName()
        let page = file.pdf.page(at: 0)!
        let note = PDFAnnotation(bounds: CGRect(x: 50, y: 50, width: 80, height: 30), forType: .square, withProperties: nil)
        note.userName = me.isEmpty ? "Someone Else" : me
        file.add(note, to: page)
        let withNote = (try? file.saveData()) ?? Data()
        check(me.isEmpty || !has(withNote, me), "meta: save never writes the account's full name")
        let blank = PDFFile()
        let blankBytes = (try? blank.saveData()) ?? Data()
        check(reload(blankBytes).map(DocumentMetadata.read(from:))?.producer == "Papyr", "meta: producer defaults to Papyr")

        // Strip
        note.userName = "Annotation Author Q7"
        file.stripMetadata()
        let s = DocumentMetadata.read(from: file)
        check(s.title.isEmpty && s.author.isEmpty && s.subject.isEmpty && s.keywords.isEmpty && s.creator.isEmpty && s.created == nil && s.modified == nil, "strip: in-memory fields are empty")
        check(note.userName == nil, "strip: annotation author removed")
        if let snap = Snapshot.copy(of: file), let sb = snap.dataRepresentation() {
            check(!me.isEmpty ? !has(sb, me) : true, "snapshot (share/reduce): no account name in bytes")
            check((snap.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String ?? "").isEmpty, "snapshot: stripped title stays stripped")
        } else { check(false, "snapshot: copy created") }
        let stripped = (try? file.saveData()) ?? Data()
        let leaks = ["New Title", "New Author", "OldTitleQ7", "OldAuthorQ7", "alpha", "kwq7a", "Maker", "Annotation Author Q7", "Quartz", "Papyr", "/CreationDate", "/ModDate"]
        let found = leaks.filter { has(stripped, $0) }
        check(found.isEmpty, "strip: no metadata text in bytes" + (found.isEmpty ? "" : " \(found)"))
        check(me.isEmpty || !has(stripped, me), "strip: no account full name in bytes")
        check(!hasXMP(stripped), "strip: XMP packet removed from the catalog")
        if let r = reload(stripped) {
            let rm = DocumentMetadata.read(from: r)
            check(r.pdf.pageCount == 1 && rm.title.isEmpty && rm.author.isEmpty && rm.keywords.isEmpty && rm.producer.isEmpty, "strip: result reopens clean")
        } else { check(false, "strip: result reopens clean") }
        file.history.undo()
        let restored = DocumentMetadata.read(from: file)
        check(restored.title == "New Title" && note.userName != nil, "strip: undo restores fields and annotation author")
        check(hasXMP((try? file.saveData()) ?? Data()), "strip: undo keeps the XMP packet again")

        // Fresh document stripped: PDFKit's own producer must not come back
        let fresh = PDFFile()
        fresh.stripMetadata()
        let freshBytes = (try? fresh.saveData()) ?? Data()
        check(!has(freshBytes, "Quartz") && !has(freshBytes, "Papyr"), "strip: fresh document has no producer text")

        // Raw scrub on uncompressed XMP, same length, decoy object untouched
        let raw = "%PDF-1.4\n12 0 obj\n<< /Length 6 >>\nstream\nKEEPME\nendstream\nendobj\n1 0 obj\n<< /Type /Catalog /Metadata 2 0 R >>\nendobj\n2 0 obj\n<< /Type /Metadata /Length 40 >>\nstream\n<x:xmpmeta>SECRETXMP</x:xmpmeta>\nendstream\nendobj\n"
        let cleaned = MetaScrub.apply(to: Data(raw.utf8), stripped: true, noProducer: false)
        check(cleaned.count == raw.utf8.count && !has(cleaned, "SECRETXMP") && !has(cleaned, "<x:xmpmeta") && has(cleaned, "KEEPME") && !has(cleaned, "/Metadata 2 0 R"), "strip: raw XMP scrub is length-preserving")
    }
}
