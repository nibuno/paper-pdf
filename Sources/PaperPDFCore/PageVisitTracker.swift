import Foundation

/// Decides which page views count as reading a page.
///
/// Pages count only after they have stayed on screen for `minimumDwell`, so
/// pages scrolled past do not wear. Each page counts at most once per opening
/// of the document, so flipping back and forth does not wear it either. Both
/// pages of a spread are shown, and counted, together.
public struct PageVisitTracker: Sendable {
  public static let minimumDwell: TimeInterval = 3

  private var shownPages: (indices: Set<Int>, since: Date)?
  private var countedPages: Set<Int> = []

  public init() {}

  /// The pages visible together with `pageIndex` in a book-style spread, where
  /// the first page stands alone on the right and later pages pair up.
  public static func spread(containing pageIndex: Int, pageCount: Int) -> Set<Int> {
    guard pageIndex > 0 else { return [pageIndex] }
    let partner = pageIndex.isMultiple(of: 2) ? pageIndex - 1 : pageIndex + 1
    return partner < pageCount ? [pageIndex, partner] : [pageIndex]
  }

  public mutating func show(pageIndices: Set<Int>, at date: Date) {
    guard shownPages?.indices != pageIndices else { return }
    shownPages = (pageIndices, date)
  }

  /// The pages to count now: those shown long enough and not counted yet.
  /// A returned page is not returned again.
  public mutating func pagesToCount(at date: Date) -> Set<Int> {
    guard let shownPages,
      date.timeIntervalSince(shownPages.since) >= Self.minimumDwell
    else { return [] }
    let pages = shownPages.indices.subtracting(countedPages)
    countedPages.formUnion(pages)
    return pages
  }
}
