import AppKit
import PDFKit

/// EPUB = zip of XHTML chapters. Reads the OPF reading order and renders each chapter through the HTML text path.
enum EPUBImporter {
    static let maxChapters = 400

    static func document(from data: Data) throws -> PDFDocument {
        let work = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("papyr-epub-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let archive = work.appendingPathComponent("book.epub"), root = work.appendingPathComponent("x")
        try data.write(to: archive)
        guard PagesImporter.run("/usr/bin/unzip", ["-q", "-o", archive.path, "-d", root.path], timeout: 60) != nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try document(unpacked: root)
    }

    static func document(unpacked root: URL) throws -> PDFDocument {
        guard let container = try? String(contentsOf: root.appendingPathComponent("META-INF/container.xml"), encoding: .utf8),
              let range = container.range(of: #"full-path\s*=\s*"([^"]+)""#, options: .regularExpression) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let opfPath = String(container[range]).replacingOccurrences(of: #"full-path\s*=\s*""#, with: "", options: .regularExpression).dropLast()
        let opf = root.appendingPathComponent(String(opfPath).removingPercentEncoding ?? String(opfPath))
        guard let opfData = try? Data(contentsOf: opf) else { throw CocoaError(.fileReadCorruptFile) }
        let parser = OPFParser()
        let xml = XMLParser(data: opfData)
        xml.delegate = parser
        guard xml.parse() else { throw CocoaError(.fileReadCorruptFile) }
        let base = opf.deletingLastPathComponent()
        let chapters = parser.spine.compactMap { parser.manifest[$0] }.prefix(maxChapters)

        let out = PDFDocument()
        // Symlinks resolved on both sides: a chapter link must not lead outside the book.
        let inside = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        for href in chapters {
            let url = base.appendingPathComponent(href.removingPercentEncoding ?? href).resolvingSymlinksInPath().standardizedFileURL
            guard url.path.hasPrefix(inside), let html = try? Data(contentsOf: url) else { continue }
            let clean = Importer.offlineHTML(html, base: url, inside: root)
            guard let text = try? NSAttributedString(data: clean.data, options: Importer.htmlOptions(baseURL: url, encoding: clean.encoding), documentAttributes: nil),
                  text.string.trimmingCharacters(in: .whitespacesAndNewlines).count > 0 else { continue }
            let part = TextPaginator.document(from: text)
            for i in 0..<part.pageCount { if let p = part.page(at: i)?.copy() as? PDFPage { out.insert(p, at: out.pageCount) } }
        }
        guard out.pageCount > 0 else { throw CocoaError(.fileReadCorruptFile) }
        return out
    }

    /// Collects manifest id -> href and the spine order (linear items only).
    private final class OPFParser: NSObject, XMLParserDelegate {
        var manifest: [String: String] = [:]
        var spine: [String] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
            switch name.split(separator: ":").last.map(String.init) ?? name {
            case "item": if let id = a["id"], let href = a["href"] { manifest[id] = href }
            case "itemref": if let id = a["idref"], a["linear"] != "no" { spine.append(id) }
            default: break
            }
        }
    }
}
