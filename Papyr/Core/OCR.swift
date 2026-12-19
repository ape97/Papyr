import AppKit
import PDFKit
import Vision

struct OCRLine {
    var text: String
    var rect: CGRect   // upright page space, points, origin bottom-left
}

/// Text recognition and the invisible text layer that makes scans searchable.
enum OCR {
    static func hasText(_ page: PDFPage) -> Bool {
        (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).count > 12
    }

    /// Upright bitmap of the page content (no annotations), `dpi` resolution.
    static func render(_ page: PDFPage, dpi: CGFloat) -> CGImage? {
        guard let ref = page.pageRef else { return nil }
        return render(ref: ref, size: PageGeometry.displaySize(page), dpi: dpi)
    }

    /// Same from the raw page reference, so it can run off the main thread.
    static func render(ref: CGPDFPage, size: CGSize, dpi: CGFloat) -> CGImage? {
        var scale = dpi / 72
        let maxPixels: CGFloat = 50_000_000
        if size.width * size.height * scale * scale > maxPixels { scale = sqrt(maxPixels / (size.width * size.height)) }
        let w = max(Int(size.width * scale), 1), h = max(Int(size.height * scale), 1)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.concatenate(ref.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(ref)
        return ctx.makeImage()
    }

    /// System languages plus English, limited to what Vision supports for accurate recognition.
    static let languages: [String] = {
        let probe = VNRecognizeTextRequest()
        probe.recognitionLevel = .accurate
        let supported = (try? probe.supportedRecognitionLanguages()) ?? []
        var out: [String] = []
        for want in Locale.preferredLanguages + ["en-US"] {
            let code = Locale(identifier: want).language.languageCode?.identifier ?? want
            if let hit = supported.first(where: { $0 == want }) ?? supported.first(where: { $0.hasPrefix(code + "-") || $0 == code }), !out.contains(hit) {
                out.append(hit)
            }
        }
        return out
    }()

    /// Runs Vision on a bitmap; `size` is the page size in points the result is mapped onto.
    /// `fast` trades accuracy for speed (huge pages in the background pass).
    static func recognize(_ image: CGImage, pageSize size: CGSize, fast: Bool = false) -> [OCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = fast ? .fast : .accurate
        request.usesLanguageCorrection = true
        if !fast {
            // Automatic language detection stalls the first request of a process for ~30 s (macOS 26/27): only without a list.
            if languages.isEmpty { request.automaticallyDetectsLanguage = true } else { request.recognitionLanguages = languages }
        }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([request]) } catch { return [] }
        return (request.results ?? []).compactMap { obs in
            guard let best = obs.topCandidates(1).first, !best.string.isEmpty else { return nil }
            let b = obs.boundingBox
            return OCRLine(text: best.string, rect: CGRect(x: b.minX * size.width, y: b.minY * size.height,
                                                          width: b.width * size.width, height: b.height * size.height))
        }
    }

    /// Draws invisible text (render mode 3) so PDF readers can select and search it.
    static func drawInvisibleText(_ lines: [OCRLine], in ctx: CGContext) {
        ctx.saveGState()
        ctx.setTextDrawingMode(.invisible)
        for line in lines where line.rect.width > 1 && line.rect.height > 1 {
            let size = max(line.rect.height * 0.8, 4)
            let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
            let attr = NSAttributedString(string: line.text, attributes: [.font: font])
            let ct = CTLineCreateWithAttributedString(attr)
            let natural = CTLineGetTypographicBounds(ct, nil, nil, nil)
            guard natural > 0 else { continue }
            ctx.textMatrix = CGAffineTransform(a: line.rect.width / natural, b: 0, c: 0, d: 1,
                                               tx: line.rect.minX, ty: line.rect.minY + line.rect.height * 0.22)
            CTLineDraw(ct, ctx)
        }
        ctx.restoreGState()
    }

    /// PDF bytes of one page = original content (still vector / original image) + invisible recognised text.
    /// Works off the main thread (only touches the page reference).
    static func searchablePageData(ref: CGPDFPage, size: CGSize, lines: [OCRLine]) -> Data? {
        var box = CGRect(origin: .zero, size: size)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.saveGState()
        ctx.concatenate(ref.getDrawingTransform(.cropBox, rect: box, rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(ref)
        ctx.restoreGState()
        drawInvisibleText(lines, in: ctx)
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    /// New page = original page content + invisible recognised text, annotations carried over.
    static func searchablePage(from page: PDFPage, lines: [OCRLine]) -> PDFPage? {
        guard let ref = page.pageRef,
              let data = searchablePageData(ref: ref, size: PageGeometry.displaySize(page), lines: lines),
              let new = PDFDocument(data: data)?.page(at: 0) else { return nil }
        moveAnnotations(from: page, to: new)
        return new
    }

    /// Annotations survive a page rebuild (copied, so the original page stays intact for undo).
    static func moveAnnotations(from old: PDFPage, to new: PDFPage, dropping drop: (PDFAnnotation) -> Bool = { _ in false }) {
        for a in old.annotations where !drop(a) {
            guard let copy = a.copy() as? PDFAnnotation else { continue }
            copy.bounds = PageGeometry.toDisplay(a.bounds, on: old)
            new.addAnnotation(copy)
        }
    }

    /// Image-only page with an invisible text layer (used after redaction).
    static func rasterPage(image: CGImage, size: CGSize, lines: [OCRLine]) -> PDFPage? {
        var box = CGRect(origin: .zero, size: size)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.interpolationQuality = .high
        ctx.draw(PageGeometry.jpegBacked(image), in: box)
        drawInvisibleText(lines, in: ctx)
        ctx.endPDFPage()
        ctx.closePDF()
        return PDFDocument(data: data as Data)?.page(at: 0)
    }
}
