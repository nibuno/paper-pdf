import Foundation
import Testing

@testable import PaperPDFCore

private func box(_ x: Int, _ y: Int, _ width: Int = 14) -> CGRect {
  CGRect(x: x + (14 - width) / 2, y: y, width: width, height: 14)
}

@Test("Characters join down each column, in any order")
func columnsJoinDownwards() {
  // Read across the columns, with a narrow digit in the first one.
  let boxes = [box(300, 500), box(276, 500), box(300, 486, 7), box(276, 486), box(300, 472)]
  #expect(
    TextColumns.joining(boxes) == [
      CGRect(x: 300, y: 472, width: 14, height: 42),
      CGRect(x: 276, y: 486, width: 14, height: 28),
    ])
}

@Test("A gap in a column stays uncovered")
func columnGapsSplit() {
  #expect(TextColumns.joining([box(300, 500), box(300, 400)]).count == 2)
  #expect(TextColumns.joining([]).isEmpty)
}
