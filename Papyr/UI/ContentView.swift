import SwiftUI
import PDFKit
import UniformTypeIdentifiers

struct ContentView: View {
    let file: PDFFile
    @State private var ws: Workspace
    @State private var sidebar = NavigationSplitViewVisibility.all
    @State private var password = ""
    @State private var passwordTry = ""
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow

    init(file: PDFFile) {
        self.file = file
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
                ToolDock(ws: ws).padding(.bottom, 16)
                if let busy = ws.busy { busyOverlay(busy) }
                if let toast = ws.toast {
                    Text(toast).padding(.horizontal, 16).padding(.vertical, 9).glassEffect(.regular, in: .capsule)
                        .frame(maxHeight: .infinity, alignment: .top).padding(.top, 12).transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.25), value: ws.tool)
            .animation(.snappy(duration: 0.25), value: ws.toast)
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in handleDrop(providers) }
        }
        .toolbar { toolbar }
        .searchable(text: $ws.searchText, placement: .toolbar, prompt: Text("Search"))
        .onSubmit(of: .search) { ws.runSearch() }
        .onChange(of: ws.searchText) { _, new in if new.isEmpty { ws.runSearch() } }
        .focusedSceneValue(\.workspace, ws)
        .sheet(isPresented: $ws.showSignatureSheet) { SignatureSheet(ws: ws) }
        .sheet(isPresented: $ws.showPasswordSheet) { passwordSheet }
        .onAppear {
            file.undoManager = undoManager; ws.refreshRedactionCount()
            if ProcessInfo.processInfo.environment["PAPYR_LIBRARY"] != nil { openWindow(id: "library") }   // snapshot hook
        }
        .onChange(of: undoManager) { _, new in file.undoManager = new }
        .navigationTitle(file.convertedFrom == nil ? "" : String(localized: "Converted – save as PDF"))
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { openWindow(id: "library") } label: { Label("PDF Library", systemImage: "square.grid.2x2") }
                .help("All PDFs on this Mac")
            Menu {
                Button("Blank Page", systemImage: "doc") { file.insertBlank(after: ws.currentPage) }
                Button("From File…", systemImage: "doc.on.doc") { Actions.insertFile(ws, after: ws.currentPage) }
            } label: { Label("Add Pages", systemImage: "plus.rectangle.on.rectangle") }
            Button { ws.recognizeText() } label: { Label("Recognize Text", systemImage: "text.viewfinder") }
                .help("Recognize text (OCR) – makes scans searchable")
            Menu {
                Button("Zoom to Fit") { ws.canvas?.autoScales = true }
                Button("Actual Size") { ws.canvas?.autoScales = false; ws.canvas?.scaleFactor = 1 }
                Button("Zoom In") { ws.canvas?.zoomIn(nil) }
                Button("Zoom Out") { ws.canvas?.zoomOut(nil) }
            } label: { Label("Zoom", systemImage: "plus.magnifyingglass") }
            Menu {
                Button("Save a Copy…", systemImage: "doc.badge.arrow.up") { Actions.saveCopy(ws) }
                Button("Save with Password…", systemImage: "lock") { ws.showPasswordSheet = true }
                Button("Export Pages as Images…", systemImage: "photo.on.rectangle") { Actions.exportImages(ws, pages: ws.pages) }
                Button("Print…", systemImage: "printer") { Actions.print(ws) }
            } label: { Label("Share", systemImage: "square.and.arrow.up") }
        }
        ToolbarItem(placement: .navigation) {
            if !ws.matches.isEmpty {
                HStack(spacing: 4) {
                    Button { ws.nextMatch(-1) } label: { Image(systemName: "chevron.up") }
                    Button { ws.nextMatch(1) } label: { Image(systemName: "chevron.down") }
                    Text("\(ws.matchIndex + 1)/\(ws.matches.count)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
    }

    private func busyOverlay(_ text: String) -> some View {
        VStack(spacing: 10) {
            ProgressView(value: ws.progress ?? 0).frame(width: 220)
            Text(text).font(.callout)
        }
        .padding(22).glassEffect(.regular, in: .rect(cornerRadius: 20))
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.12))
    }

    private var unlock: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill").font(.system(size: 34)).foregroundStyle(.secondary)
            Text("This PDF is password protected").font(.headline)
            SecureField("Password", text: $passwordTry).frame(width: 220).onSubmit(tryUnlock)
            Button("Unlock", action: tryUnlock).buttonStyle(.borderedProminent)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func tryUnlock() {
        if file.pdf.unlock(withPassword: passwordTry) { file.notify(pages: true); ws.pagesChanged() }
        passwordTry = ""
    }

    private var passwordSheet: some View {
        VStack(spacing: 14) {
            Text("Save with Password").font(.headline)
            SecureField("Password", text: $password).frame(width: 240)
            HStack {
                Button("Cancel", role: .cancel) { ws.showPasswordSheet = false; password = "" }
                Button("Save…") { ws.showPasswordSheet = false; Actions.saveCopy(ws, password: password); password = "" }
                    .buttonStyle(.borderedProminent).disabled(password.isEmpty)
            }
        }.padding(24)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async {
                    let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
                    if let type, type.conforms(to: .image), let img = NSImage(contentsOf: url) { ws.canvas?.placeImage(img) }
                    else { Actions.insert(ws, urls: [url], after: ws.currentPage) }
                }
            }
        }
        return accepted
    }
}
