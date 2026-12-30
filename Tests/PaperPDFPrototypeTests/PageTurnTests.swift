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

/// Layers of the visible pages that would show screen white: PDFKit's own
/// preview, or a sheet that is not paper coloured.
@MainActor
private func whiteLayers(in view: NSView) -> [String] {
  var found: [String] = []
  for subview in view.subviews {
    if subview is PaperWearOverlayView, let layers = subview.superview?.layer?.sublayers {
      for (index, layer) in layers.enumerated()
      where type(of: layer) == CALayer.self && !layer.isHidden {
        if layer.contents is NSImage { found.append("preview") }
        if index == 0, let color = layer.backgroundColor, color != PaperPalette.paper {
          found.append("sheet")
        }
      }
    }
    found += whiteLayers(in: subview)
  }
  return found
}

@MainActor
@Test("Turning pages never puts a white sheet on screen", arguments: [ReadingLayout.singlePage, .twoPage], [true, false])
func pageTurnsStayOnPaper(layout: ReadingLayout, repairs: Bool) throws {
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
  if !repairs, let observer = view.screenUpdateObserver { CFRunLoopObserverInvalidate(observer) }

  // Look right after Core Animation has sent each update to the screen.
  var updates = 0
  var white: [String] = []
  let observer = CFRunLoopObserverCreateWithHandler(
    nil, CFRunLoopActivity([.beforeWaiting, .exit]).rawValue, true, 2_000_001
  ) { _, _ in
    MainActor.assumeIsolated {
      updates += 1
      white += whiteLayers(in: view)
    }
  }
  CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
  defer { CFRunLoopObserverInvalidate(observer) }

  for index in [1, 3, 5, 7, 9, 11, 9, 7, 5, 3] {
    view.goToPage(at: index)
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
  }
  print("PROBE turn \(layout) repairs=\(repairs) updates=\(updates) white=\(white.count) preview=\(white.count { $0 == "preview" }) sheet=\(white.count { $0 == "sheet" })")
  #expect(updates > 0)
  if repairs { #expect(white.isEmpty) }
}
