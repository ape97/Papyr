import AppKit
import PDFKit

/// Bookmarks (outline) as a value tree: read, edit with pure functions (insert, rename, delete, move, indent, outdent),
/// write back (PDFFile.applyOutline = one undo step), and heading candidates detected from font size and weight.
extension PageTools {
    struct OutlineEntry: Equatable {
        var title: String
        /// 0-based target page; nil = no page target (URL entry or a plain group).
        var page: Int?
        /// Target height on the page in display space (points from the bottom); nil = top of the page.
        var top: CGFloat?
        /// Children shown expanded.
        var open = false
        /// Web link instead of a page target.
        var url: String?
        var children: [OutlineEntry] = []

        init(title: String, page: Int? = nil, top: CGFloat? = nil, open: Bool = false, url: String? = nil, children: [OutlineEntry] = []) {
            self.title = title; self.page = page; self.top = top; self.open = open; self.url = url; self.children = children
        }

        var count: Int { 1 + children.reduce(0) { $0 + $1.count } }
    }

    /// Flat view of the tree (list UIs): depth-first order with the nesting level.
    struct OutlineRow: Equatable {
        var title: String
        var page: Int?
        var level: Int
        var open: Bool
    }

    /// Index path into the tree: [2, 0] = first child of the third top-level entry.
    typealias OutlinePath = [Int]

    // MARK: Read

    static func outline(of doc: PDFDocument) -> [OutlineEntry] {
        guard let root = doc.outlineRoot else { return [] }
        func entry(_ o: PDFOutline, depth: Int) -> OutlineEntry {
            var e = OutlineEntry(title: o.label ?? "", open: o.isOpen)
            let dest = (o.action as? PDFActionGoTo)?.destination ?? o.destination
            if let d = dest, let p = d.page {
                let i = doc.index(for: p)
                if i != NSNotFound {
                    e.page = i
                    let pt = d.point
                    // Rotated pages: display height depends on x too, so map the whole point.
                    if pt.x.isFinite, pt.y.isFinite, abs(pt.x) < 1e6, abs(pt.y) < 1e6 { e.top = pt.applying(displayTransform(p)).y }
                }
            } else if let u = o.action as? PDFActionURL {
                e.url = u.url?.absoluteString
            }
            if depth < 64 { e.children = (0..<o.numberOfChildren).compactMap { o.child(at: $0).map { entry($0, depth: depth + 1) } } }
            return e
        }
        return (0..<root.numberOfChildren).compactMap { root.child(at: $0).map { entry($0, depth: 0) } }
    }

    static func rows(_ tree: [OutlineEntry]) -> [OutlineRow] {
        var out: [OutlineRow] = []
        func walk(_ list: [OutlineEntry], _ level: Int) {
            for e in list { out.append(OutlineRow(title: e.title, page: e.page, level: level, open: e.open)); walk(e.children, level + 1) }
        }
        walk(tree, 0)
        return out
    }

    /// Tree from flat rows; the first row has level 0 and a level may grow by at most 1 per row.
    static func tree(_ rows: [OutlineRow]) throws -> [OutlineEntry] {
        var root = OutlineEntry(title: "")
        var path: [Int] = []   // path of the last inserted entry
        for (k, r) in rows.enumerated() {
            guard r.level >= 0, r.level <= path.count else {
                throw Failure.invalid(String(localized: "Bookmark \(k + 1) is nested deeper than the one before it allows."))
            }
            let parent = Array(path.prefix(r.level))
            let siblings = entry(root, at: parent)?.children.count ?? 0
            root = inserting(root, OutlineEntry(title: r.title, page: r.page, open: r.open), at: parent + [siblings])
            path = parent + [siblings]
        }
        return root.children
    }

    // MARK: Edit (pure)

    private static func entry(_ e: OutlineEntry, at path: OutlinePath) -> OutlineEntry? {
        guard let f = path.first else { return e }
        guard e.children.indices.contains(f) else { return nil }
        return entry(e.children[f], at: Array(path.dropFirst()))
    }

    private static func inserting(_ e: OutlineEntry, _ new: OutlineEntry, at path: OutlinePath) -> OutlineEntry {
        var e = e
        guard let f = path.first else { return e }
        if path.count == 1 { e.children.insert(new, at: min(max(f, 0), e.children.count)); return e }
        guard e.children.indices.contains(f) else { return e }
        e.children[f] = inserting(e.children[f], new, at: Array(path.dropFirst()))
        return e
    }

    private static func removing(_ e: OutlineEntry, at path: OutlinePath) -> (OutlineEntry, OutlineEntry?) {
        var e = e
        guard let f = path.first, e.children.indices.contains(f) else { return (e, nil) }
        if path.count == 1 { let gone = e.children.remove(at: f); return (e, gone) }
        let (c, gone) = removing(e.children[f], at: Array(path.dropFirst()))
        e.children[f] = c
        return (e, gone)
    }

    private static func root(_ tree: [OutlineEntry]) -> OutlineEntry { OutlineEntry(title: "", children: tree) }

    static func outlineEntry(_ tree: [OutlineEntry], at path: OutlinePath) -> OutlineEntry? {
        path.isEmpty ? nil : entry(root(tree), at: path)
    }

    /// Inserts `new` at `path` (the last index may equal the sibling count = append).
    static func outlineInsert(_ tree: [OutlineEntry], _ new: OutlineEntry, at path: OutlinePath) throws -> [OutlineEntry] {
        guard let last = path.last, last >= 0, let parent = entry(root(tree), at: Array(path.dropLast())), last <= parent.children.count else {
            throw Failure.invalid(String(localized: "There is no such place in the bookmarks."))
        }
        return inserting(root(tree), new, at: path).children
    }

    static func outlineRename(_ tree: [OutlineEntry], at path: OutlinePath, to title: String) throws -> [OutlineEntry] {
        try outlineUpdate(tree, at: path) { $0.title = title }
    }

    /// Changes one entry in place (title, page, open state...).
    static func outlineUpdate(_ tree: [OutlineEntry], at path: OutlinePath, _ change: (inout OutlineEntry) -> Void) throws -> [OutlineEntry] {
        guard var e = outlineEntry(tree, at: path) else { throw Failure.invalid(String(localized: "There is no such bookmark.")) }
        change(&e)
        let (r, _) = removing(root(tree), at: path)
        return inserting(r, e, at: path).children
    }

    /// Removes the entry and its children.
    static func outlineDelete(_ tree: [OutlineEntry], at path: OutlinePath) throws -> [OutlineEntry] {
        let (r, gone) = removing(root(tree), at: path)
        guard gone != nil else { throw Failure.invalid(String(localized: "There is no such bookmark.")) }
        return r.children
    }

    /// Moves an entry (with its children) to `to`, a path in the tree as it is BEFORE the move.
    static func outlineMove(_ tree: [OutlineEntry], from: OutlinePath, to: OutlinePath) throws -> [OutlineEntry] {
        guard let e = outlineEntry(tree, at: from), !to.isEmpty else { throw Failure.invalid(String(localized: "There is no such bookmark.")) }
        guard !(to.count > from.count && Array(to.prefix(from.count)) == from) else {
            throw Failure.invalid(String(localized: "A bookmark cannot move into itself."))
        }
        _ = try outlineInsert(tree, e, at: to)   // validates the target
        var target = to
        // Removing `from` shifts later siblings on the target's path one up.
        let k = from.count - 1
        if target.count > k, Array(target.prefix(k)) == Array(from.prefix(k)), target[k] > from[k] { target[k] -= 1 }
        let (r, _) = removing(root(tree), at: from)
        return try outlineInsert(r.children, e, at: target)
    }

    /// The entry becomes the last child of its previous sibling. Returns the tree and the entry's new path.
    static func outlineIndent(_ tree: [OutlineEntry], at path: OutlinePath) throws -> (tree: [OutlineEntry], path: OutlinePath) {
        guard let last = path.last, last > 0, outlineEntry(tree, at: path) != nil else {
            throw Failure.invalid(String(localized: "Only a bookmark with one above it on the same level can be indented."))
        }
        let prev = Array(path.dropLast()) + [last - 1]
        let n = outlineEntry(tree, at: prev)?.children.count ?? 0
        let t = try outlineMove(tree, from: path, to: prev + [n])
        return (t, prev + [n])
    }

    /// The entry moves out of its parent and follows it. Returns the tree and the entry's new path.
    static func outlineOutdent(_ tree: [OutlineEntry], at path: OutlinePath) throws -> (tree: [OutlineEntry], path: OutlinePath) {
        guard path.count >= 2, outlineEntry(tree, at: path) != nil else {
            throw Failure.invalid(String(localized: "A top-level bookmark cannot be outdented."))
        }
        let parent = Array(path.dropLast())
        let to = Array(parent.dropLast()) + [parent.last! + 1]
        return (try outlineMove(tree, from: path, to: to), to)
    }

    // MARK: Write

    /// PDFKit outline for `tree` (an empty root for an empty tree: PDFKit ignores a nil root on a document that
    /// was loaded with one). Page indices are checked.
    static func makeOutline(_ tree: [OutlineEntry], for doc: PDFDocument) throws -> PDFOutline {
        var total = 0
        func make(_ e: OutlineEntry, depth: Int) throws -> PDFOutline {
            total += 1
            guard depth < 32 else { throw Failure.invalid(String(localized: "Bookmarks are nested more than 32 levels deep.")) }
            guard total <= 20_000 else { throw Failure.invalid(String(localized: "More than 20,000 bookmarks.")) }
            let o = PDFOutline()
            o.label = e.title
            if let i = e.page {
                guard let p = doc.page(at: i), i >= 0 else { throw Failure.invalid(String(localized: "Bookmark “\(e.title)” points to page \(i + 1), which does not exist.")) }
                let size = PageGeometry.displaySize(p)
                let y = min(max(e.top ?? size.height, 0), size.height)
                o.destination = PDFDestination(page: p, at: CGPoint(x: 0, y: y).applying(displayTransform(p).inverted()))
            } else if let s = e.url, let u = URL(string: s), ["http", "https", "mailto"].contains(u.scheme?.lowercased() ?? "") {
                o.action = PDFActionURL(url: u)
            }
            for c in e.children { o.insertChild(try make(c, depth: depth + 1), at: o.numberOfChildren) }
            o.isOpen = e.open && !e.children.isEmpty
            return o
        }
        let root = PDFOutline()
        for e in tree { root.insertChild(try make(e, depth: 0), at: root.numberOfChildren) }
        return root
    }

    /// Replaces the outline of `doc` (no undo; see PDFFile.applyOutline).
    static func setOutline(_ doc: PDFDocument, _ tree: [OutlineEntry]) throws {
        try checkReadable(doc)
        doc.outlineRoot = try makeOutline(tree, for: doc)
    }

    // MARK: Headings

    struct HeadingCandidate: Equatable {
        var title: String
        var page: Int
        /// Top of the line, display space.
        var top: CGFloat
        /// 0 = biggest heading style.
        var level: Int
        var fontSize: CGFloat
        var bold: Bool
    }

    private struct StyledLine { var text: String; var page: Int; var top: CGFloat; var size: CGFloat; var bold: Bool; var chars: Int }

    static func isBold(_ f: NSFont) -> Bool {
        if f.fontDescriptor.symbolicTraits.contains(.bold) { return true }
        let n = f.fontName.lowercased()
        return ["bold", "black", "heavy", "semibold", "demi"].contains { n.contains($0) }
    }

    /// Lines with their dominant font size and weight (text runs that carry no font are skipped).
    private static func styledLines(_ page: PDFPage, index: Int) -> [StyledLine] {
        let n = page.numberOfCharacters
        // One attributed string per page (per-line attributedString calls are slow and log noise).
        guard n > 0, let all = page.selection(for: NSRange(location: 0, length: n)), let full = page.attributedString else { return [] }
        return all.selectionsByLine().compactMap { sel in
            guard sel.numberOfTextRanges(on: page) > 0 else { return nil }
            let r0 = sel.range(at: 0, on: page)
            guard r0.location != NSNotFound, NSMaxRange(r0) <= full.length else { return nil }
            let a = full.attributedSubstring(from: r0)
            let text = a.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            var sizes: [CGFloat: Int] = [:]
            var boldChars = 0, chars = 0
            a.enumerateAttribute(.font, in: NSRange(location: 0, length: a.length)) { v, r, _ in
                guard let f = v as? NSFont else { return }
                let visible = (a.string as NSString).substring(with: r).filter { !$0.isWhitespace }.count
                guard visible > 0 else { return }
                sizes[(f.pointSize * 2).rounded() / 2, default: 0] += visible
                chars += visible
                if isBold(f) { boldChars += visible }
            }
            guard chars > 0, let size = sizes.max(by: { $0.value < $1.value })?.key else { return nil }
            let r = PageGeometry.toDisplay(sel.bounds(for: page), on: page)
            return StyledLine(text: text, page: index, top: r.maxY, size: size, bold: boldChars * 10 >= chars * 8, chars: chars)
        }
    }

    /// Lines that look like headings: clearly larger than the body text (or bold at body size, short, no full stop),
    /// short, not repeated on many pages (running headers). Up to 4 levels by style. Candidates only: nothing is applied.
    static func headingCandidates(_ doc: PDFDocument, pages: [Int]? = nil, maxPages: Int = 500, limit: Int = 500) throws -> [HeadingCandidate] {
        try checkReadable(doc)
        let list = Array(try indices(pages, in: doc).prefix(maxPages))
        var lines: [StyledLine] = []
        for i in list { autoreleasepool { if let p = doc.page(at: i) { lines += styledLines(p, index: i) } } }
        var sizes: [CGFloat: Int] = [:]
        for l in lines { sizes[l.size, default: 0] += l.chars }
        guard let body = sizes.max(by: { $0.value < $1.value })?.key else { return [] }
        var seenOn: [String: Set<Int>] = [:]
        for l in lines { seenOn[l.text.lowercased(), default: []].insert(l.page) }
        let running = max(3, list.count * 3 / 10)
        let picked = lines.filter { l in
            let words = l.text.split(whereSeparator: \.isWhitespace).count
            guard l.text.count >= 2, l.text.count <= 120, words <= 15, l.text.contains(where: \.isLetter) else { return false }
            guard (seenOn[l.text.lowercased()]?.count ?? 0) < running else { return false }
            if l.size >= body * 1.15 + 0.5 { return true }
            return l.bold && l.size >= body - 0.1 && words <= 10 && !l.text.hasSuffix(".") && !l.text.hasSuffix(",")
        }
        struct Style: Hashable { var size: CGFloat; var bold: Bool }
        let styles = Set(picked.map { Style(size: $0.size, bold: $0.bold) }).sorted { $0.size != $1.size ? $0.size > $1.size : ($0.bold && !$1.bold) }
        let level = Dictionary(uniqueKeysWithValues: styles.enumerated().map { ($1, min($0, 3)) })
        return picked.prefix(limit).map {
            HeadingCandidate(title: $0.text, page: $0.page, top: $0.top, level: level[Style(size: $0.size, bold: $0.bold)] ?? 3, fontSize: $0.size, bold: $0.bold)
        }
    }

    /// Outline tree from candidates (document order); levels are clamped so each entry nests at most one deeper.
    static func outline(from candidates: [HeadingCandidate]) -> [OutlineEntry] {
        var rows: [OutlineRow] = []
        var tops: [CGFloat] = []
        var last = -1
        for c in candidates.sorted(by: { $0.page != $1.page ? $0.page < $1.page : $0.top > $1.top }) {
            let lv = min(c.level, last + 1)
            rows.append(OutlineRow(title: c.title, page: c.page, level: max(lv, 0), open: false))
            tops.append(c.top)
            last = max(lv, 0)
        }
        guard var t = try? tree(rows) else { return [] }
        // tree(rows) keeps no positions: put the line tops back in depth-first order.
        var k = 0
        func fill(_ list: inout [OutlineEntry]) {
            for j in list.indices { list[j].top = tops[k]; k += 1; fill(&list[j].children) }
        }
        fill(&t)
        return t
    }
}
