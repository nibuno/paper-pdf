import AppKit
import PDFKit

/// Paper previews of the pages around the ones in view.
///
/// When a page comes into view, PDFKit shows a low-resolution white preview
/// until the page itself has been drawn, which flashed white on every page
/// turn. Rendering the neighbouring pages ahead of time lets
/// `PaperWearOverlayView` swap that preview for one on paper.
@MainActor
final class PaperPreviewCache {
  /// Sharp enough for the moment it is visible, small enough to keep several.
  private static let pixelHeight: CGFloat = 1400
  /// How many pages on each side of the visible one to keep ready.
  private static let reach = 2

  var onRender: ((Int, CGImage) -> Void)?

  private let renderer: PaperPreviewRenderer
  private let pageCount: Int
  private var images: [Int: CGImage] = [:]
  private var pending: Set<Int> = []

  init(url: URL, pageCount: Int) {
    renderer = PaperPreviewRenderer(url: url)
    self.pageCount = pageCount
  }

  func image(forPageAt pageIndex: Int) -> CGImage? {
    images[pageIndex]
  }

  func prefetch(around pageIndex: Int) {
    guard pageCount > 0 else { return }
    images = images.filter { abs($0.key - pageIndex) <= Self.reach + 1 }

    // Nearest pages first, the next page before the previous one.
    func priority(_ index: Int) -> Int {
      let distance = abs(index - pageIndex) * 2
      return index > pageIndex ? distance - 1 : distance
    }
    let range = max(0, pageIndex - Self.reach)...min(pageCount - 1, pageIndex + Self.reach)
    let wanted = range.sorted { priority($0) < priority($1) }
    for index in wanted where images[index] == nil && !pending.contains(index) {
      pending.insert(index)
      Task {
        let image = await renderer.render(pageAt: index, pixelHeight: Self.pixelHeight)
        pending.remove(index)
        guard let image else { return }
        images[index] = image
        onRender?(index, image)
      }
    }
  }
}

/// Renders from its own copy of the PDF, off the main thread, so it never
/// touches the document PDFView is showing.
private actor PaperPreviewRenderer {
  private let url: URL
  private var document: PDFDocument?
  private var didOpen = false
  private var hasAccess = false

  init(url: URL) {
    self.url = url
  }

  deinit {
    if hasAccess {
      url.stopAccessingSecurityScopedResource()
    }
  }

  func render(pageAt pageIndex: Int, pixelHeight: CGFloat) -> CGImage? {
    if !didOpen {
      didOpen = true
      hasAccess = url.startAccessingSecurityScopedResource()
      document = PDFDocument(url: url)
      document?.delegate = PaperPageFactory.shared
    }
    guard let document, !document.isLocked, let page = document.page(at: pageIndex) else {
      return nil
    }
    return PaperRenderer.image(of: page, pixelHeight: pixelHeight)
  }
}
