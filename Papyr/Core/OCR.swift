import AppKit
import PDFKit
import Vision

struct OCRLine {
    var text: String
    var rect: CGRect   // upright page space, points, origin bottom-left
    /// The single words at their own places. Empty: the text is spread over `rect`.
    var words: [Word] = []
    struct Word { var text: String; var rect: CGRect }
}

/// Text recognition and the invisible text layer that makes scans searchable.
enum OCR {
    static func hasText(_ page: PDFPage) -> Bool {
        (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).count > 12
    }

    /// Upright bitmap of the page content (no annotations), `dpi` resolution.
    static func render(_ page: PDFPage, dpi: CGFloat) -> CGImage? {
        guard let ref = page.pageRef else { return nil }
        return render(ref: ref, size: PageGeometry.displaySize(page), toDisplay: page.transform(for: .cropBox), dpi: dpi)
    }

    /// Same from the raw page reference, so it can run off the main thread.
    static func render(ref: CGPDFPage, size: CGSize, toDisplay: CGAffineTransform, dpi: CGFloat) -> CGImage? {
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
        ctx.concatenate(toDisplay)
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
        let results = request.results ?? []
        let ink = results.isEmpty ? nil : ColumnInk(image)
        return results.compactMap { obs in
            guard let best = obs.topCandidates(1).first, !best.string.isEmpty else { return nil }
            func points(_ b: CGRect) -> CGRect {
                CGRect(x: b.minX * size.width, y: b.minY * size.height, width: b.width * size.width, height: b.height * size.height)
            }
            var words: [OCRLine.Word] = []
            for range in wordRanges(best.string) {
                guard let quad = (try? best.boundingBox(for: range)) ?? nil else { words = []; break }
                let box = ink?.snap(quad.boundingBox) ?? quad.boundingBox
                words.append(.init(text: String(best.string[range]), rect: points(box)))
            }
            return OCRLine(text: best.string, rect: points(obs.boundingBox), words: words)
        }
    }

    static func wordRanges(_ s: String) -> [Range<String.Index>] {
        s.split(whereSeparator: \.isWhitespace).map { $0.startIndex..<$0.endIndex }
    }

    /// Vision's word boxes start and end somewhere in the gaps between words; this finds the letters themselves.
    private struct ColumnInk {
        let w: Int, h: Int
        private var px: [UInt8]

        init?(_ image: CGImage) {
            w = image.width; h = image.height
            px = [UInt8](repeating: 255, count: w * h)
            let (w, h) = (w, h)
            let ok = px.withUnsafeMutableBytes { p -> Bool in
                guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
                c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            if !ok { return nil }
        }

        /// `b` in unit space with its left and right edge moved to where the ink starts and ends.
        func snap(_ b: CGRect) -> CGRect {
            let H = b.height * CGFloat(h), reach = Int(H * 0.45)
            let y0 = max(Int((1 - b.maxY) * CGFloat(h) + H * 0.12), 0), y1 = min(Int((1 - b.minY) * CGFloat(h) - H * 0.12), h)
            let l = Int(b.minX * CGFloat(w)), r = Int(b.maxX * CGFloat(w)), from = max(l - reach, 0), to = min(r + reach, w)
            guard y1 - y0 > 3, to - from > 3, r - l > 3 else { return b }
            var lo = 255, hi = 0
            for y in y0..<y1 { for x in from..<to { let v = Int(px[y * w + x]); lo = min(lo, v); hi = max(hi, v) } }
            guard hi - lo > 50 else { return b }
            // paper is the more common side (white on black works too)
            var sum = 0
            for y in y0..<y1 { for x in from..<to { sum += Int(px[y * w + x]) } }
            let mean = sum / ((y1 - y0) * (to - from)), dark = mean * 2 > lo + hi
            let limit = dark ? hi - (hi - lo) * 45 / 100 : lo + (hi - lo) * 45 / 100
            func inked(_ x: Int) -> Bool {
                guard x >= from, x < to else { return false }
                for y in y0..<y1 { let v = Int(px[y * w + x]); if dark ? v < limit : v > limit { return true } }
                return false
            }
            // inside a letter: outwards to its edge (letters of one word have small gaps); in a gap: inwards to the first letter
            let gap = max(Int(H * 0.06), 1)
            func edge(_ start: Int, inward: Int) -> Int {
                func near(_ x: Int, _ step: Int) -> Bool { (0...gap).contains { inked(x + $0 * step) } }
                var x = start
                if inked(x) {
                    while abs(x - start) < reach, near(x - inward, -inward) { x -= inward }
                    while !inked(x), x != start { x += inward }
                } else {
                    while abs(x - start) < reach, !inked(x) { x += inward }
                    if !inked(x) { return start }
                }
                return x
            }
            let a = edge(l, inward: 1), z = edge(r, inward: -1)
            guard z - a > 1 else { return b }
            return CGRect(x: CGFloat(a) / CGFloat(w), y: b.minY, width: CGFloat(z + 1 - a) / CGFloat(w), height: b.height)
        }
    }

    /// Draws invisible text (render mode 3) so PDF readers can select and search it.
    static func drawInvisibleText(_ lines: [OCRLine], in ctx: CGContext) {
        ctx.saveGState()
        ctx.setTextDrawingMode(.invisible)
        for line in lines where line.rect.width > 1 && line.rect.height > 1 {
            let size = max(line.rect.height * 0.8, 4)
            guard !line.words.isEmpty else { draw(line.text, size: size, in: line.rect, line.rect.minY + line.rect.height * 0.22, ctx); continue }
            // every word over its own picture, the space stretched across the gap
            for (i, word) in line.words.enumerated() where word.rect.width > 0.2 {
                let size = min(size, max(word.rect.height * 0.8, 4)), base = word.rect.minY + word.rect.height * 0.22
                draw(word.text, size: size, in: word.rect, base, ctx)
                guard i + 1 < line.words.count else { continue }
                let gap = line.words[i + 1].rect.minX - word.rect.maxX
                draw(" ", size: size, in: CGRect(x: word.rect.maxX, y: 0, width: max(gap, 0.5), height: 1), base, ctx)
            }
        }
        ctx.restoreGState()
    }

    private static func draw(_ text: String, size: CGFloat, in rect: CGRect, _ baseline: CGFloat, _ ctx: CGContext) {
        let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let natural = CTLineGetTypographicBounds(line, nil, nil, nil)
        guard natural > 0 else { return }
        // Stretched through the page matrix: PDFKit misplaces the letters when the text matrix does it.
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: baseline)
        ctx.scaleBy(x: rect.width / natural, y: 1)
        ctx.textMatrix = .identity
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// PDF bytes of one page = original content (still vector / original image) + invisible recognised text.
    /// Works off the main thread (only touches the page reference). Keeps the page space (crop box, content direction), so
    /// annotations stay valid as they are; the caller sets the page's rotation on the result.
    /// `crop` and `toDisplay` come from the live page: the reference does not know a crop made in this session.
    static func searchablePageData(ref: CGPDFPage, crop: CGRect, toDisplay: CGAffineTransform, lines: [OCRLine]) -> Data? {
        var box = crop.intersection(ref.getBoxRect(.mediaBox))
        let data = NSMutableData()
        guard !box.isEmpty, let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.saveGState()
        ctx.drawPDFPage(ref)
        ctx.restoreGState()
        // the lines are measured on the upright page
        ctx.concatenate(toDisplay.inverted())
        drawInvisibleText(lines, in: ctx)
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    /// New page = original page content + invisible recognised text, annotations carried over.
    static func searchablePage(from page: PDFPage, lines: [OCRLine]) -> PDFPage? {
        guard let ref = page.pageRef,
              let data = searchablePageData(ref: ref, crop: page.bounds(for: .cropBox), toDisplay: page.transform(for: .cropBox), lines: lines),
              let new = PDFDocument(data: data)?.page(at: 0) else { return nil }
        new.rotation = page.rotation
        moveAnnotations(from: page, to: new)
        return new
    }

    /// Annotations survive a page rebuild in the same page space (copied, so the original page stays intact for undo).
    static func moveAnnotations(from old: PDFPage, to new: PDFPage) {
        for a in old.annotations { if let copy = Annotate.clone(a) { new.addAnnotation(copy) } }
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
