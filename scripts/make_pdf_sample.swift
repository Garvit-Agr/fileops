// Generates Tests/samples/report.pdf: 2 pages with title, headings, paragraphs, a bullet list, a table,
// an embedded photo, vector shapes and a line of "sensitive" text, plus document info.
import AppKit

let dir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Tests/samples")
let url = dir.appendingPathComponent("report.pdf")
var box = CGRect(x: 0, y: 0, width: 612, height: 792)
let info: [String: Any] = [kCGPDFContextTitle as String: "Quarterly Report", kCGPDFContextAuthor as String: "Sample Author",
                           kCGPDFContextSubject as String: "Testing", kCGPDFContextKeywords as String: "fileops, test"]
let pdf = CGContext(url as CFURL, mediaBox: &box, info as CFDictionary)!

func text(_ s: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat, bold: Bool = false) {
    let font = NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: NSColor.black]))
    pdf.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(line, pdf)
}

pdf.beginPDFPage(nil)
text("Quarterly Report", 72, 700, size: 26, bold: true)
text("Summary", 72, 660, size: 18, bold: true)
text("This report covers the third quarter. Revenue grew steadily while costs stayed", 72, 636, size: 11)
text("flat, and the team shipped two major releases on schedule.", 72, 622, size: 11)
text("Highlights", 72, 590, size: 18, bold: true)
text("•  Revenue up 12 percent", 80, 568, size: 11)
text("•  Two new offices opened", 80, 552, size: 11)
text("•  Customer satisfaction at 94", 80, 536, size: 11)
text("Figures", 72, 500, size: 18, bold: true)
let table = [["Region", "Q2", "Q3"], ["North", "1200", "1350"], ["South", "980", "1105"], ["West", "1530", "1610"]]
for (r, row) in table.enumerated() {
    for (c, cell) in row.enumerated() { text(cell, 72 + CGFloat(c) * 140, 476 - CGFloat(r) * 18, size: 11, bold: r == 0) }
}
// Vector shapes.
pdf.setFillColor(NSColor.systemTeal.cgColor); pdf.fill(CGRect(x: 72, y: 300, width: 120, height: 80))
pdf.setStrokeColor(NSColor.systemRed.cgColor); pdf.setLineWidth(3); pdf.strokeEllipse(in: CGRect(x: 220, y: 300, width: 80, height: 80))
// Embedded photo.
if let src = CGImageSourceCreateWithURL(dir.appendingPathComponent("photo.jpg") as CFURL, nil),
   let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
    pdf.draw(img, in: CGRect(x: 340, y: 290, width: 200, height: 133))
}
pdf.endPDFPage()

pdf.beginPDFPage(nil)
text("Appendix", 72, 700, size: 18, bold: true)
text("Account number: 1234 5678 9012", 72, 670, size: 12)
text("Contact: Sample Person, Room 204", 72, 650, size: 12)
text("The quick brown fox jumps over the lazy dog.", 72, 630, size: 12)
pdf.endPDFPage()
pdf.closePDF()
print("wrote \(url.path)")
