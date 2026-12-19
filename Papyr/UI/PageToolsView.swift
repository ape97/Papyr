import SwiftUI
import PDFKit

/// Tile grid of the Tools popover (toolbar), grouped like PageToolInfo.Group.
struct PageToolsGrid: View {
    let ws: Workspace
    let pick: (PageTool) -> Void

    private let columns = Array(repeating: GridItem(.fixed(200), spacing: 8, alignment: .topLeading), count: 3)

    var body: some View {
        let blocker = PageToolInfo.blocker(ws.file)
        VStack(alignment: .leading, spacing: 14) {
            Text("Page Tools").font(.headline)
            if let blocker { Label(blocker, systemImage: "lock").font(.callout).foregroundStyle(.secondary) }
            ForEach(PageToolInfo.Group.allCases, id: \.self) { group in
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                        ForEach(PageToolInfo.all.filter { $0.group == group }) { info in
                            ToolTile(info: info) { pick(info.tool) }.disabled(blocker != nil)
                        }
                    }
                }
            }
        }
        .padding(18)
    }
}

private struct ToolTile: View {
    let info: PageToolInfo
    let action: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: info.symbol).font(.title3).frame(width: 26).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.title).font(.callout.weight(.semibold))
                    Text(info.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(width: 200, height: 66, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 10).fill(hover && enabled ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.quinary)))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.5)
        .onHover { hover = $0 }
        .help(info.detail)
        .accessibilityLabel(info.title)
        .accessibilityHint(info.detail)
    }
}

// MARK: Shared sheet state and frame

@MainActor @Observable
final class ToolSheetState {
    var scope: PageScope = .all
    var range = ""
    var error: String?
    var working = false
    var previews: [NSImage] = []
    var previewLabels: [String] = []
    var caption: String?
    /// Folder written by Split / Extract Images; the sheet then offers Show in Finder.
    var doneFolder: URL?
    var doneText: String?

    func pages(_ ws: Workspace) throws -> [Int]? {
        try scope.pages(range: range, current: ws.currentPage, selected: ws.selectedIndices, count: ws.file.pdf.pageCount)
    }

    /// Above this many pages no preview is rendered (planning on the main thread would freeze the sheet).
    nonisolated static let previewPageLimit = 300
    /// Set by `list`: the document is too big for live previews.
    var previewSkipped = false

    /// The scope's pages, all pages for nil (bounded: previews look at the first ones only).
    func list(_ ws: Workspace) -> [Int] {
        previewSkipped = ws.file.pdf.pageCount > Self.previewPageLimit
        return ((try? pages(ws)) ?? nil) ?? Array(0..<ws.file.pdf.pageCount)
    }

    /// Shows the "skipped" note instead of a preview; true when it did.
    func skipLargePreview() -> Bool {
        guard previewSkipped else { return false }
        previews = []; previewLabels = []; caption = String(localized: "Preview skipped for large documents")
        return true
    }

    /// Plain-English message for a failure (engine messages are already plain).
    static func explain(_ error: Error) -> String {
        if let f = error as? PageTools.Failure, f == .pendingRedactions {
            return String(localized: "Some pages have pending redactions. Apply the redactions or save first, then try again.")
        }
        return error.localizedDescription
    }

    /// Plans off the main thread, applies as one undo step, closes and shows "<n> pages …".
    func apply(_ ws: Workspace, name: String, message: @escaping (Int) -> String,
               plan: @escaping (PDFDocument, [Int]?) throws -> PageTools.Plan, close: @escaping () -> Void) {
        error = nil
        let list: [Int]?
        do { list = try pages(ws) } catch { self.error = Self.explain(error); return }
        working = true
        ws.toolRunning = true
        Task {
            defer { working = false; ws.toolRunning = false }
            do {
                let n = try await PageToolRunner.run(ws.file, name: name) { try plan($0, list) }
                close()
                ws.show(message(n))
            } catch {
                self.error = Self.explain(error)
            }
        }
    }

    /// Debounced preview: call from `.task(id:)` so a newer option change cancels this one.
    func preview(labels: [String] = [], _ make: () -> (images: [NSImage], caption: String?)) async {
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled, !skipLargePreview() else { return }
        let r = (try? await PageToolRunner.soon(make)) ?? (images: [], caption: nil)
        guard !Task.isCancelled else { return }
        previews = r.images; caption = r.caption; previewLabels = labels
    }
}

/// Title, help line, options, scope, live preview, inline error, Cancel / Apply. Escape cancels, Return applies.
struct ToolSheetFrame<Options: View>: View {
    let tool: PageTool
    let help: String
    let ws: Workspace
    @Bindable var st: ToolSheetState
    var scopes = true
    var showsPreview = true
    var note: String?
    var applyTitle = String(localized: "Apply")
    var canApply = true
    let apply: () -> Void
    @ViewBuilder let options: () -> Options
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let info = PageToolInfo.info(tool)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: info.symbol).font(.title2).foregroundStyle(.tint).frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.title).font(.headline)
                    Text(help).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    options()
                    if scopes { ScopePicker(ws: ws, st: st) }
                    if let note { Label(note, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
                .frame(maxWidth: showsPreview ? 320 : .infinity, alignment: .leading)
                if showsPreview {
                    PreviewPane(images: st.previews, labels: st.previewLabels, caption: st.caption).frame(maxWidth: .infinity)
                }
            }
            if let e = st.error {
                Label(e, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).accessibilityLabel("Error: \(e)")
            }
            HStack {
                if st.working {
                    ProgressView().controlSize(.small)
                    Text("Working…").font(.callout).foregroundStyle(.secondary)
                } else if let done = st.doneText {
                    Label(done, systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.green)
                }
                Spacer()
                if let folder = st.doneFolder {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                    Button("Done") { close() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel", role: .cancel) { close() }.keyboardShortcut(.cancelAction).disabled(st.working)
                    Button(applyTitle) { apply() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(!canApply || st.working)
                }
            }
        }
        .padding(22)
        .frame(width: 680)
        .interactiveDismissDisabled(st.working)   // Escape must not close the sheet mid-run
    }

    private func close() { ws.pageTool = nil; dismiss() }
}

struct ScopePicker: View {
    let ws: Workspace
    @Bindable var st: ToolSheetState

    var body: some View {
        let selected = ws.selectedIndices.count
        VStack(alignment: .leading, spacing: 6) {
            Picker("Pages", selection: $st.scope) {
                ForEach(PageScope.allCases) { s in
                    Text(s == .selected && selected > 1 ? "\(s.title) (\(selected))" : s.title).tag(s)
                }
            }
            .pickerStyle(.segmented)
            if st.scope == .range {
                TextField("Pages, e.g. 1-3, 5", text: $st.range).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Page range")
            }
        }
    }
}

/// Page previews on white paper with a small shadow; "Before" / "After" labels when given.
struct PreviewPane: View {
    let images: [NSImage]
    let labels: [String]
    let caption: String?

    var body: some View {
        VStack(spacing: 8) {
            HStack(alignment: .bottom, spacing: 14) {
                if images.isEmpty {
                    RoundedRectangle(cornerRadius: 4).fill(.quinary).frame(width: 150, height: 200)
                        .overlay { ProgressView().controlSize(.small) }
                }
                ForEach(images.indices, id: \.self) { i in
                    VStack(spacing: 4) {
                        Image(nsImage: images[i]).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                            .background(Color.white).shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                            .frame(maxWidth: images.count > 1 ? 150 : 240, maxHeight: 230)
                        if i < labels.count { Text(labels[i]).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            if let caption { Text(caption).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center) }
        }
        .frame(minHeight: 250)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview")
    }
}

// MARK: Size chip

/// Non-modal offer after inserting pages of another size (or opening pictures): one click resizes them (one undo step).
struct SizeChip: View {
    let ws: Workspace
    let hint: SizeMatch.Suggestion

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.up.left.and.arrow.down.right").foregroundStyle(.secondary)
            if hint.images {
                Text("Pictures as pages")
                Menu("Fit on \(hint.label)") {
                    ForEach(SizeMatch.papers, id: \.self) { p in Button(p.name) { ws.matchSizes(paper: p) } }
                } primaryAction: { ws.matchSizes() }
                .fixedSize().accessibilityLabel("Fit pages on \(hint.label)")
            } else {
                Text("Page sizes differ · Match to \(hint.label)")
                Button("Match") { ws.matchSizes() }.buttonStyle(.borderedProminent).controlSize(.small)
                    .accessibilityLabel("Match page sizes to \(hint.label)")
            }
            Button { withAnimation { ws.sizeHint = nil } } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless).help("Dismiss").accessibilityLabel("Dismiss")
        }
        .font(.callout)
        .padding(.horizontal, 14).padding(.vertical, 7)
        .glassEffect(.regular, in: .capsule)
    }
}
