import CoreText
import Foundation
import PDFKit
import Testing

@testable import PaperPDFCore

private let sampleLines = [
  "家庭向けのインターネット回線を振り返ると",
  "電話回線を使うダイヤルアップ接続から",
  "主役は短い期間に次々と入れ替わりました",
]

/// A PDF set the way publishing tools do it: a Japanese font with a vertical
/// (-V) or horizontal (-H) character map. A page with no lines stays blank.
private func makePDF(pages: [(lines: [String], vertical: Bool)]) -> Data {
  var objects = [
    "<< /Type /Catalog /Pages 2 0 R >>",
    "",
    "<< /Type /Font /Subtype /Type0 /BaseFont /HiraMinProN-W3-V /Encoding /UniJIS-UTF16-V /DescendantFonts [5 0 R] >>",
    "<< /Type /Font /Subtype /Type0 /BaseFont /HiraMinProN-W3-H /Encoding /UniJIS-UTF16-H /DescendantFonts [5 0 R] >>",
    "<< /Type /Font /Subtype /CIDFontType0 /BaseFont /HiraMinProN-W3 /CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 6 >> /DW 1000 /FontDescriptor 6 0 R >>",
    "<< /Type /FontDescriptor /FontName /HiraMinProN-W3 /Flags 4 /FontBBox [0 -120 1000 880] /ItalicAngle 0 /Ascent 880 /Descent -120 /CapHeight 700 /StemV 80 >>",
  ]
  var kids: [String] = []
  for page in pages {
    var content = "BT /\(page.vertical ? "V" : "H") 14 Tf\n"
    for (index, line) in page.lines.enumerated() {
      let offset = index * 24
      let origin = page.vertical ? "\(340 - offset) 540" : "\(50) \(540 - offset)"
      let hex = line.utf16.map { String(format: "%04X", $0) }.joined()
      content += "1 0 0 1 \(origin) Tm <\(hex)> Tj\n"
    }
    content += "ET"
    objects.append("<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream")
    objects.append(
      "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 600] /Contents \(objects.count) 0 R /Resources << /Font << /V 3 0 R /H 4 0 R >> >> >>"
    )
    kids.append("\(objects.count) 0 R")
  }
  objects[1] = "<< /Type /Pages /Count \(kids.count) /Kids [\(kids.joined(separator: " "))] >>"

  var pdf = "%PDF-1.7\n"
  var offsets: [Int] = []
  for (index, object) in objects.enumerated() {
    offsets.append(pdf.utf8.count)
    pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
  }
  let start = pdf.utf8.count
  pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
  for offset in offsets {
    pdf += String(format: "%010d 00000 n \n", offset)
  }
  pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n"
  return Data(pdf.utf8)
}

private func detect(pages: [(lines: [String], vertical: Bool)]) throws -> Bool? {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("\(UUID().uuidString).pdf")
  try makePDF(pages: pages).write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }
  let text = try #require(PDFDocument(url: url)?.page(at: 0)).string ?? ""
  if let first = pages.first?.lines.first {
    // Otherwise "not vertical" could just mean PDFKit read no text.
    #expect(text.filter { !$0.isWhitespace }.contains(first), "PDFKit read: \(text)")
  }
  return VerticalTextDetector.isVertical(pdfAt: url)
}

@Test("A vertically set PDF is recognised through PDFKit")
func detectsVerticalPDF() throws {
  #expect(try detect(pages: [(sampleLines, true), (sampleLines, true)]) == true)
}

/// macOS places each vertical character on its own, and PDFKit then reads the
/// page across the columns.
@Test("Vertical text drawn by macOS is recognised, on a full-length book")
func detectsVerticalPDFFromCoreText() throws {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("\(UUID().uuidString).pdf")
  defer { try? FileManager.default.removeItem(at: url) }
  var box = CGRect(x: 0, y: 0, width: 400, height: 600)
  let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
  let text = NSAttributedString(
    string: String(repeating: sampleLines.joined(), count: 12),
    attributes: [
      kCTFontAttributeName as NSAttributedString.Key:
        CTFontCreateWithName("HiraMinProN-W3" as CFString, 14, nil),
      kCTVerticalFormsAttributeName as NSAttributedString.Key: true,
    ])
  let frame = CTFramesetterCreateFrame(
    CTFramesetterCreateWithAttributedString(text),
    CFRange(),
    CGPath(rect: box.insetBy(dx: 50, dy: 50), transform: nil),
    [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue] as CFDictionary)
  for _ in 0..<40 {
    context.beginPDFPage(nil)
    CTFrameDraw(frame, context)
    context.endPDFPage()
  }
  context.closePDF()
  #expect(VerticalTextDetector.isVertical(pdfAt: url) == true)
}

@Test("A horizontally set Japanese PDF is not vertical")
func detectsHorizontalPDF() throws {
  #expect(try detect(pages: [(sampleLines, false), (sampleLines, false)]) == false)
}

@Test("Most pages decide, and pages without text do not vote")
func majorityOfPagesDecides() throws {
  #expect(
    try detect(pages: [(sampleLines, true), (sampleLines, false), ([], false), (sampleLines, true)])
      == true)
  #expect(try detect(pages: [(sampleLines, false), (sampleLines, false), (sampleLines, true)]) == false)
  #expect(try detect(pages: [([], false)]) == false)
}

@Test("An unreadable PDF gives no answer, so it is judged again next time")
func unreadablePDFGivesNoAnswer() {
  let missing = FileManager.default.temporaryDirectory
    .appendingPathComponent("\(UUID().uuidString).pdf")
  #expect(VerticalTextDetector.isVertical(pdfAt: missing) == nil)
}

@Test("Pages with little Japanese text do not vote")
func littleTextDoesNotVote() {
  let boxes = (0..<10).map { index in
    CGRect(x: 0, y: -index * 12, width: 12, height: 12)
  }
  #expect(VerticalTextDetector.isVertical(characterBoxes: boxes) == nil)
}

@Test("Sampled pages are distinct, in range, and skip the front and back matter")
func samplesBodyPages() {
  #expect(VerticalTextDetector.sampleIndices(pageCount: 0).isEmpty)
  #expect(VerticalTextDetector.sampleIndices(pageCount: 3) == [0, 1, 2])
  for count in 11...300 {
    let indices = VerticalTextDetector.sampleIndices(pageCount: count)
    #expect(Set(indices).count == indices.count)
    #expect(indices.allSatisfy { $0 >= count / 10 && $0 < count - count / 10 })
  }
}
