import AppKit
import PDFKit

/// A highlight down vertical columns. PDFKit draws its own highlights with
/// ends that bulge in proportion to their height, which spill over the
/// neighbouring columns when the line is a tall one.
final class ColumnHighlightAnnotation: PDFAnnotation {
  /// In page coordinates.
  var columns: [CGRect] = []

  override func draw(with box: PDFDisplayBox, in context: CGContext) {
    context.saveGState()
    context.setBlendMode(.multiply)
    context.setFillColor(color.cgColor)
    context.fill(columns)
    context.restoreGState()
  }
}

/// Keeps diagonal text out of selections and highlights.
///
/// Books sold as PDF can carry a large, invisible watermark across each page.
/// It sits among the body text, so selecting a few lines also selected it and
/// laid a wide diagonal band over the page.
@MainActor
enum TiltedText {
  private static let hiddenName = "PaperPDFHiddenTiltedSelection"

  /// The lines of a selection on a page, without diagonal ones.
  static func uprightLines(of selection: PDFSelection, on page: PDFPage) -> [PDFSelection] {
    selection.selectionsByLine().filter { $0.pages.contains(page) && !isTilted($0, on: page) }
  }

  /// Whether a line runs neither across nor down the page, judged by where its
  /// first and last characters are.
  private static func isTilted(_ line: PDFSelection, on page: PDFPage) -> Bool {
    // Some invisible, rotated text is split into overlapping runs. PDFKit
    // can give every glyph the same page-sized box, or put both ends off
    // the same edge, so comparing the endpoints alone misses these runs.
    let box = line.bounds(for: page)
    let crop = page.bounds(for: .cropBox)
    if box.isEmpty || !box.intersects(crop) { return true }
    if box.width > crop.width * 0.3 && box.height > crop.height * 0.3 &&
      !crop.contains(box) { return true }

    let rangeCount = line.numberOfTextRanges(on: page)
    guard rangeCount > 0 else { return false }
    let first = line.range(at: 0, on: page)
    let last = line.range(at: rangeCount - 1, on: page)
    guard first.location != NSNotFound, last.location != NSNotFound, last.length > 0,
      let start = characterBox(at: first.location, on: page),
      let end = characterBox(at: last.location + last.length - 1, on: page)
    else { return false }
    let size = max(min(start.width, start.height), min(end.width, end.height))
    return abs(start.midX - end.midX) > size / 2 && abs(start.midY - end.midY) > size / 2
  }

  private static func characterBox(at index: Int, on page: PDFPage) -> CGRect? {
    guard let box = page.selection(for: NSRange(location: index, length: 1))?.bounds(for: page),
      !box.isEmpty else { return nil }
    return box
  }

  /// Hides the selection colour of diagonal lines. PDFKit colours each line
  /// with its own layer, and turns the layer to match the line.
  /// Called before each screen update; does nothing when nothing has changed.
  static func hideSelection(
    in pageLayer: CALayer, excluding areas: [ObjectIdentifier: [CGRect]] = [:],
    columns: [ObjectIdentifier: ClosedRange<CGFloat>] = [:], replacingSelectionOn replacement: ObjectIdentifier? = nil
  ) {
    for layer in selectionLayers(in: pageLayer) {
      // PDFKit may reuse a layer for another line while dragging.
      var hides = isTilted(layer)
      if !hides && (replacement != nil || !areas.isEmpty || !columns.isEmpty) {
        var ancestor = layer.superlayer
        while let parent = ancestor {
          let key = ObjectIdentifier(parent)
          if key == replacement { hides = true; break }
          if areas[key] != nil || columns[key] != nil {
            let box = layer.convert(layer.bounds, to: parent)
            hides = areas[key]?.contains { area in
              area.contains(CGPoint(x: box.midX, y: box.midY))
            } == true
            if let range = columns[key], !range.contains(box.midX) { hides = true }
            break
          }
          ancestor = parent.superlayer
        }
      }
      guard hides != (layer.name == hiddenName) || (hides && !layer.isHidden) else { continue }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer.isHidden = hides
      layer.name = hides ? hiddenName : nil
      CATransaction.commit()
    }
  }

  static func selectionLayers(in layer: CALayer) -> [CALayer] {
    (layer.sublayers ?? []).flatMap { sublayer in
      String(describing: type(of: sublayer)) == "PDFSelectionLayer"
        ? [sublayer] : selectionLayers(in: sublayer)
    }
  }

  /// Whether a layer is turned by anything but a multiple of 90 degrees.
  static func isTilted(_ layer: CALayer) -> Bool {
    let transform = layer.transform
    // Compare components relative to scale, including a skewed second
    // axis. Quarter-turns have only rounding noise on one component.
    func oblique(_ x: CGFloat, _ y: CGFloat) -> Bool {
      min(abs(x), abs(y)) > max(abs(x), abs(y)) * 0.001
    }
    return oblique(transform.m11, transform.m12) || oblique(transform.m21, transform.m22)
  }
}
