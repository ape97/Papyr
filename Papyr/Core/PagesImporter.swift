import Foundation
import PDFKit

/// The three iWork apps share one package layout and one export script.
enum IWork {
    case pages, numbers, keynote
    var appPrefix: String { switch self { case .pages: "Pages"; case .numbers: "Numbers"; case .keynote: "Keynote" } }
    var fileExtension: String { switch self { case .pages: "pages"; case .numbers: "numbers"; case .keynote: "key" } }
}

/// Opens Apple Pages, Numbers and Keynote files: exports through the installed app (started hidden), else uses the
/// preview embedded in the package.
enum PagesImporter {
    static let exportTimeout: TimeInterval = 60

    /// Pages files are zip packages (or directories); the data is written to a temp file for the tools.
    static func document(from data: Data, kind: IWork = .pages) throws -> PDFDocument {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("papyr-import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("input." + kind.fileExtension)
        try data.write(to: file)
        return try document(at: file, workDirectory: dir, kind: kind)
    }

    /// `useApp: false` skips the Pages export (tests).
    static func document(at file: URL, workDirectory: URL, useApp: Bool = true, kind: IWork = .pages) throws -> PDFDocument {
        if useApp, let app = app(for: kind), let pdf = exportWithApp(app, input: file, workDirectory: workDirectory) { return pdf }
        if let pdfData = embeddedFile("QuickLook/Preview.pdf", in: file), let pdf = PDFDocument(data: pdfData), pdf.pageCount > 0 { return pdf }
        for name in ["preview.jpg", "QuickLook/Thumbnail.jpg"] {
            if let image = embeddedFile(name, in: file), let doc = try? Importer.imageDocument(image) { return doc }
        }
        throw CocoaError(.fileReadCorruptFile)
    }

    // MARK: (a) Pages app

    static func pagesApp() -> URL? { app(for: .pages) }

    static func app(for kind: IWork) -> URL? {
        let root = URL(fileURLWithPath: "/Applications")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { $0.hasPrefix(kind.appPrefix) && $0.hasSuffix(".app") }.sorted().first.map { root.appendingPathComponent($0) }
    }

    /// The document is closed on every path: after the export and, via the error handler, when it fails.
    private static let script = [
        "on run argv",
        "tell application (item 1 of argv)",
        "set theDoc to missing value",
        "try",
        "set theDoc to open (POSIX file (item 2 of argv))",
        "export theDoc to (POSIX file (item 3 of argv)) as PDF",
        "close theDoc saving no",
        "on error errText number errNum",
        "try",
        "if theDoc is not missing value then close theDoc saving no",
        "end try",
        "error errText number errNum",
        "end try",
        "end tell",
        "end run",
    ]

    /// Cleanup after a timeout (the script was killed mid-way): closes any still-open document that is the input file.
    private static let cleanupScript = [
        "on run argv",
        "tell application (item 1 of argv)",
        "try",
        "repeat with d in (documents as list)",
        "try",
        "if (POSIX path of (file of d as alias)) is (item 2 of argv) then close d saving no",
        "end try",
        "end repeat",
        "end try",
        "end tell",
        "end run",
    ]

    private static func exportWithApp(_ app: URL, input: URL, workDirectory: URL) -> PDFDocument? {
        let output = workDirectory.appendingPathComponent("export.pdf")
        // Start the app hidden and in the background first, so it never pops up while exporting.
        _ = run("/usr/bin/open", ["-g", "-j", "-a", app.path], timeout: 15)
        var args: [String] = []
        for line in script { args += ["-e", line] }
        args += [app.path, input.path, output.path]
        if run("/usr/bin/osascript", args, timeout: exportTimeout) != nil, let pdf = PDFDocument(url: output), pdf.pageCount > 0 { return pdf }
        var cleanup: [String] = []
        for line in cleanupScript { cleanup += ["-e", line] }
        _ = run("/usr/bin/osascript", cleanup + [app.path, input.path], timeout: 10)
        return nil
    }

    // MARK: (b) / (c) embedded preview

    /// Content of one zip member, nil if missing or the archive is not a zip.
    static func embeddedFile(_ member: String, in zip: URL) -> Data? {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: zip.path, isDirectory: &isDir), isDir.boolValue {   // unpacked package
            let data = try? Data(contentsOf: zip.appendingPathComponent(member))
            return data?.isEmpty == false ? data : nil
        }
        guard let data = run("/usr/bin/unzip", ["-p", zip.path, member], timeout: 30), !data.isEmpty else { return nil }
        return data
    }

    /// Runs a tool and returns its stdout on exit status 0 (nil on failure or timeout).
    static func run(_ path: String, _ args: [String], timeout: TimeInterval) -> Data? {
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
