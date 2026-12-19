import AppKit
import CoreText
let url = URL(fileURLWithPath: CommandLine.arguments[1])
var box = CGRect(x: 0, y: 0, width: 612, height: 792)
let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
ctx.beginPDFPage(nil)
let font = CTFontCreateWithName("Times New Roman" as CFString, 18, nil)
func line(_ s: String, _ y: CGFloat) {
    let a = NSAttributedString(string: s, attributes: [.font: font])
    ctx.textPosition = CGPoint(x: 72, y: y); CTLineDraw(CTLineCreateWithAttributedString(a), ctx)
}
line("Live test line one: the quick brown fox", 700)
line("Second line to edit and move around", 650)
line("Third line stays where it is", 600)
ctx.endPDFPage(); ctx.closePDF()
