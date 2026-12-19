// Generates a large test PDF: swift scripts/makebig.swift out.pdf [pages]
import AppKit
let out = CommandLine.arguments[1]
let pages = CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2])! : 1500
var box = CGRect(x: 0, y: 0, width: 595, height: 842)
let ctx = CGContext(URL(fileURLWithPath: out) as CFURL, mediaBox: &box, nil)!
let font = NSFont(name: "Times-Roman", size: 11)!
let lorem = String(repeating: "Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua. ", count: 14)
// one 1600x1600 noise image reused in a handful of variants (incompressible → large file)
func noise(_ seed: UInt64) -> CGImage {
    let n = 1600; var s = seed; var px = [UInt8](repeating: 255, count: n * n * 4)
    for i in 0..<(n * n) { s = s &* 6364136223846793005 &+ 1442695040888963407; let v = UInt8(truncatingIfNeeded: s >> 33)
        px[i*4] = v; px[i*4+1] = UInt8(truncatingIfNeeded: s >> 41); px[i*4+2] = UInt8(truncatingIfNeeded: s >> 49) }
    let c = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    return c.makeImage()!
}
let images = (0..<6).map { noise(UInt64($0 + 1)) }
for p in 1...pages {
    ctx.beginPDFPage(nil)
    let attr = NSAttributedString(string: "Page \(p) of \(pages)\n\n" + lorem + "\n\n" + lorem, attributes: [.font: font])
    let fs = CTFramesetterCreateWithAttributedString(attr)
    let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: CGRect(x: 56, y: 56, width: 483, height: 730), transform: nil), nil)
    CTFrameDraw(frame, ctx)
    if p % 4 == 0 { ctx.draw(images[p % 6], in: CGRect(x: 56, y: 56, width: 220, height: 220)) }
    ctx.endPDFPage()
}
ctx.closePDF()
