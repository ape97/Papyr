import Foundation
import PDFKit

/// PDFKit (macOS 27) serializes an outline only as it was loaded: a new outline root, added or removed entries and
/// changed targets never reach the bytes. `data(_:)` serializes the document and, when the written outline differs
/// from the one in memory, appends the in-memory outline as an incremental update (new outline objects + catalog),
/// then lets PDFKit rewrite the result once so the file has one clean cross-reference table again (a loaded
/// outline is passed through unchanged). Check boxes and radio buttons are repaired on the way (CheckboxRepair).
enum OutlineWriter {
    /// Bytes of `doc` with its current outline. Same as `dataRepresentation(options:)` when nothing is lost.
    static func data(_ doc: PDFDocument, options: [PDFDocumentWriteOption: Any] = [:]) -> Data? {
        CheckboxRepair.remember(doc)
        let toggles = CheckboxRepair.snapshot(doc)
        let first = options.isEmpty ? doc.dataRepresentation() : doc.dataRepresentation(options: options)
        CheckboxRepair.restore(toggles)
        guard var data = first else { return nil }
        if options.isEmpty { data = keepingAttributes(of: doc, in: data) }
        data = CheckboxRepair.data(data, in: doc, toggles)
        let want = signature(doc)
        guard let written = PDFDocument(data: data), !written.isLocked, signature(written) != want else { return data }
        guard let patched = append(doc, to: data), let back = PDFDocument(data: patched) else { return data }
        if let clean = back.dataRepresentation(), let check = PDFDocument(data: clean), signature(check) == want { return clean }
        return signature(back) == want ? patched : data
    }

    /// PDFKit drops newly set title, author … when the loaded file had no Info dictionary. Its own output has one, so a
    /// second pass keeps them.
    private static func keepingAttributes(of doc: PDFDocument, in data: Data) -> Data {
        let keys: [PDFDocumentAttribute] = [.titleAttribute, .authorAttribute, .subjectAttribute, .keywordsAttribute, .creatorAttribute]
        let wanted = doc.documentAttributes ?? [:]
        let set = keys.filter { wanted[$0] != nil }
        guard !set.isEmpty, let written = PDFDocument(data: data), !written.isLocked,
              set.contains(where: { written.documentAttributes?[$0] == nil }) else { return data }
        written.documentAttributes = wanted
        return written.dataRepresentation() ?? data
    }

    /// Depth-first (level, title, page index, open, url) of the outline; empty without one.
    static func signature(_ doc: PDFDocument) -> [String] {
        var out: [String] = []
        func walk(_ o: PDFOutline, _ level: Int) {
            for i in 0..<o.numberOfChildren {
                guard let c = o.child(at: i), out.count < 50_000 else { continue }
                let d = (c.action as? PDFActionGoTo)?.destination ?? c.destination
                let page = d?.page.map { doc.index(for: $0) } ?? -1
                let y = d.map { Int(($0.point.y.isFinite && abs($0.point.y) < 1e6 ? $0.point.y : -1).rounded()) } ?? -1
                out.append("\(level)|\(c.label ?? "")|\(page)|\(y)|\(c.isOpen && c.numberOfChildren > 0)|\((c.action as? PDFActionURL)?.url?.absoluteString ?? "")")
                if level < 64 { walk(c, level + 1) }
            }
        }
        if let r = doc.outlineRoot { walk(r, 0) }
        return out
    }

    // MARK: Incremental update

    private struct Item { var title: String; var dest: (page: Int, x: CGFloat, y: CGFloat)?; var url: String?; var open: Bool; var children: [Item] }

    private static func items(_ doc: PDFDocument) -> [Item] {
        func make(_ o: PDFOutline, depth: Int) -> [Item] {
            (0..<o.numberOfChildren).compactMap { i in
                guard let c = o.child(at: i) else { return nil }
                var it = Item(title: c.label ?? "", dest: nil, url: nil, open: c.isOpen, children: depth < 64 ? make(c, depth: depth + 1) : [])
                let d = (c.action as? PDFActionGoTo)?.destination ?? c.destination
                if let d, let p = d.page, doc.index(for: p) != NSNotFound {
                    let ok: (CGFloat) -> Bool = { $0.isFinite && abs($0) < 1e6 }
                    let b = p.bounds(for: .mediaBox)
                    it.dest = (doc.index(for: p), ok(d.point.x) ? d.point.x : b.minX, ok(d.point.y) ? d.point.y : b.maxY)
                } else if let u = (c.action as? PDFActionURL)?.url {
                    it.url = u.absoluteString
                }
                return it
            }
        }
        return doc.outlineRoot.map { make($0, depth: 0) } ?? []
    }

    /// PDF text string: UTF-16BE with BOM, hex.
    static func pdfString(_ s: String) -> String {
        "<FEFF" + s.utf16.map { String(format: "%04X", $0) }.joined() + ">"
    }

    /// Literal ASCII string with escapes (URIs).
    static func literal(_ s: String) -> String {
        "(" + s.unicodeScalars.filter { $0.isASCII }.map { c -> String in
            switch c { case "(", ")", "\\": "\\" + String(c); default: String(c) }
        }.joined() + ")"
    }

    /// Object numbers of the pages, in order, from the classic file's page tree; nil when it cannot be read.
    private static func pageObjects(_ ns: NSString, objects: [Int: NSRange], root: Int) -> [Int]? {
        func body(_ n: Int) -> String? { objects[n].map { ns.substring(with: $0) } }
        func ref(_ s: String, _ key: String) -> Int? {
            guard let re = try? NSRegularExpression(pattern: "/\(key)\\s+(\\d+)\\s+\\d+\\s+R"),
                  let m = re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) else { return nil }
            return Int((s as NSString).substring(with: m.range(at: 1)))
        }
        guard let cat = body(root), let pages = ref(cat, "Pages") else { return nil }
        var out: [Int] = []
        var budget = 200_000
        func walk(_ n: Int, depth: Int) -> Bool {
            budget -= 1
            guard budget > 0, depth < 64, let b = body(n) else { return false }
            if b.range(of: #"/Type\s*/Pages\b"#, options: .regularExpression) != nil {
                guard let k = b.range(of: #"/Kids\s*\[([^\]]*)\]"#, options: .regularExpression) else { return false }
                let kids = String(b[k])
                guard let re = try? NSRegularExpression(pattern: #"(\d+)\s+\d+\s+R"#) else { return false }
                for m in re.matches(in: kids, range: NSRange(location: 0, length: (kids as NSString).length)) {
                    guard let c = Int((kids as NSString).substring(with: m.range(at: 1))), walk(c, depth: depth + 1) else { return false }
                }
                return true
            }
            out.append(n)
            return true
        }
        return walk(pages, depth: 0) ? out : nil
    }

    /// `data` + an incremental update carrying `doc`'s outline; nil when the file layout is not the classic one
    /// PDFKit writes (xref table, trailer, unencrypted) or the page tree does not match.
    static func append(_ doc: PDFDocument, to data: Data) -> Data? {
        guard data.count < 2_000_000_000, let text = String(data: data, encoding: .isoLatin1) else { return nil }
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        func last(_ pattern: String) -> NSTextCheckingResult? {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return nil }
            return re.matches(in: text, range: all).last
        }
        guard let sx = last(#"startxref\s+(\d+)\s+%%EOF"#), let prev = Int(ns.substring(with: sx.range(at: 1))),
              let tr = last(#"trailer\s*(<<.*?>>)\s*startxref"#) else { return nil }
        let trailer = ns.substring(with: tr.range(at: 1))
        guard !trailer.contains("/Encrypt"),
              let size = trailer.range(of: #"/Size\s+(\d+)"#, options: .regularExpression).flatMap({ Int(trailer[$0].split(whereSeparator: \.isWhitespace).last ?? "") }),
              let rootRange = trailer.range(of: #"/Root\s+\d+\s+\d+\s+R"#, options: .regularExpression) else { return nil }
        let rootParts = trailer[rootRange].split(whereSeparator: \.isWhitespace)
        guard rootParts.count == 4, let root = Int(rootParts[1]), let rootGen = Int(rootParts[2]) else { return nil }
        // Object bodies (the last definition wins, like an incremental reader).
        guard let objRe = try? NSRegularExpression(pattern: #"(?<![0-9])(\d+)\s+(\d+)\s+obj\b(.*?)\bendobj"#, options: [.dotMatchesLineSeparators]) else { return nil }
        var objects: [Int: NSRange] = [:]
        for m in objRe.matches(in: text, range: all) { if let n = Int(ns.substring(with: m.range(at: 1))) { objects[n] = m.range(at: 3) } }
        guard let pageObjs = pageObjects(ns, objects: objects, root: root), pageObjs.count == doc.pageCount,
              let catRange = objects[root] else { return nil }
        var catalog = ns.substring(with: catRange).trimmingCharacters(in: .whitespacesAndNewlines)
        guard catalog.hasPrefix("<<"), catalog.hasSuffix(">>") else { return nil }
        catalog = catalog.replacingOccurrences(of: #"/Outlines\s+\d+\s+\d+\s+R"#, with: "", options: .regularExpression)

        let tree = items(doc)
        var objs: [String] = []          // new objects, numbered from `size`
        var next = size
        func reserve() -> Int { defer { next += 1 }; return next }
        func visible(_ list: [Item]) -> Int { list.reduce(0) { $0 + 1 + ($1.open ? visible($1.children) : 0) } }
        var bodies: [Int: String] = [:]
        func emit(_ list: [Item], parent: Int) -> (first: Int, last: Int)? {
            guard !list.isEmpty else { return nil }
            let nums = list.map { _ in reserve() }
            for (k, it) in list.enumerated() {
                var d = "<< /Title \(pdfString(it.title)) /Parent \(parent) 0 R"
                if k > 0 { d += " /Prev \(nums[k - 1]) 0 R" }
                if k < list.count - 1 { d += " /Next \(nums[k + 1]) 0 R" }
                if let kids = emit(it.children, parent: nums[k]) {
                    let n = it.open ? visible(it.children) : -it.children.count
                    d += " /First \(kids.first) 0 R /Last \(kids.last) 0 R /Count \(n)"
                }
                if let t = it.dest {
                    d += String(format: " /Dest [%d 0 R /XYZ %.2f %.2f null]", pageObjs[t.page], Double(t.x), Double(t.y))
                } else if let u = it.url {
                    d += " /A << /S /URI /URI \(literal(u)) >>"
                }
                bodies[nums[k]] = d + " >>"
            }
            return (nums.first!, nums.last!)
        }
        var newCatalog = String(catalog.dropLast(2))
        if !tree.isEmpty {
            let rootObj = reserve()
            if let kids = emit(tree, parent: rootObj) {
                bodies[rootObj] = "<< /Type /Outlines /First \(kids.first) 0 R /Last \(kids.last) 0 R /Count \(visible(tree)) >>"
            }
            newCatalog += " /Outlines \(rootObj) 0 R"
        }
        newCatalog += " >>"
        objs = (size..<next).compactMap { bodies[$0] }
        guard objs.count == next - size else { return nil }

        var out = data
        if out.last != 0x0A { out.append(0x0A) }
        var offsets: [Int] = []
        func put(_ s: String) { out.append(contentsOf: Array(s.utf8)) }
        offsets.append(out.count)
        put("\(root) \(rootGen) obj\n\(newCatalog)\nendobj\n")
        for (k, b) in objs.enumerated() { offsets.append(out.count); put("\(size + k) 0 obj\n\(b)\nendobj\n") }
        let xref = out.count
        put("xref\n\(root) 1\n" + String(format: "%010d %05d n \n", offsets[0], rootGen))
        if !objs.isEmpty {
            put("\(size) \(objs.count)\n")
            for o in offsets.dropFirst() { put(String(format: "%010d 00000 n \n", o)) }
        }
        var t = "<< /Size \(next) /Root \(root) \(rootGen) R /Prev \(prev)"
        if let r = trailer.range(of: #"/Info\s+\d+\s+\d+\s+R"#, options: .regularExpression) { t += " " + trailer[r] }
        if let r = trailer.range(of: #"/ID\s*\[[^\]]*\]"#, options: .regularExpression) { t += " " + trailer[r] }
        put("trailer\n\(t) >>\nstartxref\n\(xref)\n%%EOF\n")
        return out
    }
}
