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
