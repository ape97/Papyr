import SwiftUI
import PDFKit

enum Tool: String, CaseIterable, Identifiable {
    case browse, write, text, region, markup, draw, shape, sign, fill, image, redact, crop, note
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .browse: "Select"
        case .write: "Write"
        case .text: "Text"
        case .region: "Move Area"
        case .markup: "Highlight"
        case .draw: "Draw"
        case .shape: "Shapes"
        case .sign: "Sign"
        case .fill: "Fill Form"
        case .image: "Image"
        case .redact: "Redact"
        case .crop: "Crop"
        case .note: "Note"
        }
    }

    var symbol: String {
        switch self {
        case .browse: "cursorarrow"
        case .write: "text.cursor"
        case .text: "textformat"
        case .region: "rectangle.dashed"
        case .markup: "highlighter"
        case .draw: "pencil.tip"
        case .shape: "square.on.circle"
        case .sign: "signature"
        case .fill: "pencil.and.list.clipboard"
        case .image: "photo"
        case .redact: "rectangle.and.pencil.and.ellipsis"
        case .crop: "crop"
        case .note: "note.text"
        }
    }

    var shortcut: Character {
        switch self {
        case .browse: "v"
        case .write: "w"
        case .text: "t"
        case .region: "m"
        case .markup: "h"
        case .draw: "d"
        case .shape: "s"
        case .sign: "g"
        case .fill: "f"
        case .image: "i"
        case .redact: "r"
        case .crop: "c"
        case .note: "n"
        }
    }
}

enum SidebarMode { case pages, outline }

enum MarkupKind: String, CaseIterable {
    case highlight, underline, strikeOut
    var subtype: PDFAnnotationSubtype {
        switch self {
        case .highlight: .highlight
        case .underline: .underline
        case .strikeOut: .strikeOut
        }
    }
    var title: LocalizedStringKey {
        switch self {
        case .highlight: "Highlight"
        case .underline: "Underline"
        case .strikeOut: "Strikethrough"
        }
    }
}

/// Per-window UI state shared by the SwiftUI shell and the AppKit canvas.
@MainActor @Observable
final class Workspace {
    var file: PDFFile
    weak var canvas: CanvasView?

    var tool: Tool = .browse {
        didSet {
            guard tool != oldValue else { return }
            if tool == .write, body == nil || busy != nil { tool = .browse; return }
            if tool == .image { imageFromWriting = oldValue == .write }
            if tool != .sign { oneTimeSignature = nil }
            canvas?.toolChanged()
            if tool == .fill { forms.analyze() }
        }
    }
    /// Flowing text of a new document; `hasBody` mirrors it for the views.
    var body: TextBody? { file.body as? TextBody }
    private(set) var hasBody = false
    var tools: [Tool] { Tool.allCases.filter { $0 != .write || hasBody } }
    /// Font and paragraph at the insertion point.
    var writeStyle = WriteStyle()
    /// The Image tool was picked while writing: placing the picture leads back.
    @ObservationIgnored private(set) var imageFromWriting = false
    @ObservationIgnored private var revise: Task<Void, Never>?
    /// Form fields and own details of the Fill Form tool.
    @ObservationIgnored lazy var forms = FormFill(self)
    var markup: MarkupKind = .highlight
    var shape: Shape = .rectangle
    var shapeFill = false
    var fillOpacity: CGFloat = 1
    var color: NSColor = NSColor(srgbRed: 1, green: 0.86, blue: 0.2, alpha: 1)
    var lineWidth: CGFloat = 3
    var fontOverride: NSFont?
    var colorOverride: NSColor?
    var detectedStyle: TextStyle?
    var cropAllPages = false
    var selectedSignature: SavedSignature? { didSet { if selectedSignature != nil { oneTimeSignature = nil } } }
    /// "Use Once": placed by the next click with the Sign tool, dropped on leaving it, never written to disk.
    var oneTimeSignature: CGImage?
    func useOnce(_ image: CGImage) {
        selectedSignature = nil
        oneTimeSignature = image
        tool = .sign
    }
    /// The Sign bar's "Date" button was pressed: the next click places today's date.
    var placingDate = false
    var sidebarMode: SidebarMode = .pages
    var showGoToPage = false
    var canUndo = false
    var canRedo = false
    /// The document has fillable form fields (shows a hint).
    var hasForm = false
    var displayMode: PDFDisplayMode = .singlePageContinuous { didSet { canvas?.displayMode = displayMode; canvas?.refresh() } }

    var currentPage = 0 { didSet { if currentPage != oldValue { autoOCR?.kick(); if tool == .fill { forms.analyze() } } } }
    /// Background text recognition progress (done, total); nil when idle.
    var ocrProgress: (done: Int, total: Int)?
    @ObservationIgnored var autoOCR: AutoOCR?
    var pagesRevision = 0
    var contentRevision = 0
    var selectedPages: Set<ObjectIdentifier> = []
    /// Selected page whose object was just replaced: the selection changes, the view must not jump to it.
    @ObservationIgnored var swappedSelection: ObjectIdentifier?
    var hasSelectedAnnotation = false
    var redactionCount = 0

    var searchText = ""
    var matches: [PDFSelection] = []
    var matchIndex = 0

    var busy: String?
    var progress: Double?
    var toast: String?
    var showSignatureSheet = false
    var showPasswordSheet = false
    var showMetadataSheet = false
    var showAreYouSure = false
    var showSaveSheet = false
    /// Page tools: the Tools popover, the open tool sheet, a running tool (pauses auto-OCR) and the size chip.
    var showToolGrid = false
    var pageTool: PageTool? { didSet { if pageTool != nil, tool == .write { tool = .browse } } }
    var toolRunning = false
    var sizeHint: SizeMatch.Suggestion?
    var closeAfterSave = false
    var quitAfterSave = false
    /// Set while an update waits for the Save sheet: receives whether to go on (see `UpdateDocuments`).
    @ObservationIgnored var updateAnswer: ((Bool) -> Void)?
    /// "Don't Save" before an update: `file.changeCount` at that moment. The edits stay until Papyr quits.
    @ObservationIgnored var discardedAt: Int?
    /// File the Save sheet wrote before an update: that one is reopened afterwards.
    @ObservationIgnored var savedForUpdate: URL?
    func answerUpdate(_ goOn: Bool) {
        let answer = updateAnswer
        updateAnswer = nil
        answer?(goOn)
    }
    var dirty = false
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var closeGuard: AnyObject?

    /// All open workspaces, so quitting can ask about every window with unsaved edits.
    static let registry = NSHashTable<Workspace>.weakObjects()

    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init(file: PDFFile) {
        self.file = file
        if body != nil {
            hasBody = true
            tool = .write
            dirty = file.isDirty
        }
        // Snapshot hook for scripts/shot.sh: start with a given tool (PAPYR_TOOL=redact).
        if let name = ProcessInfo.processInfo.environment["PAPYR_TOOL"], let t = Tool(rawValue: name) { tool = t }
        let nc = NotificationCenter.default
        Workspace.registry.add(self)
        observers.append(nc.addObserver(forName: .papyrPagesChanged, object: file, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pagesChanged() }
        })
        observers.append(nc.addObserver(forName: .papyrContentChanged, object: file, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.contentChanged() }
        })
        observers.append(nc.addObserver(forName: .papyrPagesInserted, object: file, queue: .main) { [weak self] note in
            let pages = note.userInfo?["pages"] as? [PDFPage] ?? []
            MainActor.assumeIsolated { self?.pagesInserted(pages) }
        })
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange, .NSUndoManagerDidCloseUndoGroup] {
            observers.append(nc.addObserver(forName: name, object: file.history, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshUndo() }
            })
        }
        refreshForm()
    }

    /// Starts silent text recognition for scanned pages (once per window).
    func startAutoOCR() {
        if autoOCR == nil {
            let auto = AutoOCR(file: file)
            auto.currentPage = { [weak self] in self?.currentPage ?? 0 }
            auto.isPaused = { [weak self] in self?.busy != nil || self?.toolRunning == true || self?.canvas?.isDragging == true }
            auto.onProgress = { [weak self] p in
                withAnimation(.easeInOut(duration: 0.3)) { self?.ocrProgress = p.map { (done: $0.0, total: $0.1) } }
            }
            // any page: swapping another one may scroll the view, which closes the editor in the middle of a word
            auto.isEditing = { [weak self] _ in self?.canvas?.editorPage != nil }
            auto.swap = { [weak self] old, new in self?.swapPageKeepingView(old, new) ?? false }
            autoOCR = auto
        }
        autoOCR?.kick()
    }

    func stopAutoOCR() {
        autoOCR?.cancel()
        ocrProgress = nil
    }

    /// Swaps a rebuilt page in and keeps the reader exactly where they were.
    private func swapPageKeepingView(_ old: PDFPage, _ new: PDFPage) -> Bool {
        let before = canvas?.currentDestination
        guard file.replaceSilently(old, with: new) else { return false }
        if selectedPages.contains(ObjectIdentifier(old)) {
            swappedSelection = ObjectIdentifier(new)
            selectedPages = selectedPages.subtracting([ObjectIdentifier(old)]).union([ObjectIdentifier(new)])
        }
        if let i = sizeHint?.pages.firstIndex(where: { $0 === old }) { sizeHint?.pages[i] = new }
        canvas?.layoutDocumentView()
        if let before, let page = before.page {
            let target = PDFDestination(page: page === old ? new : page, at: before.point)
            if let now = canvas?.currentDestination, now.page === target.page, abs(now.point.y - target.point.y) < 1 { /* unchanged */ }
            else { canvas?.go(to: target) }
        }
        canvas?.refresh()
        if tool == .fill { forms.analyze() }   // the fields belonged to the old page object
        return true
    }

    func refreshUndo() {
        canUndo = file.history.canUndo
        canRedo = file.history.canRedo
    }

    /// Looks for form widgets in the first pages only: cheap, and forms start at the top.
    func refreshForm() {
        let pdf = file.pdf
        hasForm = (0..<min(pdf.pageCount, 60)).contains { i in
            pdf.page(at: i)?.annotations.contains { $0.type == "Widget" } ?? false
        }
    }

    /// Reads `pagesRevision` so views showing the count refresh after inserts, deletes and drops.
    var pageCount: Int { _ = pagesRevision; return file.pdf.pageCount }

    func goTo(pageNumber n: Int) {
        guard let page = file.pdf.page(at: min(max(n, 1), file.pdf.pageCount) - 1) else { return }
        goTo(page)
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func pagesChanged() {
        dirty = file.isDirty
        if hasBody != (body != nil) {
            hasBody = body != nil
            if !hasBody {
                if tool == .write { tool = .browse }
                if file.suggestedName != nil || !Redactor.pending(in: file.pdf).isEmpty { show(String(localized: "The text is now part of the pages.")) }
            }
        }
        pagesRevision += 1
        canvas?.layoutDocumentView()
        canvas?.refresh()
        refreshRedactionCount()
        refreshUndo()
        refreshForm()
        refreshMatches()
        autoOCR?.kick()
        if tool == .fill { forms.reset(); forms.analyze() }
        if let hint = sizeHint, !hint.images, !hint.pages.contains(where: { file.pdf.index(for: $0) != NSNotFound }) { sizeHint = nil }
    }

    /// Pages from another file arrived: offer to match their size when it differs (earlier offers merge in).
    func pagesInserted(_ pages: [PDFPage]) {
        let earlier = sizeHint?.images == false ? sizeHint?.pages ?? [] : []
        withAnimation(.snappy(duration: 0.25)) { sizeHint = SizeMatch.afterInsert(file.pdf, inserted: earlier + pages) }
    }

    /// The chip's action: one undo step.
    func matchSizes(paper: PageTools.Paper? = nil) {
        guard let hint = sizeHint, !toolRunning else { return }
        toolRunning = true
        Task {
            defer { toolRunning = false }
            do {
                let n = try await PageToolRunner.match(file, hint, paper: paper)
                withAnimation { sizeHint = nil }
                show(String(localized: "\(plural(n, "page")) resized to \(paper?.name ?? hint.label)."))
            } catch {
                withAnimation { sizeHint = nil }
                show(ToolSheetState.explain(error))
            }
        }
    }

    /// 0-based indices of the pages selected in the sidebar.
    var selectedIndices: [Int] {
        guard !selectedPages.isEmpty else { return [] }
        return pages.enumerated().filter { selectedPages.contains(ObjectIdentifier($0.element)) }.map(\.offset)
    }

    func contentChanged() {
        dirty = file.isDirty
        contentRevision += 1
        canvas?.refresh()
        refreshRedactionCount()
        refreshUndo()
    }

    /// A key was typed: only what must follow at once; thumbnails wait for a pause.
    func textEdited() {
        dirty = file.isDirty
        refreshUndo()
        refreshWriteStyle()
        guard body?.writing == true else { return }
        revise?.cancel()
        revise = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { self?.contentRevision += 1 }
        }
    }

    func refreshWriteStyle() {
        guard let body else { return }
        let now = WriteStyle(body.view)
        if now != writeStyle { writeStyle = now }
    }

    func refreshRedactionCount() {
        redactionCount = Redactor.pending(in: file.pdf).reduce(0) { $0 + $1.marks.count }
    }

    func requestSave() {
        guard dirty else { return }
        if !SaveService.hasSource(file) {
            // Nothing to overwrite or sit next to: straight to a normal Save panel.
            do {
                if try SaveService.save(file, choice: .copyElsewhere) != nil { dirty = false; contentChanged() }
            } catch {
                NSAlert(error: error).runModal()   // must not vanish like a toast: nothing was saved
            }
            return
        }
        showSaveSheet = true
    }

    func show(_ text: String) {
        toast = text
        let current = text
        Task { try? await Task.sleep(for: .seconds(2.6)); if toast == current { toast = nil } }
    }

    // MARK: Pages

    var pages: [PDFPage] { (0..<file.pdf.pageCount).compactMap { file.pdf.page(at: $0) } }

    func targetPages() -> [PDFPage] {
        let chosen = pages.filter { selectedPages.contains(ObjectIdentifier($0)) }
        if !chosen.isEmpty { return chosen }
        return file.pdf.page(at: currentPage).map { [$0] } ?? []
    }

    func goTo(_ page: PDFPage) {
        canvas?.go(to: page)
        currentPage = file.pdf.index(for: page)
    }

    // MARK: Search

    /// Pages were rebuilt: found places point at the present ones again.
    private func refreshMatches() {
        guard !matches.isEmpty else { return }
        let at = matchIndex
        findMatches()
        matchIndex = min(at, max(matches.count - 1, 0))
    }

    private func findMatches() {
        matches = file.pdf.findString(searchText.trimmingCharacters(in: .whitespaces), withOptions: [.caseInsensitive, .diacriticInsensitive])
        matches.forEach { $0.color = NSColor.systemYellow.withAlphaComponent(0.6) }
        canvas?.highlightedSelections = matches
    }

    func runSearch() {
        let q = searchText.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { matches = []; canvas?.highlightedSelections = nil; canvas?.clearSelection(); return }
        file.onBody { $0.finish() }
        findMatches()
        matchIndex = -1
        nextMatch()
    }

    func nextMatch(_ step: Int = 1) {
        guard !matches.isEmpty else { return }
        matchIndex = ((matchIndex + step) % matches.count + matches.count) % matches.count
        let m = matches[matchIndex]
        canvas?.setCurrentSelection(m, animate: true)
        canvas?.go(to: m)
    }

    // MARK: Operations

    func recognizeText() {
        guard busy == nil else { return }
        if tool == .write { tool = .browse }
        busy = "Recognizing text…"; progress = 0
        Task {
            let pagesToDo = pages
            let n = await file.recognizeText(in: pagesToDo) { [self] p in progress = p }
            busy = nil; progress = nil
            show(n == 0 ? "Every page already has text."
                        : "Recognized text on \(plural(n, "page")). Search and selection now work.")
        }
    }

    func applyRedactions() {
        guard busy == nil, redactionCount > 0 else { return }
        if tool == .write { tool = .browse }
        busy = "Redacting…"; progress = 0
        Task {
            let n = await file.applyRedactions { [self] p in progress = p }
            busy = nil; progress = nil
            show("Redacted \(plural(n, "page")) permanently.")
        }
    }

    func redactSearch(_ text: String) {
        file.onBody { $0.finish() }
        let items = Redactor.marksForSearch(text, in: file.pdf)
        file.add(items, name: "Mark for Redaction")
        show(items.isEmpty ? "No match found." : "Marked \(plural(items.count, "match", "matches")).")
    }

    func redactSelection() { canvas?.redactSelection() }

    func clearMarks() {
        let items = Redactor.pending(in: file.pdf).flatMap { item in item.marks.map { (item.page, $0) } }
        guard !items.isEmpty else { return }
        file.perform("Clear Marks", redo: { [unowned file] in items.forEach { file.current($0.0).removeAnnotation($0.1) } },
                     undo: { [unowned file] in items.forEach { file.current($0.0).addAnnotation($0.1) } })
    }
}

struct WorkspaceKey: FocusedValueKey { typealias Value = Workspace }
extension FocusedValues {
    var workspace: Workspace? {
        get { self[WorkspaceKey.self] }
        set { self[WorkspaceKey.self] = newValue }
    }
}
