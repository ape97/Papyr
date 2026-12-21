import AppKit
import PDFKit

/// Pixel helpers shared by the round-2 page tools (compare, deskew, colours): bounded renders of the page as the
/// reader sees it, in grey or RGBA, plus invisible text layers taken from a page's own text.
extension PageTools {
    /// 8-bit grey bitmap, row 0 = TOP of the page. `scale` = pixels per point actually used.
    struct GrayBitmap {
        var pixels: [UInt8]
        var width: Int
        var height: Int
        var scale: CGFloat
        subscript(x: Int, y: Int) -> UInt8 { pixels[y * width + x] }
    }

    /// Scale for `size` at `dpi`, reduced so the bitmap stays under `maxPixels`.
    static func rasterScale(_ size: CGSize, dpi: CGFloat, maxPixels: CGFloat) -> CGFloat {
        var s = dpi / 72
        if size.width * size.height * s * s > maxPixels { s = sqrt(maxPixels / max(size.width * size.height, 1)) }
        return s
    }

    /// The page (display space, white paper) in grey. `size` forces the bitmap's point size (compare two pages
    /// at one grid); default the page's own displayed size.
    static func grayRaster(_ page: PDFPage, dpi: CGFloat, maxPixels: CGFloat = 4_000_000, annotations: Bool = false,
                           size: CGSize? = nil) -> GrayBitmap? {
        let d = size ?? PageGeometry.displaySize(page)
        let s = rasterScale(d, dpi: dpi, maxPixels: maxPixels)
        let w = max(Int((d.width * s).rounded()), 1), h = max(Int((d.height * s).rounded()), 1)
        var px = [UInt8](repeating: 255, count: w * h)
        let ok: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.scaleBy(x: s, y: s)
            drawPage(page, in: ctx, annotations: annotations)
            return true
        }
        // CGContext memory starts at the top row, so row 0 is the top of the page.
        return ok ? GrayBitmap(pixels: px, width: w, height: h, scale: s) : nil
    }

    /// The page in sRGB at `dpi` (white paper), as a CGImage, plus the scale used.
    static func rgbRaster(_ page: PDFPage, dpi: CGFloat, maxPixels: CGFloat, annotations: Bool) -> (image: CGImage, scale: CGFloat)? {
        let d = PageGeometry.displaySize(page)
        let s = rasterScale(d, dpi: dpi, maxPixels: maxPixels)
        let w = max(Int((d.width * s).rounded()), 1), h = max(Int((d.height * s).rounded()), 1)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: s, y: s)
        drawPage(page, in: ctx, annotations: annotations)
        guard let img = ctx.makeImage() else { return nil }
        return (img, s)
    }

    /// The page's own text as lines in display space (for an invisible text layer on a rebuilt page).
    static func textLines(_ page: PDFPage) -> [OCRLine] {
        let n = page.numberOfCharacters
        guard n > 0, let all = page.selection(for: NSRange(location: 0, length: n)) else { return [] }
        return all.selectionsByLine().compactMap { sel in
            guard let t = sel.string?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            let r = PageGeometry.toDisplay(sel.bounds(for: page), on: page)
            guard r.width > 0.5, r.height > 0.5 else { return nil }
            return OCRLine(text: t, rect: r, words: words(of: sel, on: page))
        }
    }

    /// The words of one line at their own places (display space).
    private static func words(of line: PDFSelection, on page: PDFPage) -> [OCRLine.Word] {
        guard line.numberOfTextRanges(on: page) == 1 else { return [] }
        let range = line.range(at: 0, on: page)
        guard let all = page.string as NSString?, range.location != NSNotFound, NSMaxRange(range) <= all.length else { return [] }
        let text = all.substring(with: range)
        var out: [OCRLine.Word] = []
        for r in OCR.wordRanges(text) {
            let n = NSRange(r, in: text)
            guard let sel = page.selection(for: NSRange(location: range.location + n.location, length: n.length)) else { return [] }
            let box = PageGeometry.toDisplay(sel.bounds(for: page), on: page)
            guard box.width > 0.2, box.height > 0.5 else { return [] }
            out.append(.init(text: String(text[r]), rect: box))
        }
        return out
    }

    /// Share of the page (media box) covered by images drawn directly in its content stream (0...1; form XObjects
    /// and inline images are not followed). A scan is one image over (nearly) the whole page.
    static func imageCoverage(_ page: PDFPage) -> CGFloat {
        guard let ref = page.pageRef else { return 0 }
        final class State {
            var ctm: [CGAffineTransform] = [.identity]
            var area: CGFloat = 0
            var ops = 0
        }
        let state = State()
        guard let table = CGPDFOperatorTableCreate() else { return 0 }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in
            let s = Unmanaged<State>.fromOpaque(info!).takeUnretainedValue()
            if s.ctm.count < 256 { s.ctm.append(s.ctm.last!) }
        }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in
            let s = Unmanaged<State>.fromOpaque(info!).takeUnretainedValue()
            if s.ctm.count > 1 { s.ctm.removeLast() }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            let s = Unmanaged<State>.fromOpaque(info!).takeUnretainedValue()
            var v = [CGPDFReal](repeating: 0, count: 6)
            for k in (0..<6).reversed() { guard CGPDFScannerPopNumber(scanner, &v[k]) else { return } }
            let m = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
            s.ctm[s.ctm.count - 1] = m.concatenating(s.ctm.last!)
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            let s = Unmanaged<State>.fromOpaque(info!).takeUnretainedValue()
            s.ops += 1
            var name: UnsafePointer<CChar>?
            guard s.ops < 10_000, CGPDFScannerPopName(scanner, &name), let name,
                  let obj = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "XObject", name) else { return }
            var stream: CGPDFStreamRef?
            var sub: UnsafePointer<CChar>?
            guard CGPDFObjectGetValue(obj, .stream, &stream), let stream, let d = CGPDFStreamGetDictionary(stream),
                  CGPDFDictionaryGetName(d, "Subtype", &sub), let sub, String(cString: sub) == "Image" else { return }
            let r = CGRect(x: 0, y: 0, width: 1, height: 1).applying(s.ctm.last!)
            s.area += abs(r.width * r.height)
        }
        let cs = CGPDFContentStreamCreateWithPage(ref)
        let info = Unmanaged.passUnretained(state).toOpaque()
        let scanner = CGPDFScannerCreate(cs, table, info)
        _ = CGPDFScannerScan(scanner)
        withExtendedLifetime(state) {}
        let box = ref.getBoxRect(.mediaBox)
        return min(state.area / max(box.width * box.height, 1), 1)
    }

    /// Non-link, non-popup annotations or form fields on the page (what flatten and rasterize would burn in).
    static func hasBurnable(_ page: PDFPage) -> Bool {
        page.annotations.contains { $0.type != "Link" && $0.type != "Popup" }
    }
}
