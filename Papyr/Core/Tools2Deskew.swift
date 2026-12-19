import AppKit
import PDFKit

/// Straighten scanned pages: the skew is estimated with a projection profile on a downscaled render (the angle at
/// which the rows of dark pixels line up best), then the page content is redrawn rotated about the page centre on
/// white paper, same page size. The content stays as it was (scan image data, any text layer): an OCR text layer
/// rotates along with the image, so it keeps covering the words it was recognised from.
extension PageTools {
    struct DeskewOptions {
        var pages: [Int]?
        /// Smaller skews are left alone (degrees).
        var minAngle: CGFloat = 0.1
        /// Search range ± (degrees, at most 15).
        var maxAngle: CGFloat = 15
        /// Pages whose estimate is less certain are skipped (0...1).
        var minConfidence: Double = 0.25
        /// Only pages that are mostly one image (scans: images cover at least half the page); others are skipped.
        var onlyScans = true
        /// Analysis resolution.
        var dpi: CGFloat = 100

        init(pages: [Int]? = nil, minAngle: CGFloat = 0.1, maxAngle: CGFloat = 15, minConfidence: Double = 0.25, onlyScans: Bool = true, dpi: CGFloat = 100) {
            self.pages = pages; self.minAngle = minAngle; self.maxAngle = maxAngle; self.minConfidence = minConfidence
            self.onlyScans = onlyScans; self.dpi = dpi
        }
    }

    struct DeskewEstimate: Equatable {
        enum Skip: String { case noImage = "no_image", empty, lowConfidence = "low_confidence", straight }
        var page: Int
        /// Degrees the content is turned counter-clockwise; the fix turns it back by the same amount.
        var angle: CGFloat
        /// 0...1: how much the best angle stands out from the others.
        var confidence: Double
        /// Why the page is not changed; nil = it will be straightened.
        var skip: Skip?
    }

    /// Projection-profile score of dark points for each angle (degrees).
    private static func profileScores(_ xs: [Float], _ ys: [Float], angles: [CGFloat], span: Int) -> [Double] {
        var bins = [Int32](repeating: 0, count: span)
        let half = Float(span / 2)
        return angles.map { a in
            let t = Float(a) * .pi / 180
            let s = sin(t), c = cos(t)
            for k in bins.indices { bins[k] = 0 }
            for k in xs.indices {
                let v = Int(-xs[k] * s + ys[k] * c + half)
                if v >= 0 && v < span { bins[v] += 1 }
            }
            return bins.reduce(0.0) { $0 + Double($1) * Double($1) }
        }
    }

    /// Skew of the page content (degrees, counter-clockwise) and a confidence; nil when the page has too little ink.
    static func estimateSkew(_ page: PDFPage, dpi: CGFloat = 100, maxAngle: CGFloat = 15) -> (angle: CGFloat, confidence: Double)? {
        guard let g = grayRaster(page, dpi: dpi, maxPixels: 2_500_000) else { return nil }
        let w = g.width, h = g.height
        // Dark pixels (adaptive: below the midpoint of the page's mean and black, at most 140).
        var sum = 0
        for v in g.pixels { sum += Int(v) }
        let cut = UInt8(min(140, (sum / max(w * h, 1)) / 2 + 20))
        var dark = 0
        for v in g.pixels where v < cut { dark += 1 }
        guard dark >= 300 else { return nil }
        let step = max(1, Int((Double(dark) / 150_000).rounded(.up)))
        var xs: [Float] = [], ys: [Float] = []
        xs.reserveCapacity(dark / step + 1); ys.reserveCapacity(dark / step + 1)
        var k = 0
        let cx = Float(w) / 2, cy = Float(h) / 2
        for y in 0..<h {
            let row = y * w
            for x in 0..<w where g.pixels[row + x] < cut {
                if k % step == 0 { xs.append(Float(x) - cx); ys.append(cy - Float(y)) }
                k += 1
            }
        }
        let span = Int((hypot(Double(w), Double(h))).rounded(.up)) + 4
        let range = min(max(maxAngle, 0.5), 15)
        let coarse = stride(from: -range, through: range, by: 0.5).map { $0 }
        let cs = profileScores(xs, ys, angles: coarse, span: span)
        guard let bi = cs.indices.max(by: { cs[$0] < cs[$1] }), cs[bi] > 0 else { return nil }
        let fine = stride(from: coarse[bi] - 0.5, through: coarse[bi] + 0.5, by: 0.05).map { $0 }
        let fs = profileScores(xs, ys, angles: fine, span: span)
        guard let fi = fs.indices.max(by: { fs[$0] < fs[$1] }) else { return nil }
        let best = fs[fi]
        let median = cs.sorted()[cs.count / 2]
        var conf = max(0, min(1, (best - median) / best))
        if abs(fine[fi]) >= range - 0.05 { conf *= 0.5 }   // at the edge of the range: the true angle may lie beyond
        return (fine[fi], conf)
    }

    /// Per-page angle and confidence (for a preview list), without changing anything.
    static func deskewEstimates(_ doc: PDFDocument, _ o: DeskewOptions = DeskewOptions()) throws -> [DeskewEstimate] {
        try checkReadable(doc)
        return try indices(o.pages, in: doc).map { i in
            autoreleasepool {
                guard let page = doc.page(at: i) else { return DeskewEstimate(page: i, angle: 0, confidence: 0, skip: .empty) }
                if o.onlyScans, imageCoverage(page) < 0.5 {
                    return DeskewEstimate(page: i, angle: 0, confidence: 0, skip: .noImage)
                }
                guard let e = estimateSkew(page, dpi: min(max(o.dpi, 36), 200), maxAngle: o.maxAngle) else {
                    return DeskewEstimate(page: i, angle: 0, confidence: 0, skip: .empty)
                }
                let a = (e.angle * 100).rounded() / 100
                let skip: DeskewEstimate.Skip? = e.confidence < o.minConfidence ? .lowConfidence : abs(a) < max(o.minAngle, 0.01) ? .straight : nil
                return DeskewEstimate(page: i, angle: a, confidence: (e.confidence * 1000).rounded() / 1000, skip: skip)
            }
        }
    }

    /// Display space -> display space: turns the content by `-angle` degrees about the page centre.
    static func straighten(_ angle: CGFloat, size: CGSize) -> CGAffineTransform {
        CGAffineTransform(translationX: -size.width / 2, y: -size.height / 2)
            .concatenating(CGAffineTransform(rotationAngle: -angle * .pi / 180))
            .concatenating(CGAffineTransform(translationX: size.width / 2, y: size.height / 2))
    }

    /// Plan for the pages whose estimate has no skip reason. `estimates` from deskewEstimates (a UI may have edited
    /// the angles); computed when nil.
    static func deskewPlan(_ doc: PDFDocument, _ o: DeskewOptions = DeskewOptions(), estimates: [DeskewEstimate]? = nil) throws -> (plan: Plan, estimates: [DeskewEstimate]) {
        let est = try estimates ?? deskewEstimates(doc, o)
        let items: [Rebuild] = est.compactMap { e in
            guard e.skip == nil, abs(e.angle) <= 45, let page = doc.page(at: e.page) else { return nil }
            let size = PageGeometry.displaySize(page)
            return Rebuild(source: e.page, size: size, place: straighten(e.angle, size: size), clip: CGRect(origin: .zero, size: size), background: .white)
        }
        return (try plan(doc, items), est)
    }

    static func deskew(_ doc: PDFDocument, _ o: DeskewOptions = DeskewOptions()) throws -> (document: PDFDocument, estimates: [DeskewEstimate]) {
        var est: [DeskewEstimate] = []
        let d = try applied(doc) { let r = try deskewPlan($0, o); est = r.estimates; return r.plan }
        return (d, est)
    }

    static func previewDeskew(_ doc: PDFDocument, page: Int, angle: CGFloat, maxSide: CGFloat = 320) -> NSImage? {
        let e = DeskewEstimate(page: page, angle: angle, confidence: 1, skip: nil)
        return preview((try? deskewPlan(doc, estimates: [e]))?.plan, page: page, maxSide: maxSide)
    }
}
