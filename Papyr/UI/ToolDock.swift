import SwiftUI
import PDFKit

/// Floating glass tool palette plus the contextual options for the active tool.
struct ToolDock: View {
    @Bindable var ws: Workspace

    var body: some View {
        VStack(spacing: 10) {
            ContextBar(ws: ws)
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 2) {
                    ForEach(Tool.allCases) { tool in
                        Button { withAnimation(.snappy(duration: 0.22)) { ws.tool = tool } } label: {
                            Image(systemName: tool.symbol)
                                .font(.system(size: 16, weight: .medium))
                                .frame(width: 38, height: 34)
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
                }
                .padding(5)
                .glassEffect(.regular, in: .rect(cornerRadius: 18))
            }
        }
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
            case .text:
                bar {
                    if let s = ws.detectedStyle {
                        Menu {
                            ForEach(textFamilies(s.font), id: \.self) { fam in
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
                        .pickerStyle(.segmented).frame(width: 230).labelsHidden()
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
                    }.pickerStyle(.segmented).frame(width: 150).labelsHidden()
                    swatches; Slider(value: $ws.lineWidth, in: 1...12).frame(width: 80)
                    Toggle(isOn: $ws.shapeFill) { Image(systemName: "paintbucket") }.toggleStyle(.button).controlSize(.small)
                        .help("Fill the shape").accessibilityLabel("Fill")
                    if ws.shapeFill {
                        Slider(value: $ws.fillOpacity, in: 0.2...1).frame(width: 70).help("Fill opacity").accessibilityLabel("Fill Opacity")
                    }
                }
            case .sign:
                bar { signatures }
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
    private func textFamilies(_ font: NSFont) -> [String] {
        let common = ["Helvetica Neue", "Helvetica", "Arial", "Times New Roman", "Georgia", "Avenir Next", "Courier New", "Menlo"]
        let installed = Set(NSFontManager.shared.availableFontFamilies)
        let detected = FontMatcher.installedLookalike(font).familyName
        return ([detected].compactMap { $0 } + common).filter { installed.contains($0) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    }

    private func bar<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 12) { content() }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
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
        HStack(spacing: 10) {
            ForEach(SignatureStore.shared.items) { item in
                if let img = SignatureStore.shared.image(for: item) {
                    Image(decorative: img, scale: 3)
                        .resizable().scaledToFit().frame(height: 28).frame(maxWidth: 110)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(ws.selectedSignature == item ? Color.accentColor.opacity(0.25) : .clear))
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
        HStack(spacing: 10) {
            TextField("Find text to redact", text: $term).textFieldStyle(.roundedBorder).frame(width: 140)
                .onSubmit { ws.redactSearch(term) }
            Button("Mark Selection") { ws.redactSelection() }
            if ws.redactionCount > 0 {
                Button("Clear Marks") { ws.clearMarks() }
                Button("Apply \(plural(ws.redactionCount, "Redaction"))…", systemImage: "checkmark.shield") { ws.showAreYouSure = true }
                    .buttonStyle(.borderedProminent).tint(.red)
            } else {
                Text("Drag over content to redact.").font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .confirmationDialog("Redact Permanently?", isPresented: $ws.showAreYouSure) {
            Button("Redact Permanently", role: .destructive) { ws.applyRedactions() }
        } message: {
            Text("The marked areas are removed from the file for good: text, images and graphics underneath cannot be recovered. Affected pages become flat images and their text is recognized again.")
        }
    }
}
