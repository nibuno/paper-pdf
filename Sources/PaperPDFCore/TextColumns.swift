import Foundation

public enum TextColumns {
  /// Joins the boxes of vertically set characters into one box per unbroken
  /// run down a column. A gap wider than a character starts a new box.
  public static func joining(_ boxes: [CGRect]) -> [CGRect] {
    var columns: [CGRect] = []
    // From the top of each column down, whatever order PDFKit read them in.
    for box in boxes.sorted(by: { $0.maxY > $1.maxY }) where !box.isEmpty {
      let match = columns.firstIndex { column in
        let size = max(min(column.width, column.height), min(box.width, box.height))
        return abs(column.midX - box.midX) < size / 2 && column.minY - box.maxY < size
      }
      if let match {
        columns[match] = columns[match].union(box)
      } else {
        columns.append(box)
      }
    }
    // Reading order: right to left, then top to bottom.
    return columns.sorted { lhs, rhs in
      abs(lhs.midX - rhs.midX) > min(lhs.width, rhs.width) / 2
        ? lhs.midX > rhs.midX : lhs.maxY > rhs.maxY
    }
  }
}
