import AppKit
import PDFKit
import UniformTypeIdentifiers
import ImageIO

/// Turns any supported file (PDF, images, RTF/HTML/plain text, Word) into a PDFDocument.
enum Importer {
    static let a4 = CGRect(x: 0, y: 0, width: 595, height: 842)

    static func document(from data: Data, type: UTType) throws -> PDFDocument {
        if type.conforms(to: .pdf) {
            guard let doc = PDFDocument(data: data) else { throw CocoaError(.fileReadCorruptFile) }
            return doc
        }
        if type.conforms(to: .image) { return try imageDocument(data) }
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
        let consumer = CGDataConsumer(data: data as CFMutableData)!
        let ctx = CGContext(consumer: consumer, mediaBox: &box, nil)!
        ctx.beginPDFPage(nil)
        ctx.endPDFPage()
        ctx.closePDF()
        return PDFDocument(data: data as Data)!.page(at: 0)!
    }

    // MARK: Images

    /// One PDF page per image frame (multi-page TIFF works). The pixels are embedded unchanged.
    static func imageDocument(_ data: Data) throws -> PDFDocument {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let out = NSMutableData()
        let consumer = CGDataConsumer(data: out as CFMutableData)!
        var first = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let ctx = CGContext(consumer: consumer, mediaBox: &first, nil) else { throw CocoaError(.fileReadUnknown) }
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
        if type.conforms(to: .rtf) { docType = .rtf }
        else if type.conforms(to: .html) { docType = .html }
        else if type.identifier == "org.openxmlformats.wordprocessingml.document" { docType = .officeOpenXML }
        else if type.identifier == "com.microsoft.word.doc" { docType = .docFormat }
        let attributed: NSAttributedString
        if docType == .plain {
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
        let text = NSMutableAttributedString(attributedString: source)
        text.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if value == nil { text.addAttribute(.foregroundColor, value: NSColor.black, range: range) }
        }
        let out = NSMutableData()
        let consumer = CGDataConsumer(data: out as CFMutableData)!
        var box = a4
        let ctx = CGContext(consumer: consumer, mediaBox: &box, nil)!
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let area = a4.insetBy(dx: 56, dy: 56)
        var location = 0
        repeat {
            ctx.beginPDFPage(nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: location, length: 0), CGPath(rect: area, transform: nil), nil)
            CTFrameDraw(frame, ctx)
            ctx.endPDFPage()
            let visible = CTFrameGetVisibleStringRange(frame)
            if visible.length == 0 { break }
            location += visible.length
        } while location < text.length
        ctx.closePDF()
        return PDFDocument(data: out as Data) ?? blankDocument()
    }
}
