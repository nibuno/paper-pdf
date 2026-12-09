import Foundation
import Testing

@testable import PaperPDFCore

private let start = Date(timeIntervalSinceReferenceDate: 0)

@Test("A page scrolled past does not count")
func pageVisitNeedsDwell() {
  var tracker = PageVisitTracker()
  tracker.show(pageIndices: [3], at: start)
  #expect(tracker.pagesToCount(at: start.addingTimeInterval(1)).isEmpty)
  tracker.show(pageIndices: [4], at: start.addingTimeInterval(1))
  #expect(tracker.pagesToCount(at: start.addingTimeInterval(3.5)).isEmpty)
  #expect(tracker.pagesToCount(at: start.addingTimeInterval(4)) == [4])
}

@Test("A page counts once per opening")
func pageVisitCountsOncePerOpening() {
  var tracker = PageVisitTracker()
  tracker.show(pageIndices: [2], at: start)
  #expect(tracker.pagesToCount(at: start.addingTimeInterval(3)) == [2])
  #expect(tracker.pagesToCount(at: start.addingTimeInterval(10)).isEmpty)

  tracker.show(pageIndices: [5], at: start.addingTimeInterval(10))
  tracker.show(pageIndices: [2], at: start.addingTimeInterval(11))
  #expect(tracker.pagesToCount(at: start.addingTimeInterval(20)).isEmpty)
}

@Test("Showing the same pages again does not restart their dwell")
func pageVisitIgnoresRepeatedShow() {
  var tracker = PageVisitTracker()
  tracker.show(pageIndices: [1, 2], at: start)
  tracker.show(pageIndices: [2, 1], at: start.addingTimeInterval(2))
  #expect(tracker.pagesToCount(at: start.addingTimeInterval(3)) == [1, 2])
}

@Test("Both pages of a spread count, each only once")
func pageVisitCountsSpreads() {
  var tracker = PageVisitTracker()
  tracker.show(pageIndices: [2], at: start)
  #expect(tracker.pagesToCount(at: start.addingTimeInterval(3)) == [2])
  // Switching to a spread that includes page 2 counts only its partner.
  tracker.show(pageIndices: [1, 2], at: start.addingTimeInterval(3))
  #expect(tracker.pagesToCount(at: start.addingTimeInterval(6)) == [1])
}

@Test("Spreads put the first page alone and pair the rest")
func spreadPairs() {
  #expect(PageVisitTracker.spread(containing: 0, pageCount: 8) == [0])
  #expect(PageVisitTracker.spread(containing: 1, pageCount: 8) == [1, 2])
  #expect(PageVisitTracker.spread(containing: 2, pageCount: 8) == [1, 2])
  #expect(PageVisitTracker.spread(containing: 7, pageCount: 8) == [7])
  #expect(PageVisitTracker.spread(containing: 6, pageCount: 8) == [5, 6])
}
