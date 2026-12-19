import SwiftUI
import AppKit

/// All PDFs of the Mac in one window: recently opened on top, then everything, sortable, with previews.
struct LibraryView: View {
    @State private var library = PDFLibrary.shared
    @State private var filter = ""
    @State private var sortOrder = [KeyPathComparator(\PDFItem.lastUsedSort, order: .reverse)]
    @State private var selection: Set<PDFItem.ID> = []
    @State private var scope: Scope = .all
    @State private var topRow: TopRow = .opened

    enum Scope: Hashable { case all, added, folder(String) }
    enum TopRow: Hashable { case opened, added }

    /// Derived lists, rebuilt only when their inputs change (not on every body evaluation).
    private struct Derived {
        var locations: [(name: String, count: Int)] = []
        var shown: [PDFItem] = []
        var recent: [PDFItem] = []
    }
    @State private var derived = Derived()

    private func rebuild() {
        let items = library.items
        let scoped: [PDFItem]
        switch scope {
        case .all: scoped = items
        case .added: scoped = items.filter { ($0.added ?? .distantPast) > Date().addingTimeInterval(-7 * 86400) }
        case .folder(let f): scoped = items.filter { $0.location == f }
        }
        let q = filter.trimmingCharacters(in: .whitespaces)
        let base = q.isEmpty ? scoped : scoped.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.folder.localizedCaseInsensitiveContains(q) }
        derived = Derived(
            locations: Dictionary(grouping: items, by: \.location).map { ($0.key, $0.value.count) }
                .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name },
            shown: base.sorted(using: sortOrder),
            recent: topRow == .opened ? library.recent() : library.recentlyAdded())
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            content
        }
        .searchable(text: $filter, prompt: Text("Filter"))
        .frame(minWidth: 900, minHeight: 500)
        .onAppear { library.start(); rebuild() }
        .onDisappear { library.stop() }
        .onChange(of: library.items) { rebuild() }
        .onChange(of: scope) { rebuild() }
        .onChange(of: filter) { rebuild() }
        .onChange(of: sortOrder) { rebuild() }
        .onChange(of: topRow) { rebuild() }
        .navigationTitle(Text("PDF Library"))
    }

    private var sidebar: some View {
        List(selection: Binding<Scope?>(get: { scope }, set: { scope = $0 ?? .all })) {
            Label("All PDFs", systemImage: "doc.on.doc").tag(Scope.all)
            Label("Added Last 7 Days", systemImage: "clock.badge").tag(Scope.added)
            Section("Folders") {
                ForEach(derived.locations, id: \.name) { loc in
                    HStack { Label(loc.name, systemImage: "folder"); Spacer(); Text("\(loc.count)").font(.caption).foregroundStyle(.secondary) }
                        .tag(Scope.folder(loc.name))
                }
            }
        }
        .listStyle(.sidebar)
        .frame(width: 210)
    }

    private var content: some View {
        VStack(spacing: 0) {
            let recent = derived.recent
            if filter.isEmpty, scope == .all, !recent.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("", selection: $topRow) { Text("Recently Opened").tag(TopRow.opened); Text("Recently Added").tag(TopRow.added) }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 300).padding(.horizontal, 16)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) { ForEach(recent) { RecentCard(item: $0) } }.padding(.horizontal, 16)
                    }
                }
                .padding(.vertical, 12)
                Divider()
            }
            Table(of: PDFItem.self, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Name", value: \.name) { item in
                    HStack(spacing: 8) {
                        Thumb(url: item.url, size: CGSize(width: 30, height: 40))
                        Text(item.name).lineLimit(1)
                    }
                }.width(min: 180, ideal: 260)
                TableColumn("Folder", value: \.folder) { Text($0.folder).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
                    .width(min: 160, ideal: 300)
                TableColumn("Size", value: \.size) { Text(ByteCountFormatter.string(fromByteCount: $0.size, countStyle: .file)).monospacedDigit() }
                    .width(70)
                TableColumn("Modified", value: \.modified) { Text($0.modified, format: .dateTime.day().month().year()) }
                    .width(100)
                TableColumn("Added", value: \.addedSort) { Text($0.addedSort, format: .dateTime.day().month().year()) }
                    .width(100)
                TableColumn("Last Opened", value: \.lastUsedSort) { item in
                    if let d = item.lastUsed { Text(d, format: .dateTime.day().month().year()) } else { Text("–").foregroundStyle(.tertiary) }
                }.width(100)
            } rows: {
                ForEach(derived.shown) { item in
                    TableRow(item).itemProvider { DragOut.providerForFile(item.url) }
                }
            }
            .contextMenu(forSelectionType: PDFItem.ID.self) { ids in
                Button("Open") { open(ids) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(ids.map { URL(fileURLWithPath: $0) }) }
            } primaryAction: { open($0) }
            HStack {
                Toggle("Include system and app PDFs", isOn: $library.includeSystem).toggleStyle(.checkbox).controlSize(.small)
                Spacer()
                if library.isGathering { ProgressView().controlSize(.small); Text("Searching…").font(.caption).foregroundStyle(.secondary) }
                Text(plural(derived.shown.count, "PDF")).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 7)
        }
    }

    private func open(_ ids: Set<PDFItem.ID>) {
        for id in ids { LibraryView.open(URL(fileURLWithPath: id)) }
    }

    static func open(_ url: URL) {
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error { NSApp.presentError(error) }
        }
    }
}

private struct Thumb: View {
    let url: URL
    let size: CGSize
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3).fill(.quaternary)
            if let image { Image(nsImage: image).resizable().scaledToFit() }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .task(id: url) { image = await Thumbnails.image(for: url, size: size) }
    }
}

private struct RecentCard: View {
    let item: PDFItem

    var body: some View {
        VStack(spacing: 6) {
            Thumb(url: item.url, size: CGSize(width: 96, height: 124))
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
            Text(item.name).font(.caption).lineLimit(2).multilineTextAlignment(.center).frame(width: 110)
        }
        .padding(8)
        .contentShape(Rectangle())
        .onTapGesture { LibraryView.open(item.url) }
        .onDrag { DragOut.providerForFile(item.url) }
        .help(item.folder)
    }
}
