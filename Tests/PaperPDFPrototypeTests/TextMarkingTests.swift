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
private func show(_ data: Data) async throws -> (view: PencilPDFView, window: NSWindow, page: PDFPage) {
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
  try await wait(0.5)
  return (view, window, try #require(document.page(at: 0)))
}

/// An invisible watermark from the top left to the bottom right, read between
/// the two columns, as in books sold as PDF.
private let watermarkedColumns = """
  BT /V 14 Tf 1 0 0 1 300 540 Tm <\(hex(firstColumn))> Tj ET
  BT 3 Tr /H 48 Tf 0.555 -0.832 0.832 0.555 60 520 Tm <\(hex("WATERMARK"))> Tj 0 Tr ET
  BT /V 14 Tf 1 0 0 1 276 540 Tm <\(hex(secondColumn))> Tj ET
  """

@MainActor
@Test("A diagonal watermark is left out of the selection and the highlight")
func diagonalWatermarkIsNotMarked() async throws {
  let (view, window, page) = try await show(makePDF(content: watermarkedColumns))
  defer { window.close() }
  let selection = try #require(page.selection(for: NSRange(location: 0, length: page.numberOfCharacters)))
  view.currentSelection = selection
  try await wait(0.3)

  let layers = TiltedText.selectionLayers(in: try #require(view.layer))
  let tilted = layers.filter { TiltedText.isTilted($0) }
  let visible = layers.filter { !$0.isHidden }
  #expect(!tilted.isEmpty, "PDFKit no longer reproduces the diagonal band")
  let stillShown = tilted.filter { !$0.isHidden }
  #expect(stillShown.isEmpty)
  #expect(visible.count == 2)

  let lines = TiltedText.uprightLines(of: selection, on: page)
  let text = lines.compactMap { $0.string }.joined()
  #expect(text == firstColumn + secondColumn)

  view.currentSelection = page.selection(for: NSRange(location: 0, length: 5))
  try await wait(0.3)
  let shown = TiltedText.selectionLayers(in: try #require(view.layer)).filter { !$0.isHidden }
  #expect(shown.count == 1)
}

@MainActor
@Test("Text selected while reading becomes a highlight from the context menu")
func readingSelectionBecomesHighlight() async throws {
  let (view, window, page) = try await show(makePDF(content: twoColumns))
  defer { window.close() }
  var strokes: [InkStroke] = []
  view.onStrokeFinished = { strokes.append($0) }
  func menu(at point: CGPoint) throws -> NSMenu? {
    let event = try #require(NSEvent.mouseEvent(
      with: .rightMouseDown, location: view.convert(view.convert(point, from: page), to: nil),
      modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
      eventNumber: 0, clickCount: 1, pressure: 1))
    return view.menu(for: event)
  }

  // On text, PDFKit selects the word under the pointer; use an empty spot.
  view.clearSelection()
  let emptySpot = try menu(at: CGPoint(x: 60, y: 60))?.item(withTitle: "蛍光ペンを引く")
  #expect(emptySpot == nil)

  #expect(view.interactionMode == .reading)
  view.currentSelection = page.selection(for: NSRange(location: 0, length: 5))
  let item = try menu(at: CGPoint(x: 300, y: 510))?.item(withTitle: "蛍光ペンを引く")
  let colors = try #require(item?.submenu)
  #expect(colors.items.count == HighlighterInk.allCases.count)
  colors.performActionForItem(at: colors.indexOfItem(withTitle: "ピンク"))

  let stroke = try #require(strokes.first)
  #expect(strokes.count == 1)
  #expect(stroke.kind == .highlighter)
  #expect(stroke.color == HighlighterInk.pink.color)
  #expect(stroke.text == String(firstColumn.prefix(5)))
  #expect(view.currentSelection == nil)
}

@MainActor
@Test("The start screen shows the first page with something on it")
func coverSkipsBlankPages() throws {
  let blank = try #require(PDFDocument(data: makePDF(content: "")))
  #expect(PDFCover.page(of: blank) === blank.page(at: 0))

  let document = PDFDocument()
  let faint = "0.9 g BT /H 10 Tf 1 0 0 1 20 570 Tm <\(hex("buyer@example.com"))> Tj ET"
  for content in ["", faint, twoColumns, twoColumns] {
    let page = try #require(PDFDocument(data: makePDF(content: content))?.page(at: 0))
    document.insert(page, at: document.pageCount)
  }
  let cover = try #require(PDFCover.page(of: document))
  #expect(document.index(for: cover) == 2)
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
