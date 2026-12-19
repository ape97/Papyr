import AppKit
import PDFKit

/// PostScript / EPS. macOS no longer ships a converter (CGPSConverter and NSEPSImageRep are dead), so:
/// PDF-wrapped files open directly, Ghostscript is used when installed, else an embedded TIFF preview is shown.
enum PostScriptImporter {
    static let ghostscriptPaths = ["/opt/homebrew/bin/gs", "/usr/local/bin/gs", "/usr/bin/gs"]
    static var ghostscript: URL? {
        ghostscriptPaths.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    struct Unsupported: LocalizedError {
        var errorDescription: String? {
            String(localized: "This PostScript file can't be converted: macOS no longer includes a PostScript converter. Install Ghostscript (brew install ghostscript) or export a PDF from the source app.")
        }
    }

    static func document(from data: Data, useGhostscript: Bool = true) throws -> PDFDocument {
        // Some .ai/.eps files are PDFs in disguise; DOS EPS wraps PostScript with an optional TIFF preview.
        if let start = data.prefix(1024).range(of: Data("%PDF-".utf8)), let pdf = PDFDocument(data: data.subdata(in: start.lowerBound..<data.count)), pdf.pageCount > 0 {
            return pdf
        }
        var postScript = data
        var preview: Data?
        if data.count > 30, data.starts(with: [0xC5, 0xD0, 0xD3, 0xC6]) {
            func word(_ at: Int) -> Int { (0..<4).reduce(0) { $0 | Int(data[at + $1]) << (8 * $1) } }
            let (psOff, psLen, tiffOff, tiffLen) = (word(4), word(8), word(20), word(24))
            if psOff >= 0, psLen > 0, psOff + psLen <= data.count { postScript = data.subdata(in: psOff..<(psOff + psLen)) }
            if tiffLen > 0, tiffOff > 0, tiffOff + tiffLen <= data.count { preview = data.subdata(in: tiffOff..<(tiffOff + tiffLen)) }
        }
        if useGhostscript, let gs = ghostscript, let pdf = convert(postScript, with: gs) { return pdf }
        if let preview, let doc = try? Importer.imageDocument(preview) { return doc }
        throw Unsupported()
    }

    private static func convert(_ ps: Data, with gs: URL) -> PDFDocument? {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("papyr-ps-\(UUID().uuidString)")
        guard (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("in.ps"), output = dir.appendingPathComponent("out.pdf")
        guard (try? ps.write(to: input)) != nil else { return nil }
        let isEPS = ps.prefix(64).range(of: Data("EPSF".utf8)) != nil
        let args = ["-q", "-dNOPAUSE", "-dBATCH", "-dSAFER", "-sDEVICE=pdfwrite"] + (isEPS ? ["-dEPSCrop"] : [])
            + ["-sOutputFile=" + output.path, input.path]
        guard PagesImporter.run(gs.path, args, timeout: 60) != nil, let pdf = PDFDocument(url: output), pdf.pageCount > 0 else { return nil }
        // Detach from the temp file before it is removed.
        return PDFDocument(data: pdf.dataRepresentation() ?? Data())
    }
}
