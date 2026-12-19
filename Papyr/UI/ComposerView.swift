import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Stores the writing window's draft as flat RTFD data (keeps images) in a folder.
struct ComposerDraft {
    let folder: URL
    var file: URL { folder.appendingPathComponent("draft.rtf") }

    static var standard: ComposerDraft {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ComposerDraft(folder: base.appendingPathComponent("Papyr"))
    }

    func save(_ text: NSAttributedString) {
        let range = NSRange(location: 0, length: text.length)
        guard let data = text.rtfd(from: range, documentAttributes: [:]) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    func load() -> NSAttributedString? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        for type in [NSAttributedString.DocumentType.rtfd, .rtf] {
            if let s = try? NSAttributedString(data: data, options: [.documentType: type], documentAttributes: nil) { return s }
        }
        // Unreadable: keep the file for manual recovery instead of letting the next autosave overwrite it.
        let corrupt = folder.appendingPathComponent("draft.corrupt.rtf")
        try? FileManager.default.removeItem(at: corrupt)
        try? FileManager.default.moveItem(at: file, to: corrupt)
        return nil
    }

    func clear() { try? FileManager.default.removeItem(at: file) }
}

/// NSTextView that shows a placeholder while empty.
final class ComposerTextView: NSTextView {
    var placeholder = ""
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: font ?? NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.gray]
        placeholder.draw(at: NSPoint(x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0), y: textContainerInset.height), withAttributes: attrs)
    }
}

@MainActor
@Observable
final class ComposerModel {
    @ObservationIgnored weak var textView: ComposerTextView?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored let draft = ComposerDraft.standard
    var isEmpty = true
    var error: String?
    @ObservationIgnored private var terminateObserver: NSObjectProtocol?

    init() {
        terminateObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveNow() }
        }
    }

    deinit { if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) } }

    func textChanged() {
        isEmpty = (textView?.string ?? "").isEmpty
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.saveNow() }
        }
    }

    func saveNow() {
        saveTask?.cancel()
        guard let storage = textView?.textStorage else { return }
        if storage.length == 0 { draft.clear() } else { draft.save(storage) }
    }

    func restore() {
        guard let textView, textView.string.isEmpty, let text = draft.load() else { return }
        textView.textStorage?.setAttributedString(text)
        isEmpty = text.length == 0
    }

    func clear() {
        guard let textView else { return }
        textView.textStorage?.setAttributedString(NSAttributedString())
        textView.font = .systemFont(ofSize: 12)
        textView.typingAttributes = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.black]
        draft.clear()
        isEmpty = true
    }

    func openTextFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.rtf, .rtfd, .plainText, .html, UTType(filenameExtension: "docx"), UTType(filenameExtension: "doc")].compactMap { $0 }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let local = try await CloudFile.materialize(url)
                let text = try NSAttributedString(url: local, options: [:], documentAttributes: nil)
                textView?.textStorage?.setAttributedString(text)
                textChanged()
            } catch { self.error = error.localizedDescription }
        }
    }

    func createPDF() {
        guard let storage = textView?.textStorage else { return }
        let doc = TextPaginator.document(from: storage, pageSize: Self.paper.size)
        // Own folder per document: equal names must never reuse (or show) an older file.
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Papyr", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = dir.appendingPathComponent(Self.fileName(for: storage.string) + ".pdf")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard doc.write(to: url) else { error = "Could not create the PDF."; return }
        saveNow()
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { [weak self] _, _, err in
            if let err { Task { @MainActor in self?.error = err.localizedDescription } }
        }
    }

    /// Paper of the created PDF (toolbar choice; A4, or Letter where that is the norm).
    static let paperKey = "composerPaper"
    static var paper: PageTools.Paper {
        UserDefaults.standard.string(forKey: paperKey).flatMap(PageTools.Paper.named) ?? SizeMatch.defaultPaper
    }

    nonisolated static func fileName(for text: String) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace }).prefix(5).joined(separator: " ")
        let clean = String(words.unicodeScalars.filter { !"/:\\?*\"<>|".unicodeScalars.contains($0) && !$0.properties.isDefaultIgnorableCodePoint }.map(Character.init))
            .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.controlCharacters))
        return clean.isEmpty ? "Document" : String(clean.prefix(60))
    }
}

struct ComposerView: View {
    @State private var model = ComposerModel()
    @State private var confirmNew = false
    @AppStorage(ComposerModel.paperKey) private var paper = SizeMatch.defaultPaper.name

    var body: some View {
        ZStack {
            Color(nsColor: .underPageBackgroundColor)
            ComposerEditor(model: model)
                .frame(minWidth: 595, idealWidth: 595, maxWidth: 760)
                .background(Color.white)
                .shadow(color: .black.opacity(0.3), radius: 8, y: 2)
                .padding(.vertical, 12)
        }
        .frame(minWidth: 640, minHeight: 480)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button("New", systemImage: "doc") { confirmNew = true }.disabled(model.isEmpty).help("Start a new document")
                Button("Open Text File…", systemImage: "folder") { model.openTextFile() }
            }
            ToolbarItem(placement: .primaryAction) {
                Picker("Page Size", selection: $paper) {
                    ForEach(SizeMatch.papers, id: \.name) { Text($0.name).tag($0.name) }
                }
                .pickerStyle(.menu).fixedSize().help("Paper size of the PDF").accessibilityLabel("Page Size")
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Create PDF", systemImage: "doc.richtext") { model.createPDF() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .alert("Something Went Wrong", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(model.error ?? "") }
        .confirmationDialog("Discard the current text?", isPresented: $confirmNew) {
            Button("Discard and Start Over", role: .destructive) { model.clear() }
        } message: { Text("The text in this window will be removed.") }
        .onDisappear { model.saveNow() }
        .onReceive(NotificationCenter.default.publisher(for: .papyrDemoCreatePDF)) { _ in model.createPDF() }
    }
}

struct ComposerEditor: NSViewRepresentable {
    let model: ComposerModel

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .white
        scroll.appearance = NSAppearance(named: .aqua)
        let tv = ComposerTextView(frame: NSRect(x: 0, y: 0, width: 595, height: 842))
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainerInset = NSSize(width: 40, height: 40)
        tv.isRichText = true
        tv.importsGraphics = true
        tv.allowsImageEditing = true
        tv.allowsUndo = true
        tv.usesFontPanel = true
        tv.usesRuler = true
        tv.usesInspectorBar = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.drawsBackground = true
        tv.backgroundColor = .white
        tv.insertionPointColor = .black
        tv.font = .systemFont(ofSize: 12)
        tv.textColor = .black
        tv.typingAttributes = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.black]
        tv.placeholder = String(localized: "Start typing…")
        tv.delegate = context.coordinator
        scroll.documentView = tv
        model.textView = tv
        model.restore()
        DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let model: ComposerModel
        init(_ model: ComposerModel) { self.model = model }
        func textDidChange(_ notification: Notification) { model.textChanged() }
    }
}
