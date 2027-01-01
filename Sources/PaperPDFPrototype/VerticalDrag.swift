import PDFKit
import PaperPDFCore

/// Some vertical PDFs store heading digits after the body. Dragging from
/// such a heading can select only a few unrelated glyphs in PDFKit's order.
@MainActor
struct VerticalDrag {
  struct Endpoint {
    let page: PDFPage
    let point: CGPoint
  }

  struct Passage {
    let text: String
    let columns: [CGRect]
    let missingSelectionRects: [CGRect]
  }

  let selection: PDFSelection
  let passages: [Int: Passage]

  var text: String {
    passages.keys.sorted().compactMap { passages[$0]?.text }.joined(separator: "\n")
  }

  /// PDFKit can copy and reorder the ranges when installing a selection.
  func matches(_ other: PDFSelection?) -> Bool {
    guard let other, other.pages.count == selection.pages.count else { return false }
    return selection.pages.allSatisfy { page in
      other.pages.contains(page) && Self.indices(other, page) == Self.indices(selection, page)
    }
  }

  private static func indices(_ selection: PDFSelection, _ page: PDFPage) -> IndexSet {
    var result = IndexSet()
    for i in 0..<selection.numberOfTextRanges(on: page) {
      if let range = Range(selection.range(at: i, on: page)) { result.insert(integersIn: range) }
    }
    return result
  }

  static func repair(_ original: PDFSelection, from start: Endpoint, to end: Endpoint) -> Self? {
    guard let document = start.page.document, end.page.document === document else { return nil }
    let a = document.index(for: start.page)
    let b = document.index(for: end.page)
    // Only reconstruct the two boundary pages. Never guess at interior pages.
    guard a < document.pageCount, b < document.pageCount, abs(a - b) <= 1 else { return nil }
    let (first, last) = a <= b ? (start, end) : (end, start)
    let selection = PDFSelection(document: document)
    var passages = [Int: Passage]()
    var needsRepair = false
    for index in min(a, b)...max(a, b) {
      guard let page = document.page(at: index), let layout = Layout(page) else { return nil }
      var lo = 0
      var hi = layout.glyphs.count - 1
      if first.page === page {
        guard let hit = layout.nearest(first.point) else { return nil }
        lo = hit
      }
      if last.page === page {
        guard let hit = layout.nearest(last.point) else { return nil }
        hi = hit
      }
      let span = layout.glyphs[min(lo, hi)...max(lo, hi)]
      let native = indices(original, page)
      // Keep native selection unless a genuine order inversion causes
      // loss or inclusion of an unrelated run, not an off-by-one at an edge.
      let reversed = zip(span, span.dropFirst()).contains { $0.range.location > $1.range.location }
      let missing = span.count { !native.contains($0.range.location) }
      let extra = layout.glyphs.indices.count { i in
        !span.indices.contains(i) && native.contains(layout.glyphs[i].range.location)
      }
      if reversed && (missing >= 3 || extra >= 3) { needsRepair = true }
      guard let passage = layout.append(span, to: selection, page: page) else { return nil }
      passages[index] = passage
    }
    return needsRepair ? Self(selection: selection, passages: passages) : nil
  }

  static func ordinalPrefix(before digit: NSRange, in text: NSString) -> NSRange? {
    guard digit.location >= 2, digit.location < text.length,
      text.substring(with: NSRange(location: digit.location - 2, length: 2)) == "第\n"
    else { return nil }
    return NSRange(location: digit.location - 2, length: 1)
  }

  private struct Glyph {
    let range: NSRange
    let box: CGRect
    let text: String
    var recovered = false
  }

  @MainActor
  private struct Layout {
    let glyphs: [Glyph]
    let width: CGFloat

    init?(_ page: PDFPage) {
      guard page.rotation == 0, let text = page.string, text.utf16.count <= 4096,
        VerticalTextDetector.isVertical(page: page),
        let full = page.selection(for: NSRange(location: 0, length: text.utf16.count))
      else { return nil }
      let crop = page.bounds(for: .cropBox)
      let lines = TiltedText.uprightLines(of: full, on: page)
      let widths = lines.map { $0.bounds(for: page) }
        .filter { $0.height > 4 * $0.width && $0.width > 1 }.map(\.width).sorted()
      guard !widths.isEmpty else { return nil }
      let em = widths[widths.count / 2]
      width = em

      // Discard running heads, horizontal folios and oversized watermark
      // lines before measuring individual characters in page coordinates.
      var items = [Glyph]()
      let source = text as NSString
      for line in lines {
        let box = line.bounds(for: page)
        guard box.width <= 1.65 * em, box.height >= box.width * 0.65,
          crop.contains(box), line.numberOfTextRanges(on: page) == 1,
          let range = Range(line.range(at: 0, on: page)), range.upperBound <= source.length
        else { continue }
        var i = range.lowerBound
        while i < range.upperBound {
          let r = source.rangeOfComposedCharacterSequence(at: i)
          i = NSMaxRange(r)
          let value = source.substring(with: r)
          if value.allSatisfy(\.isWhitespace) { continue }
          guard let part = page.selection(for: r), part.string == value else { return nil }
          let bounds = part.bounds(for: page)
          guard bounds.width > 0, bounds.height > 0, crop.contains(bounds) else { continue }
          items.append(Glyph(range: r, box: bounds, text: value))
        }
      }

      var ordered = [Glyph]()
      let sorted = items.sorted { $0.box.midX > $1.box.midX }
      var rest = sorted[...]
      while let first = rest.first {
        let column = rest.prefix { first.box.midX - $0.box.midX < em * 0.45 }
        rest = rest.dropFirst(column.count)
        guard column.count >= 2 else { continue }
        let down = column.sorted { $0.box.midY > $1.box.midY }
        // In mixed-font headings PDFKit can group the ordinal prefix 第
        // into the diagonal watermark. Only recover an existing prefix
        // immediately before a digit, never invent text or move a visible glyph.
        let digit = down[0]
        if digit.text.allSatisfy(\.isNumber),
          let prefix = VerticalDrag.ordinalPrefix(before: digit.range, in: source),
          let part = page.selection(for: prefix), part.string == source.substring(with: prefix),
          !crop.intersects(part.bounds(for: page))
        {
          let step = digit.box.midY - down[1].box.midY
          let box = CGRect(
            x: digit.box.midX - em / 2, y: digit.box.midY + step - em / 2,
            width: em, height: em)
          if step > em * 0.65, step < em * 1.4, crop.contains(box) {
            ordered.append(
              Glyph(range: prefix, box: box, text: source.substring(with: prefix), recovered: true))
          }
        }
        ordered += down
      }
      guard !ordered.isEmpty else { return nil }
      glyphs = ordered
    }

    func nearest(_ point: CGPoint) -> Int? {
      func distance(_ i: Int) -> CGFloat {
        let box = glyphs[i].box
        return hypot(box.midX - point.x, box.midY - point.y)
      }
      // A heading glyph sometimes has an off-page box. Its neighbouring
      // digit still gives us a reliable anchor within one character.
      guard let i = glyphs.indices.min(by: { distance($0) < distance($1) }),
        abs(glyphs[i].box.midX - point.x) < width * 0.75,
        distance(i) < width * 1.5
      else { return nil }
      return i
    }

    func append(_ span: ArraySlice<Glyph>, to selection: PDFSelection, page: PDFPage) -> Passage? {
      var columns = [CGRect]()
      var ranges = [NSRange]()
      var expected = IndexSet()
      var text = ""
      for glyph in span {
        let box = glyph.box
        if let last = columns.last, abs(last.midX - box.midX) < width * 0.45 {
          if last.minY - box.maxY > width * 2 { return nil }  // separate blocks
          columns[columns.count - 1] = last.union(box)
        } else {
          columns.append(box)
        }
        text += glyph.text
        if let last = ranges.last, NSMaxRange(last) == glyph.range.location {
          ranges[ranges.count - 1].length += glyph.range.length
        } else {
          ranges.append(glyph.range)
        }
        expected.insert(integersIn: glyph.range.location..<NSMaxRange(glyph.range))
      }
      for range in ranges {
        guard let part = page.selection(for: range) else { return nil }
        selection.add(part)
      }
      // PDFKit includes implicit newlines at line ends. No other additions
      // or missing characters are safe.
      let actual = VerticalDrag.indices(selection, page)
      let source = (page.string ?? "") as NSString
      guard expected.isSubset(of: actual),
        actual.subtracting(expected).allSatisfy({ i in
          i < source.length
            && source.substring(with: NSRange(location: i, length: 1)).allSatisfy(\.isWhitespace)
        })
      else { return nil }
      let crop = page.bounds(for: .cropBox)
      let rects = span.filter(\.recovered).map { glyph in
        CGRect(
          x: (glyph.box.minX - crop.minX) / crop.width,
          y: (glyph.box.minY - crop.minY) / crop.height,
          width: glyph.box.width / crop.width, height: glyph.box.height / crop.height)
      }
      return Passage(text: text, columns: columns, missingSelectionRects: rects)
    }
  }
}
