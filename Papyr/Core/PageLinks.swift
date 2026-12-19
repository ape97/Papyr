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
        if let go = item.action as? PDFActionGoTo {
            if let d = moved(go.destination, map) { go.destination = d; item.action = go }
        } else if let d = moved(item.destination, map) {
            item.destination = d
        }
        for i in 0..<item.numberOfChildren { retarget(outline: item.child(at: i), map) }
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
