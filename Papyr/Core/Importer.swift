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
        let copy = PDFDocument()
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i)?.copy() as? PDFPage else { return nil }
            copy.insert(page, at: copy.pageCount)
        }
        copy.documentAttributes = doc.documentAttributes
        return copy
    }

    static func document(from data: Data, type: UTType) throws -> PDFDocument {
        if type.conforms(to: .pdf) {
            guard let doc = PDFDocument(data: data) else { throw CocoaError(.fileReadCorruptFile) }
            return doc
        }
        if type.conforms(to: .image) { return try imageDocument(data) }
        if type.identifier == "com.apple.iwork.pages.sffpages" || type.preferredFilenameExtension == "pages" {
            return try PagesImporter.document(from: data)
        }
        return try textDocument(data, type: type)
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
        if type.conforms(to: .rtf) { docType = .rtf }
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
        } else {
            attributed = try NSAttributedString(data: data, options: [.documentType: docType], documentAttributes: nil)
        }
        return paginate(attributed)
    }

    /// Lays an attributed string out on A4 pages with 56 pt margins.
    static func paginate(_ source: NSAttributedString) -> PDFDocument {
        TextPaginator.document(from: source)
    }
}
