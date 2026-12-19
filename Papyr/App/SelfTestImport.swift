import AppKit
import PDFKit
import UniformTypeIdentifiers

/// Headless checks of the Markdown, Pages and ODT importers.
@MainActor
enum SelfTestImport {
    static func run(_ check: (Bool, String) -> Void) {
        markdown(check)
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("papyr-selftest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        pages(check, dir: dir)
        odt(check, dir: dir)
    }

    // MARK: Markdown

    private static func markdown(_ check: (Bool, String) -> Void) {
        let md = """
        # Main Heading

        Plain **bold** and *italic* with `inlinecode` and a [link](https://x.y).

        - bullet alpha
        - bullet beta

        1. number one
        2. number two

        ```
        let fenced = 1
        ```

        > quoted words
        """
        let attributed = MarkdownRenderer.attributedString(from: md)
        let ns = attributed.string as NSString
        func font(of word: String) -> NSFont? {
            let r = ns.range(of: word)
            return r.location == NSNotFound ? nil : attributed.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont
        }
        let heading = font(of: "Main Heading"), body = font(of: "Plain")
        check((heading?.pointSize ?? 0) > (body?.pointSize ?? 99), "markdown: heading font larger than body")
        check(font(of: "inlinecode")?.isFixedPitch == true, "markdown: inline code is monospaced")
        check(font(of: "let fenced")?.isFixedPitch == true, "markdown: fenced code is monospaced")
        let boldFont = font(of: "bold")
        check(boldFont.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true, "markdown: bold applied")
        let italicFont = font(of: "italic")
        check(italicFont.map { NSFontManager.shared.traits(of: $0).contains(.italicFontMask) } == true, "markdown: italic applied")
        let linkRange = ns.range(of: "link")
        check(linkRange.location != NSNotFound && attributed.attribute(.link, at: linkRange.location, effectiveRange: nil) != nil, "markdown: link attribute")
        check(attributed.string.contains("\u{2022}") && attributed.string.contains("1.") && attributed.string.contains("2.") && !attributed.string.contains("\t"), "markdown: list markers")
        check(!attributed.string.contains("**") && !attributed.string.contains("```"), "markdown: syntax characters removed")

        let type = UTType("net.daringfireball.markdown") ?? UTType(filenameExtension: "md") ?? .plainText
        if let doc = try? Importer.document(from: Data(md.utf8), type: type) {
            let text = doc.string ?? ""
            check(doc.pageCount >= 1, "markdown: document has a page")
            check(text.contains("Main Heading") && text.contains("bullet alpha") && text.contains("number two") && text.contains("quoted words"), "markdown: page text (\(text.replacingOccurrences(of: "\n", with: " ").prefix(120)))")
        } else {
            check(false, "markdown: document built")
        }
    }

    // MARK: Pages

    private static func zip(_ dir: URL, name: String, members: [String: Data]) -> URL? {
        let root = dir.appendingPathComponent("src-" + name)
        for (path, data) in members {
            let file = root.appendingPathComponent(path)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file)
        }
        let out = dir.appendingPathComponent(name)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        p.currentDirectoryURL = root
        // `mimetype` first and stored, as ODF requires.
        p.arguments = ["-q", "-X", "-r", out.path] + (members["mimetype"] != nil ? ["mimetype"] : []) + members.keys.filter { $0 != "mimetype" }
        p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        return p.terminationStatus == 0 ? out : nil
    }

    private static func pages(_ check: (Bool, String) -> Void, dir: URL) {
        let source = SelfTest.makeSamplePDF()
        guard let pdf = source.dataRepresentation(),
              let file = zip(dir, name: "sample.pages", members: ["QuickLook/Preview.pdf": pdf, "Index/Document.iwa": Data([1, 2, 3])]) else {
            check(false, "pages: build test zip"); return
        }
        let doc = try? PagesImporter.document(at: file, workDirectory: dir, useApp: false)
        check(doc?.pageCount == 1 && (doc?.string ?? "").contains("SECRET123"), "pages: QuickLook/Preview.pdf extracted")
        check(PagesImporter.embeddedFile("QuickLook/Missing.pdf", in: file) == nil, "pages: missing member is nil")
        let bad = dir.appendingPathComponent("bad.pages")
        try? Data("not a zip".utf8).write(to: bad)
        check((try? PagesImporter.document(at: bad, workDirectory: dir, useApp: false)) == nil, "pages: corrupt file throws")
    }

    // MARK: ODT

    private static func odt(_ check: (Bool, String) -> Void, dir: URL) {
        let content = """
        <?xml version="1.0" encoding="UTF-8"?>
        <office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" office:version="1.2"><office:body><office:text><text:p>OdtProbeWord paragraph</text:p></office:text></office:body></office:document-content>
        """
        let manifest = """
        <?xml version="1.0" encoding="UTF-8"?>
        <manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.2"><manifest:file-entry manifest:full-path="/" manifest:media-type="application/vnd.oasis.opendocument.text"/><manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/></manifest:manifest>
        """
        guard let file = zip(dir, name: "sample.odt", members: [
            "mimetype": Data("application/vnd.oasis.opendocument.text".utf8),
            "content.xml": Data(content.utf8),
            "META-INF/manifest.xml": Data(manifest.utf8),
        ]), let data = try? Data(contentsOf: file), let type = UTType("org.oasis-open.opendocument.text") else {
            check(false, "odt: build test file"); return
        }
        let doc = try? Importer.document(from: data, type: type)
        check(doc?.pageCount ?? 0 >= 1 && (doc?.string ?? "").contains("OdtProbeWord"), "odt: text imported")
    }
}
