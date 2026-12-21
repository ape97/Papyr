import AppKit
import PDFKit

enum SaveChoice: String, CaseIterable {
    case overwrite, copyNext, copyElsewhere
}

/// Saving: always asks once (overwrite or copy), remembers the last answer, opens a folder dialog only when asked to.
@MainActor
enum SaveService {
    static var remembered: SaveChoice {
        get { SaveChoice(rawValue: UserDefaults.standard.string(forKey: "saveChoice") ?? "") ?? .overwrite }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "saveChoice") }
    }

    static func isTemporary(_ url: URL) -> Bool {
        let p = url.standardizedFileURL.path
        return p.hasPrefix(NSTemporaryDirectory()) || p.hasPrefix("/private/var/folders") || p.hasPrefix("/tmp") || p.hasPrefix("/private/tmp")
    }

    /// Overwriting only makes sense for a real PDF on disk.
    static func canOverwrite(_ f: PDFFile) -> Bool {
        guard let url = f.sourceURL else { return false }
        return f.convertedFrom == nil && !isTemporary(url)
    }

    static func hasSource(_ f: PDFFile) -> Bool {
        guard let url = f.sourceURL else { return false }
        return !isTemporary(url)
    }

    /// "Name copy.pdf", "Name copy 2.pdf" … in `folder`.
    static func copyURL(for source: URL, in folder: URL, fm: FileManager = .default) -> URL {
        let base = source.deletingPathExtension().lastPathComponent
        var candidate = folder.appendingPathComponent("\(base) copy.pdf")
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent("\(base) copy \(n).pdf"); n += 1
        }
        return candidate
    }

    static func write(_ data: Data, to url: URL) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            do { try data.write(to: target, options: .atomic) } catch { writeError = error }
        }
        if let e = coordinationError ?? writeError { throw e }
    }

    /// Burns in pending redactions, then writes (re-encrypted with AES-256 if the source was protected). Returns the written file, or nil if the person cancelled a dialog.
    @discardableResult
    static func save(_ f: PDFFile, choice: SaveChoice, chooseFolder: (() -> URL?)? = nil, askName: (() -> URL?)? = nil) throws -> URL? {
        let target: URL
        switch choice {
        case .overwrite where canOverwrite(f):
            target = f.sourceURL!
        case .copyNext where hasSource(f):
            target = copyURL(for: f.sourceURL!, in: f.sourceURL!.deletingLastPathComponent())
        case .copyElsewhere where hasSource(f):
            guard let folder = (chooseFolder ?? Self.askFolder)() else { return nil }
            target = copyURL(for: f.sourceURL!, in: folder)
        default:
            guard let url = askName.map({ $0() }) ?? Self.askNewFile(f.suggestedName) else { return nil }
            target = url
        }
        try f.applyRedactionsNow()   // throws before anything is written if a mark could not be burned in
        let data = try f.saveData()
        try write(data, to: target)
        f.markSaved()
        return target
    }

    static func askFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = String(localized: "Save Here")
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func askNewFile(_ name: String? = nil) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "\(name ?? "Untitled").pdf"
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }
}
