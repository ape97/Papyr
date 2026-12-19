import Foundation
import PDFKit

/// Smaller copies of a PDF: PDFKit downsamples and re-encodes the page images.
enum Compression {
    struct Outcome { let before: Int; let after: Int }

    /// Writes an image-optimized copy to `url`. Returns the sizes, or nil if writing failed.
    /// When the result is not smaller the file is removed and `after >= before` tells the caller.
    static func writeReducedCopy(of pdf: PDFDocument, to url: URL) -> Outcome? {
        guard let original = pdf.dataRepresentation() else { return nil }
        var options: [PDFDocumentWriteOption: Any] = [.optimizeImagesForScreenOption: true, .saveImagesAsJPEGOption: true]
        // PDFKit's own image options leave most files unchanged; the system's "Reduce File Size" Quartz filter does the real work.
        if let filter = reduceFilter { options[PDFDocumentWriteOption(rawValue: "QuartzFilter")] = filter }
        guard pdf.write(to: url, withOptions: options),
              let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return nil }
        if size >= original.count { try? FileManager.default.removeItem(at: url) }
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
/// the open document untouched.
enum Snapshot {
    @MainActor
    static func copy(of file: PDFFile) -> PDFDocument? {
        guard let data = file.pdf.dataRepresentation(), let doc = PDFDocument(data: data) else { return nil }
        // A failed redaction must never leak into a shared copy.
        if !Redactor.pending(in: doc).isEmpty {
            do { try PDFFile(document: doc).applyRedactionsNow() } catch { return nil }
        }
        // Same scrubbing as a real save: no account name in annotations, stripped metadata stays stripped.
        guard !file.wasEncrypted else { return doc }
        let scratch = PDFFile(document: doc)
        scratch.metaStripped = file.metaStripped
        scratch.metaKeepProducer = file.metaKeepProducer
        guard let clean = try? scratch.saveData(), let out = PDFDocument(data: clean) else { return doc }
        return out
    }

    /// Writes the snapshot into its own temp folder (keeps the visible name) and returns the file.
    @MainActor
    static func tempFile(of file: PDFFile) -> URL? {
        guard let doc = copy(of: file) else { return nil }
        let base = file.sourceURL?.deletingPathExtension().lastPathComponent ?? "Document"
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Papyr-Share-\(UUID().uuidString)", isDirectory: true)
        let url = dir.appendingPathComponent(base + ".pdf")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return doc.write(to: url) ? url : nil
    }
}
