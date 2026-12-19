import SwiftUI
import PDFKit
import UniformTypeIdentifiers

/// The option sheet of each page tool (see PageToolInfo).
struct PageToolSheet: View {
    let ws: Workspace
    let tool: PageTool

    var body: some View {
        switch tool {
        case .pageSize: PageSizeSheet(ws: ws)
        case .removeBlank: RemoveBlankSheet(ws: ws)
        case .halve: HalveSheet(ws: ws)
        case .stamp: StampSheet(ws: ws)
        case .watermark: WatermarkSheet(ws: ws)
        case .nup: NUpSheet(ws: ws)
        case .booklet: BookletSheet(ws: ws)
        case .split: SplitSheet(ws: ws)
        case .extractImages: ExtractImagesSheet(ws: ws)
        }
    }
}

/// Papers offered in the layout sheets.
private let sheetPapers = ["A4", "A3", "A5", "Letter", "Legal", "Tabloid"]
private func paper(_ name: String) -> PageTools.Paper { PageTools.Paper.named(name) ?? .a4 }
private let thumb: CGFloat = 300

private struct PaperMenu: View {
    @Binding var name: String
    var names = sheetPapers
    var body: some View {
        Picker("Paper", selection: $name) { ForEach(names, id: \.self) { Text($0).tag($0) } }.labelsHidden().fixedSize()
    }
}

extension PageTools.Position {
    var title: String {
        switch self {
        case .topLeft: String(localized: "Top Left")
        case .topCenter: String(localized: "Top Center")
        case .topRight: String(localized: "Top Right")
        case .bottomLeft: String(localized: "Bottom Left")
        case .bottomCenter: String(localized: "Bottom Center")
        case .bottomRight: String(localized: "Bottom Right")
        }
    }
}

private struct PositionMenu: View {
    @Binding var position: PageTools.Position
    var body: some View {
        Picker("Position", selection: $position) {
            ForEach(PageTools.Position.allCases, id: \.self) { Text($0.title).tag($0) }
        }.labelsHidden().fixedSize()
    }
}

private struct ScopeKey<F: Hashable>: Hashable { let form: F; let scope: PageScope; let range: String; let pages: Int }

// MARK: Page Size

struct PageSizeForm: Hashable {
    static let presets = ["A3", "A4", "A5", "Letter", "Legal", "Tabloid"]
    static let custom = "Custom"
    var paper = "A4"
    var width = 210.0, height = 297.0
    var inches = false
    var orientation: PageTools.ResizeOptions.Orientation = .auto
    var scaling: PageTools.ResizeOptions.Scaling = .fit
    /// Millimetres.
    var margin = 0.0
    var onlyDiffering = true

    init(suggested: PageTools.ResizeOptions.Target = .paper(.a4)) {
        if case .paper(let p) = suggested {
            paper = p.name
            width = (p.size.width / PageTools.mm).rounded(); height = (p.size.height / PageTools.mm).rounded()
        }
    }

    var papers: [String] { Self.presets + (Self.presets.contains(paper) || paper == Self.custom ? [] : [paper]) }

    var target: PageTools.ResizeOptions.Target {
        if let p = PageTools.Paper.named(paper) { return .paper(p) }
        let k = inches ? 72 : PageTools.mm
        return .size(CGSize(width: width * k, height: height * k))
    }

    var targetName: String {
        if case .paper(let p) = target { return p.name }
        return inches ? "\(width.formatted()) × \(height.formatted()) in" : "\(Int(width)) × \(Int(height)) mm"
    }

    func options(pages: [Int]?) -> PageTools.ResizeOptions {
        PageTools.ResizeOptions(target: target, orientation: orientation, scaling: scaling, margin: margin * PageTools.mm,
                                pages: pages, onlyDiffering: onlyDiffering)
    }

    /// Pages of `list` the options change, the first one before/after and a caption. Throws for an invalid size.
    static func preview(_ doc: PDFDocument, list: [Int], _ o: PageTools.ResizeOptions, render: Bool = true)
        throws -> (affected: Int, images: [NSImage], caption: String?) {
        let t = try PageTools.targetSize(o.target, in: doc)
        var affected = 0, first: Int?
        for i in list {
            guard let p = doc.page(at: i) else { continue }
            let d = PageGeometry.displaySize(p)
            if !o.onlyDiffering || !PageTools.same(d, PageTools.oriented(t, for: d, o.orientation)) {
                affected += 1
                if first == nil { first = i }
            }
        }
        guard render else { return (affected, [], String(localized: "Preview skipped for large documents")) }
        guard let i = first ?? list.first, let page = doc.page(at: i) else { return (0, [], nil) }
        let before = PageTools.thumbnail(page, maxSide: thumb)
        guard first != nil, let after = PageTools.previewResize(doc, page: i, o, maxSide: thumb) else {
            return (0, [before], String(localized: "Every page already has this size."))
        }
        let d = PageGeometry.displaySize(page)
        let name = PageTools.describe(PageTools.oriented(t, for: d, o.orientation))
        return (affected, [before, after], String(localized: "Page \(i + 1): \(PageTools.describe(d)) → \(name)"))
    }
}

struct PageSizeSheet: View {
    let ws: Workspace
    @State private var st = ToolSheetState()
    @State private var form: PageSizeForm
    @State private var summary: String
    @State private var affected: Int?

    init(ws: Workspace) {
        self.ws = ws
        _form = State(initialValue: PageSizeForm(suggested: PageTools.suggestTarget(for: ws.file.pdf)))
        _summary = State(initialValue: PageTools.summary(of: ws.file.pdf))
    }

    var body: some View {
        ToolSheetFrame(tool: .pageSize, help: String(localized: "Bring pages of different sizes to one paper size. Text stays sharp and searchable."),
                       ws: ws, st: st, canApply: affected.map { $0 > 0 } ?? false, apply: apply) {
            Label("This PDF: \(summary)", systemImage: "doc.on.doc").font(.callout).lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Size").gridColumnAlignment(.trailing)
                    Picker("Size", selection: $form.paper) {
                        ForEach(form.papers, id: \.self) { Text($0).tag($0) }
                        Divider()
                        Text("Custom").tag(PageSizeForm.custom)
                    }.labelsHidden().fixedSize()
                }
                if form.paper == PageSizeForm.custom {
                    GridRow {
                        Text("")
                        HStack(spacing: 4) {
                            TextField("Width", value: $form.width, format: .number).frame(width: 56).accessibilityLabel("Width")
                            Text("×")
                            TextField("Height", value: $form.height, format: .number).frame(width: 56).accessibilityLabel("Height")
                            Picker("Unit", selection: $form.inches) { Text("mm").tag(false); Text("in").tag(true) }
                                .labelsHidden().fixedSize()
                        }.textFieldStyle(.roundedBorder)
                    }
                }
                GridRow {
                    Text("Orientation")
                    Picker("Orientation", selection: $form.orientation) {
                        Text("Auto").tag(PageTools.ResizeOptions.Orientation.auto)
                        Text("Portrait").tag(PageTools.ResizeOptions.Orientation.portrait)
                        Text("Landscape").tag(PageTools.ResizeOptions.Orientation.landscape)
                    }.pickerStyle(.segmented).labelsHidden()
                }
                GridRow {
                    Text("Content")
                    Picker("Content", selection: $form.scaling) {
                        Text("Fit").tag(PageTools.ResizeOptions.Scaling.fit)
                        Text("Fill").tag(PageTools.ResizeOptions.Scaling.fill)
                        Text("Keep Size").tag(PageTools.ResizeOptions.Scaling.none)
                    }.pickerStyle(.segmented).labelsHidden()
                }
                GridRow {
                    Text("Margin")
                    Stepper(value: $form.margin, in: 0...50, step: 5) { Text("\(Int(form.margin)) mm").monospacedDigit() }
                        .disabled(form.scaling == .none).accessibilityLabel("Margin \(Int(form.margin)) millimetres")
                }
            }
            Toggle("Only pages that differ", isOn: $form.onlyDiffering)
            if let affected {
                Text(affected == 0 ? String(localized: "Nothing to change.") : String(localized: "\(plural(affected, "page")) will change."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .task(id: ScopeKey(form: form, scope: st.scope, range: st.range, pages: ws.pageCount)) { await refresh() }
    }

    private func refresh() async {
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled else { return }
        let doc = ws.file.pdf, list = st.list(ws), o = form.options(pages: nil), skip = st.previewSkipped
        do {
            let r = try await PageToolRunner.soon { try PageSizeForm.preview(doc, list: list, o, render: !skip) }
            guard !Task.isCancelled else { return }
            st.previews = r.images; st.caption = r.caption; affected = r.affected
            st.previewLabels = r.images.count == 2 ? [String(localized: "Before"), String(localized: "After")] : []
            if st.error != nil, st.working == false { st.error = nil }
        } catch {
            affected = nil; st.error = ToolSheetState.explain(error)
        }
    }

    private func apply() {
        let f = form
        st.apply(ws, name: String(localized: "Resize Pages"), message: { String(localized: "\(plural($0, "page")) resized to \(f.targetName).") },
                 plan: { try PageTools.resizePlan($0, f.options(pages: $1)) }, close: { ws.pageTool = nil })
    }
}

// MARK: Page numbers, header and footer

struct StampForm: Hashable {
    static let formats: [(label: String, text: String)] = [
        ("1", "{page}"), ("1 / 12", "{page} / {pages}"), ("Page 1", "Page {page}"), ("Page 1 of 12", "Page {page} of {pages}"),
    ]
    var numbers = true
    var format = "{page} / {pages}"
    var position: PageTools.Position = .bottomCenter
    var header = ""
    var headerPosition: PageTools.Position = .topCenter
    var footer = ""
    var footerPosition: PageTools.Position = .bottomLeft
    var fontSize = 10.0
    var firstNumber = 1
    var skipFirst = false

    func options(pages: [Int]?) -> PageTools.StampOptions {
        var e: [PageTools.StampOptions.Entry] = []
        if numbers { e.append(.init(position: position, text: format)) }
        if !header.isEmpty { e.append(.init(position: headerPosition, text: header)) }
        if !footer.isEmpty { e.append(.init(position: footerPosition, text: footer)) }
        return PageTools.StampOptions(entries: e, fontSize: fontSize, firstNumber: firstNumber, pages: pages, skipFirst: skipFirst)
    }
}

struct StampSheet: View {
    let ws: Workspace
    @State private var st = ToolSheetState()
    @State private var form = StampForm()

    var body: some View {
        ToolSheetFrame(tool: .stamp, help: String(localized: "Numbers and text become part of the pages and print everywhere."),
                       ws: ws, st: st, canApply: form.numbers || !form.header.isEmpty || !form.footer.isEmpty, apply: apply) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Toggle("Numbers", isOn: $form.numbers).gridColumnAlignment(.leading)
                    HStack {
                        Picker("Format", selection: $form.format) {
                            ForEach(StampForm.formats, id: \.text) { Text($0.label).tag($0.text) }
                        }.labelsHidden().fixedSize()
                        PositionMenu(position: $form.position)
                    }.disabled(!form.numbers)
                }
                GridRow {
                    Text("Header")
                    HStack { TextField("Text", text: $form.header).textFieldStyle(.roundedBorder); PositionMenu(position: $form.headerPosition) }
                }
                GridRow {
                    Text("Footer")
                    HStack { TextField("Text", text: $form.footer).textFieldStyle(.roundedBorder); PositionMenu(position: $form.footerPosition) }
                }
            }
            Text("Use {page}, {pages}, {date} or {file} in the text.").font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 16) {
                Stepper(value: $form.fontSize, in: 6...36) { Text("Size \(Int(form.fontSize)) pt").monospacedDigit() }
                Stepper(value: $form.firstNumber, in: 0...9999) { Text("Start at \(form.firstNumber)").monospacedDigit() }
            }
            Toggle("Skip the first page", isOn: $form.skipFirst)
        }
        .task(id: ScopeKey(form: form, scope: st.scope, range: st.range, pages: ws.pageCount)) {
            let doc = ws.file.pdf, list = st.list(ws).filter { !form.skipFirst || $0 != 0 }, o = form.options(pages: try? st.pages(ws))
            await st.preview {
                guard let i = list.first, let img = PageTools.previewStamp(doc, page: i, o, maxSide: thumb) else { return ([], nil) }
                return ([img], String(localized: "Page \(i + 1)"))
            }
        }
    }

    private func apply() {
        let f = form
        var name = ws.file.sourceURL?.deletingPathExtension().lastPathComponent ?? ""
        if name.isEmpty { name = String(localized: "Document") }
        st.apply(ws, name: String(localized: "Header and Footer"), message: { String(localized: "Added to \(plural($0, "page")).") },
                 plan: { doc, pages in
                     var o = f.options(pages: pages); o.fileName = name
                     return try PageTools.stampPlan(doc, o)
                 }, close: { ws.pageTool = nil })
    }
}

// MARK: Watermark

struct WatermarkForm: Hashable {
    var useImage = false
    var text = "CONFIDENTIAL"
    var image: NSImage?
    var imageName = ""
    var fontSize = 72.0
    var color = NSColor(srgbRed: 0.85, green: 0.1, blue: 0.1, alpha: 1)
    var imageScale = 0.5
    var opacity = 0.3
    var diagonal = true
    var tile = false
    var behind = false

    func options(pages: [Int]?) -> PageTools.WatermarkOptions {
        let content: PageTools.WatermarkOptions.Content
        if useImage, let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) { content = .image(cg) } else { content = .text(text) }
        return PageTools.WatermarkOptions(content: content, fontSize: fontSize, color: color, imageScale: imageScale,
                                          angle: diagonal ? 45 : 0, opacity: opacity, placement: tile ? .tile : .center,
                                          behind: behind, pages: pages)
    }
}

struct WatermarkSheet: View {
    let ws: Workspace
    @State private var st = ToolSheetState()
    @State private var form = WatermarkForm()

    var body: some View {
        ToolSheetFrame(tool: .watermark, help: String(localized: "Mark pages as draft, confidential or with your logo."), ws: ws, st: st,
                       canApply: form.useImage ? form.image != nil : !form.text.trimmingCharacters(in: .whitespaces).isEmpty, apply: apply) {
            Picker("Kind", selection: $form.useImage) { Text("Text").tag(false); Text("Picture").tag(true) }
                .pickerStyle(.segmented).labelsHidden()
            if form.useImage {
                HStack {
                    Button("Choose Picture…") { choosePicture() }
                    Text(form.imageName).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                }
                LabeledContent("Width") { Slider(value: $form.imageScale, in: 0.1...1).accessibilityLabel("Picture width") }
            } else {
                HStack {
                    TextField("Text", text: $form.text).textFieldStyle(.roundedBorder)
                    ColorPicker("Colour", selection: Binding(get: { Color(nsColor: form.color) }, set: { form.color = NSColor($0) }))
                        .labelsHidden()
                }
                LabeledContent("Size") { Slider(value: $form.fontSize, in: 18...200).accessibilityLabel("Text size") }
            }
            LabeledContent("Opacity") { Slider(value: $form.opacity, in: 0.05...1).accessibilityLabel("Opacity") }
            Picker("Angle", selection: $form.diagonal) { Text("Diagonal").tag(true); Text("Straight").tag(false) }
                .pickerStyle(.segmented)
            Toggle("Repeat across the page", isOn: $form.tile)
            Toggle("Behind the content", isOn: $form.behind)
        }
        .task(id: ScopeKey(form: form, scope: st.scope, range: st.range, pages: ws.pageCount)) {
            let doc = ws.file.pdf, list = st.list(ws), o = form.options(pages: nil)
            await st.preview {
                guard let i = list.first, let img = PageTools.previewWatermark(doc, page: i, o, maxSide: thumb) else { return ([], nil) }
                return ([img], String(localized: "Page \(i + 1)"))
            }
        }
    }

    private func choosePicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url, let img = NSImage(contentsOf: url) else { return }
        form.image = img; form.imageName = url.lastPathComponent
    }

    private func apply() {
        let f = form
        st.apply(ws, name: String(localized: "Watermark"), message: { String(localized: "Watermark added to \(plural($0, "page")).") },
                 plan: { try PageTools.watermarkPlan($0, f.options(pages: $1)) }, close: { ws.pageTool = nil })
    }
}

// MARK: Halve

struct HalveSheet: View {
    let ws: Workspace
    @State private var st = ToolSheetState()
    @State private var cut = PageTools.HalveOptions.Cut.vertical
    @State private var reverse = false

    private struct Form: Hashable { let cut: PageTools.HalveOptions.Cut; let reverse: Bool }

    var body: some View {
        ToolSheetFrame(tool: .halve, help: String(localized: "Each page becomes two: for scans of an open book or two pages on one sheet."),
                       ws: ws, st: st, apply: apply) {
            Picker("Cut", selection: $cut) {
                Text("Left and Right").tag(PageTools.HalveOptions.Cut.vertical)
                Text("Top and Bottom").tag(PageTools.HalveOptions.Cut.horizontal)
            }.pickerStyle(.segmented)
            Toggle(cut == .vertical ? "Right half first" : "Bottom half first", isOn: $reverse)
        }
        .task(id: ScopeKey(form: Form(cut: cut, reverse: reverse), scope: st.scope, range: st.range, pages: ws.pageCount)) {
            let doc = ws.file.pdf, list = st.list(ws), o = PageTools.HalveOptions(cut: cut, reverse: reverse)
            await st.preview(labels: [String(localized: "First"), String(localized: "Second")]) {
                guard let i = list.first else { return ([], nil) }
                var one = o; one.pages = [i]
                guard let plan = try? PageTools.halvePlan(doc, one), plan.order.indices.contains(i + 1) else { return ([], nil) }
                return ([PageTools.thumbnail(plan.order[i], maxSide: 220), PageTools.thumbnail(plan.order[i + 1], maxSide: 220)],
                        String(localized: "Page \(i + 1)"))
            }
        }
    }

    private func apply() {
        let o = PageTools.HalveOptions(cut: cut, reverse: reverse)
        st.apply(ws, name: String(localized: "Split Double Pages"), message: { String(localized: "\(plural($0, "new page")) created.") },
                 plan: { doc, pages in var x = o; x.pages = pages; return try PageTools.halvePlan(doc, x) }, close: { ws.pageTool = nil })
    }
}

// MARK: Pages per sheet

struct NUpForm: Hashable {
    var perSheet = 4
    var paper = "A4"
    /// nil = automatic.
    var landscape: Bool?
    var border = false
    var down = false

    func options(pages: [Int]?) -> PageTools.NUpOptions {
        PageTools.NUpOptions(perSheet: perSheet, sheet: PageTools.Paper.named(paper)?.size ?? PageTools.Paper.a4.size,
                             landscape: landscape, border: border, order: down ? .down : .across, pages: pages)
    }
}

private let flattenNote = String(localized: "The pages are replaced by sheets; notes and drawings become part of the sheets.")

struct NUpSheet: View {
    let ws: Workspace
    @State private var st = ToolSheetState()
    @State private var form = NUpForm(paper: SizeMatch.defaultPaper.name)

    var body: some View {
        ToolSheetFrame(tool: .nup, help: String(localized: "Saves paper when printing: several pages shrink onto one sheet."),
                       ws: ws, st: st, note: flattenNote, apply: apply) {
            Picker("Pages per sheet", selection: $form.perSheet) {
                ForEach(PageTools.NUpOptions.counts, id: \.self) { Text("\($0)").tag($0) }
            }.pickerStyle(.segmented)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow { Text("Paper").gridColumnAlignment(.trailing); PaperMenu(name: $form.paper) }
                GridRow {
                    Text("Orientation")
                    Picker("Orientation", selection: $form.landscape) {
                        Text("Auto").tag(Bool?.none); Text("Portrait").tag(Bool?.some(false)); Text("Landscape").tag(Bool?.some(true))
                    }.pickerStyle(.segmented).labelsHidden()
                }
                GridRow {
                    Text("Order")
                    Picker("Order", selection: $form.down) { Text("Across").tag(false); Text("Down").tag(true) }
                        .pickerStyle(.segmented).labelsHidden()
                }
            }
            Toggle("Frame around each page", isOn: $form.border)
        }
        .task(id: ScopeKey(form: form, scope: st.scope, range: st.range, pages: ws.pageCount)) {
            let doc = ws.file.pdf, o = form.options(pages: Array(st.list(ws).prefix(form.perSheet)))
            await st.preview { (PageTools.previewNUp(doc, o, maxSide: thumb).map { [$0] } ?? [], String(localized: "First sheet")) }
        }
    }

    private func apply() {
        let f = form
        st.apply(ws, name: String(localized: "Pages per Sheet"), message: { String(localized: "\(plural($0, "sheet")) created.") },
                 plan: { try PageTools.nupPlan($0, f.options(pages: $1)).plan }, close: { ws.pageTool = nil })
    }
}

// MARK: Booklet

struct BookletForm: Hashable {
    var paper = "A4"
    var rightToLeft = false
    /// Millimetres.
    var gutter = 0.0
    var border = false

    func options(pages: [Int]?) -> PageTools.BookletOptions {
        PageTools.BookletOptions(sheet: PageTools.Paper.named(paper)?.size ?? PageTools.Paper.a4.size, rightToLeft: rightToLeft,
                                 gutter: gutter * PageTools.mm, border: border, pages: pages)
    }
}

struct BookletSheet: View {
    let ws: Workspace
    @State private var st = ToolSheetState()
    @State private var form = BookletForm(paper: SizeMatch.defaultPaper.name)

    var body: some View {
        let n = st.list(ws).count
        ToolSheetFrame(tool: .booklet, help: String(localized: "Print double-sided (flip on the short edge), fold in the middle, done."),
                       ws: ws, st: st, note: flattenNote, apply: apply) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow { Text("Paper").gridColumnAlignment(.trailing); PaperMenu(name: $form.paper) }
                GridRow {
                    Text("Fold gap")
                    Stepper(value: $form.gutter, in: 0...30, step: 2) { Text("\(Int(form.gutter)) mm").monospacedDigit() }
                }
            }
            Toggle("Right to left (binding on the right)", isOn: $form.rightToLeft)
            Toggle("Frame around each page", isOn: $form.border)
            Text("\(plural(n, "page")) on \(plural((n + 3) / 4, "sheet")) of paper.").font(.callout).foregroundStyle(.secondary)
        }
        .task(id: ScopeKey(form: form, scope: st.scope, range: st.range, pages: ws.pageCount)) {
            // The first sheet holds the last and the first page: plan just those four pages.
            let doc = ws.file.pdf, list = st.list(ws)
            var four = list
            if list.count > 4 { four = [list[0], list[1], list[list.count - 2], list[list.count - 1]] }
            let o = form.options(pages: four)
            await st.preview {
                guard let plan = try? PageTools.bookletPlan(doc, o).plan, let s = plan.order.first(where: { doc.index(for: $0) == NSNotFound })
                else { return ([], nil) }
                return ([PageTools.thumbnail(s, maxSide: thumb)], String(localized: "First sheet, front"))
            }
        }
    }

    private func apply() {
        let f = form
        st.apply(ws, name: String(localized: "Booklet"), message: { String(localized: "Booklet with \(plural($0, "page side")) created.") },
                 plan: { try PageTools.bookletPlan($0, f.options(pages: $1)).plan }, close: { ws.pageTool = nil })
    }
}

// MARK: Remove blank pages

struct RemoveBlankSheet: View {
    let ws: Workspace
    @State private var st = ToolSheetState()
    @State private var found: [(page: PDFPage, image: NSImage)]?
    @State private var keep: Set<ObjectIdentifier> = []
    @State private var checked = 0

    private var chosen: [PDFPage] { (found ?? []).map(\.page).filter { !keep.contains(ObjectIdentifier($0)) } }

    var body: some View {
        ToolSheetFrame(tool: .removeBlank, help: String(localized: "Pages without visible content are found and shown. Untick a page to keep it."),
                       ws: ws, st: st, scopes: false, showsPreview: false, applyTitle: String(localized: "Remove"),
                       canApply: !chosen.isEmpty, apply: apply) {
            if let found {
                if found.isEmpty {
                    Label("No blank pages found.", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                } else {
                    Text("Found \(plural(found.count, "blank page")).").font(.callout)
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 12)], spacing: 12) {
                            ForEach(found, id: \.page) { item in tile(item) }
                        }.padding(4)
                    }.frame(height: 250)
                }
            } else {
                HStack { ProgressView().controlSize(.small); Text("Looking for blank pages… \(checked) of \(ws.pageCount)").monospacedDigit().foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .task {
            // In batches, so the window stays responsive and shows progress on long documents.
            let doc = ws.file.pdf, n = doc.pageCount
            var hits: [(page: PDFPage, image: NSImage)] = []
            do {
                for start in stride(from: 0, to: n, by: 16) {
                    try await Task.sleep(for: .milliseconds(1))
                    let batch = try PageTools.blankPages(in: doc, pages: Array(start..<min(start + 16, n)))
                    hits += batch.compactMap { i in doc.page(at: i).map { (page: $0, image: PageTools.thumbnail($0, maxSide: 120)) } }
                    checked = min(start + 16, n)
                }
                found = hits
            } catch is CancellationError {
            } catch { found = []; st.error = ToolSheetState.explain(error) }
        }
    }

    private func tile(_ item: (page: PDFPage, image: NSImage)) -> some View {
        let id = ObjectIdentifier(item.page)
        let number = ws.file.pdf.index(for: item.page) + 1
        return Toggle(isOn: Binding(get: { !keep.contains(id) }, set: { if $0 { keep.remove(id) } else { keep.insert(id) } })) {
            VStack(spacing: 4) {
                Image(nsImage: item.image).resizable().aspectRatio(contentMode: .fit).frame(height: 110)
                    .background(Color.white).shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                Text("Page \(number)").font(.caption)
            }
        }
        .toggleStyle(.checkbox)
        .accessibilityLabel("Remove page \(number)")
    }

    private func apply() {
        let pages = chosen
        guard pages.count < ws.file.pdf.pageCount else { st.error = String(localized: "At least one page has to stay."); return }
        ws.file.delete(pages)
        ws.pageTool = nil
        ws.show(String(localized: "\(plural(pages.count, "blank page")) removed."))
    }
}

// MARK: Split

struct SplitSheet: View {
    enum Mode: String, CaseIterable { case every, oddEven, bookmarks, ranges, size }
    let ws: Workspace
    @State private var st = ToolSheetState()
    @State private var mode = Mode.every
    @State private var every = 1
    @State private var ranges = ""
    @State private var megabytes = 5
    @State private var parts: [PageTools.SplitPart] = []

    private var base: String { ws.file.sourceURL?.deletingPathExtension().lastPathComponent ?? String(localized: "Document") }
    private var hasOutline: Bool { (ws.file.pdf.outlineRoot?.numberOfChildren ?? 0) > 0 }

    private func splitMode() throws -> PageTools.SplitMode {
        switch mode {
        case .every: return .every(max(every, 1))
        case .oddEven: return .oddEven
        case .bookmarks: return .bookmarks
        case .size: return .maxBytes(max(megabytes, 1) * 1_000_000)
        case .ranges:
            let n = ws.file.pdf.pageCount
            let groups = ranges.split(separator: ",").map { PageScope.parseRange(String($0), count: n) }
            guard !groups.isEmpty, groups.allSatisfy({ $0 != nil }) else {
                throw PageTools.Failure.invalid(String(localized: "Enter one range per file, like 1-3, 4-9 (this PDF has \(n) pages)."))
            }
            return .ranges(groups.compactMap { $0 })
        }
    }

    var body: some View {
        ToolSheetFrame(tool: .split, help: String(localized: "Saves parts as new PDF files in a folder. This document stays as it is."),
                       ws: ws, st: st, scopes: false, showsPreview: false, applyTitle: String(localized: "Choose Folder…"),
                       canApply: !parts.isEmpty, apply: apply) {
            Picker("Split", selection: $mode) {
                Text("Every few pages").tag(Mode.every)
                Text("Odd and even pages").tag(Mode.oddEven)
                Text("At each bookmark").tag(Mode.bookmarks).disabled(!hasOutline)
                Text("Custom ranges").tag(Mode.ranges)
                Text("By file size").tag(Mode.size)
            }.pickerStyle(.radioGroup).labelsHidden()
            switch mode {
            case .every: Stepper(value: $every, in: 1...max(ws.pageCount, 1)) { Text("A new file every \(plural(every, "page"))").monospacedDigit() }
            case .ranges: TextField("One range per file, e.g. 1-3, 4-9", text: $ranges).textFieldStyle(.roundedBorder).accessibilityLabel("Ranges")
            case .size: Stepper(value: $megabytes, in: 1...500) { Text("At most \(megabytes) MB per file").monospacedDigit() }
            default: EmptyView()
            }
            if !parts.isEmpty {
                Text("Creates \(plural(parts.count, "file")):").font(.callout)
                Text(parts.prefix(4).map { "\($0.name).pdf  ·  " + String(localized: "pages \(PageTools.rangeLabel($0.pages))") }.joined(separator: "\n")
                     + (parts.count > 4 ? "\n…" : ""))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(5)
            }
        }
        .task(id: "\(mode)|\(every)|\(ranges)|\(megabytes)") {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            st.error = nil
            do {
                let m = try splitMode(), doc = ws.file.pdf, name = base
                let r = try await PageToolRunner.soon { try PageTools.splitParts(doc, m, baseName: name) }
                if !Task.isCancelled { parts = r }
            } catch {
                parts = []
                if !(mode == .ranges && ranges.isEmpty) { st.error = ToolSheetState.explain(error) }
            }
        }
    }

    private func apply() {
        guard let m = try? splitMode(), let dir = OutputFolder.choose(prompt: String(localized: "Save Here")) else { return }
        st.error = nil; st.working = true
        Task {
            defer { st.working = false }
            try? await Task.sleep(for: .milliseconds(30))   // let the spinner show before the export runs
            do {
                let files = try ws.file.exportSplit(m, baseName: base)
                let job = Unchecked(value: files)
                try await PageToolRunner.background {
                    for f in job.value { try f.data.write(to: OutputFolder.free(f.name, ext: "pdf", in: dir), options: .withoutOverwriting) }
                }
                st.doneFolder = dir
                st.doneText = String(localized: "Saved \(plural(files.count, "file")).")
                if let note = ShareActions.liftedNotice(ws.file) { ws.show(note) }
            } catch { st.error = ToolSheetState.explain(error) }
        }
    }
}

// MARK: Extract images

struct ExtractImagesSheet: View {
    let ws: Workspace
    @State private var st = ToolSheetState()

    var body: some View {
        ToolSheetFrame(tool: .extractImages, help: String(localized: "Saves the pictures inside the PDF in their original quality. This document stays as it is."),
                       ws: ws, st: st, showsPreview: false, applyTitle: String(localized: "Choose Folder…"), apply: apply) {
            Text("Photos come out as JPEG, other pictures as PNG. Each picture is saved once, named after its page.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func apply() {
        let pages: [Int]?
        do { pages = try st.pages(ws) } catch { st.error = ToolSheetState.explain(error); return }
        guard let dir = OutputFolder.choose(prompt: String(localized: "Save Here")) else { return }
        st.error = nil; st.working = true
        Task {
            defer { st.working = false }
            try? await Task.sleep(for: .milliseconds(30))
            do {
                let r = try ws.file.extractImages(pages: pages)
                guard !r.images.isEmpty else {
                    st.error = r.skipped > 0 ? String(localized: "These pages hold \(plural(r.skipped, "picture")) in a format Papyr cannot save.")
                                             : String(localized: "These pages hold no pictures.")
                    return
                }
                let job = Unchecked(value: r.images)
                try await PageToolRunner.background {
                    for img in job.value {
                        let url = URL(fileURLWithPath: img.fileName)
                        try img.data.write(to: OutputFolder.free(url.deletingPathExtension().lastPathComponent, ext: url.pathExtension, in: dir),
                                           options: .withoutOverwriting)
                    }
                }
                st.doneFolder = dir
                st.doneText = String(localized: "Saved \(plural(r.images.count, "picture"))") + (r.skipped > 0 ? String(localized: ", \(r.skipped) skipped.") : ".")
            } catch { st.error = ToolSheetState.explain(error) }
        }
    }
}
