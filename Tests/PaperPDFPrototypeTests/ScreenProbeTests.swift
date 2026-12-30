import AppKit
import PDFKit
import Testing

@testable import PaperPDFPrototype

@MainActor
@Test("Probe screen") func probeScreen() async throws {
  _ = NSApplication.shared
  NSApp.setActivationPolicy(.regular)
  let url = try makeBook(pageCount: 12)
  defer { try? FileManager.default.removeItem(at: url) }
  let view = PencilPDFView(frame: NSRect(x: 0, y: 0, width: 900, height: 660))
  view.backgroundColor = PaperPalette.desk
  view.pageOverlayViewProvider = view
  let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = view
  window.level = .floating
  defer { window.close() }
  let document = try #require(PDFDocument(url: url))
  document.delegate = PaperPageFactory.shared
  view.document = document
  view.apply(readingLayout: .twoPage, bindsOnRight: true, preferredStickyNote: nil)
  window.makeKeyAndOrderFront(nil)
  try await wait(1.5)

  func shoot(_ name: String, saves: Bool) {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    process.arguments = ["-x", "-o", "-l\(window.windowNumber)", file.path]
    try? process.run(); process.waitUntilExit()
    guard let data = try? Data(contentsOf: file), let bitmap = NSBitmapImageRep(data: data) else {
      print("PROBE shot \(name) failed \(process.terminationStatus)"); return
    }
    try? FileManager.default.removeItem(at: file)
    // Share of near-white pixels, and the most common colour among light ones.
    var white = 0, total = 0, colours: [String: Int] = [:]
    for y in stride(from: bitmap.pixelsHigh / 8, to: bitmap.pixelsHigh, by: 9) {
      for x in stride(from: 0, to: bitmap.pixelsWide, by: 9) {
        guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
        total += 1
        if c.blueComponent > 0.975 { white += 1 }
        if c.redComponent > 0.6 { colours[String(format: "%.2f,%.2f,%.2f", c.redComponent, c.greenComponent, c.blueComponent), default: 0] += 1 }
      }
    }
    print("PROBE shot \(name) white=\(white)/\(total) top=\(colours.sorted { $0.value > $1.value }.prefix(3))")
    if saves { print("PROBEIMG \(name) \(data.base64EncodedString())") }
  }
  shoot("rest", saves: true)
  if let page = view.currentPage, let overlay = view.pdfView(view, overlayViewFor: page) {
    for l in overlay.superview?.layer?.sublayers ?? [] {
      print("PROBE z \(type(of: l)) z=\(l.zPosition) mask=\(l.mask != nil) filter=\(l.compositingFilter.map { "\($0)" } ?? "-") frame=\(l.frame)")
    }
  }
  for index in [3, 5, 7, 9, 11, 5, 1] {
    view.goToPage(at: index)
    CATransaction.flush()
    shoot("turn\(index)-0", saves: index == 5)
    try await wait(0.02)
    shoot("turn\(index)-1", saves: false)
  }
  try await wait(1)
  shoot("settled", saves: true)
}
