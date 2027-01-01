import AppKit
import PDFKit
import PaperPDFCore

/// Keep the currently visible spread and its neighbours at display resolution.
/// A single worker always takes the next page from the latest request. An old
/// zoom level or a jump across the book cannot queue a long tail of stale work.
@MainActor
final class PaperPreviewCache {
  private let renderer: PaperPreviewRenderer
  private let pageCount: Int
  private(set) var pixelsPerPoint: CGFloat = 0
  private var wanted: [Int] = []
  private var worker: Task<Void, Never>?
  private(set) var images: [Int: CGImage] = [:]
  var onRender: ((Int, CGImage) -> Void)?

  init(url: URL, pageCount: Int) {
    renderer = PaperPreviewRenderer(url: url)
    self.pageCount = pageCount
  }

  func image(forPageAt pageIndex: Int) -> CGImage? {
    images[pageIndex]
  }

  // Stop waiting if the background copy cannot render a page (e.g. locked).
  func finished(_ indices: [Int]) -> Bool {
    indices.allSatisfy { images[$0] != nil || !wanted.contains($0) }
  }

  func pages(containing index: Int, twoPage: Bool) -> [Int] {
    guard (0..<pageCount).contains(index) else { return [] }
    return twoPage ? PageVisitTracker.spread(containing: index, pageCount: pageCount).sorted() : [index]
  }

  func prefetch(around index: Int, twoPage: Bool, pixelsPerPoint scale: CGFloat) {
    let current = pages(containing: index, twoPage: twoPage)
    guard let first = current.first, let last = current.last, scale.isFinite, scale > 0 else { return }
    let next = pages(containing: last + 1, twoPage: twoPage)
    let previous = pages(containing: first - 1, twoPage: twoPage)
    let order = current + next + previous
    let resized = abs(scale - pixelsPerPoint) > 0.0001
    guard order != wanted || resized else { return }
    if resized {
      images.removeAll()
      pixelsPerPoint = scale
    }
    images = images.filter { order.contains($0.key) }
    wanted = order
    guard worker == nil else { return }
    worker = Task { [weak self, renderer] in
      while let index = self?.nextMissing, let scale = self?.pixelsPerPoint {
        let image = await renderer.render(pageAt: index, pixelsPerPoint: scale)
        guard let self, self.pixelsPerPoint == scale, self.wanted.contains(index) else { continue }
        guard let image else {
          self.wanted.removeAll { $0 == index }
          continue
        }
        self.images[index] = image
        self.onRender?(index, image)
      }
      self?.worker = nil
    }
  }

  private var nextMissing: Int? {
    wanted.first { images[$0] == nil }
  }

  // At most 24 MiB of RGBA pixels per page. Limit the long edge too,
  // including for extremely narrow scans or unusually wide foldouts.
  nonisolated static func pixelHeight(size: CGSize, pixelsPerPoint: CGFloat) -> CGFloat? {
    guard size.width > 0, size.height > 0, pixelsPerPoint > 0,
          size.width.isFinite, size.height.isFinite, pixelsPerPoint.isFinite else { return nil }
    let scale = min(pixelsPerPoint, 4096 / max(size.width, size.height),
                    sqrt(6_291_456 / (size.width * size.height)))
    let height = (size.height * scale).rounded(.down)
    guard height >= 1, (size.width / size.height * height).rounded() >= 1 else { return nil }
    return height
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

  func render(pageAt pageIndex: Int, pixelsPerPoint: CGFloat) -> CGImage? {
    if !didOpen {
      didOpen = true
      hasAccess = url.startAccessingSecurityScopedResource()
      document = PDFDocument(url: url)
      document?.delegate = PaperPageFactory.shared
    }
    guard let document, !document.isLocked, let page = document.page(at: pageIndex) else {
      return nil
    }
    var size = page.bounds(for: .cropBox).size
    if page.rotation % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
    guard let height = PaperPreviewCache.pixelHeight(size: size, pixelsPerPoint: pixelsPerPoint)
    else { return nil }
    return PaperRenderer.image(of: page, pixelHeight: height)
  }
}
