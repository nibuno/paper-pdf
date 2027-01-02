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

@MainActor
@Test("A cover cropped away from the origin is rendered once, including rotation",
      arguments: [0, 90, 180, 270])
func croppedCover(rotation: Int) throws {
  let document = try #require(PDFDocument(data: makePDF(
    content: "0 0 1 rg 260 260 80 80 re f")))
  document.delegate = PaperPageFactory.shared
  let page = try #require(document.page(at: 0))
  page.setBounds(CGRect(x: 240, y: 200, width: 120, height: 200), for: .cropBox)
  page.rotation = rotation
  let other = try #require(PDFDocument(data: makePDF(content: twoColumns)))
  document.insert(try #require(other.page(at: 0)), at: 1)
  #expect(PDFCover.page(of: document) === page)
  let image = try #require(PaperRenderer.image(of: page, pixelHeight: 240))
  let bitmap = NSBitmapImageRep(cgImage: image)
  let center = try #require(bitmap.colorAt(x: image.width / 2, y: image.height / 2))
  #expect(center.blueComponent - center.redComponent > 0.5)
  let corner = try #require(bitmap.colorAt(x: 5, y: 5))
  #expect(corner.redComponent - corner.blueComponent > 0.025)
}

/// PDFKit reads the horizontal digits and their preceding glyphs before
/// all the body columns. The first column should never be part of this drag.
private let mixedHeadings = (0...2).map { i in
  let x = 320 - i * 28
  let title = ["無関係な内容", "青色の花", "黄色の花"][i]
  return """
    BT /V 14 Tf 1 0 0 1 \(x) 550 Tm <\(hex("第"))> Tj ET
    BT /H 14 Tf 1 0 0 1 \(x - 4) 524 Tm <\(hex(String(i + 1)))> Tj ET
    BT /V 14 Tf 1 0 0 1 \(x) 522 Tm <\(hex("部" + title + firstColumn))> Tj ET
    """
}.joined(separator: "\n")

@MainActor
@Test("A horizontal heading digit does not select an unrelated column",
      arguments: [false, true])
func verticalHeadingDrag(reverse: Bool) throws {
  let document = try #require(PDFDocument(data: makePDF(content: mixedHeadings)))
  let page = try #require(document.page(at: 0))
  let start = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 292, y: 528))
  let end = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 264, y: 320))
  // Use a truncated selection to exercise the repair even if a newer PDFKit
  // version starts selecting the correct body text on its own.
  let index = try #require((page.string as NSString?)?.range(of: "2").location)
  let partial = try #require(page.selection(for: NSRange(location: index, length: 1)))
  let fixed = try #require(VerticalDrag.repair(
    partial, from: reverse ? end : start, to: reverse ? start : end))
  #expect(fixed.text.hasPrefix("2部青色の花" + firstColumn + "第3部黄色の花"))
  #expect(fixed.selection.string?.contains("無関係") == false)
  #expect(fixed.selection.string?.contains("青色の花") == true)
  #expect(fixed.passages[0]?.columns.count == 2)
  #expect(!fixed.matches(partial))
  #expect(VerticalDrag.repair(fixed.selection, from: start, to: end) == nil)
}

@MainActor
@Test("A spread repairs the first page and stops inside the next column")
func verticalSpreadDrag() throws {
  let document = try #require(PDFDocument(data: makePDF(content: mixedHeadings)))
  let other = try #require(PDFDocument(data: makePDF(content: twoColumns)))
  let next = try #require(other.page(at: 0))
  document.insert(next, at: 1)
  let page = try #require(document.page(at: 0))
  let start = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 292, y: 528))
  let end = VerticalDrag.Endpoint(page: next, point: CGPoint(x: 300, y: 450))
  let partial = try #require(next.selection(for: NSRange(location: 0, length: 6)))
  let fixed = try #require(VerticalDrag.repair(partial, from: end, to: start))
  #expect(fixed.selection.pages.count == 2)
  #expect(fixed.passages[0]?.text.contains("青色の花") == true)
  #expect(fixed.passages[1]?.text == String(firstColumn.prefix(7)))
  #expect(!fixed.text.contains("無関係"))
}

@MainActor
@Test("Ordinary vertical and horizontal drags keep PDFKit's native selection")
func nativeSelectionIsKept() throws {
  for content in [twoColumns, twoColumns.replacingOccurrences(of: "/V", with: "/H")] {
    let document = try #require(PDFDocument(data: makePDF(content: content)))
    let page = try #require(document.page(at: 0))
    let selection = try #require(page.selection(for: NSRange(location: 0, length: 5)))
    let start = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 300, y: 530))
    let end = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 276, y: 410))
    #expect(VerticalDrag.repair(selection, from: start, to: end) == nil)
  }
}

@MainActor
@Test("An ordinal must have a real prefix in the source")
func verticalHeadingPrefix() {
  let source: NSString = "第\n2\n部\n3"
  #expect(VerticalDrag.ordinalPrefix(before: NSRange(location: 2, length: 1), in: source)
    == NSRange(location: 0, length: 1))
  #expect(VerticalDrag.ordinalPrefix(before: NSRange(location: 6, length: 1), in: source) == nil)
  #expect(VerticalDrag.ordinalPrefix(before: NSRange(location: 0, length: 1), in: source) == nil)
}

/// The smaller columns are stored between the second and third body columns.
private let interleavedNotes = """
  BT /V 14 Tf 1 0 0 1 300 540 Tm <\(hex(firstColumn))> Tj ET
  BT /V 14 Tf 1 0 0 1 276 540 Tm <\(hex("日付は"))> Tj ET
  BT /H 14 Tf 0.5 0 0 1 269 485 Tm <\(hex("10"))> Tj ET
  BT /V 14 Tf 1 0 0 1 276 484 Tm <\(hex("月です" + secondColumn))> Tj ET
  BT /V 10 Tf 1 0 0 1 300 170 Tm <\(hex("脚注の最初の列です"))> Tj ET
  BT /V 10 Tf 1 0 0 1 282 170 Tm <\(hex("脚注の次の列です"))> Tj ET
  BT /V 14 Tf 1 0 0 1 252 540 Tm <\(hex("本文の続きです"))> Tj ET
  """

@MainActor
@Test("A body drag skips interleaved footnotes and keeps paired digits in order",
      arguments: [false, true])
func skipFootnotes(reverse: Bool) throws {
  let document = try #require(PDFDocument(data: makePDF(content: interleavedNotes)))
  let page = try #require(document.page(at: 0))
  let start = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 300, y: 533))
  let end = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 252, y: 507))
  let full = try #require(page.selection(for: NSRange(location: 0, length: page.numberOfCharacters)))
  let result = try #require(VerticalDrag.repair(
    full, from: reverse ? end : start, to: reverse ? start : end))
  #expect(result.text == firstColumn + "日付は10月です" + secondColumn + "本文の")
  #expect(result.selection.string?.contains("脚注") == false)
  let rects = try #require(result.passages[0]?.columns)
  #expect(rects.count == 3)
  #expect(rects.allSatisfy { $0.minY > 180 })
  #expect(VerticalDrag.repair(result.selection, from: start, to: end) == nil)
}

@MainActor
@Test("An intentional drag inside a footnote or into it keeps PDFKit's selection")
func selectNotes() throws {
  let document = try #require(PDFDocument(data: makePDF(content: interleavedNotes)))
  let page = try #require(document.page(at: 0))
  for y in [165.0, 533.0] {
    let start = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 300, y: y))
    let end = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 282, y: 130))
    let selection = try #require(page.selection(from: start.point, to: end.point))
    #expect(selection.string?.contains("脚注") == true)
    #expect(VerticalDrag.repair(selection, from: start, to: end) == nil)
  }
}

@MainActor
@Test("A diagonal selection is hidden even without a page overlay")
func noOverlaySelection() async throws {
  let (view, window, _) = try await show(makePDF(content: twoColumns))
  defer { window.close() }
  view.pageOverlayViewProvider = nil
  let document = try #require(PDFDocument(data: makePDF(content: watermarkedColumns)))
  view.document = document
  let page = try #require(document.page(at: 0))
  try await wait(0.25)
  view.currentSelection = page.selection(for: NSRange(location: 0, length: page.numberOfCharacters))
  try await wait(0.3)
  let layers = TiltedText.selectionLayers(in: try #require(view.layer))
  #expect(layers.contains { TiltedText.isTilted($0) && $0.isHidden })
  #expect(layers.filter { !$0.isHidden }.count == 2)
}

@MainActor
@Test("Scaled or skewed selection layers can be diagonal at low zoom")
func tiltedLayerAtLowZoom() {
  let layer = CALayer()
  layer.transform = CATransform3DMakeRotation(.pi / 2, 0, 0, 1)
  #expect(!TiltedText.isTilted(layer))
  layer.transform = CATransform3DMakeAffineTransform(
    CGAffineTransform(scaleX: 0.1, y: 0.1).rotated(by: 0.05))
  #expect(TiltedText.isTilted(layer))
  layer.transform = CATransform3DMakeAffineTransform(
    CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0))
  #expect(TiltedText.isTilted(layer))
}

@MainActor
@Test("Highlighting body columns never saves the lower notes, even from the gutter",
      arguments: [252.0, 263.0, 220.0])
func highlightBodyOnly(endX: Double) async throws {
  let (view, window, page) = try await show(makePDF(content: interleavedNotes))
  defer { window.close() }
  view.interactionMode = .highlighter
  view.highlighterFollowsText = true
  var strokes: [InkStroke] = []
  view.onStrokeFinished = { strokes.append($0) }
  view.currentSelection = page.selection(for: NSRange(location: 0, length: page.numberOfCharacters))
  view.completeTextSelection(
    from: .init(page: page, point: CGPoint(x: 300, y: 533)),
    to: .init(page: page, point: CGPoint(x: endX, y: 507)), highlight: true)
  let stroke = try #require(strokes.first)
  #expect(strokes.count == 1)
  let lines = try #require(stroke.textLines)
  #expect(!lines.isEmpty && lines.allSatisfy { $0.y > 180 })
  let quote = try #require(stroke.text)
  #expect(!quote.contains("脚注"))
  #expect(quote.contains("月です"))
  if endX >= 252 {
    #expect(quote == firstColumn + "日付は10月です" + secondColumn + "本文の")
    #expect(lines.count == 3)
  }
  #expect(view.currentSelection == nil)
}

@MainActor
@Test("Preview hides note rows only during a body drag")
func bodyPreviewLayers() async throws {
  let (view, window, page) = try await show(makePDF(content: interleavedNotes))
  defer { window.close() }
  view.currentSelection = page.selection(for: NSRange(location: 0, length: page.numberOfCharacters))
  try await wait(0.3)
  let overlay = try #require(view.pdfView(view, overlayViewFor: page))
  let container = try #require(overlay.superview?.layer)
  let root = try #require(view.layer)
  let area = try #require(VerticalDrag.Regions(page)?.noteArea)
  let layers = TiltedText.selectionLayers(in: root)
  TiltedText.hideSelection(in: root, excluding: [ObjectIdentifier(container): [area]])
  #expect(layers.filter(\.isHidden).count == 2)
  #expect(layers.filter { !$0.isHidden }.allSatisfy { $0.frame.minY > 180 })
  TiltedText.hideSelection(in: root)
  #expect(!layers.contains { $0.isHidden })
}

private let shortColumn = """
  BT /V 14 Tf 1 0 0 1 324 540 Tm <\(hex(secondColumn))> Tj ET
  BT /V 14 Tf 1 0 0 1 300 540 Tm <\(hex("短い本文です"))> Tj ET
  BT /V 14 Tf 1 0 0 1 276 540 Tm <\(hex(firstColumn))> Tj ET
  """

@MainActor
@Test("Gutter drift or white space after a short line does not select a neighbour",
      arguments: [286.0, 300.0, 314.0])
func constrainColumn(endX: Double) throws {
  let doc = try #require(PDFDocument(data: makePDF(content: shortColumn)))
  let page = try #require(doc.page(at: 0))
  let full = try #require(page.selection(for: NSRange(location: 0, length: page.numberOfCharacters)))
  let a = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 300, y: 533))
  let b = VerticalDrag.Endpoint(page: page, point: CGPoint(x: endX, y: 335))
  for (start, end) in [(a, b), (b, a)] {
    let fixed = try #require(VerticalDrag.repair(full, from: start, to: end))
    #expect(fixed.text == "短い本文です")
    #expect(fixed.passages[0]?.columns.count == 1)
    #expect(fixed.selection.string?.contains("年収") == false)
    #expect(VerticalDrag.repair(fixed.selection, from: start, to: end) == nil)
  }
}

@MainActor
@Test("The preview, saved ink and quote stop at the last column reached")
func textHighlightEndsInGutter() async throws {
  let (view, window, page) = try await show(makePDF(content: shortColumn))
  defer { window.close() }
  let full = try #require(page.selection(for: NSRange(location: 0, length: page.numberOfCharacters)))
  let a = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 324, y: 533))
  let b = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 286, y: 335))
  let regions = try #require(VerticalDrag.Regions(page))
  let limits = try #require(regions.columnLimits(from: a.point, to: b.point))
  view.currentSelection = full
  try await wait(0.3)
  let overlay = try #require(view.pdfView(view, overlayViewFor: page))
  let container = try #require(overlay.superview?.layer)
  let root = try #require(view.layer)
  let layers = TiltedText.selectionLayers(in: root)
  TiltedText.hideSelection(in: root, columns: [ObjectIdentifier(container): limits])
  #expect(layers.filter(\.isHidden).count == 1)
  TiltedText.hideSelection(in: root)
  #expect(!layers.contains { $0.isHidden })
  var strokes = [InkStroke]()
  view.onStrokeFinished = { strokes.append($0) }
  view.completeTextSelection(from: a, to: b, highlight: true)
  let stroke = try #require(strokes.first)
  #expect(stroke.text == secondColumn + "短い本文です")
  #expect(stroke.textLines?.count == 2)
  // Moving into the third column deliberately still includes it.
  let third = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 280, y: 425))
  let next = try #require(regions.columnLimits(from: a.point, to: third.point))
  #expect(next.contains(276))
  let raw = try #require(page.selection(from: a.point, to: third.point))
  view.currentSelection = raw
  view.completeTextSelection(from: a, to: third, highlight: true)
  #expect(strokes.last?.text?.contains("年収") == true)
}

private let runningHead = """
  BT /H 10 Tf 1 0 0 1 35 574 Tm <\(hex("第六章"))> Tj ET
  BT /H 10 Tf 1 0 0 1 120 574 Tm <\(hex("上部の章名"))> Tj ET
  """
private let folio = "BT /H 9 Tf 1 0 0 1 320 16 Tm <\(hex("２１８"))> Tj ET"

@MainActor
@Test("A spread skips the page number and running head in either direction")
func runningMatterOnSpread() throws {
  let doc = try #require(PDFDocument(data: makePDF(content: twoColumns + "\n" + folio)))
  let other = try #require(PDFDocument(data: makePDF(content: runningHead + "\n" + twoColumns)))
  let first = try #require(doc.page(at: 0))
  let next = try #require(other.page(at: 0))
  doc.insert(next, at: 1)
  let a = VerticalDrag.Endpoint(page: first, point: CGPoint(x: 276, y: 533))
  let b = VerticalDrag.Endpoint(page: next, point: CGPoint(x: 300, y: 450))
  let raw = PDFSelection(document: doc)
  for page in [first, next] {
    raw.add(try #require(page.selection(for: NSRange(location: 0, length: page.numberOfCharacters))))
  }
  for (start, end) in [(a, b), (b, a)] {
    let repair = try #require(VerticalDrag.repair(raw, from: start, to: end))
    #expect(repair.text == secondColumn + "\n" + firstColumn.prefix(7))
    #expect(repair.passages[0]?.columns.count == 1)
    #expect(repair.passages[1]?.columns.count == 1)
    #expect(repair.selection.string?.contains("章") == false)
    #expect(repair.selection.string?.contains("２") == false)
  }
}

@MainActor
@Test("Running matter is hidden in previews and cannot be highlighted from the menu")
func marginPreviewAndHighlight() async throws {
  let content = [runningHead, twoColumns, folio].joined(separator: "\n")
  let (view, window, page) = try await show(makePDF(content: content))
  defer { window.close() }
  let full = try #require(page.selection(for: NSRange(location: 0, length: page.numberOfCharacters)))
  let regions = try #require(VerticalDrag.Regions(page))
  view.currentSelection = full
  try await wait(0.3)
  let overlay = try #require(view.pdfView(view, overlayViewFor: page))
  let container = try #require(overlay.superview?.layer)
  let root = try #require(view.layer)
  let layers = TiltedText.selectionLayers(in: root)
  TiltedText.hideSelection(in: root, excluding: [ObjectIdentifier(container): regions.margins])
  #expect(layers.filter { !$0.isHidden }.count == 2)
  #expect(layers.contains { $0.isHidden })
  TiltedText.hideSelection(in: root)
  #expect(!layers.contains { $0.isHidden })

  var strokes = [InkStroke]()
  view.onStrokeFinished = { strokes.append($0) }
  view.highlightSelection(with: .yellow)
  #expect(strokes.first?.text == firstColumn + secondColumn)
  #expect(strokes.first?.textLines?.count == 2)
  let source = try #require(page.string as NSString?)
  for part in ["章", "２"] {
    let range = source.range(of: part)
    try #require(range.location != NSNotFound)
    let selection = try #require(page.selection(for: range))
    view.currentSelection = selection
    view.highlightSelection(with: .yellow)
    #expect(strokes.count == 1)
    let box = selection.bounds(for: page)
    view.currentSelection = selection
    view.completeTextSelection(
      from: .init(page: page, point: CGPoint(x: box.minX, y: box.midY)),
      to: .init(page: page, point: CGPoint(x: box.maxX, y: box.midY)), highlight: true)
    #expect(strokes.count == 1)
  }
}

@MainActor
@Test("A vertical full stop leaves a gap above the next character without changing the quote")
func verticalStopClearance() throws {
  let content = twoColumns + "\nBT /V 14 Tf 1 0 0 1 252 540 Tm <\(hex("本文です。次の文"))> Tj ET"
  let doc = try #require(PDFDocument(data: makePDF(content: content)))
  let page = try #require(doc.page(at: 0))
  let source = try #require(page.string as NSString?)
  let view = PencilPDFView()
  view.document = doc
  let range = source.range(of: "本文です。")
  try #require(range.location != NSNotFound)
  let selected = try #require(page.selection(for: range))
  let next = try #require(page.selection(for: NSRange(location: NSMaxRange(range), length: 1)))
  var saved: InkStroke?
  view.onStrokeFinished = { saved = $0 }
  view.currentSelection = selected
  view.highlightSelection(with: .yellow)
  var stroke = try #require(saved)
  #expect(stroke.text == "本文です。")
  let box = CGRect(try #require(stroke.textLines?.last))
  let previous = CGRect(x: 276, y: 240, width: 15, height: 300)
  stroke.textLines?.insert(PDFRect(previous), at: 0)
  let annotation = try #require(view.makeAnnotation(for: stroke) as? ColumnHighlightAnnotation)
  let last = try #require(annotation.columns.last)
  #expect(annotation.columns.first == previous)
  #expect(last.minY > next.bounds(for: page).maxY)
  #expect(last.minY < selected.bounds(for: page).minY + box.width * 0.2)
  #expect(last.maxY == box.maxY && last.width == box.width)
  #expect(stroke.textLines?.last == PDFRect(box))
  stroke.text = "本文です"
  let ordinary = try #require(view.makeAnnotation(for: stroke) as? ColumnHighlightAnnotation)
  #expect(ordinary.columns == [previous, box])
  stroke.text = "横書き。"
  let row = CGRect(x: 50, y: 100, width: 170, height: 16)
  stroke.textLines = [PDFRect(row)]
  #expect(view.makeAnnotation(for: stroke)?.bounds == row)
}

@MainActor
@Test("A separately saved half-width digit has the same highlight width as the column")
func verticalDigitWidth() throws {
  let content = twoColumns + """

  BT /V 14 Tf 1 0 0 1 252 540 Tm <\(hex("あいうえお"))> Tj ET
  BT /H 14 Tf 0.5 0 0 1 248.5 458 Tm <\(hex("1"))> Tj ET
  BT /V 14 Tf 1 0 0 1 252 456 Tm <\(hex("かきくけこ"))> Tj ET
  """
  let doc = try #require(PDFDocument(data: makePDF(content: content)))
  let page = try #require(doc.page(at: 0))
  let source = try #require(page.string as NSString?)
  let selected = try #require(page.selection(for: source.range(of: "1")))
  let original = selected.bounds(for: page).insetBy(dx: -0.5, dy: -1)
  let view = PencilPDFView()
  view.document = doc
  let stroke = InkStroke(pageIndex: 0, points: [], kind: .highlighter,
                         textLines: [PDFRect(original)], text: "1")
  let ink = try #require(view.makeAnnotation(for: stroke) as? ColumnHighlightAnnotation)
  let digit = try #require(ink.columns.first)
  #expect(digit.width > original.width)
  #expect(abs(digit.width - 15) < 0.1)
  #expect(abs(digit.midX - original.midX) < 0.1)
  #expect(stroke.textLines == [PDFRect(original)])
}

@MainActor
@Test("Checkbox text positions include kerning and exclude the marker")
func verticalListPositions() throws {
  let content = """
    BT /V 1 Tf
    11 0 0 11 248 540 Tm <25A0> Tj
    0 -11 11 0 244 529 Tm <0020> Tj
    14 0 0 14 248 526 Tm [<\(hex("春夏"))> -250 <\(hex("秋冬"))>] TJ
    11 0 0 11 224 540 Tm <25A0> Tj
    14 0 0 14 224 526 Tm <\(hex("月火水木金"))> Tj
    ET
    """
  let doc = try #require(PDFDocument(data: makePDF(content: content)))
  let page = try #require(doc.page(at: 0)?.pageRef)
  let runs = VerticalList.Positions().scan(page, em: 14)
  #expect(runs.map(\.count) == [4, 5])
  #expect(runs.first?.first?.midX == 248)
  #expect(runs.first?.last?.minY == 473.5)
  #expect(runs.last?.last?.minY == 456)
}

@MainActor
@Test("A gap inside a column keeps the preview limits even if reconstruction fails")
func splitBodyColumn() throws {
  let content = shortColumn + "\nBT /V 14 Tf 1 0 0 1 300 400 Tm <\(hex("別の本文です"))> Tj ET"
  let doc = try #require(PDFDocument(data: makePDF(content: content)))
  let page = try #require(doc.page(at: 0))
  let a = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 300, y: 533))
  let b = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 286, y: 335))
  let regions = try #require(VerticalDrag.Regions(page))
  let full = try #require(page.selection(for: NSRange(location: 0, length: page.numberOfCharacters)))
  for (start, end) in [(a, b), (b, a)] {
    let limits = try #require(regions.columnLimits(from: start.point, to: end.point))
    let result = try #require(VerticalDrag.repair(full, from: start, to: end))
    let boxes = try #require(result.passages[0]?.columns)
    #expect(boxes.allSatisfy { limits.contains($0.midX) })
    #expect(result.text.filter { !$0.isWhitespace } == "短い本文です別の本文です")
    #expect(result.selection.string?.contains("年収") == false)
  }
}

@MainActor
@Test("Dragging into a two-character final column keeps the intended quote and ink")
func shortFinalColumn() throws {
  let content = twoColumns + "\nBT /V 14 Tf 1 0 0 1 256 540 Tm <\(hex("完了"))> Tj ET"
  let doc = try #require(PDFDocument(data: makePDF(content: content)))
  let page = try #require(doc.page(at: 0))
  let a = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 276, y: 433))
  let b = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 258, y: 519))
  let raw = try #require(page.selection(from: a.point, to: b.point))
  let view = PencilPDFView()
  view.document = doc
  for (start, end) in [(a, b), (b, a)] {
    var saved: InkStroke?
    view.onStrokeFinished = { saved = $0 }
    view.currentSelection = raw
    view.completeTextSelection(from: start, to: end, highlight: true)
    #expect(saved?.text == "関係を整理します完了")
    #expect(saved?.textLines?.count == 2)
  }
}

private func checkbox(at x: Int, text: String) -> String {
  let marker = """
    BT /V 1 Tf 11 0 0 11 \(x) 540 Tm <25A0> Tj
    0 -11 11 0 \(Double(x) - 4.18) 529 Tm <0020> Tj
    """
  return """
    \(marker) ET
    \(marker)
    14 0 0 14 \(x) 526 Tm <\(hex(text))> Tj ET
    """
}

@MainActor
@Test("Translated checkbox runs follow graphics state and support font-size scaling")
func checkboxCoordinates() throws {
  let content = """
    q 1 0 0 1 40 -20 cm
    \(checkbox(at: 248, text: "春夏秋冬"))
    Q
    BT /V 11 Tf 1 0 0 1 200 540 Tm <25A0> Tj
    /V 14 Tf 1 0 0 1 200 526 Tm <\(hex("花鳥風月"))> Tj ET
    q 0 1 -1 0 600 0 cm
    \(checkbox(at: 180, text: "回転した行"))
    Q
    """
  let doc = try #require(PDFDocument(data: makePDF(content: content)))
  let page = try #require(doc.page(at: 0)?.pageRef)
  let runs = VerticalList.Positions().scan(page, em: 14)
  #expect(runs.compactMap { $0.first?.midX } == [288, 200])
  #expect(runs.compactMap { $0.first?.maxY } == [506, 526])
}

@MainActor
@Test("A three-item checklist with no native selection has the same preview, quote and ink")
func checkboxSelection() throws {
  let items = ["花壇に春の花を植えてみる", "夏の夜に星空を眺める", "秋の公園を歩く"]
  let content = [twoColumns, "q 1 0 0 1 8 0 cm", checkbox(at: 232, text: items[0]),
                 checkbox(at: 208, text: items[1]), checkbox(at: 184, text: items[2]), "Q"]
    .joined(separator: "\n")
  let doc = try #require(PDFDocument(data: makePDF(content: content)))
  let page = try #require(doc.page(at: 0))
  let info = try #require(VerticalDrag.Regions(page))
  let crop = page.bounds(for: .cropBox)
  let a = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 240, y: 519))
  let b = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 192, y: 526 - 14 * items[2].count + 7))
  let view = PencilPDFView()
  view.document = doc
  for (start, end) in [(a, b), (b, a)] {
    let preview = try #require(info.listPreview(from: start.point, to: end.point, crop: crop))
    #expect(preview.count == 3)
    view.currentSelection = nil
    view.completeTextSelection(from: start, to: end, highlight: false)
    #expect(view.readingSelectionText == items.joined())
    var saved: InkStroke?
    view.onStrokeFinished = { saved = $0 }
    view.currentSelection = nil
    view.completeTextSelection(from: start, to: end, highlight: true)
    #expect(saved?.text == items.joined())
    let rects = try #require(saved?.textLines?.map(CGRect.init))
    #expect(rects.map(\.midX) == [240, 216, 192])
    for (box, line) in zip(preview, rects) {
      #expect(abs(box.midX * crop.width - line.midX) < 0.01)
      #expect(abs(box.midY * crop.height - line.midY) < 0.01)
      #expect(abs(box.height * crop.height + 2 - line.height) < 0.01)
    }
  }
}

@MainActor
@Test("A large title and a horizontal document can still be highlighted from the menu")
func highlightTitle() throws {
  let title = "季節を楽しむ"
  let heading = "BT /H 20 Tf 1 0 0 1 40 570 Tm <\(hex(title))> Tj ET"
  let view = PencilPDFView()
  for body in [twoColumns, twoColumns.replacingOccurrences(of: "/V", with: "/H")] {
    let doc = try #require(PDFDocument(data: makePDF(content: heading + "\n" + body)))
    let page = try #require(doc.page(at: 0))
    let source = try #require(page.string as NSString?)
    view.prepareForDocumentChange()
    view.document = doc
    var saved: InkStroke?
    view.onStrokeFinished = { saved = $0 }
    view.currentSelection = page.selection(for: source.range(of: title))
    view.highlightSelection(with: .yellow)
    #expect(saved?.text == title)
  }
}

@MainActor
@Test("Releasing on a folio below a short column keeps the same column")
func finishOnFolio() throws {
  let content = shortColumn + "\nBT /H 9 Tf 1 0 0 1 291 16 Tm <\(hex("１２"))> Tj ET"
  let doc = try #require(PDFDocument(data: makePDF(content: content)))
  let page = try #require(doc.page(at: 0))
  let a = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 300, y: 533))
  let b = VerticalDrag.Endpoint(page: page, point: CGPoint(x: 300, y: 19))
  let info = try #require(VerticalDrag.Regions(page))
  #expect(info.margins.contains { $0.contains(b.point) })
  let raw = try #require(page.selection(for: NSRange(location: 0, length: page.numberOfCharacters)))
  for (start, end) in [(a, b), (b, a)] {
    let fixed = try #require(VerticalDrag.repair(raw, from: start, to: end))
    #expect(fixed.text == "短い本文です")
    #expect(fixed.passages[0]?.columns.count == 1)
  }
}

@MainActor
@Test("Equal length checkbox items are never matched by guessing their order")
func ambiguousCheckboxes() throws {
  let content = [twoColumns, checkbox(at: 232, text: "春の公園を歩く"),
                 checkbox(at: 208, text: "夏の夜空を見る")].joined(separator: "\n")
  let doc = try #require(PDFDocument(data: makePDF(content: content)))
  let page = try #require(doc.page(at: 0))
  let info = try #require(VerticalDrag.Regions(page))
  #expect(info.listCells.isEmpty)
}
