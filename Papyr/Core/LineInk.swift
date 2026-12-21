import AppKit
import PDFKit

/// Where a line of text really sits: baseline and letter height read from the rendered ink. The boxes PDFKit reports come
/// from font metrics (or from the invisible text of a scan) and can hang into the next line.
struct LineBand {
    /// Box around the line in line space (baseline runs left to right): full letter height, never into the next line.
    var rect: CGRect
    var baseline: CGFloat
    /// Height of the letters without ascenders (x-height, or capital height for capitals).
    var body: CGFloat
    /// Line space -> page space.
    var angle: Int
    var pageRect: CGRect { rect.applying(LineFitter.rotation(angle)) }
    /// Corners in page space as the reader sees them: top left, top right, bottom left, bottom right.
    var corners: [CGPoint] {
        let t = LineFitter.rotation(angle)
        return [CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
                CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY)].map { $0.applying(t) }
    }
}

enum LineInk {
    /// Bands of every line of a selection, one entry per line and page.
    static func bands(of selection: PDFSelection) -> [(page: PDFPage, band: LineBand)] {
        lines(of: selection).map { ($0.page, $0.band) }
    }

    /// The bands together with PDFKit's own line boxes, grown over accents that stand out of them (both in line space).
    static func lines(of selection: PDFSelection) -> [(page: PDFPage, band: LineBand, box: CGRect)] {
        var lines: [(page: PDFPage, rect: CGRect, angle: Int, size: CGFloat)] = []
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let b = line.bounds(for: page)
                guard b.width > 0.5, b.height > 0.5 else { continue }
                // too short to tell the direction by itself: the page's own reading direction, or the line around it
                let angle = direction(line, on: page)
                lines.append((page, b.applying(LineFitter.rotation(angle).inverted()), angle, FontMatcher.style(of: line)?.font.pointSize ?? 0))
            }
        }
        var rasters: [String: Raster] = [:], current: PDFPage?
        return lines.map { l in
            if current !== l.page { rasters = [:]; current = l.page }       // one page picture at a time
            let key = "\(ObjectIdentifier(l.page).hashValue)/\(l.angle)"
            if rasters[key] == nil {
                let all = lines.filter { $0.page === l.page && $0.angle == l.angle }.reduce(CGRect.null) { $0.union($1.rect.insetBy(dx: -1, dy: -$1.rect.height)) }
                rasters[key] = Raster(page: l.page, rect: all, angle: l.angle)
            }
            return (l.page, band(l.rect, size: l.size, angle: l.angle, in: rasters[key]), whole(l.rect, in: rasters[key]))
        }
    }

    private static func direction(_ sel: PDFSelection, on page: PDFPage) -> Int {
        if (sel.string ?? "").filter({ !$0.isWhitespace }).count > 1 { return LineFitter.direction(sel, on: page) }
        let b = sel.bounds(for: page)
        guard let line = page.selectionForLine(at: CGPoint(x: b.midX, y: b.midY)) else { return page.rotation }
        return LineFitter.direction(line, on: page)
    }

    /// Greyscale pixels of a page region in line space.
    final class Raster {
        let rect: CGRect, scale: CGFloat, w: Int, h: Int
        private let lum: [UInt8]

        init?(page: PDFPage, rect: CGRect, angle: Int) {
            let scale = min(3, 3000 / max(rect.width, rect.height, 1))
            guard !rect.isNull, let r = PageSampler.raster(page: page, rect: rect, scale: scale, transform: LineFitter.rotation(angle)) else { return nil }
            self.rect = rect; self.scale = scale; w = r.w; h = r.h
            var l = [UInt8](repeating: 0, count: r.w * r.h)
            for i in l.indices { l[i] = UInt8(min(255, (Int(r.data[i * 4]) * 299 + Int(r.data[i * 4 + 1]) * 587 + Int(r.data[i * 4 + 2]) * 114) / 1000)) }
            lum = l
        }

        func row(_ y: CGFloat) -> Int { Int((rect.maxY - y) * scale) }
        func y(_ row: Int) -> CGFloat { rect.maxY - CGFloat(row) / scale }

        /// Inked pixels per row between two x positions; rows that are ruled across count as empty.
        func profile(_ x0: CGFloat, _ x1: CGFloat, rows: Range<Int>) -> [Int] {
            let a = max(Int((x0 - rect.minX) * scale), 0), b = min(Int((x1 - rect.minX) * scale), w)
            guard b > a else { return [] }
            var hist = [Int](repeating: 0, count: 256)
            for r in rows { for x in a..<b { hist[Int(lum[r * w + x])] += 1 } }
            // paper = the most common shade (a small window, scans are noisy)
            var paper = 255, best = -1
            for v in 0..<256 { let n = hist[max(v - 6, 0)...min(v + 6, 255)].reduce(0, +); if n >= best { best = n; paper = v } }
            return rows.map { r in
                var n = 0
                for x in a..<b where abs(Int(lum[r * w + x]) - paper) > 70 { n += 1 }
                return n > (b - a) * 9 / 10 ? 0 : n
            }
        }
    }

    /// The box plus the ink right above and below it that is not clearly part of the neighbouring line.
    private static func whole(_ box: CGRect, in raster: Raster?) -> CGRect {
        guard let raster else { return box }
        let reach = box.height * 0.22
        /// Rows from the box outwards; returns how many of them still belong to the line.
        func extra(_ p: [Int]) -> Int {
            guard let last = p.lastIndex(where: { $0 > 0 }) else { return 0 }
            if last < p.count - 1 { return last + 1 }                       // ends inside the window: all of it is ours
            guard let gap = p.lastIndex(of: 0) else { return p.count }      // no gap to the neighbour: rather too much
            return (p[..<gap].lastIndex { $0 > 0 } ?? -1) + 1
        }
        let top = min(max(raster.row(box.maxY), 0), raster.h), bottom = min(max(raster.row(box.minY), 0), raster.h)
        let above = min(max(raster.row(box.maxY + reach), 0), top)..<top, below = bottom..<max(min(raster.row(box.minY - reach), raster.h), bottom)
        let up = extra(raster.profile(box.minX, box.maxX, rows: above).reversed()), down = extra(raster.profile(box.minX, box.maxX, rows: below))
        return CGRect(x: box.minX, y: box.minY - CGFloat(down) / raster.scale, width: box.width, height: box.height + CGFloat(up + down) / raster.scale)
    }

    private static func band(_ box: CGRect, size: CGFloat, angle: Int, in raster: Raster?) -> LineBand {
        let plain = LineBand(rect: box, baseline: box.minY + box.height * 0.22, body: box.height * 0.45, angle: angle)
        guard let raster else { return plain }
        let top = max(raster.row(box.maxY + box.height * 0.3), 0), bottom = min(raster.row(box.minY - box.height * 0.45), raster.h)
        guard bottom - top > 6 else { return plain }
        let p = raster.profile(box.minX, box.maxX, rows: top..<bottom)
        guard let most = p.max(), most > 1 else { return plain }

        // Runs of dense rows = the letter bodies; the one nearest to the middle of the box is this line.
        var runs: [Range<Int>] = [], start: Int?
        for i in 0...p.count {
            let dense = i < p.count && p[i] * 100 >= most * 28
            if dense, start == nil { start = i }
            if !dense, let s = start {
                if let last = runs.last, s - last.upperBound <= max(1, Int(raster.scale * 0.7)) { runs[runs.count - 1] = last.lowerBound..<i } else { runs.append(s..<i) }
                start = nil
            }
        }
        let middle = raster.row(box.midY) - top, minimum = max(Int(box.height * raster.scale * 0.15), 3)
        func distance(_ r: Range<Int>) -> Int { r.contains(middle) ? 0 : min(abs(r.lowerBound - middle), abs(r.upperBound - middle)) }
        guard let run = runs.filter({ $0.count >= minimum }).min(by: { distance($0) < distance($1) }) else { return plain }

        // The baseline is the sharpest drop of ink in the lower part (descenders go on below it), the letter top the
        // sharpest rise in the upper part.
        func at(_ i: Int) -> Int { p.indices.contains(i) ? p[i] : 0 }
        let half = run.lowerBound + run.count * 45 / 100
        var base = run.upperBound, drop = Int.min
        for i in half...run.upperBound { let d = at(i - 2) + at(i - 1) - at(i) - at(i + 1); if d > drop { drop = d; base = i } }
        var head = run.lowerBound, rise = Int.min
        for i in run.lowerBound...max(run.lowerBound, min(half, base - minimum)) { let d = at(i) + at(i + 1) - at(i - 1) - at(i - 2); if d > rise { rise = d; head = i } }
        let baseline = raster.y(top + base), body = raster.y(top + head) - baseline
        guard body > 1.5, body < box.height * 1.3 else { return plain }

        // Em size: the font's when it fits the measured letters, else from the letters themselves.
        let em = size > body * 1.2 && size < body * 2.6 ? size : body * 1.9
        // Ascenders and descenders as far as there is ink, at most to where the next line may start.
        var hi = head, lo = base
        while hi > 0, raster.y(top + hi) < baseline + em * 0.95, at(hi - 1) > 0 { hi -= 1 }
        while lo < p.count, raster.y(top + lo) > baseline - em * 0.3, at(lo) > 0 { lo += 1 }
        let maxY = max(raster.y(top + hi), baseline + body), minY = min(raster.y(top + lo), baseline)
        return LineBand(rect: CGRect(x: box.minX, y: minY, width: box.width, height: maxY - minY), baseline: baseline, body: body, angle: angle)
    }
}
