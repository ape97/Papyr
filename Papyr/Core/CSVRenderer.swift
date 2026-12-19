import AppKit
import PDFKit

/// CSV / TSV as a ruled table: header row (repeated on every page), fitted column widths, wrapped cells, pagination.
enum CSVRenderer {
    static let margin: CGFloat = 36
    static let pad: CGFloat = 4
    static let fontSize: CGFloat = 9
    static let maxColumn: CGFloat = 240
    static let minColumn: CGFloat = 36

    // MARK: Parsing

    static func decode(_ data: Data) -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let s = String(data: data, encoding: .utf16) { return s }
        var d = data
        if d.starts(with: [0xEF, 0xBB, 0xBF]) { d = d.dropFirst(3) }
        return String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) ?? String(decoding: d, as: UTF8.self)
    }

    /// Comma, semicolon or tab: whichever is most frequent in the first line outside quotes.
    static func detectDelimiter(_ text: String) -> Character {
        var counts: [Character: Int] = [",": 0, ";": 0, "\t": 0]
        var quoted = false
        for ch in text.prefix(4000) {
            if ch == "\"" { quoted.toggle() }
            else if !quoted, ch == "\n" || ch == "\r\n" || ch == "\r" { break }
            else if !quoted, counts[ch] != nil { counts[ch]! += 1 }
        }
        return counts.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }.flatMap { $0.value > 0 ? $0.key : nil } ?? ","
    }

    /// RFC 4180 style: quoted fields may hold delimiters, line breaks and doubled quotes.
    static func parse(_ text: String, delimiter: Character) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = [], field = ""
        var quoted = false, pending = false   // `pending`: a field or row has started
        var chars = text.makeIterator()
        var next = chars.next()
        func endField() { row.append(field); field = ""; pending = true }
        func endRow() { if pending || !row.isEmpty { endField(); rows.append(row) }; row = []; pending = false }
        while let ch = next {
            next = chars.next()
            if quoted {
                if ch == "\"" {
                    if next == "\"" { field.append("\""); next = chars.next() } else { quoted = false }
                } else { field.append(ch) }
            } else if ch == "\"" && field.isEmpty { quoted = true; pending = true }
            else if ch == delimiter { endField() }
            else if ch == "\n" || ch == "\r\n" || ch == "\r" { endRow() }
            else { field.append(ch); pending = true }
        }
        endRow()
        let width = rows.map(\.count).max() ?? 0
        return rows.map { $0 + Array(repeating: "", count: width - $0.count) }
    }

    // MARK: Layout

    private static func isNumber(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.count < 24 else { return false }
        return t.allSatisfy { "0123456789.,-+%€$ ".contains($0) } && t.contains { $0.isNumber }
    }

    private static func attributed(_ s: String, bold: Bool, right: Bool) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = right ? .right : .left
        style.lineBreakMode = .byWordWrapping
        let font = bold ? NSFont.boldSystemFont(ofSize: fontSize) : NSFont.systemFont(ofSize: fontSize)
        return NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: NSColor.black, .paragraphStyle: style])
    }

    private static func naturalWidth(_ s: String, bold: Bool) -> CGFloat {
        let font = bold ? NSFont.boldSystemFont(ofSize: fontSize) : NSFont.systemFont(ofSize: fontSize)
        return s.split(separator: "\n", omittingEmptySubsequences: false)
            .map { ceil(NSAttributedString(string: String($0), attributes: [.font: font]).size().width) }.max() ?? 0
    }

    /// Column widths that fit `available`: short columns keep their natural width, long ones share the rest.
    static func fit(_ natural: [CGFloat], into available: CGFloat) -> [CGFloat] {
        guard natural.reduce(0, +) > available else { return natural }
        var widths = natural
        var fixed = Set<Int>()
        var room = available
        while true {
            let open = widths.indices.filter { !fixed.contains($0) }
            guard !open.isEmpty else { break }
            let share = room / CGFloat(open.count)
            let small = open.filter { natural[$0] <= share }
            if small.isEmpty {
                let total = open.reduce(0) { $0 + natural[$1] }
                for i in open { widths[i] = max(room * natural[i] / total, minColumn) }
                break
            }
            for i in small { widths[i] = natural[i]; fixed.insert(i); room -= natural[i] }
        }
        return widths
    }

    static func document(from data: Data, delimiter: Character? = nil) throws -> PDFDocument {
        let text = decode(data)
        let rows = parse(text, delimiter: delimiter ?? detectDelimiter(text))
        guard let header = rows.first, !header.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let columns = header.count
        let natural = (0..<columns).map { c in
            min(max(rows.enumerated().map { naturalWidth($0.element[c], bold: $0.offset == 0) }.max() ?? 0, 12) + 2 * pad, maxColumn)
        }
        let total = natural.reduce(0, +)
        let portrait = CGSize(width: 595, height: 842)
        let pageSize = total > portrait.width - 2 * margin ? CGSize(width: 842, height: 595) : portrait
        let available = pageSize.width - 2 * margin
        // Far too wide even for a fitted landscape page: split the columns into bands, each printed on its own pages.
        var bands: [[Int]] = []
        if total > available * 1.6 {
            var band: [Int] = [], used: CGFloat = 0
            for c in 0..<columns {
                if !band.isEmpty, used + natural[c] > available { bands.append(band); band = []; used = 0 }
                band.append(c); used += natural[c]
            }
            bands.append(band)
        } else {
            bands = [Array(0..<columns)]
        }

        let out = NSMutableData()
        var box = CGRect(origin: .zero, size: pageSize)
        guard let consumer = CGDataConsumer(data: out as CFMutableData), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let bottom = margin
        for band in bands {
            let widths = fit(band.map { natural[$0] }, into: available)
            let textWidths = widths.map { max($0 - 2 * pad, 4) }
            func height(of row: [String], isHeader: Bool) -> CGFloat {
                var h: CGFloat = 0
                for (i, c) in band.enumerated() {
                    let setter = CTFramesetterCreateWithAttributedString(attributed(row[c], bold: isHeader, right: !isHeader && isNumber(row[c])))
                    let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil,
                                                                            CGSize(width: textWidths[i], height: .greatestFiniteMagnitude), nil)
                    h = max(h, ceil(size.height))
                }
                return min(max(h, fontSize + 3) + 2 * pad - 2, pageSize.height - 2 * margin - 20)
            }
            func draw(_ row: [String], top: CGFloat, height h: CGFloat, isHeader: Bool) {
                var x = margin
                if isHeader { ctx.setFillColor(NSColor(white: 0.9, alpha: 1).cgColor); ctx.fill(CGRect(x: margin, y: top - h, width: widths.reduce(0, +), height: h)) }
                ctx.setStrokeColor(NSColor(white: 0.55, alpha: 1).cgColor)
                ctx.setLineWidth(0.5)
                for (i, c) in band.enumerated() {
                    let cell = CGRect(x: x, y: top - h, width: widths[i], height: h)
                    ctx.stroke(cell)
                    let setter = CTFramesetterCreateWithAttributedString(attributed(row[c], bold: isHeader, right: !isHeader && isNumber(row[c])))
                    let path = CGPath(rect: cell.insetBy(dx: pad, dy: pad - 1), transform: nil)
                    ctx.saveGState()
                    ctx.clip(to: cell)
                    CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), path, nil), ctx)
                    ctx.restoreGState()
                    x += widths[i]
                }
            }
            let headerHeight = height(of: header, isHeader: true)
            var y = CGFloat.zero
            var started = false
            func newPage() {
                if started { ctx.endPDFPage() }
                ctx.beginPDFPage(nil); started = true
                y = pageSize.height - margin
                draw(header, top: y, height: headerHeight, isHeader: true)
                y -= headerHeight
            }
            newPage()
            for row in rows.dropFirst() {
                let h = height(of: row, isHeader: false)
                if y - h < bottom { newPage() }
                draw(row, top: y, height: h, isHeader: false)
                y -= h
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        guard let doc = PDFDocument(data: out as Data), doc.pageCount > 0 else { throw CocoaError(.fileReadCorruptFile) }
        return doc
    }
}
