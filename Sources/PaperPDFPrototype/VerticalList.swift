import PDFKit

/// A checkbox painted twice (outline and fill) with a rotated space can
/// make PDFKit report the following vertical text as a diagonal off-page
/// line. Use the original text matrix only when we can match it uniquely
/// to a damaged range. All text still comes from PDFKit.
enum VerticalList {
  struct Cell {
    let index: Int
    let box: CGRect
  }

  static func cells(on page: PDFPage, lines: [PDFSelection], em: CGFloat) -> [Cell] {
    guard let source = page.string as NSString?, let ref = page.pageRef else { return [] }
    let crop = page.bounds(for: .cropBox)
    let broken = lines.compactMap { line -> NSRange? in
      guard let value = line.string, value.hasPrefix("■ ■ "),
        !crop.contains(line.bounds(for: page)), line.numberOfTextRanges(on: page) == 1
      else { return nil }
      let body = String(value.dropFirst(4))
      guard let original = Range(line.range(at: 0, on: page)), original.count >= 4,
        original.upperBound <= source.length else { return nil }
      let range = NSRange(location: original.lowerBound + 4, length: body.utf16.count)
      guard body.count >= 3, body.count == range.length, NSMaxRange(range) <= source.length,
        source.substring(with: range) == body else { return nil }
      return range
    }
    guard !broken.isEmpty else { return [] }
    let runs = Positions().scan(ref, em: em)
    var result = [Cell]()
    for range in broken {
      let matches = runs.filter { $0.count == range.length }
      guard matches.count == 1, broken.count(where: { $0.length == range.length }) == 1,
        let boxes = matches.first, boxes.allSatisfy({ crop.contains($0) }) else { continue }
      for (offset, box) in boxes.enumerated() {
        result.append(Cell(index: range.location + offset, box: box))
      }
    }
    return result
  }

  /// Recognise a small marker followed one em below by a vertical body
  /// run. Only handle upright, uniformly scaled, two-byte glyph runs.
  final class Positions {
    private struct Graphics {
      var transform = CGAffineTransform.identity
      var fontSize: CGFloat = 0
      var spacing: CGFloat = 0
    }
    private var graphics = Graphics()
    private var stack = [Graphics]()
    private var invalid = false
    private var marker: CGPoint?
    private var origin: CGPoint?
    private var width: CGFloat = 0
    private var runs = [[CGRect]]()
    private var remaining = 4096

    private func resetPosition() {
      marker = nil
      origin = nil
    }

    private static func matrix(_ scanner: CGPDFScannerRef) -> CGAffineTransform? {
      var m = [CGFloat](repeating: 0, count: 6)
      for i in m.indices.reversed() {
        guard CGPDFScannerPopNumber(scanner, &m[i]), m[i].isFinite else { return nil }
      }
      return CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5])
    }

    func scan(_ page: CGPDFPage, em: CGFloat) -> [[CGRect]] {
      resetPosition()
      graphics = Graphics()
      stack.removeAll()
      invalid = false
      runs.removeAll()
      remaining = 4096
      width = em
      guard let ops = CGPDFOperatorTableCreate() else { return [] }
      CGPDFOperatorTableSetCallback(ops, "q") { _, info in
        guard let info else { return }
        let state = Unmanaged<Positions>.fromOpaque(info).takeUnretainedValue()
        state.resetPosition()
        guard state.stack.count < 128 else { state.invalid = true; return }
        state.stack.append(state.graphics)
      }
      CGPDFOperatorTableSetCallback(ops, "Q") { _, info in
        guard let info else { return }
        let state = Unmanaged<Positions>.fromOpaque(info).takeUnretainedValue()
        state.resetPosition()
        guard let saved = state.stack.popLast() else { state.invalid = true; return }
        state.graphics = saved
      }
      CGPDFOperatorTableSetCallback(ops, "cm") { scanner, info in
        guard let info else { return }
        let state = Unmanaged<Positions>.fromOpaque(info).takeUnretainedValue()
        state.resetPosition()
        guard let matrix = Positions.matrix(scanner) else { state.invalid = true; return }
        state.graphics.transform = matrix.concatenating(state.graphics.transform)
      }
      CGPDFOperatorTableSetCallback(ops, "Tf") { scanner, info in
        guard let info else { return }
        let state = Unmanaged<Positions>.fromOpaque(info).takeUnretainedValue()
        state.origin = nil
        if !CGPDFScannerPopNumber(scanner, &state.graphics.fontSize) { state.invalid = true }
      }
      CGPDFOperatorTableSetCallback(ops, "Tc") { scanner, info in
        guard let info else { return }
        let state = Unmanaged<Positions>.fromOpaque(info).takeUnretainedValue()
        state.resetPosition()
        if !CGPDFScannerPopNumber(scanner, &state.graphics.spacing) { state.invalid = true }
      }
      // A relative move invalidates the absolute marker/body pair.
      for op in ["BT", "ET", "Td", "TD", "T*", "'", "\""] {
        CGPDFOperatorTableSetCallback(ops, op) { _, info in
          if let info { Unmanaged<Positions>.fromOpaque(info).takeUnretainedValue().resetPosition() }
        }
      }
      CGPDFOperatorTableSetCallback(ops, "Tm") { scanner, info in
        guard let info else { return }
        let state = Unmanaged<Positions>.fromOpaque(info).takeUnretainedValue()
        state.origin = nil
        guard state.graphics.spacing == 0, let matrix = Positions.matrix(scanner) else { return }
        let m = matrix.concatenating(state.graphics.transform)
        guard m.b == 0, m.c == 0, m.a == m.d, m.a > 0 else { return }
        let pt = CGPoint(x: m.tx, y: m.ty)
        let size = m.a * state.graphics.fontSize
        if (0.6...0.95).contains(size / state.width) {
          state.marker = pt
        } else if let marker = state.marker, abs(size - state.width) < 0.1,
          abs(marker.x - pt.x) < 0.1, abs(marker.y - pt.y - state.width) < 0.1 {
          state.origin = pt
          state.marker = nil
        }
      }
      CGPDFOperatorTableSetCallback(ops, "Tj") { scanner, info in
        guard let info else { return }
        let state = Unmanaged<Positions>.fromOpaque(info).takeUnretainedValue()
        guard let origin = state.origin else { return }
        state.origin = nil
        var str: CGPDFStringRef?
        guard CGPDFScannerPopString(scanner, &str), let str else { return }
        var y = origin.y, boxes = [CGRect]()
        if state.append(str, x: origin.x, y: &y, boxes: &boxes) { state.runs.append(boxes) }
      }
      CGPDFOperatorTableSetCallback(ops, "TJ") { scanner, info in
        guard let info else { return }
        let state = Unmanaged<Positions>.fromOpaque(info).takeUnretainedValue()
        guard let origin = state.origin else { return }
        state.origin = nil
        var array: CGPDFArrayRef?
        guard CGPDFScannerPopArray(scanner, &array), let array, CGPDFArrayGetCount(array) <= 8192 else { return }
        var y = origin.y, boxes = [CGRect]()
        for i in 0..<CGPDFArrayGetCount(array) {
          var str: CGPDFStringRef?, spacing: CGPDFReal = 0
          if CGPDFArrayGetString(array, i, &str), let str {
            guard state.append(str, x: origin.x, y: &y, boxes: &boxes) else { return }
          } else if CGPDFArrayGetNumber(array, i, &spacing), abs(spacing) < 1000 {
            y -= spacing * state.width / 1000
          } else { return }
        }
        if !boxes.isEmpty { state.runs.append(boxes) }
      }
      let stream = CGPDFContentStreamCreateWithPage(page)
      let scanner = CGPDFScannerCreate(stream, ops, Unmanaged.passUnretained(self).toOpaque())
      defer {
        CGPDFScannerRelease(scanner)
        CGPDFContentStreamRelease(stream)
        CGPDFOperatorTableRelease(ops)
      }
      guard CGPDFScannerScan(scanner), !invalid, stack.isEmpty else { return [] }
      return runs
    }

    private func append(_ str: CGPDFStringRef, x: CGFloat, y: inout CGFloat, boxes: inout [CGRect]) -> Bool {
      let size = CGPDFStringGetLength(str)
      guard size > 0, size.isMultiple(of: 2), size / 2 <= remaining else { return false }
      remaining -= size / 2
      for _ in 0..<(size / 2) {
        y -= width
        boxes.append(CGRect(x: x - width / 2, y: y, width: width, height: width))
      }
      return true
    }
  }
}
