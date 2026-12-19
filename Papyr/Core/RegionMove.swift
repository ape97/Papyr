import AppKit
import PDFKit

/// "Move Area": a marked page region becomes a picture stamp of what is shown there, over a patch in the sampled
/// paper colour at the old place. Like edited text, the original content stays in the file under the patch (copy,
/// search and accessibility still find it); Redact removes it for good. On non-plain backgrounds the patch is an
/// approximation (one colour).
enum RegionMove {
    /// Areas smaller than this (points, either side) are ignored as accidental clicks.
    static let minSide: CGFloat = 6
    /// Capture resolution: 4 pixels per point, long side capped.
    static let scale: CGFloat = 4
    static let maxSide: CGFloat = 4096

    enum Outcome {
        case tooSmall
        case empty
        case ready(cover: PDFAnnotation, stamp: ImageStampAnnotation)
    }

    /// Builds the patch and the stamp for `rect` (page space, clipped to the crop box); adds nothing to the page.
    static func make(page: PDFPage, rect: CGRect) -> Outcome {
        let r = rect.standardized.intersection(page.bounds(for: .cropBox))
        guard !r.isNull, r.width >= minSide, r.height >= minSide else { return .tooSmall }
        let paper = PageSampler.backgroundColor(page: page, rect: r)
        guard let shot = capture(page: page, rect: r) else { return .tooSmall }
        if isPlain(shot, paper: paper) { return .empty }
        let stamp = ImageStampAnnotation(image: PageGeometry.jpegBacked(shot.image, quality: 0.92), bounds: r)
        return .ready(cover: Annotate.cover(r.insetBy(dx: -0.5, dy: -0.5), color: paper), stamp: stamp)
    }

    /// Pixels of `rect` as the reader sees it (upright on rotated pages), annotations included. Pending redaction
    /// marks are hidden and their areas burned in black, as on every output path, so a marked word never reaches
    /// the stamp.
    static func capture(page: PDFPage, rect: CGRect) -> (image: CGImage, data: [UInt8], w: Int, h: Int)? {
        let d = PageGeometry.toDisplay(rect, on: page)
        let s = min(scale, maxSide / max(d.width, d.height, 1))
        let w = max(Int((d.width * s).rounded()), 1), h = max(Int((d.height * s).rounded()), 1)
        var data = [UInt8](repeating: 255, count: w * h * 4)
        let marks = Redactor.marks(on: page)
        let image: CGImage? = data.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.interpolationQuality = .high
            ctx.scaleBy(x: CGFloat(w) / d.width, y: CGFloat(h) / d.height)
            ctx.translateBy(x: -d.minX, y: -d.minY)
            let shown = marks.map(\.shouldDisplay)
            marks.forEach { $0.shouldDisplay = false }
            page.draw(with: .cropBox, to: ctx)          // crop-box origin at the context origin, rotation applied
            zip(marks, shown).forEach { $0.shouldDisplay = $1 }
            ctx.setFillColor(NSColor.black.cgColor)
            for m in marks { ctx.fill(PageGeometry.toDisplay(m.bounds, on: page).insetBy(dx: -0.5, dy: -0.5)) }
            return ctx.makeImage()
        }
        return image.map { ($0, data, w, h) }
    }

    /// Nothing but paper: (almost) every pixel within a small tolerance of the paper colour (light grey still counts).
    static func isPlain(_ shot: (image: CGImage, data: [UInt8], w: Int, h: Int), paper: NSColor) -> Bool {
        let c = paper.usingColorSpace(.sRGB) ?? .white
        let pr = Int(c.redComponent * 255), pg = Int(c.greenComponent * 255), pb = Int(c.blueComponent * 255)
        let n = shot.w * shot.h
        var off = 0
        for i in 0..<n {
            let o = i * 4
            if abs(Int(shot.data[o]) - pr) + abs(Int(shot.data[o + 1]) - pg) + abs(Int(shot.data[o + 2]) - pb) > 9 { off += 1 }
        }
        return off <= max(2, n / 2000)
    }
}
