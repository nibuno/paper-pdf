import AppKit
import PDFKit
import Testing

@testable import PaperPDFPrototype

@MainActor
private func makeBook(pageCount: Int) throws -> URL {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("\(UUID().uuidString).pdf")
  var box = CGRect(x: 0, y: 0, width: 400, height: 600)
  let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
  for page in 0..<pageCount {
    context.beginPDFPage(nil)
    context.setFillColor(.black)
    for row in 0..<20 {
      context.fill(CGRect(x: 60, y: 60 + row * 24, width: 200 + page * 5, height: 8))
    }
    context.endPDFPage()
  }
  context.closePDF()
  return url
}

/// What would flash on the visible pages before PDFKit has drawn them: its own
/// "preview", a "white" sheet, or a "blank" one without our preview.
@MainActor
private func flashes(in view: NSView) -> [String] {
  var found: [String] = []
  for subview in view.subviews {
    if subview is PaperWearOverlayView, let layers = subview.superview?.layer?.sublayers {
      for (index, layer) in layers.enumerated()
      where type(of: layer) == CALayer.self && !layer.isHidden && layer.opacity > 0 {
        if layer.contents is NSImage { found.append("preview") }
        if layer.backgroundColor != nil, index > 0, layer.contents == nil {
          found.append("blank")
        }
        if let color = layer.backgroundColor, color != PaperPalette.paper {
          found.append("white")
        }
      }
    }
    found += flashes(in: subview)
  }
  return found
}

/// The run loop cannot be run directly from an async function.
@MainActor
private func runLoopBriefly() {
  RunLoop.main.run(until: Date().addingTimeInterval(0.01))
}

/// Lets both the run loop and main actor tasks make progress.
@MainActor
func wait(_ seconds: TimeInterval) async throws {
  let end = Date().addingTimeInterval(seconds)
  while Date() < end {
    runLoopBriefly()
    try await Task.sleep(for: .milliseconds(1))
  }
}

@MainActor
@Test("Turning pages never puts a white sheet on screen", arguments: [ReadingLayout.singlePage, .twoPage])
func pageTurnsStayOnPaper(layout: ReadingLayout) async throws {
  let url = try makeBook(pageCount: 12)
  defer { try? FileManager.default.removeItem(at: url) }
  _ = NSApplication.shared
  let view = PencilPDFView(frame: NSRect(x: 0, y: 0, width: 900, height: 660))
  view.pageOverlayViewProvider = view
  let window = NSWindow(
    contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = view
  defer { window.close() }
  let document = try #require(PDFDocument(url: url))
  document.delegate = PaperPageFactory.shared
  view.document = document
  view.apply(readingLayout: layout, bindsOnRight: true, preferredStickyNote: nil)
  window.makeKeyAndOrderFront(nil)

  // Look right after Core Animation has sent each update to the screen.
  var updates = 0
  var seen: [String] = []
  let observer = CFRunLoopObserverCreateWithHandler(
    nil, CFRunLoopActivity([.beforeWaiting, .exit]).rawValue, true, 2_000_001
  ) { _, _ in
    MainActor.assumeIsolated {
      updates += 1
      seen += flashes(in: view)
    }
  }
  CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
  defer { CFRunLoopObserverInvalidate(observer) }

  try await wait(1)
  let spreads = [1, 3, 5, 7, 9, 11, 9, 7, 5, 3]

  // At a reading pace, the text is there from the first update.
  seen = []
  for index in spreads {
    view.goToPage(at: index)
    try await wait(0.5)
  }
  #expect(updates > 0)
  #expect(seen.isEmpty)

  // Flicking through, pages may be blank for a moment, but never white.
  for index in spreads {
    view.goToPage(at: index)
    try await wait(0.05)
  }
  #expect(seen.filter { $0 != "blank" }.isEmpty)
}

private let cursorBounds = CGRect(x: 0, y: 0, width: 900, height: 660)

@Test("One edge crossing turns once until the cursor comes back inside")
func cursorTurnLatch() {
  var gesture = CursorPageTurn()
  func move(_ x: CGFloat, _ time: TimeInterval) -> PaperEdge? {
    gesture.move(to: CGPoint(x: x, y: 330), at: time, in: cursorBounds, speed: .standard)
  }
  #expect(move(170, 0) == nil)
  #expect(move(90, 0.06) == nil)
  #expect(move(46, 0.1) == .left)
  #expect(move(5, 0.11) == nil)
  #expect(move(90, 4) == nil)
  #expect(move(4, 4.03) == nil)
  #expect(move(150, 4.1) == nil)
  #expect(move(10, 4.17) == .left)
  #expect(move(500, 4.22) == nil)
  #expect(move(870, 4.3) == nil)
  #expect(move(660, 5) == nil)
  #expect(move(880, 5.12) == .right)
}

@Test("Cursor flicks require an unbroken, mostly horizontal run in the centre band")
func cursorTurnThresholds() {
  func flick(_ x: CGFloat, _ y: CGFloat, _ duration: Double,
             _ speed: CursorTurnSpeed = .standard, cancel: Bool = false) -> PaperEdge? {
    var gesture = CursorPageTurn()
    _ = gesture.move(to: CGPoint(x: 130, y: 330), at: 1, in: cursorBounds, speed: speed)
    if cancel { gesture.cancel() }
    return gesture.move(to: CGPoint(x: x, y: y), at: 1 + duration, in: cursorBounds, speed: speed)
  }
  #expect(flick(40, 330, 0.19) == nil)
  #expect(flick(40, 330, 0.19, .gentle) == .left)
  #expect(flick(40, 330, 0.15) == .left)
  #expect(flick(40, 330, 0.1) == .left)
  #expect(flick(40, 330, 0.1, .fast) == nil)
  #expect(flick(40, 330, 0.05, .fast) == .left)
  #expect(flick(40, 330, 0.05, .off) == nil)
  #expect(flick(0, 330, 0.4) == nil)
  #expect(flick(30, 450, 0.04) == nil)
  #expect(flick(870, 45, 0.07) == nil)
  #expect(flick(860, 610, 0.08) == nil)
  #expect(flick(20, 330, 0.04, cancel: true) == nil)
}

@Test("A short flick can accelerate within the margin but never turns twice")
func cursorMarginTravel() {
  let paper = cursorBounds.insetBy(dx: 240, dy: 20)
  var gesture = CursorPageTurn()
  func move(_ x: CGFloat, _ time: TimeInterval) -> PaperEdge? {
    gesture.move(to: CGPoint(x: x, y: 130), at: time, in: cursorBounds,
                 paper: paper, speed: .standard)
  }

  #expect(move(380, 0) == nil)
  #expect(move(282, 0.4) == nil)
  #expect(move(245, 0.55) == nil)
  #expect(move(191, 0.64) == .left)
  #expect(move(98, 1.2) == nil)
  #expect(move(18, 1.27) == nil)
  #expect(move(120, 1.6) == nil)
  #expect(move(45, 1.71) == .left)
  #expect(move(360, 2.1) == nil)
  #expect(move(475, 2.16) == nil)  // Crossing the spine.
  #expect(move(650, 2.3) == .right)
}

@MainActor
@Test("Cursor turns respect binding, covers, single pages and spreads")
func cursorReaderTurns() async throws {
  let url = try makeBook(pageCount: 6)
  defer { try? FileManager.default.removeItem(at: url) }
  _ = NSApplication.shared
  let surface = PDFReaderSurface(frame: cursorBounds)
  let window = NSWindow(contentRect: cursorBounds, styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = surface
  defer { window.close() }
  let view = surface.pdfView
  let book = try #require(PDFDocument(url: url))
  view.document = book
  window.makeKeyAndOrderFront(nil)
  func visible() -> [Int] { view.visiblePages.map { book.index(for: $0) }.sorted() }
  for rightBound in [true, false] {
    let next: PaperEdge = rightBound ? .left : .right
    let back: PaperEdge = rightBound ? .right : .left
    surface.readingLayout = .twoPage
    view.apply(readingLayout: .twoPage, bindsOnRight: rightBound, preferredStickyNote: nil)
    view.goToPage(at: 0)
    try await wait(0.12)
    view.turnPage(toward: back)
    #expect(visible() == [0])
    view.turnPage(toward: next)
    try await wait(0.08)
    #expect(visible() == [1, 2])
    view.turnPage(toward: next)
    try await wait(0.08)
    #expect(visible() == [3, 4])
    view.turnPage(toward: next)
    try await wait(0.08)
    view.turnPage(toward: next)
    #expect(visible() == [5])
    view.turnPage(toward: back)
    try await wait(0.08)
    #expect(visible() == [3, 4])
    surface.readingLayout = .singlePage
    view.apply(readingLayout: .singlePage, bindsOnRight: rightBound, preferredStickyNote: nil)
    view.goToPage(at: 1)
    try await wait(0.1)
    view.turnPage(toward: next)
    try await wait(0.08)
    #expect(visible() == [2])
  }
}

// SwiftPM runs without activating the test app. Simulate the key window
// without taking focus from the user.
@MainActor
private final class CursorEventWindow: NSWindow {
  override var isKeyWindow: Bool { true }
}

@MainActor
@Test("A cursor flick through the PDF window advances 108–109 to 110–111 exactly once")
func cursorWindowEvents() async throws {
  let url = try makeBook(pageCount: 112)
  defer { try? FileManager.default.removeItem(at: url) }
  _ = NSApplication.shared
  let wide = CGRect(x: 0, y: 0, width: 1600, height: 660)
  let surface = PDFReaderSurface(frame: wide)
  let window = CursorEventWindow(
    contentRect: wide, styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = surface
  defer { window.close() }
  let view = surface.pdfView
  let book = try #require(PDFDocument(url: url))
  view.interactionMode = .highlighter
  view.highlighterFollowsText = true
  view.autoScales = true
  view.document = book
  surface.readingLayout = .twoPage
  view.apply(readingLayout: .twoPage, bindsOnRight: true, preferredStickyNote: nil)
  window.orderFront(nil)
  view.goToPage(at: 107)
  try await wait(0.2)
  func visible() -> [Int] { view.visiblePages.map { book.index(for: $0) + 1 }.sorted() }
  #expect(visible() == [108, 109])

  var time = ProcessInfo.processInfo.systemUptime
  func move(_ positions: [CGFloat], flags: NSEvent.ModifierFlags = []) throws {
    for x in positions {
      time += 0.018
      let event = try #require(NSEvent.mouseEvent(
        with: .mouseMoved, location: NSPoint(x: x, y: 330), modifierFlags: flags,
        timestamp: time, windowNumber: window.windowNumber, context: nil,
        eventNumber: 0, clickCount: 0, pressure: 0))
      NSApp.sendEvent(event)
    }
  }

  // Stop at the paper, hundreds of points before the window boundary.
  let spread = view.visiblePages.map { page in
    surface.convert(view.convert(page.bounds(for: view.displayBox), from: page), from: view)
  }.reduce(CGRect.null) { $0.union($1) }
  try #require(spread.minX > 200 && wide.maxX - spread.maxX > 200)
  let sweep = [100, 83, 65, 44, 21, 0].map { spread.minX + CGFloat($0) }
  surface.cursorTurnSpeed = .off
  try move(sweep)
  surface.cursorTurnSpeed = .standard
  try move(sweep, flags: .shift)
  try await wait(0.1)
  #expect(visible() == [108, 109])
  try move(sweep)
  try await wait(0.1)
  #expect(visible() == [110, 111])
  time += 1
  try move([spread.minX - 70, spread.minX - 150, 10, 90, 4])
  try await wait(0.1)
  #expect(visible() == [110, 111])
  try move(sweep.map { wide.width - $0 })
  try await wait(0.1)
  #expect(visible() == [108, 109])
}

@MainActor
@Test("Previews track the screen scale and only retain neighbouring spreads")
func previewResolutionAndEviction() async throws {
  let url = try makeBook(pageCount: 12)
  defer { try? FileManager.default.removeItem(at: url) }
  let cache = PaperPreviewCache(url: url, pageCount: 12)
  func waitForImages(_ count: Int) async throws {
    let deadline = CACurrentMediaTime() + 4
    while cache.images.count < count && CACurrentMediaTime() < deadline { try await wait(0.025) }
  }
  cache.prefetch(around: 4, twoPage: true, pixelsPerPoint: 1)
  try await waitForImages(6)
  #expect(cache.images.keys.sorted() == [1, 2, 3, 4, 5, 6])
  #expect(cache.images.values.allSatisfy { $0.height == 600 })
  cache.prefetch(around: 6, twoPage: true, pixelsPerPoint: 2)
  cache.prefetch(around: 11, twoPage: true, pixelsPerPoint: 2.5)
  try await waitForImages(3)
  #expect(cache.images.keys.sorted() == [9, 10, 11])
  #expect(cache.images.values.allSatisfy { $0.height == 1500 })
  cache.prefetch(around: 0, twoPage: true, pixelsPerPoint: 1)
  try await waitForImages(3)
  #expect(cache.images.keys.sorted() == [0, 1, 2])
  cache.prefetch(around: 5, twoPage: false, pixelsPerPoint: 1)
  try await waitForImages(3)
  #expect(cache.images.keys.sorted() == [4, 5, 6])
}

@Test("Oversized pages respect the preview pixel budget")
func previewBudget() throws {
  for size in [CGSize(width: 400, height: 600), CGSize(width: 8000, height: 600),
               CGSize(width: 100, height: 5000)] {
    let height = try #require(PaperPreviewCache.pixelHeight(size: size, pixelsPerPoint: 20))
    let width = (height * size.width / size.height).rounded()
    #expect(max(height, width) <= 4096)
    #expect(width * height <= 6_291_456)
  }
}

@MainActor
@Test("Both prepared pages stay above incomplete tiles and leave together")
func turnWithPreparedSpread() async throws {
  let url = try makeBook(pageCount: 12)
  defer { try? FileManager.default.removeItem(at: url) }
  _ = NSApplication.shared
  let surface = PDFReaderSurface(frame: cursorBounds)
  let window = NSWindow(contentRect: cursorBounds, styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = surface
  defer { window.close() }
  let view = surface.pdfView
  view.autoScales = true
  view.pageOverlayViewProvider = view
  let doc = try #require(PDFDocument(url: url))
  doc.delegate = PaperPageFactory.shared
  view.document = doc
  surface.readingLayout = .twoPage
  view.apply(readingLayout: .twoPage, bindsOnRight: true, preferredStickyNote: nil)
  window.orderBack(nil)
  view.goToPage(at: 3)
  let deadline = CACurrentMediaTime() + 5
  while CACurrentMediaTime() < deadline {
    try await wait(0.03)
    if let cache = view.paperPreviews, cache.image(forPageAt: 5) != nil,
       cache.image(forPageAt: 6) != nil, cache.pixelsPerPoint == view.scaleFactor * window.backingScaleFactor {
      break
    }
  }
  func visible() -> [Int] { view.visiblePages.map { doc.index(for: $0) }.sorted() }
  view.turnPage(toward: .left)
  #expect(visible() == [5, 6])
  let covers = view.turnCovers
  try #require(covers.count == 2)
  for cover in covers {
    let image = try #require(cover.contents)
    let height = (image as! CGImage).height
    #expect(abs(CGFloat(height) - 600 * view.scaleFactor * window.backingScaleFactor) <= 1)
    #expect(!cover.frame.isEmpty)
    #expect(cover.superlayer != nil)
  }
  try await wait(0.7)
  #expect(view.turnCovers.isEmpty)
  #expect(covers.allSatisfy { $0.superlayer == nil })
  view.turnPage(toward: .left)
  view.turnPage(toward: .left)
  try await wait(0.7)
  #expect(visible() == [9, 10])
  view.turnPage(toward: .right)
  view.goToPage(at: 1)
  try await wait(0.6)
  #expect(visible() == [1, 2])
  #expect(view.turnCovers.isEmpty)
}
