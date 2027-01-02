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

  static func repair(
    _ original: PDFSelection, from start: Endpoint, to end: Endpoint,
    measure: (PDFPage) -> Regions? = { Regions($0) }
  ) -> Self? {
    guard let document = start.page.document, end.page.document === document else { return nil }
    let a = document.index(for: start.page)
    let b = document.index(for: end.page)
    // Only reconstruct the two boundary pages. Never guess at interior pages.
    guard a < document.pageCount, b < document.pageCount, abs(a - b) <= 1 else { return nil }
    let (first, last) = a <= b ? (start, end) : (end, start)
    var regions = [Int: Regions]()
    for index in min(a, b)...max(a, b) {
      guard let page = document.page(at: index) else { return nil }
      regions[index] = measure(page)
    }
    let inNotes = [first, last].contains { hit in
      regions[document.index(for: hit.page)]?.noteArea?.contains(hit.point) == true
    }
    let inMargin = [first, last].contains { hit in
      regions[document.index(for: hit.page)]?.margins.contains { $0.contains(hit.point) } == true
    }
    let columns = a == b && !inNotes
      ? regions[a]?.columnLimits(from: first.point, to: last.point) : nil
    if !inNotes, !inMargin,
      let fixed = reconstruct(original, document: document, first: first, last: last,
                              pages: min(a, b)...max(a, b), regions: regions, columns: columns)
    {
      return fixed
    }

    // Even when the body is in the correct reading order, PDFKit inserts
    // the folio and the next running head between pages of a spread.
    // When a gap splits the body into blocks, reconstruction can fail.
    // Apply the preview's column limits to the native lines as well.
    guard columns != nil || regions.values.contains(where: {
      !$0.margins.isEmpty || (!inNotes && $0.noteArea != nil)
    })
    else { return nil }
    let filtered = PDFSelection(document: document)
    var kept = [Int: Passage]()
    var removed = false
    for page in original.pages {
      let index = document.index(for: page)
      let lines = TiltedText.uprightLines(of: original, on: page).filter { line in
        guard let info = regions[index] else { return true }
        let box = line.bounds(for: page)
        if info.isMargin(box) || (!inNotes && info.isNote(box))
          || columns?.contains(box.midX) == false {
          removed = true
          return false
        }
        return true
      }
      guard !lines.isEmpty else { continue }
      for line in lines { filtered.add(line) }
      kept[index] = Passage(
        text: TextPassage.joining(lines: lines.compactMap(\.string)) ?? "",
        columns: lines.map { $0.bounds(for: page) }, missingSelectionRects: [])
    }
    return removed ? Self(selection: filtered, passages: kept) : nil
  }

  private static func reconstruct(
    _ original: PDFSelection, document: PDFDocument, first: Endpoint, last: Endpoint,
    pages: ClosedRange<Int>, regions: [Int: Regions], columns: ClosedRange<CGFloat>?
  ) -> Self? {
    let selection = PDFSelection(document: document)
    var passages = [Int: Passage]()
    var needsRepair = false
    for index in pages {
      guard let page = document.page(at: index), let info = regions[index],
        let layout = info.listLayout ?? Layout(page, regions: info) else { return nil }
      var lo = 0
      var hi = layout.glyphs.count - 1
      if first.page === page {
        guard let hit = layout.nearest(first.point, in: columns) else { return nil }
        lo = hit
      }
      if last.page === page {
        guard let hit = layout.nearest(last.point, in: columns) else { return nil }
        hi = hit
      }
      let span = layout.glyphs[min(lo, hi)...max(lo, hi)]
      let native = indices(original, page)
      // A list may have no native selection, or only an unrelated digit.
      if !info.listCells.isEmpty && span.contains(where: \.recovered) { needsRepair = true }
      // Keep native selection unless a genuine order inversion causes
      // loss or inclusion of an unrelated run, not an off-by-one at an edge.
      let reversed = zip(span, span.dropFirst()).contains { $0.range.location > $1.range.location }
      let missing = span.count { !native.contains($0.range.location) }
      let extra = layout.glyphs.indices.count { i in
        !span.indices.contains(i) && native.contains(layout.glyphs[i].range.location)
      }
      // PDFKit can include a whole neighbouring column in correct file order
      // when the pointer stops in the gutter or below a short line.
      if let columns, layout.glyphs.contains(where: {
        !columns.contains($0.box.midX) && native.contains($0.range.location)
      }) {
        needsRepair = true
      }
      // A page break or footnote can insert unrelated text without
      // inverting the order of the body itself.
      if (reversed && (missing >= 3 || extra >= 3)) || !native.isDisjoint(with: layout.excluded) {
        needsRepair = true
      }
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

  fileprivate struct Glyph {
    let range: NSRange
    let box: CGRect
    let text: String
    var recovered = false
  }

  @MainActor
  struct Regions {
    let lines: [PDFSelection]
    let boxes: [CGRect]
    let width: CGFloat
    let noteArea: CGRect?
    let margins: [CGRect]
    let listCells: [VerticalList.Cell]
    let listColumns: [CGRect]
    fileprivate var listLayout: Layout?

    // Require several smaller columns with a shared top below the body.
    // A single short column, ruby or a page number is not enough.
    private static func noteArea(in boxes: [CGRect], crop: CGRect, em: CGFloat) -> CGRect? {
      let small = boxes.filter {
        $0.maxY < crop.minY + crop.height * 0.4 && $0.height >= 4 * em &&
          $0.width >= 0.5 * em && $0.width < 0.88 * em
      }
      guard let top = small.map(\.maxY).max() else { return nil }
      let aligned = small.filter { top - $0.maxY < 1.5 * em }
      guard aligned.count >= 2 else { return nil }
      let band = aligned.reduce(CGRect.null) { $0.union($1) }
      guard band.width > 1.5 * em, boxes.contains(where: {
        $0.midX >= band.minX && $0.midX <= band.maxX && $0.height > 6 * em &&
          $0.width >= 0.9 * em && $0.minY > top + 0.6 * em
      }) else { return nil }
      return CGRect(x: band.minX - em, y: crop.minY,
                    width: band.width + 2 * em, height: top + em - crop.minY)
    }

    init?(_ page: PDFPage) {
      guard page.rotation == 0, let text = page.string, text.utf16.count <= 4096,
        VerticalTextDetector.isVertical(page: page),
        let full = page.selection(for: NSRange(location: 0, length: text.utf16.count))
      else { return nil }
      let crop = page.bounds(for: .cropBox)
      lines = TiltedText.uprightLines(of: full, on: page)
      boxes = lines.map { $0.bounds(for: page) }
      let widths = boxes
        .filter { $0.maxY > crop.midY && $0.height > 4 * $0.width && $0.width > 1 }.map(\.width).sorted()
      guard !widths.isEmpty else { return nil }
      let em = widths[widths.count / 2]
      width = em
      listCells = text.contains("■ ■ ") ?
        VerticalList.cells(on: page, lines: full.selectionsByLine(), em: em) : []
      listColumns = Dictionary(grouping: listCells, by: { $0.box.midX }).values.map { cells in
        cells.reduce(CGRect.null) { $0.union($1.box) }
      }
      noteArea = Self.noteArea(in: boxes, crop: crop, em: em)

      // Identify complete lines before testing partial selections. A single
      // selected character cannot tell us the orientation of its parent line.
      let body = boxes.filter { $0.height > 4 * $0.width && $0.width >= em * 0.8 }
        .reduce(CGRect.null) { $0.union($1) }
      margins = zip(lines, boxes).compactMap { line, box in
        guard !body.isNull, box.height <= 2 * em, crop.contains(box) else { return nil }
        let edge = min(crop.height * 0.1, 6 * em)
        let atTop = box.midY > crop.maxY - edge && box.minY > body.maxY + em
        let atBottom = box.midY < crop.minY + edge && box.maxY < body.minY - em
        guard atTop || atBottom else { return nil }
        let text = (line.string ?? "").filter { !$0.isWhitespace }
        // Larger standalone titles at the top are selectable. The chapter
        // label in a running head can itself use an enlarged numeral.
        let chapter = text.hasPrefix("第") && text.hasSuffix("章")
        let small = box.height <= 1.1 * em
        let folio = small && !text.isEmpty && text.count <= 6
          && text.unicodeScalars.allSatisfy { CharacterSet.decimalDigits.contains($0) }
        guard folio || (atTop && (small || chapter) && box.width > 1.5 * box.height)
        else { return nil }
        return box.insetBy(dx: -1, dy: -1)
      }
      if !listCells.isEmpty { listLayout = Layout(page, regions: self) }
    }

    func listPreview(from start: CGPoint, to end: CGPoint, crop: CGRect) -> [CGRect]? {
      guard let layout = listLayout,
        !margins.contains(where: { $0.contains(start) || $0.contains(end) }) else { return nil }
      let columns = columnLimits(from: start, to: end)
      guard let a = layout.nearest(start, in: columns), let b = layout.nearest(end, in: columns)
      else { return nil }
      let span = layout.glyphs[min(a, b)...max(a, b)]
      guard span.contains(where: \.recovered) else { return nil }
      return layout.columnRects(span)?.map { $0.normalized(in: crop) }
    }

    /// Half-width digits can be separate PDF lines, even separate strokes.
    /// Infer their cell from adjacent body text on the same vertical axis.
    func digitCells(padding: CGFloat) -> [(source: CGRect, cell: CGRect)] {
      let body = (boxes + listColumns).filter {
        $0.height > 2 * width && abs($0.width - width) < width * 0.2
      }
      return zip(lines, boxes).compactMap { line, box in
        guard box.width < 0.75 * width, box.height > 0.9 * width, box.height < 2 * width,
          let value = line.string, value.count == 1, value.first?.isNumber == true,
          !isNote(box), !isMargin(box) else { return nil }
        let aligned = body.filter { abs($0.midX - box.midX) < width * 0.15 }
        let above = aligned.filter { $0.minY > box.midY }.map(\.minY).min()
        let below = aligned.filter { $0.maxY < box.midY }.map(\.maxY).max()
        let top = above.flatMap { $0 - box.midY < width ? $0 - padding : nil }
        let bottom = below.flatMap { box.midY - $0 < width ? $0 + padding : nil }
        guard top != nil || bottom != nil else { return nil }
        let y = bottom ?? ((top ?? box.maxY) - width)
        let height = (top ?? (y + width)) - y
        guard height > 0.6 * width && height < 1.5 * width else { return nil }
        return (box, CGRect(x: box.midX - width / 2, y: y, width: width, height: height))
      }
    }

    func isMargin(_ box: CGRect) -> Bool {
      margins.contains { $0.contains(CGPoint(x: box.midX, y: box.midY)) }
    }

    /// Only constrain horizontal extent when both ends are in the same
    /// vertical body block. A drag down a column can drift through the
    /// gutter. Switching columns on that drift adds a whole line of text.
    func columnLimits(from start: CGPoint, to end: CGPoint) -> ClosedRange<CGFloat>? {
      let body = (boxes + listColumns).filter {
        // A short final line is a valid endpoint when hit directly. Do
        // not use it to attract pointers in the neighbouring gutter.
        !isNote($0) && !isMargin($0) && $0.width >= 0.8 * width && $0.width <= 1.35 * width
          && ($0.height >= 3 * width || $0.contains(start) || $0.contains(end))
      }
      guard let top = body.map(\.maxY).max(), let bottom = body.map(\.minY).min()
      else { return nil }
      // Keep the horizontal constraint when one end slips onto a folio.
      let band = (bottom - 2 * width)...(top + width)
      let endpoints = [start, end].filter { point in
        !margins.contains(where: { $0.contains(point) })
      }
      guard !endpoints.isEmpty, endpoints.allSatisfy({ band.contains($0.y) }) else { return nil }
      let left = min(start.x, end.x), right = max(start.x, end.x)
      // Keep nearest-column behaviour for wrapping from the bottom of one
      // line to the top of the next, and for short cross-column drags.
      let travel = start.x >= end.x ? start.y - end.y : end.y - start.y
      let down = travel > 2 * width || (right - left < 1.35 * width && abs(travel) > 2 * width)
      let candidates = body.filter {
        !down || ($0.maxX >= left && $0.minX <= right)
      }
      func anchor(_ x: CGFloat) -> CGFloat? {
        guard let box = candidates.min(by: { abs($0.midX - x) < abs($1.midX - x) }),
          abs(box.midX - x) <= width * 1.35 else { return nil }
        return box.midX
      }
      guard let a = anchor(left), let b = anchor(right) else { return nil }
      return (a - 0.55 * width)...(b + 0.55 * width)
    }

    func isNote(_ box: CGRect) -> Bool {
      guard let area = noteArea else { return false }
      return box.maxY <= area.maxY && box.maxX >= area.minX && box.minX <= area.maxX
    }
  }

  @MainActor
  fileprivate struct Layout {
    let glyphs: [Glyph]
    let width: CGFloat
    let excluded: IndexSet
    let noteArea: CGRect?

    init?(_ page: PDFPage, regions: Regions) {
      guard let text = page.string else { return nil }
      let crop = page.bounds(for: .cropBox)
      let em = regions.width
      width = em
      noteArea = regions.noteArea
      var excludedIndices = IndexSet()

      // Discard running heads, horizontal folios and oversized watermark
      // lines before measuring individual characters in page coordinates.
      var items = [Glyph]()
      let source = text as NSString
      for cell in regions.listCells {
        let range = NSRange(location: cell.index, length: 1)
        items.append(Glyph(range: range, box: cell.box, text: source.substring(with: range), recovered: true))
      }
      for (line, box) in zip(regions.lines, regions.boxes) {
        if regions.isMargin(box) || regions.isNote(box) {
          excludedIndices.formUnion(VerticalDrag.indices(line, page))
          continue
        }
        guard box.width <= 1.65 * em, box.height >= box.width * 0.65,
          crop.contains(box), line.numberOfTextRanges(on: page) == 1,
          let range = Range(line.range(at: 0, on: page)), range.upperBound <= source.length
        else { continue }
        // Small raised reference numbers sit between body columns.
        if noteArea != nil, box.width < 0.45 * em, box.height < 0.85 * em,
          line.string?.allSatisfy(\.isNumber) == true { continue }
        // Two half-width digits written horizontally share a single cell
        // (tate-chu-yoko). Sorting their individual boxes splits the column.
        if range.count >= 2, box.width <= 1.2 * em, box.height < 2 * em,
          let value = line.string, value.count == 2, value.allSatisfy(\.isNumber),
          source.substring(with: NSRange(location: range.lowerBound, length: 2)) == value,
          let first = page.selection(for: NSRange(location: range.lowerBound, length: 1)),
          first.bounds(for: page).width < 0.75 * box.width
        {
          items.append(Glyph(range: NSRange(location: range.lowerBound, length: 2), box: box, text: value))
          continue
        }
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

      excluded = excludedIndices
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

    func nearest(_ point: CGPoint, in columns: ClosedRange<CGFloat>? = nil) -> Int? {
      guard noteArea?.contains(point) != true else { return nil }
      func distance(_ i: Int) -> CGFloat {
        let box = glyphs[i].box
        return hypot(box.midX - point.x, box.midY - point.y)
      }
      if let columns {
        let edge = abs(point.x - columns.lowerBound) < abs(point.x - columns.upperBound)
          ? columns.lowerBound : columns.upperBound
        return glyphs.indices.filter {
          columns.contains(glyphs[$0].box.midX) && abs(glyphs[$0].box.midX - edge) < width
        }.min { distance($0) < distance($1) }
      }
      // In the body, allow the gutter between columns and the whitespace
      // after the last glyph of a short column. Pick the column before
      // snapping vertically so a longer neighbouring line cannot steal it.
      if let area = noteArea, point.y > area.maxY,
        let anchor = glyphs.min(by: { abs($0.box.midX - point.x) < abs($1.box.midX - point.x) }),
        abs(anchor.box.midX - point.x) <= 1.8 * width
      {
        return glyphs.indices.filter { abs(glyphs[$0].box.midX - anchor.box.midX) < width * 0.45 }
          .min { distance($0) < distance($1) }
      }
      // A heading glyph sometimes has an off-page box. Its neighbouring
      // digit still gives us a reliable anchor within one character.
      guard let i = glyphs.indices.min(by: { distance($0) < distance($1) }),
        abs(glyphs[i].box.midX - point.x) < width * 0.75,
        distance(i) < width * 1.5
      else { return nil }
      return i
    }

    func columnRects(_ span: ArraySlice<Glyph>) -> [CGRect]? {
      var columns = [CGRect]()
      for glyph in span {
        let box = glyph.box
        if let last = columns.last, abs(last.midX - box.midX) < width * 0.45 {
          if last.minY - box.maxY > width * 2 { return nil }  // separate blocks
          columns[columns.count - 1] = last.union(box)
        } else {
          columns.append(box)
        }
      }
      return columns
    }

    func append(_ span: ArraySlice<Glyph>, to selection: PDFSelection, page: PDFPage) -> Passage? {
      guard let columns = columnRects(span) else { return nil }
      var ranges = [NSRange]()
      var expected = IndexSet()
      var text = ""
      for glyph in span {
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
      let rects = span.filter(\.recovered).map { $0.box.normalized(in: crop) }
      return Passage(text: text, columns: columns, missingSelectionRects: rects)
    }
  }
}

private extension CGRect {
  func normalized(in crop: CGRect) -> CGRect {
    CGRect(x: (minX - crop.minX) / crop.width, y: (minY - crop.minY) / crop.height,
           width: width / crop.width, height: height / crop.height)
  }
}
