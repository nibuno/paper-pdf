import AppKit
import PDFKit
import PaperPDFCore
import Testing

@testable import PaperPDFPrototype

private func hex(_ text: String) -> String {
  text.utf16.map { String(format: "%04X", $0) }.joined()
}

/// One 400 × 600 page. `/V` is a vertical Japanese font, `/H` a horizontal one.
private func makePDF(content: String) -> Data {
  let font = "/DescendantFonts [5 0 R]"
  let objects = [
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Count 1 /Kids [8 0 R] >>",
    "<< /Type /Font /Subtype /Type0 /BaseFont /HiraMinProN-W3-V /Encoding /UniJIS-UTF16-V \(font) >>",
    "<< /Type /Font /Subtype /Type0 /BaseFont /HiraMinProN-W3-H /Encoding /UniJIS-UTF16-H \(font) >>",
    "<< /Type /Font /Subtype /CIDFontType0 /BaseFont /HiraMinProN-W3 /CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 6 >> /DW 1000 /FontDescriptor 6 0 R >>",
    "<< /Type /FontDescriptor /FontName /HiraMinProN-W3 /Flags 4 /FontBBox [0 -120 1000 880] /ItalicAngle 0 /Ascent 880 /Descent -120 /CapHeight 700 /StemV 80 >>",
    "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 600] /Contents 7 0 R /Resources << /Font << /V 3 0 R /H 4 0 R >> >> >>",
  ]
  var pdf = "%PDF-1.7\n"
  var offsets: [Int] = []
  for (index, object) in objects.enumerated() {
    offsets.append(pdf.utf8.count)
    pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
  }
  let start = pdf.utf8.count
  pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
  pdf += offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
  pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n"
  return Data(pdf.utf8)
}

private let firstColumn = "年収と生涯賃金のリアルを扱った後技術変化と"
private let secondColumn = "キャリアの本質の関係を整理します"
private let twoColumns = """
  BT /V 14 Tf 1 0 0 1 300 540 Tm <\(hex(firstColumn))> Tj ET
  BT /V 14 Tf 1 0 0 1 276 540 Tm <\(hex(secondColumn))> Tj ET
  """

@MainActor
private func show(_ data: Data) throws -> (view: PencilPDFView, window: NSWindow, page: PDFPage) {
  _ = NSApplication.shared
  let view = PencilPDFView(frame: NSRect(x: 0, y: 0, width: 800, height: 660))
  view.pageOverlayViewProvider = view
  let window = NSWindow(
    contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = view
  let document = try #require(PDFDocument(data: data))
  view.document = document
  view.apply(readingLayout: .singlePage, bindsOnRight: true, preferredStickyNote: nil)
  window.makeKeyAndOrderFront(nil)
  RunLoop.main.run(until: Date().addingTimeInterval(0.5))
  return (view, window, try #require(document.page(at: 0)))
}

@MainActor
@Test("A diagonal selection band is replaced by the selected columns")
func tiltedSelectionIsRepaired() throws {
  let (view, window, page) = try show(makePDF(content: twoColumns))
  defer { window.close() }
  view.currentSelection = page.selection(for: page.bounds(for: .mediaBox))
  RunLoop.main.run(until: Date().addingTimeInterval(0.3))

  let layer = try #require(view.layer)
  let lines = VerticalSelection.selectionLayers(in: layer)
  #expect(!lines.isEmpty)
  #expect(VerticalSelection.replacements(in: layer).isEmpty)

  // What PDFKit does in the books this happens in.
  lines.first?.transform = CATransform3DMakeRotation(0.6, 0, 0, 1)
  RunLoop.main.run(until: Date().addingTimeInterval(0.3))
  let visibleLines = VerticalSelection.selectionLayers(in: layer).filter { !$0.isHidden }
  #expect(visibleLines.isEmpty)
  let columns = VerticalSelection.replacements(in: layer)
  #expect(columns.count == 2)
  let shortColumns = columns.filter { $0.frame.height < $0.frame.width * 5 }
  #expect(shortColumns.isEmpty)

  view.clearSelection()
  RunLoop.main.run(until: Date().addingTimeInterval(0.3))
  #expect(VerticalSelection.replacements(in: layer).isEmpty)
}

@MainActor
@Test("A highlight down a column stays inside it")
func columnHighlightStaysInColumn() throws {
  let document = try #require(PDFDocument(data: makePDF(content: "")))
  let page = try #require(document.page(at: 0))
  let column = PDFRect(x: 100, y: 100, width: 14, height: 400)
  let stroke = InkStroke(
    pageIndex: 0, points: [], lineWidth: 0, kind: .highlighter,
    color: HighlighterInk.blue.color, textLines: [column])
  page.addAnnotation(try #require(PencilPDFView().makeAnnotation(for: stroke)))
  let image = try #require(PaperRenderer.image(of: page, pixelHeight: 600))
  let bitmap = NSBitmapImageRep(cgImage: image)
  func isBlue(_ x: Int, _ y: Int) -> Bool {
    // Bitmap rows run down from the top.
    guard let color = bitmap.colorAt(x: x, y: 599 - y) else { return false }
    return color.blueComponent - color.redComponent > 0.1
  }
  for y in [105, 300, 495] {
    #expect(isBlue(107, y))
    #expect(!isBlue(90, y))
    #expect(!isBlue(124, y))
  }
}

@MainActor
@Test("Probe tilt") func probeTilt() throws {
  let a = hex("年収と生涯賃金のリアルを扱った後"), b = hex("ます")
  let variants: [(String, String)] = [
    ("wrapTd", "BT /V 14 Tf 1 0 0 1 300 540 Tm <\(a)> Tj -24 -70 Td <\(b)> Tj ET"),
    ("wrapDown", "BT /V 14 Tf 1 0 0 1 300 540 Tm <\(a)> Tj 1 0 0 1 276 470 Tm <\(b)> Tj ET"),
    ("colonH", "BT /V 14 Tf 1 0 0 1 300 540 Tm <\(hex("第"))> Tj /H 14 Tf 1 0 0 1 293 514 Tm <\(hex("２"))> Tj /V 14 Tf 1 0 0 1 300 512 Tm <\(hex("部"))> Tj /H 14 Tf 0 -1 1 0 295 498 Tm <\(hex("："))> Tj /V 14 Tf 1 0 0 1 300 484 Tm <\(a)> Tj 1 0 0 1 276 484 Tm <\(b)> Tj ET"),
    ("scaledTm", "BT /V 1 Tf 14 0 0 14 300 540 Tm <\(a)> Tj 14 0 0 14 276 470 Tm <\(b)> Tj ET"),
    ("eachGlyphV", (0..<16).map { "BT /V 14 Tf 1 0 0 1 300 \(540 - $0 * 14) Tm <\(Array(stride(from: 0, to: a.count, by: 4)).map { i in String(Array(a)[i..<i + 4]) }[$0])> Tj ET" }.joined(separator: "\n") + " BT /V 14 Tf 1 0 0 1 276 470 Tm <\(b)> Tj ET"),
    ("rotatedLatin", "BT /V 14 Tf 1 0 0 1 300 540 Tm <\(a)> Tj /H 14 Tf 0 -1 1 0 295 300 Tm <\(hex("Flash"))> Tj /V 14 Tf 1 0 0 1 276 470 Tm <\(b)> Tj ET"),
  ]
  for (name, content) in variants {
    let (view, window, page) = try show(makePDF(content: content))
    view.currentSelection = page.selection(for: page.bounds(for: .mediaBox))
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    print("PROBE tilt \(name) text=\((page.string ?? "").debugDescription) replaced=\(VerticalSelection.replacements(in: view.layer!).map(\.frame))")
    for l in VerticalSelection.selectionLayers(in: view.layer!) {
      print("PROBE tilt \(name) \(l.frame) m11=\(l.transform.m11) m12=\(l.transform.m12) tilted=\(VerticalSelection.isTilted(l))")
    }
    window.close()
  }
}
