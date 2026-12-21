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

    var body: some View {
        let _ = ws.contentRevision
        VStack(spacing: 4) {
            Image(nsImage: ThumbnailCache.image(for: page, revision: ws.contentRevision, text: ws.body))
                .resizable().scaledToFit()
                .frame(maxWidth: 130, maxHeight: 170)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor, lineWidth: ws.currentPage == index ? 2 : 0))
            Text("\(index + 1)").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }
}

@MainActor
enum ThumbnailCache {
    private static let cache = NSCache<NSString, NSImage>()
    static func image(for page: PDFPage, revision: Int, text: TextBody? = nil) -> NSImage {
        let b = page.bounds(for: .cropBox)
        let key = "\(ObjectIdentifier(page).hashValue)-\(revision)-\(page.rotation)-\(Int(b.width))x\(Int(b.height))" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let size = PageGeometry.displaySize(page)
        let k = 170 / max(size.height, 1)
        let img = text?.thumbnail(of: page, height: 340) ?? page.thumbnail(of: CGSize(width: max(size.width * k, 20) * 2, height: 340), for: .cropBox)
        cache.setObject(img, forKey: key)
        return img
    }
}
