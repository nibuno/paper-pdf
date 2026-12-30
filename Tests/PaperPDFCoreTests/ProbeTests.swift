import AppKit
import PDFKit
import Testing

/// Columns like the book's: "□第2部：年収と…" with the digit in a horizontal font.
private func mixedPDF() -> Data {
  var c = ""
  func v(_ s: String, _ x: Int, _ y: Int) {
    c += "BT /V 14 Tf 1 0 0 1 \(x) \(y) Tm <\(s.utf16.map { String(format: "%04X", $0) }.joined())> Tj ET\n"
  }
  for (i, line) in [("1", "高い求人倍率の裏で起きている企業事情"), ("2", "年収と生涯賃金のリアルを扱った後"), ("3", "キャリアの選択肢をどう設計するか")].enumerated() {
    let x = 340 - i * 40
    v("第", x, 540)
    c += "BT /H 14 Tf 1 0 0 1 \(x - 4) 514 Tm <003\(line.0)> Tj ET\n"
    v("部" + line.1, x, 512)
  }
  let d = "/DescendantFonts [5 0 R]"
  let objects = [
    "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 1 /Kids [8 0 R] >>",
    "<< /Type /Font /Subtype /Type0 /BaseFont /HiraMinProN-W3-V /Encoding /UniJIS-UTF16-V \(d) >>",
    "<< /Type /Font /Subtype /Type0 /BaseFont /HiraMinProN-W3-H /Encoding /UniJIS-UTF16-H \(d) >>",
    "<< /Type /Font /Subtype /CIDFontType0 /BaseFont /HiraMinProN-W3 /CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 6 >> /DW 1000 /W [1 [500 500 500 500 500 500 500 500 500 500 500 500 500 500 500 500 500 500 500 500 500]] /FontDescriptor 6 0 R >>",
    "<< /Type /FontDescriptor /FontName /HiraMinProN-W3 /Flags 4 /FontBBox [0 -120 1000 880] /ItalicAngle 0 /Ascent 880 /Descent -120 /CapHeight 700 /StemV 80 >>",
    "<< /Length \(c.utf8.count) >>\nstream\n\(c)\nendstream",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 600] /Contents 7 0 R /Resources << /Font << /V 3 0 R /H 4 0 R >> >> >>",
  ]
  var pdf = "%PDF-1.7\n"
  var offsets: [Int] = []
  for (i, o) in objects.enumerated() { offsets.append(pdf.utf8.count); pdf += "\(i + 1) 0 obj\n\(o)\nendobj\n" }
  let start = pdf.utf8.count
  pdf += "xref\n0 9\n0000000000 65535 f \n" + offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
  pdf += "trailer\n<< /Size 9 /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n"
  return Data(pdf.utf8)
}

/// Draws with 200pt of desk around the page and prints a PNG.
@MainActor private func picture(_ name: String, _ draw: (CGContext) -> Void) {
  let c = CGContext(data: nil, width: 800, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  c.setFillColor(CGColor(gray: 0.8, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 800, height: 1000))
  c.setFillColor(.white); c.fill(CGRect(x: 200, y: 200, width: 400, height: 600))
  c.translateBy(x: 200, y: 200)
  let old = NSGraphicsContext.current
  NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
  draw(c)
  NSGraphicsContext.current = old
  let png = NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
  print("PROBEIMG \(name) \(png.base64EncodedString())")
}

@MainActor @Test("Probe") func probe() throws {
  let document = try #require(PDFDocument(data: mixedPDF()))
  let page = try #require(document.page(at: 0))
  print("PROBE text \((page.string ?? "").debugDescription)")
  let drags: [(String, CGPoint, CGPoint)] = [
    ("across", CGPoint(x: 300, y: 521), CGPoint(x: 260, y: 300)),
    ("within", CGPoint(x: 300, y: 535), CGPoint(x: 300, y: 350)),
    ("body", CGPoint(x: 300, y: 480), CGPoint(x: 260, y: 300)),
  ]
  for (name, from, to) in drags {
    guard let s = page.selection(from: from, to: to) else { print("PROBE \(name) nil"); continue }
    print("PROBE \(name) \((s.string ?? "").debugDescription) \(s.bounds(for: page))")
    let lines = s.selectionsByLine()
    for l in lines { print("PROBE \(name) line \((l.string ?? "").debugDescription) \(l.bounds(for: page))") }
    for r in 0..<s.numberOfTextRanges(on: page) { print("PROBE \(name) range \(s.range(at: r, on: page))") }
    s.color = .systemBlue.withAlphaComponent(0.4)
    picture("\(name)-selection") { c in page.draw(with: .mediaBox, to: c); s.draw(for: page, active: true) }
    let rects = lines.map { $0.bounds(for: page).insetBy(dx: -0.5, dy: -1) }.filter { $0.width > 1 && $0.height > 1 }
    guard let first = rects.first else { continue }
    let b = rects.dropFirst().reduce(first) { $0.union($1) }
    let a = PDFAnnotation(bounds: b, forType: .highlight, withProperties: nil)
    a.quadrilateralPoints = rects.flatMap { q in
      [CGPoint(x: q.minX, y: q.maxY), CGPoint(x: q.maxX, y: q.maxY), CGPoint(x: q.minX, y: q.minY), CGPoint(x: q.maxX, y: q.minY)]
        .map { NSValue(point: CGPoint(x: $0.x - b.minX, y: $0.y - b.minY)) }
    }
    a.color = NSColor(calibratedRed: 0.3, green: 0.62, blue: 1, alpha: 0.32)
    page.addAnnotation(a)
    picture("\(name)-annotation") { c in page.draw(with: .mediaBox, to: c) }
    page.removeAnnotation(a)
  }
}
