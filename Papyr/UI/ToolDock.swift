import SwiftUI
import PDFKit

/// Floating glass tool palette plus the contextual options for the active tool. Folds into a small bubble in the corner.
struct ToolDock: View {
    @Bindable var ws: Workspace
    @AppStorage(ToolDock.foldedKey) private var folded = false
    @Namespace private var glass

    static let foldedKey = "ToolsFolded"

    var body: some View {
        VStack(alignment: folded ? .trailing : .center, spacing: 10) {
            ContextBar(ws: ws)
            GlassEffectContainer(spacing: 6) {
                if folded { bubble } else {
                    // smaller buttons before anything runs out of a narrow window
                    ViewThatFits(in: .horizontal) { palette(38); palette(33); palette(28); palette(22) }
                        .panelGlass(in: .rect(cornerRadius: 18))
                        .glassEffectID("tools", in: glass)
                        .padding(.horizontal, ws.hasBody ? 46 : 0)          // one button more: clear of the page number
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: folded ? .trailing : .center)
        .padding(.horizontal, 16)
        // a tool chosen by menu or shortcut needs its options
        .onChange(of: ws.tool) { _, tool in if tool != .browse, folded { fold(false) } }
    }

    private func palette(_ width: CGFloat) -> some View {
        HStack(spacing: 2) {
            ForEach(ws.tools) { tool in
                Button { withAnimation(.snappy(duration: 0.22)) { ws.tool = tool } } label: {
                    Image(systemName: tool.symbol)
                        .font(.system(size: width < 25 ? 12 : width < 30 ? 14 : 16, weight: .medium))
                        .frame(width: width, height: 34)
                        .foregroundStyle(ws.tool == tool ? Color.white : Color.primary)
                        .background {
                            if ws.tool == tool { RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.gradient) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text(tool.title))
                .accessibilityLabel(Text(tool.title))
            }
            Divider().frame(height: 20).padding(.horizontal, 3)
            Button { fold(true) } label: {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(width: 22, height: 34).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Hide Tools").accessibilityLabel("Hide Tools")
        }
        .padding(5)
    }

    private var bubble: some View {
        Button { fold(false) } label: {
            Image(systemName: "pencil.and.outline").font(.system(size: 18, weight: .medium))
                .frame(width: 46, height: 46).contentShape(Circle())
        }
        .buttonStyle(.plain).help("Show Tools").accessibilityLabel("Show Tools")
        .panelGlass(interactive: true, in: .circle)
        .glassEffectID("tools", in: glass)
    }

    private func fold(_ on: Bool) {
        withAnimation(.snappy(duration: 0.3)) {
            if on { ws.tool = .browse }                 // folded = reading
            folded = on
        }
    }
}

/// Keeps the palette above the system Dock when that slides in over the window.
struct DockClearance: NSViewRepresentable {
    @Binding var space: CGFloat
    static let normal: CGFloat = 26

    /// Room needed below the palette for a window ending `gap` points above the screen's bottom edge.
    static func space(gap: CGFloat, dockHeight: CGFloat?) -> CGFloat {
        guard let dockHeight else { return normal }
        return max(normal, min(dockHeight, 130) + 10 - max(gap, 0))
    }

    /// Height of a Dock that hides itself at the bottom; nil when it cannot cover the window.
    static var hidingDockHeight: CGFloat? {
        guard let d = UserDefaults(suiteName: "com.apple.dock"), d.bool(forKey: "autohide"),
              (d.string(forKey: "orientation") ?? "bottom") == "bottom" else { return nil }
        let tile = d.double(forKey: "tilesize")
        return (tile > 0 ? tile : 64) + 18
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ v: Probe, context: Context) { v.changed = { if space != $0 { space = $0 } } }

    final class Probe: NSView {
        var changed: (CGFloat) -> Void = { _ in }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            for n in [NSWindow.didMoveNotification, NSWindow.didEndLiveResizeNotification, NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didChangeScreenNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(measure), name: n, object: window)
            }
            DispatchQueue.main.async { [weak self] in self?.measure() }
        }
        @objc private func measure() {
            guard let window, let screen = window.screen else { return }
            let new = DockClearance.space(gap: window.frame.minY - screen.frame.minY, dockHeight: DockClearance.hidingDockHeight)
            DispatchQueue.main.async { [changed] in changed(new) }
        }
    }
}

/// A row that breaks into centred lines instead of running out of its bar.
struct WrapRow: Layout {
    var spacing: CGFloat = 12
    var lineSpacing: CGFloat = 8

    private struct Line { var items: [(Int, CGSize)] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func lines(_ limit: CGFloat, _ subviews: Subviews) -> [Line] {
        var out = [Line()]
        for (i, v) in subviews.enumerated() {
            var size = v.sizeThatFits(.unspecified)
            if size.width > limit { size = v.sizeThatFits(ProposedViewSize(width: limit, height: nil)) }
            guard size.width > 0 else { continue }
            if !out[out.count - 1].items.isEmpty, out[out.count - 1].width + spacing + size.width > limit + 0.5 { out.append(Line()) }
            let n = out.count - 1
            out[n].width += (out[n].items.isEmpty ? 0 : spacing) + size.width
            out[n].height = max(out[n].height, size.height)
            out[n].items.append((i, size))
        }
        return out
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let l = lines(proposal.width ?? .infinity, subviews)
        return CGSize(width: l.map(\.width).max() ?? 0, height: l.map(\.height).reduce(0, +) + CGFloat(max(l.count - 1, 0)) * lineSpacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for l in lines(max(bounds.width, 1), subviews) {
            var x = bounds.midX - l.width / 2
            for (i, size) in l.items {
                subviews[i].place(at: CGPoint(x: x, y: y + (l.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += l.height + lineSpacing
        }
    }
}

/// Glass over a page. In dark mode pages stay white and shine through, so labels get a dark ground.
private struct PanelGlass<S: InsettableShape>: ViewModifier {
    let shape: S, interactive: Bool
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.background(Color(white: 0.13).opacity(scheme == .dark ? 0.82 : 0), in: shape)
            .glassEffect(.regular.interactive(interactive), in: shape)
    }
}

extension View {
    func panelGlass(interactive: Bool = false, in shape: some InsettableShape) -> some View { modifier(PanelGlass(shape: shape, interactive: interactive)) }

    /// The glass bar above the palette.
    func contextGlass() -> some View {
        padding(.horizontal, 16).padding(.vertical, 9).panelGlass(in: .rect(cornerRadius: 20))
    }
}

private let paletteNames = ["Yellow", "Green", "Pink", "Blue", "Orange", "Red", "Black"]
private let palette: [NSColor] = [
    NSColor(srgbRed: 1, green: 0.86, blue: 0.2, alpha: 1), NSColor(srgbRed: 0.35, green: 0.85, blue: 0.4, alpha: 1),
    NSColor(srgbRed: 1, green: 0.45, blue: 0.7, alpha: 1), NSColor(srgbRed: 0.3, green: 0.6, blue: 1, alpha: 1),
    NSColor(srgbRed: 1, green: 0.6, blue: 0.15, alpha: 1), NSColor(srgbRed: 0.95, green: 0.2, blue: 0.2, alpha: 1),
    NSColor(srgbRed: 0.1, green: 0.1, blue: 0.12, alpha: 1),
]

struct ContextBar: View {
    @Bindable var ws: Workspace

    var body: some View {
        Group {
            switch ws.tool {
            case .browse:
                if ws.hasSelectedAnnotation {
                    bar { Button("Delete", systemImage: "trash", role: .destructive) { ws.canvas?.deleteSelection() } }
                }
            case .write:
                WriteBar(ws: ws)
            case .text:
                bar {
                    if let s = ws.detectedStyle {
                        Menu {
                            ForEach(Self.textFamilies(s.font), id: \.self) { fam in
                                Button(fam) { setFont(NSFontManager.shared.convert(ws.fontOverride ?? s.font, toFamily: fam)) }
                            }
                        } label: { Label(shownName(s), systemImage: "textformat") }
                            .menuStyle(.borderlessButton).fixedSize().help("Font")
                        Stepper(value: Binding(get: { s.font.pointSize }, set: { v in
                            setFont(CTFontCreateCopyWithAttributes((ws.fontOverride ?? s.font) as CTFont, v, nil, nil) as NSFont)
                        }), in: 4...144) { EmptyView() }.labelsHidden().help("Size")
                        ColorPicker("", selection: Binding(get: { Color(nsColor: s.color) }, set: { c in
                            let n = NSColor(c); ws.colorOverride = n; ws.detectedStyle?.color = n
                            ws.canvas?.restyleSelectedText(font: nil, color: n)
                        })).labelsHidden().help("Text Colour")
                        if ws.fontOverride != nil || ws.colorOverride != nil {
                            Button("Auto") { ws.fontOverride = nil; ws.colorOverride = nil }.buttonStyle(.borderless)
                        }
                        Text("Drag to move · Double-click to edit").font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text("Click text to pick it, drag to move, double-click to edit; click empty space to add text.").font(.callout).foregroundStyle(.secondary)
                    }
                }
            case .region:
                bar {
                    Text(ws.hasSelectedAnnotation ? "Drag to move · Option-drag to copy · Delete removes"
                                                  : "Drag a box around text or pictures, then drag it to move.")
                        .font(.callout).foregroundStyle(.secondary)
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                        .help("The original stays in the file under a patch (copy and search still find it); use Redact to remove it. On coloured backgrounds the patch is one colour.")
                        .accessibilityLabel("About moving areas")
                }
            case .markup:
                bar {
                    Picker("", selection: $ws.markup) { ForEach(MarkupKind.allCases, id: \.self) { Text($0.title).tag($0) } }
                        .pickerStyle(.segmented).fixedSize().labelsHidden()
                    swatches
                }
            case .draw:
                bar { swatches; Slider(value: $ws.lineWidth, in: 1...12).frame(width: 90) }
            case .shape:
                bar {
                    Picker("", selection: $ws.shape) {
                        Image(systemName: "rectangle").accessibilityLabel("Rectangle").tag(Shape.rectangle)
                        Image(systemName: "circle").accessibilityLabel("Ellipse").tag(Shape.ellipse)
                        Image(systemName: "line.diagonal").accessibilityLabel("Line").tag(Shape.line)
                        Image(systemName: "arrow.up.right").accessibilityLabel("Arrow").tag(Shape.arrow)
                    }.pickerStyle(.segmented).fixedSize().labelsHidden()
                    swatches; Slider(value: $ws.lineWidth, in: 1...12).frame(width: 80)
                    Toggle(isOn: $ws.shapeFill) { Image(systemName: "paint.bucket.classic") }.toggleStyle(.button).controlSize(.small)
                        .help("Fill the shape").accessibilityLabel("Fill")
                    if ws.shapeFill {
                        Slider(value: $ws.fillOpacity, in: 0.2...1).frame(width: 70).help("Fill opacity").accessibilityLabel("Fill Opacity")
                    }
                }
            case .sign:
                bar { signatures }
            case .fill:
                FillBar(ws: ws)
            case .image:
                bar {
                    Button("Choose Image…", systemImage: "photo.badge.plus") { ws.canvas?.pickImage() }
                    Text("or paste or drop one").font(.callout).foregroundStyle(.secondary)
                }
            case .redact:
                RedactBar(ws: ws)
            case .crop:
                bar {
                    Text("Drag to select the area to keep.").font(.callout).foregroundStyle(.secondary)
                    Toggle("All Pages", isOn: $ws.cropAllPages).toggleStyle(.switch).controlSize(.small)
                }
            case .note:
                bar { Text("Click to place a note.").font(.callout).foregroundStyle(.secondary) }
            }
        }
        .transition(.scale(scale: 0.96).combined(with: .opacity))
    }

    private func setFont(_ f: NSFont) {
        ws.fontOverride = f; ws.detectedStyle?.font = f
        ws.canvas?.restyleSelectedText(font: f, color: nil)
    }

    /// Embedded subset fonts carry a tag ("AAAAAD+Georgia"): show only the real name.
    private func shownName(_ s: TextStyle) -> String {
        s.displayName.replacing(/^[A-Z]{6}\+/, with: "")
    }

    /// Detected family first, then common installed families.
    static func textFamilies(_ font: NSFont) -> [String] {
        let common = ["Helvetica Neue", "Helvetica", "Arial", "Times New Roman", "Georgia", "Avenir Next", "Courier New", "Menlo"]
        let installed = Set(NSFontManager.shared.availableFontFamilies)
        let detected = FontMatcher.installedLookalike(font).familyName
        return ([detected].compactMap { $0 } + common).filter { installed.contains($0) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    }

    private func bar<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        WrapRow { content() }.contextGlass()
    }

    private var swatches: some View {
        HStack(spacing: 6) {
            ForEach(palette.indices, id: \.self) { i in
                let c = palette[i]
                Circle().fill(Color(nsColor: c)).frame(width: 18, height: 18)
                    .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: sameColor(c, ws.color) ? 2.5 : 0))
                    .overlay(Circle().strokeBorder(.black.opacity(0.15), lineWidth: 0.5))
                    .onTapGesture { ws.color = c }
                    .accessibilityLabel(paletteNames[i]).accessibilityAddTraits(.isButton)
            }
        }
    }

    private func sameColor(_ a: NSColor, _ b: NSColor) -> Bool {
        guard let x = a.usingColorSpace(.sRGB), let y = b.usingColorSpace(.sRGB) else { return false }
        return abs(x.redComponent - y.redComponent) + abs(x.greenComponent - y.greenComponent) + abs(x.blueComponent - y.blueComponent) < 0.02
    }

    private var signatures: some View {
        Group {
            ForEach(SignatureStore.shared.items) { item in
                if let img = SignatureStore.shared.image(for: item) {
                    Image(decorative: img, scale: 3)
                        .resizable().scaledToFit().frame(height: 28).frame(maxWidth: 110)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(.white))   // paper: the ink stays visible in dark mode
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(ws.selectedSignature == item ? Color.accentColor : Color.primary.opacity(0.12),
                                                                          lineWidth: ws.selectedSignature == item ? 2 : 1))
                        .onTapGesture { ws.selectedSignature = item }
                        .accessibilityLabel(item.label).accessibilityAddTraits(.isButton)
                        .contextMenu { Button("Remove", role: .destructive) { SignatureStore.shared.remove(item); if ws.selectedSignature == item { ws.selectedSignature = nil } } }
                }
            }
            if let once = ws.oneTimeSignature {
                Image(decorative: once, scale: 3)
                    .resizable().scaledToFit().frame(height: 28).frame(maxWidth: 110)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.white))   // paper: the ink stays visible in dark mode
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 2))
                    .accessibilityLabel("One-time signature")
                Button("Discard", systemImage: "xmark.circle.fill") { ws.oneTimeSignature = nil }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Discard the one-time signature")
            }
            Button("Add Signature…", systemImage: "plus") { ws.showSignatureSheet = true }
            Button("Date", systemImage: "calendar") { ws.placingDate = true }
                .help("Place today's date with the next click")
            if ws.placingDate { Text("Click the page to place the date.").font(.callout).foregroundStyle(.secondary) }
            else if ws.selectedSignature != nil || ws.oneTimeSignature != nil { Text("Click the page to place it.").font(.callout).foregroundStyle(.secondary) }
        }
    }
}

private struct RedactBar: View {
    @Bindable var ws: Workspace
    @State private var term = ""

    var body: some View {
        WrapRow(spacing: 10) {
            TextField("Find text to redact", text: $term).textFieldStyle(.roundedBorder).frame(width: 140)
                .onSubmit { ws.redactSearch(term) }
            if ws.redactionCount > 0 {
                Button("Clear Marks") { ws.clearMarks() }
                Button("Apply \(plural(ws.redactionCount, "Redaction"))…", systemImage: "checkmark.shield") { ws.showAreYouSure = true }
                    .buttonStyle(.borderedProminent).tint(.red)
            } else {
                Text("Drag over text or draw a box · Option always draws a box").font(.callout).foregroundStyle(.secondary)
            }
        }
        .contextGlass()
        .confirmationDialog("Redact Permanently?", isPresented: $ws.showAreYouSure) {
            Button("Redact Permanently", role: .destructive) { ws.applyRedactions() }
        } message: {
            Text("The marked areas are removed from the file for good: text, images and graphics underneath cannot be recovered. Affected pages become flat images and their text is recognized again.")
        }
    }
}
