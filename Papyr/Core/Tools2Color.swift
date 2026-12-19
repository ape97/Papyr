import AppKit
import PDFKit

/// Colours and rasterising: pages become images (rendered page by page at `dpi`, pixel-capped), recoloured
/// (greyscale, black and white, inverted, brightness/contrast/saturation) or left as they are (rasterise). The text
/// stays searchable: the page's own text is re-attached as an invisible layer, or recognised (OCR) when the page
/// had none. Annotations, links and form fields are re-attached (rasterise can burn annotations in instead).
extension PageTools {
    struct ColorOptions {
        enum Mode: Equatable {
            /// Rasterise only.
            case keep
            case grayscale
            /// Luminance below `threshold` (0-255) becomes black, the rest white.
            case blackWhite(threshold: Int)
            /// Dark mode: every channel inverted.
            case invert
            /// brightness -1...1 (added), contrast 0...4 (1 = unchanged), saturation 0...4 (0 = grey, 1 = unchanged).
            case adjust(brightness: Double, contrast: Double, saturation: Double)
        }
        enum TextLayer: String, CaseIterable {
            /// No text layer (pure images).
            case none
            /// The page's own text, invisible; pages without text stay without.
            case keep
            /// The page's own text, else OCR.
            case keepOrOCR
        }
        var mode: Mode = .grayscale
        var dpi: CGFloat = 200
        /// Pixel cap per page (memory bound); the dpi is lowered for larger pages.
        var maxPixels: CGFloat = 40_000_000
        var pages: [Int]?
        var textLayer: TextLayer = .keepOrOCR
        /// Draw annotations and form fields into the image (links stay links); else they are re-attached as they are.
        var burnAnnotations = false
        var jpegQuality: CGFloat = 0.85

        init(mode: Mode = .grayscale, dpi: CGFloat = 200, maxPixels: CGFloat = 40_000_000, pages: [Int]? = nil,
             textLayer: TextLayer = .keepOrOCR, burnAnnotations: Bool = false, jpegQuality: CGFloat = 0.85) {
            self.mode = mode; self.dpi = dpi; self.maxPixels = maxPixels; self.pages = pages; self.textLayer = textLayer
            self.burnAnnotations = burnAnnotations; self.jpegQuality = jpegQuality
        }
    }

    struct ColorResult {
        var plan: Plan
        /// 0-based pages whose text layer came from OCR.
        var ocrPages: [Int]
        /// 0-based pages that got a text layer (own text or OCR).
        var textPages: [Int]
    }

    /// Recoloured copy of an sRGB image (pure; also for previews). Greyscale and black-and-white come back as
    /// one-channel grey images, so every pixel is neutral.
    static func recolor(_ image: CGImage, _ mode: ColorOptions.Mode) -> CGImage? {
        if mode == .keep { return image }
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 255, count: w * h * 4)
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let drawn: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: srgb,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        func luma(_ k: Int) -> Int { (Int(px[k]) * 299 + Int(px[k + 1]) * 587 + Int(px[k + 2]) * 114) / 1000 }
        switch mode {
        case .grayscale, .blackWhite:
            var g = [UInt8](repeating: 255, count: w * h)
            var t = 256
            if case .blackWhite(let th) = mode { t = min(max(th, 1), 255) }
            for i in 0..<(w * h) {
                let l = luma(i * 4)
                g[i] = t > 255 ? UInt8(l) : (l < t ? 0 : 255)
            }
            return grayImage(g, w: w, h: h)
        case .invert:
            for i in stride(from: 0, to: w * h * 4, by: 4) { px[i] = 255 - px[i]; px[i + 1] = 255 - px[i + 1]; px[i + 2] = 255 - px[i + 2] }
        case .adjust(let b, let c, let s):
            let bb = min(max(b, -1), 1) * 255, cc = min(max(c, 0), 4), ss = min(max(s, 0), 4)
            var lut = [UInt8](repeating: 0, count: 256)
            for v in 0..<256 { lut[v] = UInt8(min(max((Double(v) - 127.5) * cc + 127.5 + bb, 0), 255).rounded()) }
            for i in stride(from: 0, to: w * h * 4, by: 4) {
                let l = Double(luma(i))
                for ch in 0..<3 {
                    let v = min(max(l + (Double(px[i + ch]) - l) * ss, 0), 255)
                    px[i + ch] = lut[Int(v.rounded())]
                }
            }
        case .keep:
            break
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: srgb,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static func grayImage(_ g: [UInt8], w: Int, h: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(g) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Plan that replaces the chosen pages with recoloured images plus their text layer. Pending redaction marks are
    /// refused (the hidden content would end up in the image).
    static func colorPlan(_ doc: PDFDocument, _ o: ColorOptions) throws -> ColorResult {
        try checkReadable(doc)
        let list = try indices(o.pages, in: doc)
        try refusePendingRedactions(doc, pages: list)
        guard !list.isEmpty else { throw Failure.nothingToDo }
        guard o.dpi >= 36, o.dpi <= 600 else { throw Failure.invalid(String(localized: "The resolution must be 36–600 dpi.")) }
        if case .blackWhite(let t) = o.mode, !(1...255).contains(t) { throw Failure.invalid(String(localized: "The threshold must be 1–255.")) }
        let sources = list.compactMap { doc.page(at: $0) }
        guard sources.count == list.count else { throw Failure.unreadable }
        var ocr: [Int] = [], texts: [Int] = []
        let bw: Bool = { if case .blackWhite = o.mode { return true }; return false }()
        var failed = false
        let out = try build(count: sources.count, size: { PageGeometry.displaySize(sources[$0]) }) { k, ctx in
            let page = sources[k]
            let size = PageGeometry.displaySize(page)
            guard let r = rgbRaster(page, dpi: o.dpi, maxPixels: min(max(o.maxPixels, 100_000), 100_000_000), annotations: o.burnAnnotations),
                  let img = recolor(r.image, o.mode) else { failed = true; return }
            ctx.interpolationQuality = .high
            // Two-level images stay lossless (JPEG would add grey fringes); the rest is JPEG-compressed.
            ctx.draw(bw ? img : PageGeometry.jpegBacked(img, quality: min(max(o.jpegQuality, 0.1), 1)), in: CGRect(origin: .zero, size: size))
            guard o.textLayer != .none else { return }
            var lines = textLines(page)
            if lines.isEmpty, o.textLayer == .keepOrOCR {
                lines = OCR.recognize(r.image, pageSize: size, fast: r.image.width * r.image.height > AutoOCR.fastAbovePixels)
                if !lines.isEmpty { ocr.append(list[k]) }
            }
            if !lines.isEmpty { texts.append(list[k]); OCR.drawInvisibleText(lines, in: ctx) }
        }
        guard !failed else { throw Failure.unreadable }
        var pairs: [(old: PDFPage, new: PDFPage)] = []
        for (k, old) in sources.enumerated() {
            guard let new = out.page(at: k) else { throw Failure.unreadable }
            copyAnnotations(from: old, to: new) { a in !o.burnAnnotations || a.type == "Link" }
            pairs.append((old, new))
        }
        return ColorResult(plan: swapPlan(doc, pairs), ocrPages: ocr, textPages: texts)
    }

    /// Recoloured (or rasterised) copy of `doc`.
    static func recolor(_ doc: PDFDocument, _ o: ColorOptions) throws -> (document: PDFDocument, ocrPages: [Int], textPages: [Int]) {
        var r: ColorResult?
        let d = try applied(doc) { let x = try colorPlan($0, o); r = x; return x.plan }
        return (d, r?.ocrPages ?? [], r?.textPages ?? [])
    }

    /// Quick preview: the page rendered small and recoloured (no OCR).
    static func previewColor(_ doc: PDFDocument, page: Int, _ mode: ColorOptions.Mode, maxSide: CGFloat = 320) -> NSImage? {
        guard let p = doc.page(at: page) else { return nil }
        let s = PageGeometry.displaySize(p)
        let dpi = 72 * maxSide / max(s.width, s.height, 1)
        guard let r = rgbRaster(p, dpi: dpi, maxPixels: 1_000_000, annotations: false), let img = recolor(r.image, mode) else { return nil }
        return NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))
    }

    // MARK: Shared page swapping

    /// Copies annotations that pass `keep` onto a same-size display-space page (form fields, links included).
    static func copyAnnotations(from old: PDFPage, to new: PDFPage, keep: (PDFAnnotation) -> Bool) {
        for a in old.annotations where keep(a) {
            guard let c = a.copy() as? PDFAnnotation else { continue }
            c.bounds = PageGeometry.toDisplay(a.bounds, on: old)
            new.addAnnotation(c)
        }
    }

    /// Plan that swaps each old page for its new one in place (outline entries and links follow).
    static func swapPlan(_ doc: PDFDocument, _ pairs: [(old: PDFPage, new: PDFPage)]) -> Plan {
        var swap = [ObjectIdentifier: PDFPage]()
        for p in pairs { swap[ObjectIdentifier(p.old)] = p.new }
        let order = pages(of: doc).map { swap[ObjectIdentifier($0)] ?? $0 }
        return Plan(order: order, moves: pairs.map { ($0.old, $0.new) }, changed: pairs.count)
    }
}
