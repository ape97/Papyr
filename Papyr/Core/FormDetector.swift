import AppKit
import PDFKit

enum FieldKind { case text, multiline, checkbox, comb, date, signature }
enum FieldSource { case widget, detected }

/// One place on a page where something has to be entered.
struct FormField {
    var rect: CGRect                 // page space
    var kind: FieldKind
    var label: String
    var detail: ContactKey?
    var source: FieldSource
    /// Text already stands in the field (or the box is ticked) in the page content itself.
    var filled = false
    var cells = 0                    // comb: number of boxes
    var textSize: CGFloat = 0        // typical text size of the page, 0 unknown
    var widget: PDFAnnotation?
    /// Stands in a part of the form about someone else: never filled automatically.
    var otherPerson = false
}

extension PageGeometry {
    /// Inverse of `toDisplay`: a rect of the upright, rotated page back into page space.
    static func fromDisplay(_ r: CGRect, on page: PDFPage) -> CGRect {
        r.applying(displayTransform(box: page.bounds(for: .cropBox), rotation: page.rotation).inverted())
    }

    /// Page space -> upright page space with origin zero.
    static func displayTransform(box b: CGRect, rotation: Int) -> CGAffineTransform {
        switch (rotation % 360 + 360) % 360 {
        case 90: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: -b.minY, ty: b.width + b.minX)
        case 180: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: b.width + b.minX, ty: b.height + b.minY)
        case 270: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: b.height + b.minY, ty: -b.minX)
        default: CGAffineTransform(translationX: -b.minX, y: -b.minY)
        }
    }
}

/// Finds form fields: real widgets, and on flat pages and scans the lines, boxes and check boxes of the page picture.
enum FormDetector {
    /// Everything read from PDFKit up front, so the analysis itself can run off the main thread.
    struct Input: @unchecked Sendable {
        var ref: CGPDFPage
        var box: CGRect
        var rotation: Int
        var words: [OCRLine]         // upright page space; empty for scans
        var widgets: [Widget]
        var occupied: [CGRect]       // upright: every widget, also read-only and hidden ones
    }

    struct Widget {
        var rect: CGRect             // upright page space
        var kind: FieldKind
        var names: [String]          // alternate name, field name
        var annotation: PDFAnnotation   // only handed back, never read off the main thread
        var bounds: CGRect              // page space
        var cells: Int
    }

    static func detect(_ page: PDFPage) -> [FormField] { input(page).map(analyze) ?? [] }

    // MARK: Reading the page

    static func input(_ page: PDFPage) -> Input? {
        guard let ref = page.pageRef else { return nil }
        let box = page.bounds(for: .cropBox)
        var widgets: [Widget] = [], occupied: [CGRect] = []
        for a in page.annotations where a.type == "Widget" {
            let rect = PageGeometry.toDisplay(a.bounds, on: page)
            if !rect.isEmpty { occupied.append(rect) }
            guard a.shouldDisplay, !a.isReadOnly else { continue }
            let kind: FieldKind
            switch a.widgetFieldType {
            case .button:
                if a.widgetControlType == .pushButtonControl { continue }
                kind = .checkbox
            case .signature: kind = .signature
            case .text: kind = a.hasComb && a.maximumLength > 0 ? .comb : a.isMultiline ? .multiline : .text
            default: kind = .text
            }
            let alternate = a.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/TU")) as? String
            let name = a.fieldName.map { $0.replacing(/([a-z])([A-Z])/, with: { "\($0.1) \($0.2)" }) }
            widgets.append(Widget(rect: rect, kind: kind, names: [alternate, name].compactMap { $0 },
                                  annotation: a, bounds: a.bounds, cells: kind == .comb ? a.maximumLength : 0))
        }
        return Input(ref: ref, box: box, rotation: page.rotation, words: words(page), widgets: widgets, occupied: occupied)
    }

    /// Words of the text layer with their boxes; fill characters ("____", "....") and box glyphs are dropped.
    private static func words(_ page: PDFPage) -> [OCRLine] {
        guard OCR.hasText(page), let string = page.string else { return [] }
        // Whole-word ranges drift against page.string (line breaks); one-character selections stay self-consistent.
        var glyphs: [(text: String, rect: CGRect)] = []
        for i in 0..<min((string as NSString).length, 8000) {
            guard let s = page.selection(for: NSRange(location: i, length: 1)), let t = s.string else { glyphs.append((" ", .zero)); continue }
            let r = PageGeometry.toDisplay(s.bounds(for: page), on: page)
            // a line break selects the letter before it once more
            glyphs.append(glyphs.last?.rect == r ? (" ", .zero) : (t, r))
        }
        func dot(_ i: Int) -> Bool { glyphs.indices.contains(i) && glyphs[i].text == "." }
        var out: [OCRLine] = [], word: OCRLine?, last = CGRect.zero
        func end() { if let w = word, w.text.contains(where: { $0.isLetter || $0.isNumber }) { out.append(w) }; word = nil }
        for (i, g) in glyphs.enumerated() {
            let leader = dot(i) && (dot(i - 1) && dot(i + 1) || dot(i - 1) && dot(i - 2) || dot(i + 1) && dot(i + 2))
            if leader || g.text.allSatisfy({ $0.isWhitespace || "_…□☐☒❏❑".contains($0) }) || g.rect.width <= 0 { end(); continue }
            let h = max(g.rect.height, last.height)
            if word != nil, abs(g.rect.midY - last.midY) > h * 0.6 || g.rect.minX - last.maxX > h * 0.6 || g.rect.maxX < last.minX { end() }
            if word == nil { word = OCRLine(text: g.text, rect: g.rect) }
            else { word!.text += g.text; word!.rect = word!.rect.union(g.rect) }
            last = g.rect
        }
        end()
        return out
    }

    /// Scans have no text layer: recognised lines, cut before their fill characters.
    private static func recognised(_ input: Input, size: CGSize) -> [OCRLine] {
        // Vision finds nothing at all on a sparse, noisy page below about 300 dpi
        guard let image = picture(input, size: size, scale: min(300 / 72, (30_000_000 / max(size.width * size.height, 1)).squareRoot()))?.makeImage() else { return [] }
        return OCR.recognize(image, pageSize: size).compactMap { line in
            var text = Substring(line.text), rect = line.rect
            let total = CGFloat(max(text.count, 1))
            while let c = text.first, "□☐☒❏|".contains(c) || text.hasPrefix("O ") || text.hasPrefix("0 ") {
                text = text.dropFirst().drop { $0 == " " }
                let cut = line.rect.width * (CGFloat(line.text.count - text.count) / total)
                rect = CGRect(x: line.rect.minX + cut, y: rect.minY, width: line.rect.width - cut, height: rect.height)
            }
            let before = text.count
            while let c = text.last, "_.… -".contains(c) { text = text.dropLast() }
            rect.size.width -= line.rect.width * CGFloat(before - text.count) / total
            guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
            return OCRLine(text: text.replacingOccurrences(of: "_", with: " "), rect: rect)
        }
    }

    /// Gray picture of the upright page.
    private static func picture(_ input: Input, size: CGSize, scale: CGFloat) -> CGContext? {
        let w = PageGeometry.pixels(size.width * scale), h = PageGeometry.pixels(size.height * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.concatenate(PageGeometry.displayTransform(box: input.box, rotation: input.rotation))
        ctx.drawPDFPage(input.ref)
        return ctx
    }

    // MARK: Picture

    /// Black-and-white page picture, row 0 at the bottom like page space.
    private struct Bitmap {
        let w: Int, h: Int
        let scale: CGFloat           // pixels per point
        let dark: [Bool]

        init?(_ input: Input, size: CGSize) {
            let s = min(170 / 72, (12_000_000 / max(size.width * size.height, 1)).squareRoot())
            guard let ctx = picture(input, size: size, scale: s) else { return nil }
            let w = ctx.width, h = ctx.height
            guard let data = ctx.data else { return nil }
            let p = data.bindMemory(to: UInt8.self, capacity: w * h)
            var dark = [Bool](repeating: false, count: w * h)
            for row in 0..<h {
                for x in 0..<w { dark[row * w + x] = p[(h - 1 - row) * w + x] < 190 }
            }
            self.w = w; self.h = h; self.scale = s; self.dark = dark
        }

        /// Share of dark pixels in a rect (points).
        func ink(_ r: CGRect) -> CGFloat {
            let x0 = max(Int(r.minX * scale), 0), x1 = min(Int(r.maxX * scale), w)
            let y0 = max(Int(r.minY * scale), 0), y1 = min(Int(r.maxY * scale), h)
            guard x1 > x0, y1 > y0 else { return 0 }
            var n = 0
            for y in y0..<y1 { for x in x0..<x1 where dark[y * w + x] { n += 1 } }
            return CGFloat(n) / CGFloat((x1 - x0) * (y1 - y0))
        }

        /// Thin straight strokes as rects in points. `gap`: largest hole bridged (dotted lines); vertical swaps the axes.
        func strokes(vertical: Bool, gap: CGFloat, minLength: CGFloat, coverage: CGFloat) -> [CGRect] {
            struct Cluster { var lo, hi, first, last, span, ink: Int }
            let lines = vertical ? w : h, length = vertical ? h : w
            let step = vertical ? w : 1, lineStep = vertical ? 1 : w
            let maxGap = max(Int(gap * scale), 1), minRun = Int(minLength * scale)
            var open: [Cluster] = [], done: [Cluster] = []
            for line in 0..<lines {
                var i = 0
                let base = line * lineStep
                while i < length {
                    guard dark[base + i * step] else { i += 1; continue }
                    var end = i, n = 1, j = i + 1
                    while j < length, j - end <= maxGap + 1 {
                        if dark[base + j * step] { end = j; n += 1 }
                        j += 1
                    }
                    let run = end - i + 1
                    if run >= minRun {
                        if let k = open.firstIndex(where: { line - $0.last <= 2 && i <= $0.hi + 2 && end >= $0.lo - 2 }) {
                            open[k].lo = min(open[k].lo, i); open[k].hi = max(open[k].hi, end)
                            open[k].last = line; open[k].span += run; open[k].ink += n
                        } else {
                            open.append(Cluster(lo: i, hi: end, first: line, last: line, span: run, ink: n))
                        }
                    }
                    i = end + 1
                }
                open.removeAll { if line - $0.last > 2 { done.append($0); return true }; return false }
            }
            return (done + open).compactMap { c in
                let len = CGFloat(c.hi - c.lo + 1), height = CGFloat(c.last - c.first + 1)
                let thickness = CGFloat(c.span) / len
                // text rows are tall and full; a skewed rule spreads over rows but stays thin
                guard thickness <= 3.2 * scale, height <= 3.5 * scale + len * 0.015, CGFloat(c.ink) / CGFloat(c.span) >= coverage else { return nil }
                let across = (CGFloat(c.first + c.last) / 2 + 0.5) / scale, from = CGFloat(c.lo) / scale, long = len / scale, t = height / scale
                return vertical ? CGRect(x: across - t / 2, y: from, width: t, height: long) : CGRect(x: from, y: across - t / 2, width: long, height: t)
            }
        }
    }

    // MARK: Analysis

    static func analyze(_ input: Input) -> [FormField] {
        let turned = input.rotation % 180 != 0
        let size = turned ? CGSize(width: input.box.height, height: input.box.width) : input.box.size
        guard let bmp = Bitmap(input, size: size) else { return [] }
        let words = input.words.isEmpty ? recognised(input, size: size) : input.words
        let heights = words.map(\.rect.height).sorted()
        let body = heights.isEmpty ? 11 : heights[heights.count / 2]

        let vertical = bmp.strokes(vertical: true, gap: 1, minLength: 6, coverage: 0.75)
        let solid = bmp.strokes(vertical: false, gap: 1, minLength: 6, coverage: 0.75)
        var rules = bmp.strokes(vertical: false, gap: 4, minLength: 26, coverage: 0.2)
        var text = segments(words, separators: vertical)
        // fill characters that stayed part of a recognised line
        for i in text.indices {
            for r in rules where input.words.isEmpty && text[i].rect.minX < r.minX - 4 && text[i].rect.maxX > r.minX + 8 && text[i].rect.maxX < r.maxX + 8 && abs(text[i].rect.minY - r.midY) < 4 {
                text[i].rect.size.width = r.minX - 1 - text[i].rect.minX
            }
        }

        let cells = cells(horizontal: solid, vertical: vertical)
        var found = boxes(cells, bmp: bmp, text: text, body: body)
        var widgetFields = input.widgets.map { w in
            let label = w.kind == .checkbox
                ? right(of: w.rect, text) ?? left(of: w.rect, text, others: [])
                : left(of: w.rect, text, others: input.widgets.map(\.rect)) ?? above(w.rect, text) ?? below(w.rect.minY, w.rect, text)
            var f = field(w.rect, w.kind, label?.text ?? "", .widget)
            // the visible label decides; a label naming someone else is not overruled by the field's internal name
            let words = ContactLabel.words(label?.text ?? "")
            if f.detail == nil, words.isEmpty || words.count > 9 && !ContactLabel.namesOther(words) {
                f.detail = w.names.lazy.compactMap(ContactLabel.match).first
                f.kind = kind(f.kind, f.detail, f.label)
            }
            if f.label.isEmpty { f.label = w.names.first ?? "" }
            f.widget = w.annotation
            f.cells = w.cells
            return f
        }

        // lines: not the edge of a box, not an underline, not a page-wide separator
        rules.removeAll { r in
            r.width > size.width * 0.86
                || vertical.contains { v in v.height >= 9 && v.midX > r.minX - 3 && v.midX < r.maxX + 3 && r.midY > v.minY - 2.5 && r.midY < v.maxY + 2.5 }
                // strokes running through letters: bars and serifs of a word
                || text.contains { t in r.midY > t.rect.minY + t.rect.height * 0.08 && r.midY < t.rect.maxY && min(t.rect.maxX, r.maxX) - max(t.rect.minX, r.minX) > r.width * 0.7 }
                || cells.contains { c in (abs(c.minY - r.midY) < 2.5 || abs(c.maxY - r.midY) < 2.5) && min(c.maxX, r.maxX) - max(c.minX, r.minX) > 5 }
        }
        rules.sort { abs($0.midY - $1.midY) > 3 ? $0.midY > $1.midY : $0.minX < $1.minX }
        var lineFields: [(rule: CGRect, field: FormField)] = []
        for r in rules {
            let y = r.midY
            let on = text.filter { $0.rect.minY > y - 6 && $0.rect.minY < y + 3 && min($0.rect.maxX, r.maxX) - max($0.rect.minX, r.minX) > 2 }
            let covered = on.reduce(0) { $0 + min($1.rect.maxX, r.maxX) - max($1.rect.minX, r.minX) }
            if covered > r.width * 0.55 { continue }                                   // underlined text, heading
            let row = text.filter { $0.rect.minY >= y - 1 && $0.rect.minY < y + 8 && $0.rect.midX > r.minX && $0.rect.midX < r.maxX }
            if row.count >= 2, row.contains(where: { $0.rect.minX < r.minX + 20 }) { continue }   // separator under a table row
            let beside = left(of: CGRect(x: r.minX, y: y, width: r.width, height: 14), text, others: rules.filter { $0 != r })
            let over = above(CGRect(x: r.minX, y: y - 14, width: r.width, height: 14), text, reach: 19)
            let under = below(y, r, text)
            var label = beside
            if label == nil {
                let gapUnder = under.map { y - $0.rect.maxY } ?? 99, gapOver = over.map { $0.rect.minY - y } ?? 99
                if let under, gapUnder <= 6, gapUnder < gapOver, under.rect.height < body * 0.95 || over == nil { label = under }
                else { label = over ?? under }
            }
            if let l = label, l.text.count > 60 || ContactLabel.words(l.text).count > 8 || l.rect.height > body * 1.45 { label = nil }
            var title = label?.text ?? ""
            if label == nil {
                // further writing lines under a labelled one
                guard let prev = lineFields.last(where: { abs($0.rule.minX - r.minX) < 5 && abs($0.rule.width - r.width) < 8
                    && $0.rule.midY - y > 8 && $0.rule.midY - y < 34 }) else { continue }
                title = prev.field.label
            }
            // room up to the text above
            var height: CGFloat = 17
            for s in text where s.rect.minY > y + 4 && s.rect.minX < r.maxX && s.rect.maxX > r.minX { height = min(height, s.rect.minY - y) }
            var f = field(CGRect(x: r.minX, y: y, width: r.width, height: max(height, 11)), .text, title, .detected)
            if label == nil { f.detail = nil; f.kind = .text }
            f.filled = on.contains { $0.rect.minX > r.minX + 3 }
            lineFields.append((r, f))
        }
        found += lineFields.map(\.field)

        widgetFields += found.filter { f in !input.occupied.contains { $0.insetBy(dx: -4, dy: -4).intersects(f.rect.insetBy(dx: 2, dy: 2)) } }
        var all = widgetFields
        // next to a first-name field a bare "Name" is the family name
        if all.contains(where: { $0.detail == .givenName }) {
            for i in all.indices where all[i].detail == .fullName && ["name", "nom"].contains(ContactLabel.words(all[i].label).joined(separator: " ")) {
                all[i].detail = .familyName
            }
        }
        markOtherSections(&all, text: text, body: body)
        // reading order, then back into page space
        all.sort { abs($0.rect.midY - $1.rect.midY) > 8 ? $0.rect.midY > $1.rect.midY : $0.rect.minX < $1.rect.minX }
        let back = PageGeometry.displayTransform(box: input.box, rotation: input.rotation).inverted()
        return all.map { f in
            var f = f
            f.rect = input.widgets.first { $0.annotation === f.widget }?.bounds ?? f.rect.applying(back)
            f.textSize = heights.isEmpty ? 0 : body / 1.17
            return f
        }
    }

    /// Marks the fields under a heading about someone else ("Angaben zum Kind", "Employer") up to the next heading.
    /// A heading is a short run of text that labels no field. When in doubt the section goes on.
    private static func markOtherSections(_ fields: inout [FormField], text: [OCRLine], body: CGFloat) {
        var headings: [(y: CGFloat, other: Bool)] = []       // top to bottom
        var size: CGFloat = 0                                // of the heading whose foreign section is open, 0: none
        for t in text.sorted(by: { $0.rect.midY > $1.rect.midY }) {
            let words = ContactLabel.words(t.text)
            let big = t.rect.height > body * 1.15, long = words.count > 6
            // a longer one only when it looks like a heading ("Angaben zum Kind, für das Kindergeld beantragt wird")
            guard !words.isEmpty, !long || words.count <= 15 && (big || ContactLabel.opensSection([words[0]])) else { continue }
            let other = ContactLabel.namesOther(words)
            // only a heading of the same rank that clearly starts something new closes the section, no plain sentence
            // ("Ihre Angaben sind freiwillig.")
            let sentence = !big && (long || t.text.hasSuffix("."))
            guard other || size > 0 && !sentence && t.rect.height >= size * 0.85 && (big || ContactLabel.opensSection(words)) else { continue }
            let label = clean(t.text)
            if fields.contains(where: { $0.rect.insetBy(dx: -4, dy: -3).intersects(t.rect) || $0.label == label && abs($0.rect.midY - t.rect.midY) < 45 }) { continue }
            headings.append((t.rect.minY, other))
            size = other ? t.rect.height : 0
        }
        for i in fields.indices { fields[i].otherPerson = headings.last { $0.y >= fields[i].rect.midY }?.other == true }
    }

    private static func clean(_ label: String) -> String { label.trimmingCharacters(in: CharacterSet(charactersIn: " :*_.\t")) }

    private static func kind(_ kind: FieldKind, _ detail: ContactKey?, _ label: String) -> FieldKind {
        guard kind == .text else { return kind }
        let w = ContactLabel.words(label)
        // "Date of signature" asks for the date, "Date, signature" is one line for both
        if detail == .today, !label.contains(where: { ",/&|".contains($0) }), w.contains("unterschriftsdatum") || w.contains(where: { ["of", "der"].contains($0) }) || w.last == "date" && w.count > 1 { return .date }
        if w.contains(where: { $0.hasPrefix("unterschrift") || $0.hasPrefix("signatur") }) { return .signature }
        if detail == .birthday || detail == .today || detail == .placeDate || w.contains(where: { $0 == "date" || $0.hasSuffix("datum") }) { return .date }
        return .text
    }

    private static func field(_ rect: CGRect, _ base: FieldKind, _ label: String, _ source: FieldSource) -> FormField {
        let label = clean(label)
        let detail = base == .checkbox || base == .signature ? nil : ContactLabel.match(label)
        let k = kind(base, detail, label)
        return FormField(rect: rect, kind: k, label: label, detail: k == .signature ? nil : detail, source: source)
    }

    /// Words joined into runs of text; a wide space or a vertical stroke ends a run.
    private static func segments(_ words: [OCRLine], separators: [CGRect]) -> [OCRLine] {
        var rows: [[OCRLine]] = []
        for w in words.sorted(by: { $0.rect.midY > $1.rect.midY }) {
            if let first = rows.last?.first, abs(first.rect.midY - w.rect.midY) < min(first.rect.height, w.rect.height) * 0.5 { rows[rows.count - 1].append(w) }
            else { rows.append([w]) }
        }
        var out: [OCRLine] = []
        for row in rows {
            var run: OCRLine?
            for w in row.sorted(by: { $0.rect.minX < $1.rect.minX }) {
                if var r = run, w.rect.minX - r.rect.maxX < r.rect.height * 0.9,
                   !separators.contains(where: { $0.midX > r.rect.maxX - 1 && $0.midX < w.rect.minX + 1 && $0.height > w.rect.height && $0.minY < w.rect.midY && $0.maxY > w.rect.midY }) {
                    r.text += " " + w.text
                    r.rect = r.rect.union(w.rect)
                    run = r
                } else {
                    if let r = run { out.append(r) }
                    run = w
                }
            }
            if let r = run { out.append(r) }
        }
        return out
    }

    // MARK: Labels

    private static func left(of r: CGRect, _ text: [OCRLine], others: [CGRect]) -> OCRLine? {
        let hit = text.filter { $0.rect.midY > r.minY - 3 && $0.rect.midY < max(r.maxY, r.minY + 14) && $0.rect.maxX <= r.minX + 6 && r.minX - $0.rect.maxX <= 220 }
            .max { $0.rect.maxX < $1.rect.maxX }
        guard let hit else { return nil }
        // another field between label and this one owns the label
        let taken = others.contains { $0.minX >= hit.rect.maxX - 4 && $0.maxX <= r.minX + 2 && $0.minY < hit.rect.maxY + 3 && $0.maxY > hit.rect.minY - 3 }
        return taken ? nil : hit
    }

    private static func right(of r: CGRect, _ text: [OCRLine]) -> OCRLine? {
        text.filter { $0.rect.midY > r.minY - 4 && $0.rect.midY < r.maxY + 4 && $0.rect.minX >= r.maxX - 4 && $0.rect.minX - r.maxX <= 30 }
            .min { $0.rect.minX < $1.rect.minX }
    }

    private static func above(_ r: CGRect, _ text: [OCRLine], reach: CGFloat = 10) -> OCRLine? {
        text.filter { $0.rect.minY - r.minY > 2.5 && $0.rect.minY - r.maxY < reach && $0.rect.minX > r.minX - 30
            && $0.rect.minX < r.minX + max(30, r.width * 0.5) && $0.rect.maxX > r.minX }
            .min { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) }
    }

    /// Small print under a line at height `y`.
    private static func below(_ y: CGFloat, _ r: CGRect, _ text: [OCRLine]) -> OCRLine? {
        text.filter { y - $0.rect.maxY > -2 && y - $0.rect.maxY <= 9 && $0.rect.minX < r.maxX - 4 && $0.rect.maxX > r.minX + 4 }
            .min { (-$0.rect.maxY, $0.rect.minX) < (-$1.rect.maxY, $1.rect.minX) }
    }

    // MARK: Boxes

    /// Rectangles closed by strokes on all four sides with nothing dividing them.
    private static func cells(horizontal: [CGRect], vertical: [CGRect]) -> [CGRect] {
        let h = horizontal.sorted { $0.midY > $1.midY }
        var out: [CGRect] = []
        for (i, top) in h.enumerated() {
            for bottom in h[(i + 1)...] {
                let height = top.midY - bottom.midY
                if height > 260 { break }
                let lo = max(top.minX, bottom.minX) - 3, hi = min(top.maxX, bottom.maxX) + 3
                guard height >= 6, hi - lo > 12 else { continue }
                var xs: [CGFloat] = []
                for v in vertical.filter({ $0.midX >= lo && $0.midX <= hi && $0.minY <= bottom.midY + 3 && $0.maxY >= top.midY - 3 }).sorted(by: { $0.midX < $1.midX })
                where xs.last.map({ v.midX - $0 > 3 }) ?? true { xs.append(v.midX) }
                guard xs.count > 1 else { continue }
                for (a, b) in zip(xs, xs.dropFirst()) where b - a >= 6 {
                    let cell = CGRect(x: a, y: bottom.midY, width: b - a, height: height)
                    let divided = h.contains { $0.midY > cell.minY + 3 && $0.midY < cell.maxY - 3 && min($0.maxX, cell.maxX) - max($0.minX, cell.minX) > cell.width * 0.8 }
                    if !divided, !out.contains(where: { abs($0.minX - a) < 3 && abs($0.minY - cell.minY) < 3 && abs($0.width - cell.width) < 4 }) { out.append(cell) }
                }
                if out.count > 2000 { return out }
            }
        }
        return out
    }

    /// Comb boxes, check boxes and empty table cells.
    private static func boxes(_ cells: [CGRect], bmp: Bitmap, text: [OCRLine], body: CGFloat) -> [FormField] {
        var out: [FormField] = []
        var used = Set<Int>()
        func inside(_ c: CGRect) -> [OCRLine] { text.filter { c.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) } }
        func empty(_ c: CGRect, _ limit: CGFloat = 0.012) -> Bool { bmp.ink(c.insetBy(dx: 2, dy: 2)) < limit }

        // comb: a run of equal narrow boxes sharing their sides
        let narrow = cells.indices.filter { cells[$0].width <= 26 && cells[$0].height <= 30 && cells[$0].height >= 9 }
            .sorted { abs(cells[$0].minY - cells[$1].minY) > 2 ? cells[$0].minY > cells[$1].minY : cells[$0].minX < cells[$1].minX }
        var runs: [[Int]] = []
        for i in narrow {
            if let j = runs.last?.last, abs(cells[i].minY - cells[j].minY) <= 2, abs(cells[i].height - cells[j].height) <= 3,
               abs(cells[i].minX - cells[j].maxX) < 2.5, abs(cells[i].width - cells[j].width) < 3 { runs[runs.count - 1].append(i) }
            else { runs.append([i]) }
        }
        for run in runs where run.count >= 3 && run.allSatisfy({ empty(cells[$0]) }) {
            let r = run.dropFirst().reduce(cells[run[0]]) { $0.union(cells[$1]) }
            guard let label = left(of: r, text, others: []) ?? above(r, text) ?? below(r.minY, r, text) else { continue }
            used.formUnion(run)
            var f = field(r, .comb, label.text, .detected)
            f.cells = run.count
            out.append(f)
        }

        for (i, c) in cells.enumerated() where !used.contains(i) {
            if c.width <= 20, c.height <= 20, c.width >= 6.5, c.width / c.height > 0.75, c.width / c.height < 1.33 {
                if inside(c).contains(where: { $0.text.count > 1 }) { continue }
                // the closed bowl of a letter, not a box
                // (a letter has its neighbours right next to it, a box has air)
                if text.contains(where: { $0.rect.contains(CGPoint(x: c.midX, y: c.midY)) && $0.rect.width > c.width + 3 }),
                   [c.minX - 2.5, c.maxX + 0.8].contains(where: { bmp.ink(CGRect(x: $0, y: c.minY, width: 1.7, height: c.height)) > 0.03 }) { continue }
                var f = field(c, .checkbox, (right(of: c, text) ?? left(of: c, text, others: []))?.text ?? "", .detected)
                f.filled = !empty(c, 0.04)
                out.append(f)
                continue
            }
            guard c.width >= 30, c.height >= 11, c.width < CGFloat(bmp.w) / bmp.scale * 0.96 else { continue }
            let content = inside(c)
            if content.isEmpty {
                guard empty(c) else { continue }
                let label = left(of: c, text, others: cells.filter { $0 != c && $0.width > 30 && inside($0).isEmpty }) ?? above(c, text)
                guard let label, label.text.count <= 60 else { continue }
                out.append(field(c, c.height >= 34 ? .multiline : .text, label.text, .detected))
                continue
            }
            let joined = content.sorted { $0.rect.midY == $1.rect.midY ? $0.rect.minX < $1.rect.minX : $0.rect.midY > $1.rect.midY }.map(\.text).joined(separator: " ")
            guard joined.count <= 40 else { continue }
            let asks = joined.hasSuffix(":") || ContactLabel.match(joined) != nil
            let bounds = content.dropFirst().reduce(content[0].rect) { $0.union($1.rect) }
            let free = CGRect(x: c.minX, y: c.minY, width: c.width, height: bounds.minY - c.minY)
            if c.height >= 20, free.height >= 11, bounds.minY > c.minY + c.height * 0.4, bounds.height <= body * 1.1,
               asks || bounds.height < body * 0.9, empty(free) {
                // label printed small in the top of the box
                out.append(field(free, free.height >= 34 ? .multiline : .text, joined, .detected))
                continue
            }
            let rest = CGRect(x: bounds.maxX + 3, y: c.minY, width: c.maxX - bounds.maxX - 3, height: c.height)
            if asks, c.height < 34, rest.width >= 60, empty(rest) { out.append(field(rest, .text, joined, .detected)) }
        }
        return out
    }
}
