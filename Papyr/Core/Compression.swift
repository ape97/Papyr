import Foundation
import PDFKit

/// Smaller copies of a PDF: PDFKit downsamples and re-encodes the page images.
enum Compression {
    struct Outcome { let before: Int; let after: Int }

    /// Writes an image-optimized copy to `url`. Returns the sizes, or nil if writing failed.
    /// The copy is written to a temp file next to `url` first; `url` is only replaced when the result is smaller,
    /// otherwise it stays as it was (an existing file is never deleted) and `after >= before` tells the caller.
    static func writeReducedCopy(of pdf: PDFDocument, to url: URL) -> Outcome? {
        guard let original = pdf.dataRepresentation() else { return nil }
        var options: [PDFDocumentWriteOption: Any] = [.optimizeImagesForScreenOption: true, .saveImagesAsJPEGOption: true]
        // PDFKit's own image options leave most files unchanged; the system's "Reduce File Size" Quartz filter does the real work.
        if let filter = reduceFilter { options[PDFDocumentWriteOption(rawValue: "QuartzFilter")] = filter }
        let fm = FileManager.default
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).papyr-\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: tmp) }
        guard pdf.write(to: tmp, withOptions: options),
              let size = (try? tmp.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return nil }
        guard size < original.count else { return Outcome(before: original.count, after: size) }
        do {
            if fm.fileExists(atPath: url.path) { _ = try fm.replaceItemAt(url, withItemAt: tmp) } else { try fm.moveItem(at: tmp, to: url) }
        } catch { return nil }
        return Outcome(before: original.count, after: size)
    }

    /// The system "Reduce File Size" filter (a QuartzFilter object, loaded on demand), nil if this macOS lacks it.
    private static var reduceFilter: AnyObject? {
        let url = URL(fileURLWithPath: "/System/Library/Filters/Reduce File Size.qfilter")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        _ = Bundle(path: "/System/Library/Frameworks/Quartz.framework")?.load()
        guard let cls = NSClassFromString("QuartzFilter") as? NSObject.Type else { return nil }
        return cls.perform(NSSelectorFromString("quartzFilterWithURL:"), with: url)?.takeUnretainedValue()
    }

    static func describe(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }
}

/// A throwaway copy of a document for sharing or reducing: pending edits included, pending redactions burned in,
/// scrubbed like a save, the open document untouched. A protected source stays protected.
enum Snapshot {
    /// In-memory, unencrypted copy (tests, reducing before re-encryption); nil if a mark cannot be burned in.
    @MainActor
    static func copy(of file: PDFFile) -> PDFDocument? {
        guard let data = try? file.detachedCopy().saveData(clear: true) else { return nil }
        return PDFDocument(data: data)
    }

    /// File bytes to hand out: encrypted with the source's password when it was protected; a still-locked document
    /// is handed out as its original bytes.
    @MainActor
    static func data(of file: PDFFile) throws -> Data {
        if file.pdf.isLocked {
            guard let url = file.sourceURL else { throw ExportError.locked }
            return try Data(contentsOf: url)
        }
        return try file.exportData()
    }

    /// Writes the snapshot into its own temp folder (keeps the visible name) and returns the file.
    @MainActor
    static func tempFile(of file: PDFFile) throws -> URL {
        let data = try data(of: file)
        let base = file.sourceURL?.deletingPathExtension().lastPathComponent ?? "Document"
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Papyr-Share-\(UUID().uuidString)", isDirectory: true)
        let url = dir.appendingPathComponent(base + ".pdf")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return url
    }
}

extension Compression {
    /// Reduced copy of an open document. A protected source is reduced in memory and encrypted again with the same
    /// password and permissions; a still-locked one is refused. Nil if writing failed.
    @MainActor
    static func writeReducedCopy(of file: PDFFile, to url: URL) throws -> Outcome? {
        let copy = try file.detachedCopy()
        guard copy.wasEncrypted else {
            guard let doc = PDFDocument(data: try copy.saveData()) else { return nil }
            return writeReducedCopy(of: doc, to: url)
        }
        let before = try copy.saveData().count
        guard let plain = PDFDocument(data: try copy.saveData(clear: true)) else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("papyr-reduce-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tmp = dir.appendingPathComponent("reduced.pdf")
        guard writeReducedCopy(of: plain, to: tmp) != nil else { return nil }
        guard let reduced = (try? Data(contentsOf: tmp)).flatMap(PDFDocument.init(data:)) else { return Outcome(before: before, after: before) }
        let protected = try PDFEncryptor.encrypt(reduced, userPassword: copy.unlockPassword ?? "", ownerPassword: nil,
                                                 permissions: copy.originalPermissions ?? .init())
        guard protected.count < before else { return Outcome(before: before, after: protected.count) }
        try protected.write(to: url, options: .atomic)
        return Outcome(before: before, after: protected.count)
    }
}
