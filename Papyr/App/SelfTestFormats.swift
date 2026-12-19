import AppKit
import PDFKit
import UniformTypeIdentifiers
import ImageIO

/// Table-driven check that every supported format opens through `Importer`: a tiny sample is generated for each.
@MainActor
enum SelfTestFormats {
    private struct Row {
        var name: String
        var file: String
        var make: (URL) throws -> Void
        var pages: Int = 1               // at least this many pages
        var text: String?                // must appear in the page text
    }

    private static let token = "FmtProbe"

    static func run(_ check: (Bool, String) -> Void) {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("papyr-formats-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let styled = NSAttributedString(string: "\(token) paragraph one.\nSecond line with Müller.", attributes: [.font: NSFont.systemFont(ofSize: 12)])
        func write(_ data: Data?) -> (URL) throws -> Void { { url in
            guard let data else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url)
        } }
        func image(_ id: String, frames: Int = 1) -> (URL) throws -> Void { { url in
            guard let cg = sampleImage(), let dest = CGImageDestinationCreateWithURL(url as CFURL, id as CFString, frames, nil) else { throw CocoaError(.fileWriteUnknown) }
            for _ in 0..<frames { CGImageDestinationAddImage(dest, cg, nil) }
            guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
        } }
        let encodable = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
        let decodable = Set((CGImageSourceCopyTypeIdentifiers() as? [String]) ?? [])
        let pdfBytes = SelfTest.makeSamplePDF().dataRepresentation()
        let longRows = (1...140).map { "\($0),Müller \($0),\"quoted, \"\"cell\"\"\",\($0 * 3).50" }.joined(separator: "\n")
        let wideRow = (0..<30).map { "column\($0)" }

        var rows: [Row] = [
            Row(name: "PDF", file: "a.pdf", make: write(pdfBytes), text: "SECRET123"),
            Row(name: "RTF", file: "a.rtf", make: write(try? styled.data(from: NSRange(location: 0, length: styled.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])), text: token),
            Row(name: "HTML", file: "a.html", make: write(Data("<html><body><h1>\(token)</h1><p>text</p></body></html>".utf8)), text: token),
            Row(name: "TXT", file: "a.txt", make: write(Data("\(token) plain text".utf8)), text: token),
            Row(name: "Markdown", file: "a.md", make: write(Data("# \(token)\n\n- item **bold**".utf8)), text: token),
            Row(name: "CSV", file: "a.csv", make: write(Data("No,Name,Note,Amount\n\(longRows)\n".utf8)), pages: 2, text: "Müller 140"),
            Row(name: "CSV semicolon", file: "b.csv", make: write(Data("A;B\n\(token);2\n".utf8)), text: token),
            Row(name: "TSV", file: "a.tsv", make: write(Data("A\tB\n\(token)\t2\n".utf8)), text: token),
            Row(name: "CSV wide", file: "w.csv", make: write(Data((wideRow.joined(separator: ",") + "\n" + wideRow.map { _ in "value" }.joined(separator: ",")).utf8)), text: "column29"),
            Row(name: "SVG", file: "a.svg", make: write(Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"120\" height=\"80\"><rect width=\"120\" height=\"80\" fill=\"#ff0000\"/></svg>".utf8))),
            Row(name: "RTFD", file: "a.rtfd", make: { url in
                guard let w = styled.rtfdFileWrapper(from: NSRange(location: 0, length: styled.length), documentAttributes: [:]) else { throw CocoaError(.fileWriteUnknown) }
                try w.write(to: url, options: [], originalContentsURL: nil)
            }, text: token),
        ]
        // Images the system can write.
        for (name, id, file, frames) in [("PNG", "public.png", "a.png", 1), ("JPEG", "public.jpeg", "a.jpg", 1), ("TIFF multi-page", "public.tiff", "a.tiff", 3),
                                         ("GIF", "com.compuserve.gif", "a.gif", 1), ("BMP", "com.microsoft.bmp", "a.bmp", 1),
                                         ("HEIC", "public.heic", "a.heic", 1), ("AVIF", "public.avif", "a.avif", 1)] {
            if encodable.contains(id) { rows.append(Row(name: name, file: file, make: image(id, frames: frames), pages: frames)) }
            else { check(true, "formats: \(name) skipped (this Mac cannot encode it)") }
        }
        // WebP cannot be encoded by ImageIO: a 1x1 lossless sample is embedded instead.
        if decodable.contains("org.webmproject.webp") {
            rows.append(Row(name: "WebP", file: "a.webp", make: write(Data(base64Encoded: "UklGRhoAAABXRUJQVlA4TA0AAAAvAAAAEAcQERGIiP4HAA=="))))
        } else { check(true, "formats: WebP skipped (this Mac cannot decode it)") }
        // Word-processor formats the system can write.
        for (name, type, file) in [("DOCX", NSAttributedString.DocumentType.officeOpenXML, "a.docx"), ("DOC", .docFormat, "a.doc"), ("ODT", .openDocument, "a.odt")] {
            if let data = try? styled.data(from: NSRange(location: 0, length: styled.length), documentAttributes: [.documentType: type]) {
                rows.append(Row(name: name, file: file, make: write(data), text: token))
            } else { check(true, "formats: \(name) skipped (cannot generate a sample)") }
        }
        if let epub = makeEPUB(dir) { rows.append(Row(name: "EPUB", file: "a.epub", make: { try FileManager.default.copyItem(at: epub, to: $0) }, pages: 2, text: "SecondChapter")) }
        else { check(false, "formats: build EPUB sample") }

        for row in rows {
            let url = dir.appendingPathComponent(row.file)
            do { try row.make(url) } catch { check(false, "formats: \(row.name) sample not generated"); continue }
            do {
                let doc = try Importer.document(at: url)
                let text = doc.string ?? ""
                var ok = doc.pageCount >= row.pages
                if let t = row.text { ok = ok && text.contains(t) }
                check(ok, "formats: \(row.name) opens (\(doc.pageCount) page(s))")
            } catch {
                check(false, "formats: \(row.name) opens (error \(error.localizedDescription))")
            }
        }

        csvDetails(check, dir: dir)
        svgPixels(check, dir: dir)
        iwork(check, dir: dir, pdf: pdfBytes)
        postScript(check, dir: dir)
        registration(check)
    }

    // MARK: iCloud placeholder

    /// A real placeholder needs an iCloud container, so the download is simulated: `start` writes the file, status flips to
    /// current after two polls. Then the downloaded file opens through `Importer` like any local one (text + page count).
    static func cloud(_ check: (Bool, String) -> Void) async {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("papyr-cloud-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        guard let pdf = SelfTest.makeSamplePDF().dataRepresentation() else { check(false, "formats: iCloud placeholder sample"); return }
        let url = dir.appendingPathComponent("evicted.pdf")
        final class Polls: @unchecked Sendable { var n = 0 }
        let polls = Polls()
        let got = try? await CloudFile.materialize(url, timeout: 5, interval: 0.01,
            status: { _ in polls.n += 1; return polls.n > 2 ? .current : .notDownloaded },
            start: { try pdf.write(to: $0) })
        let doc = got.flatMap { try? Importer.document(at: $0) }
        check(doc?.pageCount ?? 0 >= 1 && (doc?.string ?? "").contains("SECRET123"), "formats: iCloud placeholder downloads (simulated), then opens (\(doc?.pageCount ?? 0) page(s))")
        let local = dir.appendingPathComponent("local.pdf")
        try? pdf.write(to: local)
        check(!CloudFile.needsDownload(local), "formats: a local file is never treated as a placeholder")
    }

    // MARK: Details

    private static func csvDetails(_ check: (Bool, String) -> Void, dir: URL) {
        let rows = CSVRenderer.parse("a,\"b,\"\"c\"\"\nline\",d\r\n\r\ne,f\n", delimiter: ",")
        check(rows == [["a", "b,\"c\"\nline", "d"], ["e", "f", ""]], "formats: CSV parser handles quotes, embedded line breaks, CRLF")
        check(CSVRenderer.detectDelimiter("a;b;c\n1,2,3") == ";" && CSVRenderer.detectDelimiter("a\tb\n") == "\t", "formats: CSV delimiter detection")
        let fit = CSVRenderer.fit([100, 100, 600], into: 400)
        check(abs(fit.reduce(0, +) - 400) < 1 && fit[0] == 100 && fit[1] == 100, "formats: CSV widths fit the page, short columns stay intact")
        if let data = try? Data(contentsOf: dir.appendingPathComponent("a.csv")), let doc = try? CSVRenderer.document(from: data) {
            check((doc.page(at: 1)?.string ?? "").contains("Amount"), "formats: CSV header repeats on every page")
            let size = doc.page(at: 0)?.bounds(for: .mediaBox).size
            check(size?.width == 595, "formats: narrow CSV stays portrait")
        }
        if let data = try? Data(contentsOf: dir.appendingPathComponent("w.csv")), let doc = try? CSVRenderer.document(from: data) {
            check(doc.pageCount >= 2 && doc.page(at: 0)?.bounds(for: .mediaBox).width == 842, "formats: very wide CSV goes landscape and splits into column bands (\(doc.pageCount) pages)")
        }
    }

    private static func svgPixels(_ check: (Bool, String) -> Void, dir: URL) {
        guard let doc = try? Importer.document(at: dir.appendingPathComponent("a.svg")), let page = doc.page(at: 0) else { check(false, "formats: SVG page"); return }
        let c = SelfTest.pixel(page, at: CGPoint(x: 100, y: 100)).usingColorSpace(.sRGB)
        check((c?.redComponent ?? 0) > 0.8 && (c?.greenComponent ?? 1) < 0.5 && (c?.blueComponent ?? 1) < 0.4, "formats: SVG is drawn (red fill)")
    }

    private static func iwork(_ check: (Bool, String) -> Void, dir: URL, pdf: Data?) {
        guard let pdf, let jpg = sampleImage().flatMap({ jpegData($0) }) else { check(false, "formats: iWork sample inputs"); return }
        for (kind, name) in [(IWork.pages, "Pages"), (.numbers, "Numbers"), (.keynote, "Keynote")] {
            let ext = kind.fileExtension
            if let file = zip(dir, name: "s.\(ext)", members: ["QuickLook/Preview.pdf": pdf, "Index/Document.iwa": Data([1, 2])]),
               let doc = try? PagesImporter.document(at: file, workDirectory: dir, useApp: false, kind: kind) {
                check(doc.pageCount == 1 && (doc.string ?? "").contains("SECRET123"), "formats: \(name) preview PDF used")
            } else { check(false, "formats: \(name) preview PDF used") }
            if let file = zip(dir, name: "j.\(ext)", members: ["preview.jpg": jpg, "Index/Document.iwa": Data([1, 2])]),
               let doc = try? PagesImporter.document(at: file, workDirectory: dir, useApp: false, kind: kind) {
                check(doc.pageCount == 1, "formats: \(name) preview image used")
            } else { check(false, "formats: \(name) preview image used") }
            // The same through the generic importer path (data + content type), with the app export disabled by a missing app name.
            check(Formats.kind(of: UTType(filenameExtension: ext) ?? .data).isIWork(kind), "formats: .\(ext) routes to the \(name) importer")
        }
        // Unpacked package (directory) as macOS delivers some iWork files.
        let pkg = dir.appendingPathComponent("pkg.numbers")
        try? FileManager.default.createDirectory(at: pkg.appendingPathComponent("QuickLook"), withIntermediateDirectories: true)
        try? pdf.write(to: pkg.appendingPathComponent("QuickLook/Preview.pdf"))
        let doc = try? PagesImporter.document(at: pkg, workDirectory: dir, useApp: false, kind: .numbers)
        check((doc?.string ?? "").contains("SECRET123"), "formats: unpacked iWork package read")
    }

    private static func postScript(_ check: (Bool, String) -> Void, dir: URL) {
        let ps = "%!PS-Adobe-3.0 EPSF-3.0\n%%BoundingBox: 0 0 300 200\n/Helvetica findfont 24 scalefont setfont\n20 100 moveto (\(token)) show\nshowpage\n"
        // DOS EPS with a TIFF preview: works without any converter.
        if let tiff = sampleImage().flatMap({ tiffData($0) }) {
            let body = Data(ps.utf8)
            var header = Data([0xC5, 0xD0, 0xD3, 0xC6])
            func le(_ v: Int) -> Data { Data((0..<4).map { UInt8((v >> (8 * $0)) & 0xFF) }) }
            for v in [30, body.count, 0, 0, 30 + body.count, tiff.count] { header += le(v) }   // PS, WMF, TIFF offset/length
            header += Data([0xFF, 0xFF])
            let dos = header + body + tiff
            let doc = try? PostScriptImporter.document(from: dos, useGhostscript: false)
            check(doc?.pageCount == 1, "formats: EPS with embedded preview shows the preview")
        }
        check((try? PostScriptImporter.document(from: Data(ps.utf8), useGhostscript: false)) == nil, "formats: PostScript without converter fails with a clear error")
        // PDF in disguise.
        if let pdf = SelfTest.makeSamplePDF().dataRepresentation() {
            check((try? PostScriptImporter.document(from: Data("%junk\n".utf8) + pdf, useGhostscript: false))?.pageCount == 1, "formats: EPS/AI that is a PDF inside opens")
        }
        if PostScriptImporter.ghostscript != nil {
            let doc = try? Importer.document(from: Data(ps.utf8), type: UTType("com.adobe.encapsulated-postscript") ?? .data)
            check(doc?.pageCount == 1 && (doc?.string ?? "").contains(token), "formats: PostScript converted with Ghostscript")
        } else {
            check(true, "formats: Ghostscript not installed, PostScript conversion not exercised")
        }
    }

    /// Open panel types and Info.plist stay in step with the format list; non-PDF types are viewer role, never the default.
    private static func registration(_ check: (Bool, String) -> Void) {
        let readable = Formats.readable
        let missing = Formats.extensions.filter { ext in UTType(filenameExtension: ext).map { t in !readable.contains { t.conforms(to: $0) } } ?? false }
        check(missing.isEmpty, "formats: open panel accepts every extension (missing \(missing))")
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? []
        let declared = types.flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }.compactMap { UTType($0) }
        let unlisted = Formats.identifiers.filter { id in UTType(id).map { t in !declared.contains { t.conforms(to: $0) } } ?? false }
        check(unlisted.isEmpty, "formats: Info.plist declares every type (undeclared \(unlisted))")
        let owners = types.filter { ($0["LSItemContentTypes"] as? [String])?.contains("com.adobe.pdf") != true }
            .filter { ($0["CFBundleTypeRole"] as? String) != "Viewer" || ($0["LSHandlerRank"] as? String) == "Default" }
        check(owners.isEmpty, "formats: non-PDF types are viewer role, alternate rank")
    }

    // MARK: Helpers

    private static func sampleImage() -> CGImage? {
        guard let ctx = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        for x in 0..<8 { ctx.setFillColor(CGColor(red: CGFloat(x) / 8, green: 0.4, blue: 0.7, alpha: 1)); ctx.fill(CGRect(x: x * 8, y: 0, width: 8, height: 48)) }
        return ctx.makeImage()
    }

    private static func jpegData(_ image: CGImage) -> Data? { encode(image, "public.jpeg") }
    private static func tiffData(_ image: CGImage) -> Data? { encode(image, "public.tiff") }
    private static func encode(_ image: CGImage, _ id: String) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, id as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    private static func makeEPUB(_ dir: URL) -> URL? {
        let container = "<?xml version=\"1.0\"?><container version=\"1.0\" xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\"><rootfiles><rootfile full-path=\"OEBPS/content.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>"
        let opf = "<?xml version=\"1.0\"?><package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\"><manifest><item id=\"c1\" href=\"ch1.xhtml\" media-type=\"application/xhtml+xml\"/><item id=\"c2\" href=\"text/ch2.xhtml\" media-type=\"application/xhtml+xml\"/></manifest><spine><itemref idref=\"c1\"/><itemref idref=\"c2\"/></spine></package>"
        func chapter(_ t: String) -> Data { Data("<?xml version=\"1.0\" encoding=\"utf-8\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>t</title></head><body><h1>\(t)</h1><p>Some words in \(t).</p></body></html>".utf8) }
        return zip(dir, name: "src.epub", members: [
            "mimetype": Data("application/epub+zip".utf8), "META-INF/container.xml": Data(container.utf8), "OEBPS/content.opf": Data(opf.utf8),
            "OEBPS/ch1.xhtml": chapter("FirstChapter"), "OEBPS/text/ch2.xhtml": chapter("SecondChapter"),
        ])
    }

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
        p.arguments = ["-q", "-X", "-r", out.path] + (members["mimetype"] != nil ? ["mimetype"] : []) + members.keys.filter { $0 != "mimetype" }
        p.standardOutput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        return p.terminationStatus == 0 ? out : nil
    }
}

private extension Formats.Kind {
    func isIWork(_ k: IWork) -> Bool { if case .iwork(let x) = self { return x == k }; return false }
}
