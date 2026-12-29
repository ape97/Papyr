// Composes README media: the raw Papyr window captured by the demo mode (Papyr/App/Demo.swift) on a fake macOS 26-style
// desktop: soft wallpaper in the icon's colours, menu bar with Papyr's real menus, window shadow, pointer, caption pill.
// Usage:
//   swift scripts/compose.swift --frames <sceneDir> <outDir> <icon.png>
//     sceneDir holds frames.json and the window PNGs it names; writes <outDir>/frame-NNN.png (1200 x 750 px, a 1280 x 800 pt
//     desktop) and <outDir>/frames.txt, a list for ffmpeg's concat demuxer.
//   swift scripts/compose.swift --stills <stillsDir> <outDir> <icon.png> <light|dark>
//     composes every <stillsDir>/*.png at 2x on a desktop sized to the window, and hero.png (the edit-text window on the
//     full 1280 x 800 pt desktop) when edit-text.png exists.
//   swift scripts/compose.swift --panel <mcpDir> <outDir> <icon.png> <light|dark>
//     writes <outDir>/mcp.png: a plain terminal-like window with the calls and results in mcpDir/transcript.json
//     (scripts/mcp_panel.py) and the rendered page in mcpDir/page.png.
// The wallpaper colours are sampled from the app icon (light: lighter, dark: darker). Menu bar 37 pt, measured on macOS 27.
import AppKit
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 5, ["--frames", "--stills", "--panel"].contains(args[1]) else {
    FileHandle.standardError.write(Data("usage: compose.swift --frames sceneDir outDir icon.png | --stills stillsDir outDir icon.png light|dark | --panel mcpDir outDir icon.png light|dark\n".utf8)); exit(2)
}
let mode = args[1], inDir = args[2], outDir = args[3], iconPath = args[4]
let barHeight: CGFloat = 37, margin: CGFloat = 48, edge: CGFloat = 12, spacing: CGFloat = 20
/// The GIF desktop: 1280 x 800 pt written at 1200 x 750 px; the caption pill sits in the band below the window.
let screen = CGSize(width: 1280, height: 800), captionBand: CGFloat = 61, topGap: CGFloat = 22
/// Pixels per point of the written images.
var outputScale: CGFloat = 2
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func fail(_ s: String) -> Never { FileHandle.standardError.write(Data("compose: \(s)\n".utf8)); exit(1) }

func load(_ path: String) -> CGImage {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        fail("missing \(path)")
    }
    return image
}

/// Two colours of the icon's gradient: the warm highlight at the top left and the deep tone at the bottom right
/// (sampled beside the white glyph).
func iconColors(_ path: String) -> ([CGFloat], [CGFloat]) {
    let img = load(path), n = 64
    var px = [UInt8](repeating: 0, count: n * n * 4)
    let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: sRGB,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: n, height: n))
    func avg(_ x0: Int, _ y0: Int) -> [CGFloat] {   // top-left origin, 4 x 4 block
        var c: [CGFloat] = [0, 0, 0], k: CGFloat = 0
        for y in y0..<y0 + 4 { for x in x0..<x0 + 4 {
            let i = ((n - 1 - y) * n + x) * 4, a = CGFloat(px[i + 3])
            guard a > 200 else { continue }
            for j in 0..<3 { c[j] += CGFloat(px[i + j]) / a }
            k += 1
        } }
        return k > 0 ? c.map { $0 / k } : [0.5, 0.5, 0.5]
    }
    return (avg(14, 14), avg(46, 48))
}
let (colorA, colorB) = iconColors(iconPath)
func mix(_ c: [CGFloat], _ with: CGFloat, _ t: CGFloat, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: c[0] + (with - c[0]) * t, green: c[1] + (with - c[1]) * t, blue: c[2] + (with - c[2]) * t, alpha: alpha)
}

/// Creates a top-down context (y = 0 is the top edge) of the given size in points.
func canvas(width: CGFloat, height: CGFloat) -> CGContext {
    let ctx = CGContext(data: nil, width: Int((width * outputScale).rounded()), height: Int((height * outputScale).rounded()), bitsPerComponent: 8,
                        bytesPerRow: 0, space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: outputScale, y: outputScale)
    ctx.translateBy(x: 0, y: height); ctx.scaleBy(x: 1, y: -1)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
    return ctx
}

/// Wallpaper: a diagonal gradient in the icon's colours with two soft glows, so the scene reads like a desktop.
func wallpaper(_ ctx: CGContext, width: CGFloat, height: CGFloat, dark: Bool) {
    let base = dark ? [mix(colorB, 0, 0.55), mix(colorB, 0, 0.82)] : [mix(colorA, 1, 0.62), mix(colorB, 1, 0.68)]
    ctx.drawLinearGradient(CGGradient(colorsSpace: sRGB, colors: base as CFArray, locations: [0, 1])!,
                           start: .zero, end: CGPoint(x: width, y: height), options: [])
    for (color, center, radius) in [(colorA, CGPoint(x: width * 0.85, y: height * 0.12), max(width, height) * 0.75),
                                    (colorB, CGPoint(x: width * 0.05, y: height * 0.95), max(width, height) * 0.6)] {
        let glow = dark ? [mix(color, 0, 0.3, alpha: 0.5), mix(color, 0, 0.3, alpha: 0)]
                        : [mix(color, 1, 0.35, alpha: 0.5), mix(color, 1, 0.35, alpha: 0)]
        ctx.drawRadialGradient(CGGradient(colorsSpace: sRGB, colors: glow as CFArray, locations: [0, 1])!,
                               startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }
}

func glyph(_ name: String, ink: NSColor, size: CGFloat = 14) -> NSImage? {
    let config = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
    guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return nil }
    return NSImage(size: base.size, flipped: false) { r in base.draw(in: r); ink.set(); r.fill(using: .sourceIn); return true }
}

func drawGlyph(_ g: NSImage, x: CGFloat) {
    g.draw(in: NSRect(x: x, y: ((barHeight - g.size.height) / 2).rounded(), width: g.size.width, height: g.size.height), from: .zero,
           operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
}

/// Generic system items right to left: Control Center, Spotlight, Wi-Fi, battery; the clock at the right edge.
let systemGlyphs = ["switch.2", "magnifyingglass", "wifi", "battery.100percent"]

/// Menu bar along the top edge: transparent as in macOS 26 and later, only a faint shade for legibility.
/// Left: Apple logo, the bold app name and the app's menus; right: status items and the clock.
func menuBar(_ ctx: CGContext, width: CGFloat, menus: [String], dark: Bool) {
    let shade = dark ? [CGColor(gray: 0, alpha: 0.28), CGColor(gray: 0, alpha: 0.12)] : [CGColor(gray: 1, alpha: 0.45), CGColor(gray: 1, alpha: 0.25)]
    ctx.drawLinearGradient(CGGradient(colorsSpace: sRGB, colors: shade as CFArray, locations: [0, 1])!,
                           start: .zero, end: CGPoint(x: 0, y: barHeight), options: [])
    let ink = dark ? NSColor.white : NSColor.black
    var x: CGFloat = 20
    if let apple = glyph("apple.logo", ink: ink, size: 15) { drawGlyph(apple, x: x); x += apple.size.width + spacing + 2 }
    for (i, title) in (["Papyr"] + menus).enumerated() {
        let t = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13.5, weight: i == 0 ? .bold : .medium), .foregroundColor: ink])
        t.draw(at: NSPoint(x: x, y: (barHeight - t.size().height) / 2))
        x += t.size().width + spacing
    }
    let clock = NSAttributedString(string: "Mon Jun 8  9:41 AM", attributes: [.font: NSFont.systemFont(ofSize: 13.5, weight: .medium), .foregroundColor: ink])
    var r = width - edge - clock.size().width
    clock.draw(at: NSPoint(x: r, y: (barHeight - clock.size().height) / 2))
    for name in systemGlyphs {
        guard let g = glyph(name, ink: ink) else { continue }
        r -= spacing + g.size.width
        drawGlyph(g, x: r)
    }
}

/// The window image with a macOS-like two-layer shadow that follows its transparent rounded corners. Shadow offsets and
/// blur are in device pixels with y up, hence the scaling and the negative offsets. `buttons` (window points) get the
/// active close / minimize / zoom colours, because the recorded app never becomes the active one.
func drawWindow(_ ctx: CGContext, _ img: CGImage, in r: CGRect, dark: Bool, buttons: [[CGFloat]] = []) {
    func place() {
        ctx.saveGState(); ctx.translateBy(x: 0, y: r.maxY); ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(x: r.minX, y: 0, width: r.width, height: r.height)); ctx.restoreGState()
    }
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -20 * outputScale), blur: 50 * outputScale, color: CGColor(gray: 0, alpha: dark ? 0.6 : 0.3))
    place()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -1 * outputScale), blur: 3 * outputScale, color: CGColor(gray: 0, alpha: dark ? 0.6 : 0.25))
    place()
    ctx.restoreGState()
    let s = r.width * 2 / CGFloat(img.width)   // window points -> desktop points (captures have 2 px per point)
    let colors: [(CGFloat, CGFloat, CGFloat)] = [(1, 0.373, 0.341), (0.996, 0.737, 0.18), (0.157, 0.784, 0.251)]
    for (b, c) in zip(buttons, colors) where b.count == 4 {
        let d = min(b[2], b[3]) * s, box = CGRect(x: r.minX + (b[0] + b[2] / 2) * s - d / 2, y: r.minY + (b[1] + b[3] / 2) * s - d / 2, width: d, height: d)
        ctx.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)); ctx.fillEllipse(in: box)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.12)); ctx.setLineWidth(0.5); ctx.strokeEllipse(in: box.insetBy(dx: 0.25, dy: 0.25))
    }
}

/// The standard black arrow pointer with its white outline, tip at `tip`.
func arrow(_ ctx: CGContext, at tip: CGPoint) {
    let points: [CGPoint] = [(0, 0), (0, 16.5), (4, 12.8), (6.7, 18.8), (9.4, 17.6), (6.8, 11.8), (12, 11.8)].map { CGPoint(x: tip.x + $0.0, y: tip.y + $0.1) }
    let path = CGMutablePath(); path.addLines(between: points); path.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -1.5 * outputScale), blur: 3 * outputScale, color: CGColor(gray: 0, alpha: 0.45))
    ctx.setLineJoin(.round); ctx.setLineWidth(2.2); ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
    ctx.addPath(path); ctx.strokePath()
    ctx.restoreGState()
    ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.addPath(path); ctx.fillPath()
}

let accent = CGColor(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 1)
/// Click ripple: `pulse` counts down 5…1 over the frames after a click; the ring grows and fades.
func ripple(_ ctx: CGContext, at p: CGPoint, pulse: Int) {
    let k = CGFloat(5 - pulse) / 4, r = 9 + 15 * k
    let box = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
    ctx.setFillColor(accent.copy(alpha: 0.28 * (1 - k) + 0.06)!); ctx.fillEllipse(in: box)
    ctx.setStrokeColor(accent.copy(alpha: 0.9 * (1 - k) + 0.15)!); ctx.setLineWidth(2); ctx.strokeEllipse(in: box)
}

func pill(_ ctx: CGContext, _ text: String, centre: CGPoint, size: CGFloat, maxWidth: CGFloat) {
    let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingTail
    let label = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: NSColor.white,
                                                              .paragraphStyle: style])
    let s = label.size(), w = min(s.width, maxWidth - size * 1.8)
    if s.width > w { FileHandle.standardError.write(Data("compose: caption too long, truncated: \(text)\n".utf8)) }
    let r = CGRect(x: centre.x - w / 2 - size * 0.9, y: centre.y - s.height / 2 - size * 0.45, width: w + size * 1.8, height: s.height + size * 0.9)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -3 * outputScale), blur: 10 * outputScale, color: CGColor(gray: 0, alpha: 0.4))
    ctx.setFillColor(CGColor(gray: 0.08, alpha: 0.84)); ctx.addPath(CGPath(roundedRect: r, cornerWidth: r.height / 2, cornerHeight: r.height / 2, transform: nil)); ctx.fillPath()
    ctx.restoreGState()
    label.draw(in: NSRect(x: r.minX + size * 0.9, y: r.minY + size * 0.45, width: w, height: s.height))
}

/// ImageIO adds an eXIf chunk (pixel size) even without properties; keep only the chunks needed to display the image.
func stripMetadata(_ png: Data) -> Data {
    let keep: Set<String> = ["IHDR", "PLTE", "IDAT", "IEND", "sRGB"]
    var out = png.prefix(8), i = 8
    while i + 12 <= png.count {
        let length = png[i..<i + 4].reduce(0) { $0 << 8 | Int($1) }
        if keep.contains(String(decoding: png[i + 4..<i + 8], as: UTF8.self)) { out += png[i..<i + 12 + length] }
        i += 12 + length
    }
    return out
}

func write(_ ctx: CGContext, to path: String) {
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { exit(1) }
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    guard CGImageDestinationFinalize(dest) else { exit(1) }
    do { try stripMetadata(data as Data).write(to: URL(fileURLWithPath: path)) } catch { fail("cannot write \(path)") }
}

/// Where the window sits on the GIF desktop: centred between menu bar and caption band, scaled down only if too large.
func windowRect(_ img: CGImage, captureScale: CGFloat) -> (CGRect, CGFloat) {
    let w = CGFloat(img.width) / captureScale, h = CGFloat(img.height) / captureScale
    let areaTop = barHeight + topGap, areaH = screen.height - areaTop - captionBand, areaW = screen.width - 2 * margin
    let s = min(1, areaW / w, areaH / h)
    return (CGRect(x: ((screen.width - w * s) / 2).rounded(), y: (areaTop + (areaH - h * s) / 2).rounded(), width: w * s, height: h * s), s)
}

// MARK: Frames (GIF scenes)

struct Frame: Decodable { let file: String; let duration: Double; let pulse: Int; let caption: String; let cursor: [CGFloat]?; let buttons: [[CGFloat]]? }
struct Scene: Decodable { let scale: CGFloat; let dark: Bool; let menus: [String]; let frames: [Frame] }

func composeFrames() {
    guard let data = FileManager.default.contents(atPath: "\(inDir)/frames.json") else { fail("missing \(inDir)/frames.json") }
    let scene: Scene
    do { scene = try JSONDecoder().decode(Scene.self, from: data) } catch { fail("invalid frames.json: \(error)") }
    guard !scene.frames.isEmpty else { fail("no frames in \(inDir)") }
    outputScale = 1200 / screen.width
    // Equal consecutive frames (same image, pointer and caption, no ripple) become one longer frame.
    var merged: [(Frame, Double)] = []
    for f in scene.frames {
        if let (last, d) = merged.last, last.file == f.file, last.caption == f.caption, last.cursor == f.cursor, last.pulse == 0, f.pulse == 0 {
            merged[merged.count - 1] = (last, d + f.duration)
        } else { merged.append((f, f.duration)) }
    }
    var cache: [String: CGImage] = [:]
    var list = ""
    for (i, (f, duration)) in merged.enumerated() {
        let img = cache[f.file] ?? load("\(inDir)/\(f.file)"); cache[f.file] = img
        let ctx = canvas(width: screen.width, height: screen.height)
        wallpaper(ctx, width: screen.width, height: screen.height, dark: scene.dark)
        menuBar(ctx, width: screen.width, menus: scene.menus, dark: scene.dark)
        let (r, s) = windowRect(img, captureScale: scene.scale)
        drawWindow(ctx, img, in: r, dark: scene.dark, buttons: f.buttons ?? [])
        if let c = f.cursor, c.count == 2 {
            let tip = CGPoint(x: r.minX + c[0] * s, y: r.minY + c[1] * s)
            if f.pulse > 0 { ripple(ctx, at: tip, pulse: f.pulse) }
            arrow(ctx, at: tip)
        }
        if !f.caption.isEmpty {
            pill(ctx, f.caption, centre: CGPoint(x: screen.width / 2, y: screen.height - captionBand / 2), size: 15, maxWidth: screen.width - 2 * margin)
        }
        let name = String(format: "frame-%03d.png", i)
        write(ctx, to: "\(outDir)/\(name)")
        list += "file '\(name)'\nduration \(String(format: "%.4f", duration))\n"
    }
    // The concat demuxer ignores the last entry's duration unless the file is listed once more.
    list += "file '\(String(format: "frame-%03d.png", merged.count - 1))'\n"
    do { try list.write(toFile: "\(outDir)/frames.txt", atomically: true, encoding: .utf8) }
    catch { FileHandle.standardError.write(Data("compose: cannot write frames.txt: \(error)\n".utf8)); exit(1) }
    print("\(outDir)/frames.txt (\(merged.count) frames)")
}

// MARK: Stills

func composeStills(dark: Bool) {
    let menus = FileManager.default.contents(atPath: "\(inDir)/menus.json").flatMap { try? JSONDecoder().decode([String].self, from: $0) }
        ?? ["File", "Edit", "View", "Tools", "Window", "Help"]
    let files = ((try? FileManager.default.contentsOfDirectory(atPath: inDir)) ?? []).filter { $0.hasSuffix(".png") }.sorted()
    guard !files.isEmpty else { fail("no stills in \(inDir)") }
    outputScale = 2
    func buttons(_ file: String) -> [[CGFloat]] {
        let json = "\(inDir)/\((file as NSString).deletingPathExtension).json"
        return FileManager.default.contents(atPath: json).flatMap { try? JSONDecoder().decode([[CGFloat]].self, from: $0) } ?? []
    }
    for file in files {
        let img = load("\(inDir)/\(file)")
        let w = CGFloat(img.width) / 2, h = CGFloat(img.height) / 2
        // A desktop just large enough for the window and a readable menu bar.
        let width = max(w + 2 * margin, 980), height = barHeight + 28 + h + margin
        let ctx = canvas(width: width, height: height)
        wallpaper(ctx, width: width, height: height, dark: dark)
        menuBar(ctx, width: width, menus: menus, dark: dark)
        drawWindow(ctx, img, in: CGRect(x: ((width - w) / 2).rounded(), y: barHeight + 28, width: w, height: h), dark: dark, buttons: buttons(file))
        write(ctx, to: "\(outDir)/\(file)")
        print("\(outDir)/\(file)")
    }
    if files.contains("edit-text.png") {   // hero: the editor on the full desktop, as in the animations
        let img = load("\(inDir)/edit-text.png")
        let ctx = canvas(width: screen.width, height: screen.height)
        wallpaper(ctx, width: screen.width, height: screen.height, dark: dark)
        menuBar(ctx, width: screen.width, menus: menus, dark: dark)
        let (r, _) = windowRect(img, captureScale: 2)
        let centred = CGRect(x: r.minX, y: (barHeight + (screen.height - barHeight - r.height) / 2).rounded(), width: r.width, height: r.height)
        drawWindow(ctx, img, in: centred, dark: dark, buttons: buttons("edit-text.png"))
        write(ctx, to: "\(outDir)/hero.png")
        print("\(outDir)/hero.png")
    }
}

// MARK: MCP panel

/// The transcript of a real papyr-mcp run as a neutral terminal-like window. Results are cut to the telling fields.
func composePanel(dark: Bool) {
    guard let data = FileManager.default.contents(atPath: "\(inDir)/transcript.json"),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let request = json["request"] as? String, let steps = json["steps"] as? [[String: Any]] else { fail("no transcript in \(inDir)") }
    let page = load("\(inDir)/page.png")
    let ink = dark ? NSColor(white: 0.92, alpha: 1) : NSColor(white: 0.12, alpha: 1), faint = ink.withAlphaComponent(0.55)
    let accent = dark ? NSColor(srgbRed: 0.55, green: 0.75, blue: 1, alpha: 1) : NSColor(srgbRed: 0.05, green: 0.34, blue: 0.75, alpha: 1)
    func value(_ v: Any) -> String {
        if let s = v as? String { return "\"\(s)\"" }
        if let n = v as? NSNumber { return CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue }
        return "[" + ((v as? [Any]) ?? []).map(value).joined(separator: ", ") + "]"
    }
    func fields(_ d: [String: Any], _ keys: [String]) -> String { keys.compactMap { k in d[k].map { "\(k): \(value($0))" } }.joined(separator: "   ") }
    var rows: [(String, NSColor, NSFont.Weight, CGFloat)] = [("Example request", faint, .regular, 0), (request, ink, .semibold, 0)]
    for step in steps {
        guard let tool = step["tool"] as? String, let a = step["args"] as? [String: Any], let r = step["result"] as? [String: Any] else { fail("bad step") }
        rows.append((tool, accent, .bold, 14))
        rows.append((fields(a, ["path", "query", "page", "dpi", "crop"]), faint, .regular, 0))
        var shown = fields(r, ["output", "count", "areas", "verified_gone", "metadata_cleared"])
        if let first = (r["matches"] as? [[String: Any]])?.first { shown += "   " + fields(first, ["page", "text"]) }
        if !shown.isEmpty { rows.append(("\u{2192} " + shown, ink, .regular, 0)) }
    }
    rows.append(("\u{2192} image of the saved copy:", ink, .regular, 0))

    let pad: CGFloat = 28, title: CGFloat = 38, line: CGFloat = 20
    let pageSize = CGSize(width: CGFloat(page.width) / 2, height: CGFloat(page.height) / 2)
    let window = CGSize(width: 860, height: title + 18 + rows.reduce(0) { $0 + line + $1.3 } + 10 + pageSize.height + 44)
    outputScale = 2
    let width = window.width + 2 * margin, height = window.height + 2 * margin
    let ctx = canvas(width: width, height: height)
    wallpaper(ctx, width: width, height: height, dark: dark)
    let r = CGRect(x: margin, y: margin, width: window.width, height: window.height)
    let shape = CGPath(roundedRect: r, cornerWidth: 12, cornerHeight: 12, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -20 * outputScale), blur: 50 * outputScale, color: CGColor(gray: 0, alpha: dark ? 0.6 : 0.3))
    ctx.addPath(shape); ctx.setFillColor(CGColor(gray: dark ? 0.11 : 0.985, alpha: 1)); ctx.fillPath()
    ctx.restoreGState()
    for (i, c) in [(1.0, 0.37, 0.34), (1.0, 0.74, 0.18), (0.16, 0.79, 0.25)].enumerated() {
        ctx.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: r.minX + 14 + 20 * CGFloat(i), y: r.minY + 13, width: 12, height: 12))
    }
    func text(_ s: String, _ color: NSColor, _ weight: NSFont.Weight, x: CGFloat, y: CGFloat, size: CGFloat = 12.5) {
        let t = NSAttributedString(string: s, attributes: [.font: NSFont.monospacedSystemFont(ofSize: size, weight: weight), .foregroundColor: color])
        guard x + t.size().width <= r.maxX - 12 else { fail("line too long for the panel: \(s)") }
        t.draw(at: NSPoint(x: x, y: y))
    }
    text("AI client \u{2192} papyr-mcp", faint, .medium, x: r.minX + 90, y: r.minY + 11)
    var y = r.minY + title + 18
    for row in rows {
        y += row.3
        text(row.0, row.1, row.2, x: r.minX + pad, y: y)
        y += line
    }
    let at = CGRect(x: r.minX + pad, y: y + 10, width: pageSize.width, height: pageSize.height)
    ctx.saveGState(); ctx.translateBy(x: 0, y: at.maxY); ctx.scaleBy(x: 1, y: -1)
    ctx.draw(page, in: CGRect(x: at.minX, y: 0, width: at.width, height: at.height)); ctx.restoreGState()
    ctx.setStrokeColor(CGColor(gray: 0.5, alpha: 0.5)); ctx.stroke(at)
    text("Real calls and results of papyr-mcp, shortened.", faint, .regular, x: r.minX + pad, y: at.maxY + 14, size: 11)
    write(ctx, to: "\(outDir)/mcp.png")
    print("\(outDir)/mcp.png")
}

if mode == "--frames" { composeFrames() }
else if mode == "--panel" { composePanel(dark: args.count > 5 && args[5] == "dark") }
else { composeStills(dark: args.count > 5 && args[5] == "dark") }
