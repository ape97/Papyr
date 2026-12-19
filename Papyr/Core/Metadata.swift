import Foundation
import PDFKit

/// What the document says about itself (Info dictionary) plus read-only facts about the file.
struct DocumentMetadata: Equatable {
    var title = ""
    var author = ""
    var subject = ""
    var keywords: [String] = []
    var creator = ""
    var producer = ""
    var created: Date?
    var modified: Date?
    var version = ""
    var pageCount = 0
    /// First page as the reader sees it, in points.
    var pageSize = CGSize.zero
    var isEncrypted = false
    /// Size on disk; nil for a document that was never saved.
    var fileSize: Int?

    var pageSizeMM: CGSize { CGSize(width: pageSize.width / 72 * 25.4, height: pageSize.height / 72 * 25.4) }
    var pageSizeInches: CGSize { CGSize(width: pageSize.width / 72, height: pageSize.height / 72) }

    /// "210 × 297 mm (8.27 × 11.69 in)"
    var pageSizeText: String {
        guard pageCount > 0 else { return "–" }
        let mm = pageSizeMM, i = pageSizeInches
        return String(format: "%.0f × %.0f mm (%.2f × %.2f in)", mm.width, mm.height, i.width, i.height)
    }

    /// Splits "a, b; c" into trimmed, non-empty keywords.
    static func parseKeywords(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == ";" }).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    static func read(from file: PDFFile) -> DocumentMetadata {
        let pdf = file.pdf
        let a = pdf.documentAttributes ?? [:]
        var m = DocumentMetadata()
        m.title = a[PDFDocumentAttribute.titleAttribute] as? String ?? ""
        m.author = a[PDFDocumentAttribute.authorAttribute] as? String ?? ""
        m.subject = a[PDFDocumentAttribute.subjectAttribute] as? String ?? ""
        if let list = a[PDFDocumentAttribute.keywordsAttribute] as? [String] { m.keywords = list }
        else if let one = a[PDFDocumentAttribute.keywordsAttribute] as? String { m.keywords = parseKeywords(one) }
        m.creator = a[PDFDocumentAttribute.creatorAttribute] as? String ?? ""
        m.producer = (a[PDFDocumentAttribute.producerAttribute] as? String ?? "").trimmingCharacters(in: .whitespaces)   // padded by MetaScrub
        m.created = a[PDFDocumentAttribute.creationDateAttribute] as? Date
        m.modified = a[PDFDocumentAttribute.modificationDateAttribute] as? Date
        var major: Int32 = 0, minor: Int32 = 0
        if let ref = pdf.documentRef, !pdf.isLocked { ref.getVersion(majorVersion: &major, minorVersion: &minor) }
        m.version = major > 0 ? "\(major).\(minor)" : "\(pdf.majorVersion).\(pdf.minorVersion)"
        m.pageCount = pdf.pageCount
        if let p = pdf.page(at: 0) { m.pageSize = PageGeometry.displaySize(p) }
        m.isEncrypted = file.wasEncrypted || pdf.isEncrypted
        if let url = file.sourceURL, let n = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize { m.fileSize = n }
        return m
    }
}

/// Byte-level clean-up of what PDFKit carries over: it keeps the XMP packet and orphaned source objects, and it
/// stamps its own producer/dates on documents without them. Every edit keeps the byte length, so xref offsets stay valid.
enum MetaScrub {
    /// Metadata left in `data` (Info Title/Author/Subject/Keywords/Creator, an XMP stream), read through the
    /// encryption with `password`. Nil when the bytes cannot be opened or unlocked, so nothing can be verified.
    static func leftovers(in data: Data, password: String?) -> [String]? {
        guard let p = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(p) else { return nil }
        if !doc.isUnlocked { guard let password, doc.unlockWithPassword(password) else { return nil } }
        guard let catalog = doc.catalog else { return nil }
        var out: [String] = []
        var stream: CGPDFStreamRef?
        if CGPDFDictionaryGetStream(catalog, "Metadata", &stream) { out.append("XMP") }
        if let info = doc.info {
            for key in ["Title", "Author", "Subject", "Keywords", "Creator"] {
                var o: CGPDFObjectRef?
                guard CGPDFDictionaryGetObject(info, key, &o) else { continue }
                var s: CGPDFStringRef?
                if CGPDFDictionaryGetString(info, key, &s), let s, let text = CGPDFStringCopyTextString(s) as String?,
                   text.trimmingCharacters(in: .whitespaces).isEmpty { continue }   // blanked in place by `apply`
                out.append(key)
            }
        }
        return out
    }

    /// `stripped`: XMP, dates, producer and orphaned string objects (old keywords...). `noProducer`: only the producer.
    /// `papyrProducer`: PDFKit's own "...Quartz PDFContext" producer becomes "Papyr" (space padded, files up to 64 MB).
    static func apply(to data: Data, stripped: Bool, noProducer: Bool, papyrProducer: Bool = false) -> Data {
        let papyr = papyrProducer && !stripped && !noProducer && data.count < 64_000_000
        guard stripped || noProducer || papyr, let text = String(data: data, encoding: .isoLatin1) else { return data }   // latin1: 1 byte per char
        let ns = text as NSString
        var bytes = [UInt8](data)
        func blank(_ r: NSRange) { for i in r.location..<(r.location + r.length) { bytes[i] = 0x20 } }
        func each(_ pattern: String, _ body: (NSTextCheckingResult) -> Void) {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return }
            re.matches(in: text, range: NSRange(location: 0, length: ns.length)).forEach(body)
        }
        let string = #"(?:\((?:[^()\\]|\\.)*\)|<[0-9A-Fa-f\s]*>)"#
        if papyr {
            each(#"/Producer\s*"# + string) { m in
                let s = ns.substring(with: m.range)
                guard s.contains("Quartz PDFContext"), let open = s.firstIndex(of: "(") else { return }
                let at = m.range.location + s.distance(from: s.startIndex, to: open) + 1
                for (i, c) in "Papyr".utf8.enumerated() { bytes[at + i] = c }
                for i in (at + 5)..<(m.range.location + m.range.length - 1) { bytes[i] = 0x20 }
            }
            return Data(bytes)
        }
        each(#"/Producer\s*"# + string) { blank($0.range) }
        guard stripped else { return Data(bytes) }
        each(#"/(?:CreationDate|ModDate)\s*"# + string) { blank($0.range) }
        each(#"/Metadata\s+(\d+)\s+(\d+)\s+R"#) { m in
            blank(m.range)
            removeStream(object: "\(ns.substring(with: m.range(at: 1))) \(ns.substring(with: m.range(at: 2))) obj", ns, &bytes)
        }
        // An old Info value that is its own object (e.g. keywords) stays behind unreferenced.
        if !text.contains("/ObjStm") {
            each(#"(?<![0-9])(\d+)\s+(\d+)\s+obj\s*("# + string + #")\s*endobj"#) { m in
                let n = ns.substring(with: m.range(at: 1)), g = ns.substring(with: m.range(at: 2))
                guard let ref = try? NSRegularExpression(pattern: "(?<![0-9])\(n)\\s+\(g)\\s+R(?![A-Za-z])"),
                      ref.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) == nil else { return }
                let s = m.range(at: 3)
                blank(NSRange(location: s.location + 1, length: s.length - 2))
            }
        }
        return Data(bytes)
    }

    /// Overwrites the stream data of the object that starts with `head` ("16 0 obj").
    private static func removeStream(object head: String, _ ns: NSString, _ bytes: inout [UInt8]) {
        var from = 0
        while from < ns.length {
            let r = ns.range(of: head, options: .literal, range: NSRange(location: from, length: ns.length - from))
            guard r.location != NSNotFound else { return }
            from = r.location + r.length
            if r.location > 0, bytes[r.location - 1] >= 0x30, bytes[r.location - 1] <= 0x39 { continue }   // "16 0 obj" inside "116 0 obj"
            let end = ns.range(of: "endobj", options: .literal, range: NSRange(location: from, length: ns.length - from))
            guard end.location != NSNotFound else { continue }
            let body = NSRange(location: from, length: end.location - from)
            let s = ns.range(of: "stream", options: .literal, range: body)
            let e = ns.range(of: "endstream", options: .backwards, range: body)
            guard s.location != NSNotFound, e.location != NSNotFound else { continue }
            var start = s.location + s.length
            if start < bytes.count, bytes[start] == 0x0D { start += 1 }
            if start < bytes.count, bytes[start] == 0x0A { start += 1 }
            if e.location > start { for i in start..<e.location { bytes[i] = 0x20 } }
        }
    }
}

extension PDFFile {
    private struct MetaState {
        var attributes: [AnyHashable: Any]
        var stripXMP: Bool
        var keepProducer: Bool
    }

    private var metaState: MetaState {
        get { MetaState(attributes: pdf.documentAttributes ?? [:], stripXMP: metaStripped, keepProducer: metaKeepProducer) }
        set { pdf.documentAttributes = newValue.attributes; metaStripped = newValue.stripXMP; metaKeepProducer = newValue.keepProducer }
    }

    /// Applies the editable fields; only keys that really changed are touched. One undo step, no-op (not dirty) when equal.
    func setMetadata(_ new: DocumentMetadata) {
        let old = DocumentMetadata.read(from: self)
        let before = metaState
        var after = before
        func put(_ key: PDFDocumentAttribute, _ was: String, _ value: String) {
            guard was != value else { return }
            if value.isEmpty { after.attributes.removeValue(forKey: key) } else { after.attributes[key] = value }
        }
        put(.titleAttribute, old.title, new.title)
        put(.authorAttribute, old.author, new.author)
        put(.subjectAttribute, old.subject, new.subject)
        put(.creatorAttribute, old.creator, new.creator)
        if old.producer != new.producer {
            put(.producerAttribute, old.producer, new.producer)
            after.keepProducer = true   // the user decided; no "Papyr" default
        }
        if old.keywords != new.keywords {
            if new.keywords.isEmpty { after.attributes.removeValue(forKey: PDFDocumentAttribute.keywordsAttribute) }
            else { after.attributes[PDFDocumentAttribute.keywordsAttribute] = new.keywords }
        }
        guard after.keepProducer != before.keepProducer || (after.attributes as NSDictionary) != (before.attributes as NSDictionary) else { return }
        perform("Edit Document Info", redo: { [unowned self] in metaState = after }, undo: { [unowned self] in metaState = before })
    }

    /// Clears the Info dictionary, dates, annotation authors and (on save) the XMP packet. One undo step.
    func stripMetadata() {
        let before = metaState
        var after = before
        after.attributes = [:]
        after.stripXMP = true
        after.keepProducer = true
        var annotations: [(PDFAnnotation, String?, Date?)] = []
        for i in 0..<pdf.pageCount {
            for a in pdf.page(at: i)?.annotations ?? [] where a.userName != nil || a.modificationDate != nil {
                annotations.append((a, a.userName, a.modificationDate))
            }
        }
        perform("Remove All Metadata", redo: { [unowned self] in
            metaState = after
            for (a, _, _) in annotations { a.userName = nil; a.modificationDate = nil }
        }, undo: { [unowned self] in
            metaState = before
            for (a, user, date) in annotations { a.userName = user; a.modificationDate = date }
        })
    }

    /// Bytes as PDFKit wrote them, minus what a strip or a cleared producer must not leave behind.
    func scrubbed(_ data: Data) -> Data {
        let noProducer = metaKeepProducer && (pdf.documentAttributes?[PDFDocumentAttribute.producerAttribute] as? String ?? "").isEmpty
        return MetaScrub.apply(to: data, stripped: metaStripped, noProducer: noProducer, papyrProducer: !metaKeepProducer)
    }

    /// Before writing: "Papyr" as producer unless the user cleared or stripped it. Not an undo step.
    func applyDefaultProducer() {
        guard !metaKeepProducer else { return }
        var a = pdf.documentAttributes ?? [:]
        if (a[PDFDocumentAttribute.producerAttribute] as? String ?? "").isEmpty {
            a[PDFDocumentAttribute.producerAttribute] = "Papyr"
            pdf.documentAttributes = a
        }
    }
}
