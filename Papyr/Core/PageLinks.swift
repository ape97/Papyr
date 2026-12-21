import PDFKit

/// PDFKit ties outline entries and link targets to page objects: a swapped or copied page leaves them pointing at a
/// page that is no longer in the document (written as page 1). These helpers move them to the replacement page.
enum PageLinks {
    /// The same target on the page `map` returns (point and zoom kept); nil when the page is not mapped.
    static func moved(_ d: PDFDestination?, _ map: (PDFPage) -> PDFPage?) -> PDFDestination? {
        guard let d, let page = d.page, let to = map(page) else { return nil }
        let out = PDFDestination(page: to, at: d.point)
        out.zoom = d.zoom
        return out
    }

    /// Re-points every outline entry below `item` in place.
    static func retarget(outline item: PDFOutline?, _ map: (PDFPage) -> PDFPage?) {
        guard let item else { return }
        retarget(item: item, map)
        for i in 0..<item.numberOfChildren { retarget(outline: item.child(at: i), map) }
    }

    /// The pages the entries below `item` name, each once.
    static func targets(_ item: PDFOutline?) -> [PDFPage] {
        var seen = Set<ObjectIdentifier>(), out: [PDFPage] = []
        func walk(_ o: PDFOutline) {
            if let p = target(of: o)?.page, seen.insert(ObjectIdentifier(p)).inserted { out.append(p) }
            for i in 0..<o.numberOfChildren { if let c = o.child(at: i) { walk(c) } }
        }
        if let item { walk(item) }
        return out
    }

    /// Re-points link annotations in place.
    static func retarget(links: [PDFAnnotation], _ map: (PDFPage) -> PDFPage?) {
        for a in links {
            if let go = a.action as? PDFActionGoTo {
                if let d = moved(go.destination, map) { go.destination = d; a.action = go }
            } else if let d = moved(a.destination, map) {
                a.destination = d
            }
        }
    }

    /// Every outline entry and link annotation of a document, by target page. Built once per batch of swaps
    /// (O(links + outline)); a swap then touches only the entries that point at a swapped page.
    final class Index {
        private enum Hit { case outline(PDFOutline), link(PDFAnnotation) }
        private var hits: [ObjectIdentifier: [Hit]] = [:]

        init(_ doc: PDFDocument) {
            func walk(_ item: PDFOutline) {
                if let p = target(of: item)?.page { hits[ObjectIdentifier(p), default: []].append(.outline(item)) }
                for i in 0..<item.numberOfChildren { if let c = item.child(at: i) { walk(c) } }
            }
            if let root = doc.outlineRoot { walk(root) }
            for i in 0..<doc.pageCount { if let p = doc.page(at: i) { add(linksOn: p) } }
        }

        /// Indexes the links of a page that was not in the document when the index was built.
        func add(linksOn page: PDFPage) {
            for a in PageLinks.links(on: page) {
                if let p = PageLinks.target(of: a)?.page { hits[ObjectIdentifier(p), default: []].append(.link(a)) }
            }
        }

        /// Re-points the entries of every `from` page to its `to` page. Returns the number of entries moved. A page
        /// listed more than once goes to its first `to` (undo of an N-up sheet: links to the sheet go to its first page).
        @discardableResult
        func retarget(_ swaps: [(from: PDFPage, to: PDFPage)]) -> Int {
            var map = [ObjectIdentifier: PDFPage]()
            for s in swaps where s.from !== s.to && map[ObjectIdentifier(s.from)] == nil { map[ObjectIdentifier(s.from)] = s.to }
            let mapper: (PDFPage) -> PDFPage? = { map[ObjectIdentifier($0)] }
            var moved = 0
            for (key, to) in map {
                guard let list = hits.removeValue(forKey: key) else { continue }
                for hit in list {
                    switch hit {
                    case .outline(let o): PageLinks.retarget(item: o, mapper)
                    case .link(let a): PageLinks.retarget(links: [a], mapper)
                    }
                }
                hits[ObjectIdentifier(to), default: []].append(contentsOf: list)
                moved += list.count
            }
            return moved
        }
    }

    private static func target(of item: PDFOutline) -> PDFDestination? {
        (item.action as? PDFActionGoTo)?.destination ?? item.destination
    }

    private static func target(of a: PDFAnnotation) -> PDFDestination? {
        (a.action as? PDFActionGoTo)?.destination ?? a.destination
    }

    /// Re-points one outline entry (not its children).
    private static func retarget(item: PDFOutline, _ map: (PDFPage) -> PDFPage?) {
        if let go = item.action as? PDFActionGoTo {
            if let d = moved(go.destination, map) { go.destination = d; item.action = go }
        } else if let d = moved(item.destination, map) {
            item.destination = d
        }
    }

    static func links(on page: PDFPage) -> [PDFAnnotation] {
        page.annotations.filter { $0.type == "Link" && ($0.destination != nil || $0.action is PDFActionGoTo) }
    }

    /// A copy of `src`'s outline tree whose targets point to `dst`'s pages (same index).
    static func copyOutline(from src: PDFDocument, to dst: PDFDocument) {
        guard let root = src.outlineRoot else { return }
        let map: (PDFPage) -> PDFPage? = { p in
            let i = src.index(for: p)
            return i == NSNotFound ? nil : dst.page(at: i)
        }
        func clone(_ item: PDFOutline) -> PDFOutline {
            let c = PDFOutline()
            c.label = item.label
            if let go = item.action as? PDFActionGoTo {
                if let d = moved(go.destination, map) { c.destination = d }
            } else if let d = moved(item.destination, map) {
                c.destination = d
            } else if let a = item.action {
                c.action = a   // URL and named actions stay as they are
            }
            for i in 0..<item.numberOfChildren { if let ch = item.child(at: i) { c.insertChild(clone(ch), at: c.numberOfChildren) } }
            c.isOpen = item.isOpen
            return c
        }
        dst.outlineRoot = clone(root)
    }
}
