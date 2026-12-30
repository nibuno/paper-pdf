import CoreText
import Foundation
import PDFKit
import Testing

@testable import PaperPDFCore

private func dump(_ name: String, _ data: Data) {
  guard let page = PDFDocument(data: data)?.page(at: 0) else { return print("PROBE \(name) none") }
  let text = (page.string ?? "") as NSString
  print("PROBE \(name) len=\(text.length) n=\(page.numberOfCharacters)")
  for i in 0..<min(6, text.length) {
    let c = page.characterBounds(at: i)
    let s = page.selection(for: NSRange(location: i, length: 1))?.bounds(for: page) ?? .null
    print("PROBE \(name) \(i) \(String(format: "%04X", text.character(at: i))) char=\(c) sel=\(s)")
  }
  for line in page.selection(for: page.bounds(for: .mediaBox))?.selectionsByLine() ?? [] {
    print("PROBE \(name) line \(line.string?.count ?? 0) \(line.bounds(for: page))")
  }
}

@Test("Probe") func probe() {
  let lines = ["家庭向けのインターネット回線を振り返ると", "電話回線を使うダイヤルアップ接続から"]
  dump("cmapV", makePDF(pages: [(lines, true)]))
  dump("cmapH", makePDF(pages: [(lines, false)]))
  let data = NSMutableData()
  var box = CGRect(x: 0, y: 0, width: 400, height: 600)
  let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
  context.beginPDFPage(nil)
  let text = NSAttributedString(string: lines.joined(separator: "\n"), attributes: [
    kCTFontAttributeName as NSAttributedString.Key: CTFontCreateWithName("HiraMinProN-W3" as CFString, 14, nil),
    kCTVerticalFormsAttributeName as NSAttributedString.Key: true,
  ])
  let setter = CTFramesetterCreateWithAttributedString(text)
  let frame = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: box.insetBy(dx: 50, dy: 50), transform: nil),
    [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue] as CFDictionary)
  CTFrameDraw(frame, context)
  context.endPDFPage()
  context.closePDF()
  dump("coretext", data as Data)
}
