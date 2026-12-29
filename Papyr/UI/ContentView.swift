import SwiftUI
import PDFKit
import UniformTypeIdentifiers

struct ContentView: View {
    let file: PDFFile
    @State private var ws: Workspace
    @State private var sidebar = NavigationSplitViewVisibility.all
    @State private var passwordTry = ""
    @State private var unlockFailed = false
    @State private var clearance = DockClearance.normal
    @Environment(\.openWindow) private var openWindow

    init(file: PDFFile, url: URL?) {
        self.file = file
        file.sourceURL = url
        if file.isNew { TextBody.start(in: file) }
        _ws = State(initialValue: Workspace(file: file))
    }

    var body: some View {
        Group {
            if file.pdf.isLocked { unlock } else { editor }
        }
        .frame(minWidth: 760, minHeight: 520)
    }

    private var editor: some View {
        NavigationSplitView(columnVisibility: $sidebar) {
            SidebarView(ws: ws).navigationSplitViewColumnWidth(min: 150, ideal: 170, max: 240)
        } detail: {
            ZStack(alignment: .bottom) {
                PDFViewRepresentable(workspace: ws)
                VStack(spacing: 10) {
                    if let hint = ws.sizeHint { SizeChip(ws: ws, hint: hint).transition(.move(edge: .bottom).combined(with: .opacity)) }
                    ToolDock(ws: ws)
                }.padding(.bottom, clearance).background(DockClearance(space: $clearance).frame(width: 0, height: 0))
                PageChip(ws: ws).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(16)
                if ws.hasForm && ws.tool == .browse { FormHint().frame(maxHeight: .infinity, alignment: .top).padding(.top, 12) }
                if !ws.matches.isEmpty { matchBar.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(12) }
                VStack(alignment: .trailing, spacing: 8) {
                    if let p = ws.ocrProgress { OCRChip(done: p.done, total: p.total).transition(.opacity) }
                    UpdateNotice()
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(12)
                if let busy = ws.busy { busyOverlay(busy) }
                if let toast = ws.toast {
                    Text(toast).padding(.horizontal, 16).padding(.vertical, 9).panelGlass(in: .capsule)
                        .frame(maxHeight: .infinity, alignment: .top).padding(.top, 12).transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.25), value: ws.tool)
            .animation(.snappy(duration: 0.25), value: ws.toast)
            .onDrop(of: DropHandler.types, isTargeted: nil) { providers, location in
                DropHandler.handle(ws, providers: providers, at: location, imagesAsPages: false)
            }
        }
        .toolbar { toolbar }
        .searchable(text: $ws.searchText, placement: .toolbar, prompt: Text("Search"))
        .onSubmit(of: .search) { ws.runSearch() }
        .onChange(of: ws.searchText) { _, new in if new.isEmpty { ws.runSearch() } }
        .focusedSceneValue(\.workspace, ws)
        .sheet(isPresented: $ws.showSignatureSheet) { SignatureSheet(ws: ws) }
        .sheet(isPresented: $ws.showGoToPage) { GoToPageSheet(ws: ws) }
        .sheet(isPresented: $ws.showPasswordSheet) { ProtectSheet(ws: ws) }
        .sheet(isPresented: $ws.showMetadataSheet) { MetadataSheet(ws: ws) }
        .background(WindowGuard(ws: ws))
        .sheet(isPresented: $ws.showSaveSheet) { SaveSheet(ws: ws) }
        .sheet(item: $ws.pageTool) { tool in PageToolSheet(ws: ws, tool: tool) }
        .onAppear {
            if file.convertedFrom?.conforms(to: .image) == true, !file.isDirty { ws.sizeHint = SizeMatch.forImages(file.pdf) }
            ws.refreshRedactionCount()
            ws.startAutoOCR()
            if ProcessInfo.processInfo.environment["PAPYR_LIBRARY"] != nil { openWindow(id: "library") }   // snapshot hook
        }
        .onDisappear { ws.stopAutoOCR() }
        .navigationTitle(file.convertedFrom == nil ? "" : String(localized: "Converted – Save as PDF"))
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Menu {
                Button("New Document", systemImage: "square.and.pencil") { NSDocumentController.shared.newDocument(nil) }
                Button("Open…", systemImage: "folder") { WelcomeView.openPanel(types: PDFFile.readableContentTypes) }
            } label: { Label("New or Open", systemImage: "plus") }
                .help("Create or open a document").accessibilityLabel("New or Open")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { PapyrApp.undo(ws, redo: false) } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .disabled(!ws.canUndo).help("Undo").accessibilityLabel("Undo")
            Button { PapyrApp.undo(ws, redo: true) } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .disabled(!ws.canRedo).help("Redo").accessibilityLabel("Redo")
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItemGroup(placement: .primaryAction) {
            Button { openWindow(id: "library") } label: { Label("PDF Library", systemImage: "square.grid.2x2") }
                .help("Open the PDF Library").accessibilityLabel("PDF Library")
            Menu {
                Button("Blank Page", systemImage: "doc") { file.insertBlank(after: ws.currentPage) }
                Button("Pages from File…", systemImage: "doc.on.doc") { Actions.insertFile(ws, after: ws.currentPage) }
            } label: { Label("Add Pages", systemImage: "plus.rectangle.on.rectangle") }
                .help("Add pages").accessibilityLabel("Add Pages")
            Button { ws.showToolGrid.toggle() } label: { Label("Tools", systemImage: "wand.and.stars").labelStyle(.titleAndIcon) }
                .help("Page tools: page size, page numbers, watermark, split and more (⇧⌘T)").accessibilityLabel("Tools")
                .popover(isPresented: $ws.showToolGrid, arrowEdge: .bottom) {
                    PageToolsGrid(ws: ws) { tool in ws.showToolGrid = false; ws.pageTool = tool }
                }
            Button { ws.recognizeText() } label: { Label("Recognize Text", systemImage: "text.viewfinder") }
                .help("Recognize text to make scans searchable").accessibilityLabel("Recognize Text")
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button("Share…", systemImage: "square.and.arrow.up") { ShareActions.share(ws) }
                Divider()
                Button("Save a Copy…", systemImage: "doc.badge.arrow.up") { Actions.saveCopy(ws) }
                Button("Save with Password…", systemImage: "lock") { ws.showPasswordSheet = true }
                Button("Document Info…", systemImage: "info.circle") { ws.showMetadataSheet = true }
                Button("Save Reduced Copy…", systemImage: "arrow.down.right.and.arrow.up.left") { ShareActions.saveReducedCopy(ws) }
                Button("Export Pages as Images…", systemImage: "photo.on.rectangle") { Actions.exportImages(ws, pages: ws.pages) }
                Button("Print…", systemImage: "printer") { Actions.print(ws) }
            } label: { Label("Share", systemImage: "square.and.arrow.up") }
                .help("Share, export or print").accessibilityLabel("Share")
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            Button("Save") { ws.requestSave() }
                .buttonStyle(.borderedProminent)
                .disabled(!ws.dirty).help("Save changes").accessibilityLabel("Save")
        }
    }

    /// Search results navigator; lives on the canvas so the toolbar never runs out of room.
    private var matchBar: some View {
        HStack(spacing: 6) {
            Button { ws.nextMatch(-1) } label: { Image(systemName: "chevron.up") }
                .help("Previous Match").accessibilityLabel("Previous Match")
            Button { ws.nextMatch(1) } label: { Image(systemName: "chevron.down") }
                .help("Next Match").accessibilityLabel("Next Match")
            Text("Match \(ws.matchIndex + 1) of \(ws.matches.count)").font(.callout).monospacedDigit()
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .panelGlass(in: .capsule)
    }

    private func busyOverlay(_ text: String) -> some View {
        VStack(spacing: 10) {
            if let p = ws.progress { ProgressView(value: p).frame(width: 220) } else { ProgressView().controlSize(.small) }
            Text(text).font(.callout)
        }
        .padding(22).panelGlass(in: .rect(cornerRadius: 20))
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.12))
    }

    private var unlock: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill").font(.system(size: 34)).foregroundStyle(.secondary)
            Text("This PDF is password protected").font(.headline)
            SecureField("Password", text: $passwordTry).frame(width: 220).onSubmit(tryUnlock)
                .onChange(of: passwordTry) { _, new in if !new.isEmpty { unlockFailed = false } }
            if unlockFailed {
                Text("Wrong password. Check Caps Lock and try again.").font(.callout).foregroundStyle(.red)
            }
            Button("Unlock", action: tryUnlock).buttonStyle(.borderedProminent)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func tryUnlock() {
        if file.pdf.unlock(withPassword: passwordTry) {
            file.unlockPassword = passwordTry   // saving re-encrypts with it
            file.liftRestrictionsAfterUnlock()
            file.notify(pages: true); ws.pagesChanged(); ws.startAutoOCR()
        } else {
            unlockFailed = true
        }
        passwordTry = ""
    }
}
