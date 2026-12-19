import Foundation
import PDFKit

/// Opens Apple Pages files: exports through an installed Pages app, else uses the preview embedded in the package.
enum PagesImporter {
    static let exportTimeout: TimeInterval = 90

    /// Pages files are zip packages (or directories); the data is written to a temp file for the tools.
    static func document(from data: Data) throws -> PDFDocument {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("papyr-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("input.pages")
        try data.write(to: file)
        return try document(at: file, workDirectory: dir)
    }

    /// `useApp: false` skips the Pages export (tests).
    static func document(at file: URL, workDirectory: URL, useApp: Bool = true) throws -> PDFDocument {
        if useApp, let app = pagesApp(), let pdf = exportWithApp(app, input: file, workDirectory: workDirectory) { return pdf }
        if let pdfData = embeddedFile("QuickLook/Preview.pdf", in: file), let pdf = PDFDocument(data: pdfData), pdf.pageCount > 0 { return pdf }
        for name in ["preview.jpg", "QuickLook/Thumbnail.jpg"] {
            if let image = embeddedFile(name, in: file), let doc = try? Importer.imageDocument(image) { return doc }
        }
        throw CocoaError(.fileReadCorruptFile)
    }

    // MARK: (a) Pages app

    static func pagesApp() -> URL? {
        let root = URL(fileURLWithPath: "/Applications")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { $0.hasPrefix("Pages") && $0.hasSuffix(".app") }.sorted().first.map { root.appendingPathComponent($0) }
    }

    private static let script = [
        "on run argv",
        "tell application (item 1 of argv)",
        "set theDoc to open (POSIX file (item 2 of argv))",
        "export theDoc to (POSIX file (item 3 of argv)) as PDF",
        "close theDoc saving no",
        "end tell",
        "end run",
    ]

    private static func exportWithApp(_ app: URL, input: URL, workDirectory: URL) -> PDFDocument? {
        let output = workDirectory.appendingPathComponent("export.pdf")
        var args: [String] = []
        for line in script { args += ["-e", line] }
        args += [app.path, input.path, output.path]
        guard run("/usr/bin/osascript", args, timeout: exportTimeout) != nil,
              let pdf = PDFDocument(url: output), pdf.pageCount > 0 else { return nil }
        return pdf
    }

    // MARK: (b) / (c) embedded preview

    /// Content of one zip member, nil if missing or the archive is not a zip.
    static func embeddedFile(_ member: String, in zip: URL) -> Data? {
        guard let data = run("/usr/bin/unzip", ["-p", zip.path, member], timeout: 30), !data.isEmpty else { return nil }
        return data
    }

    /// Runs a tool and returns its stdout on exit status 0 (nil on failure or timeout).
    private static func run(_ path: String, _ args: [String], timeout: TimeInterval) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return nil }
        var collected = Data()
        let reader = DispatchQueue(label: "papyr.pages.read")
        let readDone = DispatchSemaphore(value: 0)
        reader.async { collected = out.fileHandleForReading.readDataToEndOfFile(); readDone.signal() }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = finished.wait(timeout: .now() + 5)
            return nil
        }
        readDone.wait()
        return process.terminationStatus == 0 ? collected : nil
    }
}
