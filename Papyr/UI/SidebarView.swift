import SwiftUI
import PDFKit
import UniformTypeIdentifiers

/// Page thumbnails: click to jump, drag to reorder, right-click for page actions.
struct SidebarView: View {
    @Bindable var ws: Workspace

    private var hasOutline: Bool { (ws.file.pdf.outlineRoot?.numberOfChildren ?? 0) > 0 }

    var body: some View {
        let _ = ws.pagesRevision
        Group {
            if ws.sidebarMode == .outline && hasOutline { OutlineList(ws: ws) } else { pageList }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if hasOutline {
                Picker("Sidebar", selection: $ws.sidebarMode) {
                    Text("Pages").tag(SidebarMode.pages)
                    Text("Outline").tag(SidebarMode.outline)
                }
                .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 10).padding(.vertical, 6)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !(ws.sidebarMode == .outline && hasOutline) { PageDragPill(ws: ws) }
        }
        .onDrop(of: DropHandler.types, isTargeted: nil) { providers in
            DropHandler.handle(ws, providers: providers, at: nil, imagesAsPages: true)
        }
    }

    private var pageList: some View {
        List(selection: $ws.selectedPages) {
            ForEach(Array(ws.pages.enumerated()), id: \.element) { index, page in
                PageRow(ws: ws, page: page, index: index)
                    .tag(ObjectIdentifier(page))
                    .listRowSeparator(.hidden)
                    .contextMenu { menu(for: page) }
            }
            .onMove { from, to in
                let pages = ws.pages
                ws.file.move(from.map { pages[$0] }, to: to)
            }
        }
        .listStyle(.sidebar)
        .onChange(of: ws.selectedPages) { _, new in
            if new.count == 1, let p = ws.pages.first(where: { new.contains(ObjectIdentifier($0)) }) { ws.goTo(p) }
        }
    }

    @ViewBuilder private func menu(for page: PDFPage) -> some View {
        let targets = ws.selectedPages.contains(ObjectIdentifier(page)) ? ws.pages.filter { ws.selectedPages.contains(ObjectIdentifier($0)) } : [page]
        Button("Rotate Left", systemImage: "rotate.left") { ws.file.rotate(targets, by: -90) }
        Button("Rotate Right", systemImage: "rotate.right") { ws.file.rotate(targets, by: 90) }
        Divider()
        Button("Insert Blank Page After", systemImage: "doc.badge.plus") { ws.file.insertBlank(after: ws.file.pdf.index(for: page)) }
        Button("Insert Pages from File…", systemImage: "doc.on.doc") { Actions.insertFile(ws, after: ws.file.pdf.index(for: page)) }
        Button("Duplicate", systemImage: "plus.square.on.square") { ws.file.duplicate(targets) }
        Button("Extract to New PDF…", systemImage: "square.and.arrow.up") { Actions.extract(ws, pages: targets) }
        Button("Document Info…", systemImage: "info.circle") { ws.showMetadataSheet = true }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { ws.file.delete(targets) }
    }
}

private struct PageRow: View {
    let ws: Workspace
    let page: PDFPage
    let index: Int
    @State private var redrawn = 0

    var body: some View {
        let _ = (ws.contentRevision, redrawn)
        let look = ThumbnailCache.look(of: page)
        VStack(spacing: 4) {
            Image(nsImage: ThumbnailCache.image(for: page))
                .resizable().scaledToFit()
                .frame(maxWidth: 130, maxHeight: 170)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor, lineWidth: ws.currentPage == index ? 2 : 0))
            Text("\(index + 1)").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .task(id: look) {
            guard !ThumbnailCache.isCurrent(page) else { return }
            try? await Task.sleep(for: .milliseconds(250))      // a picture of a scan is slow: not while things still change
            guard !Task.isCancelled else { return }
            ThumbnailCache.redraw(page)
            redrawn += 1
        }
    }
}

/// Small page pictures. A changed page keeps its old picture until `redraw`, all others are left alone.
@MainActor
enum ThumbnailCache {
    private final class Entry { let look: Int, image: NSImage; init(_ l: Int, _ i: NSImage) { look = l; image = i } }
    /// One key object per page: gone with the page, so a new page never inherits an old picture.
    private static let keys = NSMapTable<PDFPage, NSObject>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    private static let cache = NSCache<NSObject, Entry>()

    /// Changes whenever something visible on the page does.
    static func look(of page: PDFPage) -> Int {
        var h = Hasher()
        let b = page.bounds(for: .cropBox)
        for v in [b.minX, b.minY, b.width, b.height] { h.combine(v) }
        h.combine(page.rotation)
        for a in page.annotations {
            h.combine(ObjectIdentifier(a)); h.combine(a.shouldDisplay); h.combine(a.contents); h.combine(a.color); h.combine(a.interiorColor)
            h.combine(a.font); h.combine(a.fontColor); h.combine(a.border?.lineWidth); h.combine(a.widgetStringValue); h.combine(a.buttonWidgetState.rawValue)
            for v in [a.bounds.minX, a.bounds.minY, a.bounds.width, a.bounds.height] { h.combine(v) }
        }
        return h.finalize()
    }

    private static func key(_ page: PDFPage) -> NSObject {
        if let k = keys.object(forKey: page) { return k }
        let k = NSObject(); keys.setObject(k, forKey: page); return k
    }

    static func isCurrent(_ page: PDFPage) -> Bool { cache.object(forKey: key(page))?.look == look(of: page) }

    static func image(for page: PDFPage) -> NSImage { cache.object(forKey: key(page))?.image ?? redraw(page) }

    @discardableResult
    static func redraw(_ page: PDFPage) -> NSImage {
        let size = PageGeometry.displaySize(page)
        let k = 170 / max(size.height, 1)
        let img = page.thumbnail(of: CGSize(width: max(size.width * k, 20) * 2, height: 340), for: .cropBox)
        cache.setObject(Entry(look(of: page), img), forKey: key(page))
        return img
    }
}
