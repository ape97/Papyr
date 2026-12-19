import AppKit
import PDFKit
import UniformTypeIdentifiers
import ImageIO

/// Turns any supported file (PDF, images, RTF/HTML/plain text/Markdown, Word, ODT, Pages) into a PDFDocument.
enum Importer {
    static let a4 = CGRect(x: 0, y: 0, width: 595, height: 842)

    /// PDFKit refuses to add annotations to documents whose permissions forbid it. For an open (unlocked) document with
    /// such owner restrictions, returns a fresh copy of its pages so all tools work; nil when nothing needs lifting.
    static func unrestricted(_ doc: PDFDocument) -> PDFDocument? {
        guard doc.isEncrypted, !doc.isLocked, !(doc.allowsCommenting && doc.allowsDocumentChanges) else { return nil }
        return pageCopy(doc)
    }

    /// New unencrypted document with copies of all pages (annotations and form fields included), the outline,
    /// internal links and the Info fields; nil if a page cannot be copied.
    static func pageCopy(_ doc: PDFDocument) -> PDFDocument? {
        let copy = PDFDocument()
        var map = [ObjectIdentifier: PDFPage]()
        for i in 0..<doc.pageCount {
            guard let old = doc.page(at: i), let page = old.copy() as? PDFPage else { return nil }
            map[ObjectIdentifier(old)] = page
            copy.insert(page, at: copy.pageCount)
        }
        copy.documentAttributes = doc.documentAttributes
        PageLinks.copyOutline(from: doc, to: copy)
        for i in 0..<copy.pageCount {
            if let p = copy.page(at: i) { PageLinks.retarget(links: PageLinks.links(on: p)) { map[ObjectIdentifier($0)] } }
        }
        return copy
    }

    static func document(from data: Data, type: UTType) throws -> PDFDocument {
        switch Formats.kind(of: type) {
        case .pdf:
            guard let doc = PDFDocument(data: data) else { throw CocoaError(.fileReadCorruptFile) }
            return doc
        case .svg: return try svgDocument(data)
        case .postScript: return try PostScriptImporter.document(from: data)
        case .table: return try CSVRenderer.document(from: data, delimiter: type.conforms(to: .tabSeparatedText) ? "\t" : nil)
        case .epub: return try EPUBImporter.document(from: data)
        case .iwork(let kind): return try PagesImporter.document(from: data, kind: kind)
        case .image: return try imageDocument(data)
        case .rtfd, .text: return try textDocument(data, type: type)
        }
    }

    /// File or package on disk (RTFD and unpacked iWork packages are directories).
    static func document(at url: URL) throws -> PDFDocument {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension) ?? .data
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            return try document(from: try FileWrapper(url: url), type: type)
        }
        return try document(from: try Data(contentsOf: url), type: type)
    }

    /// Document packages arrive as directory wrappers.
    static func document(from wrapper: FileWrapper, type: UTType) throws -> PDFDocument {
        if wrapper.isRegularFile, let data = wrapper.regularFileContents { return try document(from: data, type: type) }
        guard wrapper.isDirectory else { throw CocoaError(.fileReadCorruptFile) }
        switch Formats.kind(of: type) {
        case .rtfd:
            guard let text = NSAttributedString(rtfdFileWrapper: wrapper, documentAttributes: nil) else { throw CocoaError(.fileReadCorruptFile) }
            return paginate(text)
        case .iwork(let kind):
            let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("papyr-import-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let package = dir.appendingPathComponent("input." + kind.fileExtension)
            try wrapper.write(to: package, options: [], originalContentsURL: nil)
            return try PagesImporter.document(at: package, workDirectory: dir, kind: kind)
        default:
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    /// SVG stays vector: the NSImage SVG representation is drawn straight into the PDF page.
    static func svgDocument(_ data: Data) throws -> PDFDocument {
        guard let image = NSImage(data: data) else { throw CocoaError(.fileReadCorruptFile) }
        var size = image.size
        if size.width < 1 || size.height < 1 || size.width > 20000 || size.height > 20000 { size = CGSize(width: 512, height: 512) }
        let k = 842 / max(size.width, size.height)
        let page = CGSize(width: size.width * k, height: size.height * k)
        var box = CGRect(origin: .zero, size: page)
        let out = NSMutableData()
        guard let consumer = CGDataConsumer(data: out as CFMutableData), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw CocoaError(.fileReadUnknown)
        }
        ctx.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        image.draw(in: box)
        NSGraphicsContext.restoreGraphicsState()
        ctx.endPDFPage()
        ctx.closePDF()
        guard let doc = PDFDocument(data: out as Data), doc.pageCount > 0 else { throw CocoaError(.fileReadCorruptFile) }
        return doc
    }

    // MARK: Blank

    static func blankDocument() -> PDFDocument {
        let doc = PDFDocument()
        doc.insert(blankPage(size: a4.size), at: 0)
        return doc
    }

    static func blankPage(size: CGSize) -> PDFPage {
        var box = CGRect(origin: .zero, size: size)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return PDFPage() }
        ctx.beginPDFPage(nil)
        ctx.endPDFPage()
        ctx.closePDF()
        return PDFDocument(data: data as Data)?.page(at: 0) ?? PDFPage()
    }

    // MARK: Images

    /// One PDF page per image frame (multi-page TIFF works). The pixels are embedded unchanged.
    static func imageDocument(_ data: Data) throws -> PDFDocument {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let out = NSMutableData()
        var first = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: out as CFMutableData), let ctx = CGContext(consumer: consumer, mediaBox: &first, nil) else { throw CocoaError(.fileReadUnknown) }
        for i in 0..<CGImageSourceGetCount(src) {
            guard let image = CGImageSourceCreateImageAtIndex(src, i, nil) else { continue }
            let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
            let size = pageSize(pixelWidth: image.width, pixelHeight: image.height, dpi: props?[kCGImagePropertyDPIWidth] as? Double)
            var box = CGRect(origin: .zero, size: size)
            ctx.beginPDFPage([kCGPDFContextMediaBox as String: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary)
            ctx.draw(image, in: box)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        guard let doc = PDFDocument(data: out as Data), doc.pageCount > 0 else { throw CocoaError(.fileReadCorruptFile) }
        return doc
    }

    static func pageSize(pixelWidth w: Int, pixelHeight h: Int, dpi: Double?) -> CGSize {
        var width = Double(w), height = Double(h)
        if let dpi, dpi >= 72, dpi <= 1200 {
            width = width * 72 / dpi; height = height * 72 / dpi
        }
        let longEdge = max(width, height)
        if longEdge > 1190 || dpi == nil || (dpi ?? 0) < 72 {
            let k = 842 / longEdge
            width *= k; height *= k
        }
        return CGSize(width: width, height: height)
    }

    // MARK: Text formats

    static func textDocument(_ data: Data, type: UTType) throws -> PDFDocument {
        var docType: NSAttributedString.DocumentType = .plain
        let ext = type.preferredFilenameExtension?.lowercased()
        let isMarkdown = type.identifier == "net.daringfireball.markdown" || ext == "md" || ext == "markdown"
        if type.conforms(to: .rtfd) { docType = .rtfd }
        else if type.conforms(to: .rtf) { docType = .rtf }
        else if type.conforms(to: .html) { docType = .html }
        else if type.identifier == "org.openxmlformats.wordprocessingml.document" { docType = .officeOpenXML }
        else if type.identifier == "com.microsoft.word.doc" { docType = .docFormat }
        else if type.identifier == "org.oasis-open.opendocument.text" { docType = .openDocument }
        let attributed: NSAttributedString
        if isMarkdown {
            attributed = MarkdownRenderer.attributedString(from: String(decoding: data, as: UTF8.self))
        } else if docType == .plain {
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            attributed = NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular),
                .foregroundColor: NSColor.black,
            ])
        } else if docType == .html {
            attributed = try NSAttributedString(data: offlineHTML(data), options: htmlOptions(baseURL: nil), documentAttributes: nil)
        } else {
            attributed = try NSAttributedString(data: data, options: [.documentType: docType], documentAttributes: nil)
        }
        return paginate(attributed)
    }

    /// HTML reading options: UTF-8 (see `offlineHTML`) and a load timeout as a backstop.
    static func htmlOptions(baseURL: URL?) -> [NSAttributedString.DocumentReadingOptionKey: Any] {
        var o: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue, .timeout: 15,
        ]
        if let baseURL { o[.baseURL] = baseURL }
        return o
    }

    /// The HTML importer fetches remote images, stylesheets and frames (and blocks until they load). Points every
    /// remote resource URL at nothing; local files, data URLs and plain hyperlinks stay. Returns UTF-8.
    static func offlineHTML(_ data: Data) -> Data {
        let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        var s = (utf16 ? String(data: data, encoding: .utf16) : nil) ?? String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
        let remote = #"(?=[a-z][a-z0-9+.\-]*:|//)(?!file:|data:)"#
        let rules: [(String, String)] = [
            (#"(?i)<link\b(?=[^>]*\bhref\s*=\s*["']?\s*"# + remote + #")[^>]*>"#, ""),
            (#"(?i)\b(src|srcset|background|poster|data|lowsrc|dynsrc|xlink:href)(\s*=\s*["']?\s*)"# + remote, "$1$2about:blank#"),
            (#"(?i)url\(\s*(["']?)\s*"# + remote, "url($1about:blank#"),
            (#"(?i)@import\s*(["'])\s*"# + remote, "@import $1about:blank#"),
        ]
        for (pattern, template) in rules { s = s.replacingOccurrences(of: pattern, with: template, options: .regularExpression) }
        return Data(s.utf8)
    }

    /// Lays an attributed string out on A4 pages with 56 pt margins.
    static func paginate(_ source: NSAttributedString) -> PDFDocument {
        TextPaginator.document(from: source)
    }
}
