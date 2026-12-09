import Foundation

/// Decides which page views count as reading a page.
///
/// A page counts only after it has stayed on screen for `minimumDwell`, so
/// pages scrolled past do not wear. Each page counts at most once per opening
/// of the document, so flipping back and forth does not wear it either.
public struct PageVisitTracker: Sendable {
  public static let minimumDwell: TimeInterval = 3

  private var shownPage: (index: Int, since: Date)?
  private var countedPages: Set<Int> = []

  public init() {}

  public mutating func show(pageIndex: Int, at date: Date) {
    guard shownPage?.index != pageIndex else { return }
    shownPage = (pageIndex, date)
  }

  /// The page to count now, if the shown page has been read long enough and has
  /// not been counted yet. A returned page is not returned again.
  public mutating func pageToCount(at date: Date) -> Int? {
    guard let shownPage,
      date.timeIntervalSince(shownPage.since) >= Self.minimumDwell,
      !countedPages.contains(shownPage.index)
    else { return nil }
    countedPages.insert(shownPage.index)
    return shownPage.index
  }
}
