import AppKit
import PDFKit
import PaperPDFCore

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

/// Repairs how PDFKit shows selected text in vertical books.
///
/// PDFKit colours a selection with one layer per line. In some vertical books
/// it takes text from several columns for one line and lays a wide band
/// diagonally across the page. Replace the layers of such a page with boxes
/// around the selected characters.
@MainActor
enum VerticalSelection {
  private static let replacementName = "PaperPDFColumnSelection"
  /// Holds the state of PDFKit's layers that was last repaired.
  private static let repairedKey = "PaperPDFRepairedSelection"

  /// The columns covered by a selection, measured character by character.
  static func columns(of selection: PDFSelection, on page: PDFPage) -> [CGRect] {
    var boxes: [CGRect] = []
    for rangeIndex in 0..<selection.numberOfTextRanges(on: page) {
      let range = selection.range(at: rangeIndex, on: page)
      guard range.location != NSNotFound else { continue }
      for index in range.location..<(range.location + range.length) {
        if let box = page.selection(for: NSRange(location: index, length: 1))?.bounds(for: page),
          box.width > 1, box.height > 1
        {
          boxes.append(box)
        }
      }
    }
    return TextColumns.joining(boxes)
  }

  /// Called before each screen update; does nothing unless a layer is tilted.
  /// `columns` measures the selection, and is only called when it has changed.
  static func repair(pageLayer: CALayer, pageBox: CGRect, columns: () -> [CGRect]) {
    let lines = selectionLayers(in: pageLayer)
    let repaired = pageLayer.value(forKey: repairedKey) as? String
    guard let parent = lines.first?.superlayer, lines.contains(where: isTilted) else {
      if repaired != nil {
        removeReplacements(in: pageLayer)
        setHidden(false, lines)
        pageLayer.setValue(nil, forKey: repairedKey)
      }
      return
    }
    // PDFKit may reuse its hidden layers while the selection is dragged.
    let current = lines.map { "\($0.position) \($0.bounds) \($0.transform.m12)" }.joined()
    guard current != repaired || lines.contains(where: { !$0.isHidden }),
      pageBox.width > 0, pageBox.height > 0
    else { return }
    pageLayer.setValue(current, forKey: repairedKey)

    let color = lines[0].backgroundColor
    let scaleX = parent.bounds.width / pageBox.width
    let scaleY = parent.bounds.height / pageBox.height
    removeReplacements(in: pageLayer)
    setHidden(true, lines)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for column in columns() {
      let layer = CALayer()
      layer.name = replacementName
      layer.frame = CGRect(
        x: parent.bounds.minX + (column.minX - pageBox.minX) * scaleX,
        y: parent.bounds.minY + (column.minY - pageBox.minY) * scaleY,
        width: column.width * scaleX,
        height: column.height * scaleY
      )
      layer.backgroundColor = color
      layer.compositingFilter = "multiplyBlendMode"
      parent.addSublayer(layer)
    }
    CATransaction.commit()
  }

  static func selectionLayers(in layer: CALayer) -> [CALayer] {
    (layer.sublayers ?? []).flatMap { sublayer in
      String(describing: type(of: sublayer)) == "PDFSelectionLayer"
        ? [sublayer] : selectionLayers(in: sublayer)
    }
  }

  static func replacements(in layer: CALayer) -> [CALayer] {
    (layer.sublayers ?? []).flatMap { sublayer in
      sublayer.name == replacementName ? [sublayer] : replacements(in: sublayer)
    }
  }

  /// Whether a layer is turned by anything but a multiple of 90 degrees.
  static func isTilted(_ layer: CALayer) -> Bool {
    let transform = layer.transform
    return abs(transform.m11) > 0.01 && abs(transform.m12) > 0.01
  }

  private static func setHidden(_ hidden: Bool, _ layers: [CALayer]) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layers.forEach { $0.isHidden = hidden }
    CATransaction.commit()
  }

  private static func removeReplacements(in layer: CALayer) {
    let old = replacements(in: layer)
    guard !old.isEmpty else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    old.forEach { $0.removeFromSuperlayer() }
    CATransaction.commit()
  }
}
