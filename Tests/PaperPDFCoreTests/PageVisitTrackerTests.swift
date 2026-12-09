import Foundation
import Testing

@testable import PaperPDFCore

private let start = Date(timeIntervalSinceReferenceDate: 0)

@Test("A page scrolled past does not count")
func pageVisitNeedsDwell() {
  var tracker = PageVisitTracker()
  tracker.show(pageIndex: 3, at: start)
  #expect(tracker.pageToCount(at: start.addingTimeInterval(1)) == nil)
  tracker.show(pageIndex: 4, at: start.addingTimeInterval(1))
  #expect(tracker.pageToCount(at: start.addingTimeInterval(3.5)) == nil)
  #expect(tracker.pageToCount(at: start.addingTimeInterval(4)) == 4)
}

@Test("A page counts once per opening")
func pageVisitCountsOncePerOpening() {
  var tracker = PageVisitTracker()
  tracker.show(pageIndex: 2, at: start)
  #expect(tracker.pageToCount(at: start.addingTimeInterval(3)) == 2)
  #expect(tracker.pageToCount(at: start.addingTimeInterval(10)) == nil)

  tracker.show(pageIndex: 5, at: start.addingTimeInterval(10))
  tracker.show(pageIndex: 2, at: start.addingTimeInterval(11))
  #expect(tracker.pageToCount(at: start.addingTimeInterval(20)) == nil)
}

@Test("Showing the same page again does not restart its dwell")
func pageVisitIgnoresRepeatedShow() {
  var tracker = PageVisitTracker()
  tracker.show(pageIndex: 1, at: start)
  tracker.show(pageIndex: 1, at: start.addingTimeInterval(2))
  #expect(tracker.pageToCount(at: start.addingTimeInterval(3)) == 1)
}
