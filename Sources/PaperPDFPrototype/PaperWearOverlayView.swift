import AppKit
import PaperPDFCore

/// Drawn over a page: the gutter shade in a book-style spread, a faint thumb
/// mark near the outer bottom corner once a page has been reread, and the
/// page's sticky note markers. The paper itself is drawn by `PaperPage`.
///
/// This view composites normally over the page, which is fine for soft dark
/// shading but would wash out the text if it tinted the whole sheet.
@MainActor
final class PaperWearOverlayView: NSView {
  let pageIndex: Int

  private var visitCount: Int
  /// The binding side of this page, whether or not the gutter is drawn.
  private var bindingEdge: PaperEdge
  private var showsGutter: Bool
  private var stickyMarkers: [StickyMarker]
  private weak var preview: CGImage?
  var missingSelectionRects: [CGRect] = [] {
    didSet { if oldValue != missingSelectionRects { needsDisplay = true } }
  }

  init(
    pageIndex: Int,
    visitCount: Int,
    bindingEdge: PaperEdge,
    showsGutter: Bool,
    stickyMarkers: [StickyMarker]
  ) {
    self.pageIndex = pageIndex
    self.visitCount = visitCount
    self.bindingEdge = bindingEdge
    self.showsGutter = showsGutter
    self.stickyMarkers = stickyMarkers
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override var isOpaque: Bool { false }

  override func viewDidMoveToSuperview() {
    super.viewDidMoveToSuperview()
    paintPageBackground()
    // PDFKit may build the page's layers after adding this overlay.
    DispatchQueue.main.async { [weak self] in
      self?.paintPageBackground()
    }
  }

  override func layout() {
    super.layout()
    paintPageBackground()
  }

  func update(preview: CGImage?) {
    guard self.preview !== preview else { return }
    self.preview = preview
    paintPageBackground()
  }

  // Place both paper images above PDFKit's partially drawn tiles, below
  // selection and the existing gutter / note overlays. Leave PDFKit's own
  // layers untouched. If its layer hierarchy changes, fall back to normal drawing.
  func turnLayer(image: CGImage) -> CALayer? {
    guard let page = superview?.layer, !page.bounds.isEmpty,
      let backing = sheets.dropFirst().first, !backing.bounds.isEmpty, backing.zPosition < 0 else { return nil }
    let cover = CALayer()
    cover.bounds = backing.bounds
    cover.anchorPoint = backing.anchorPoint
    cover.position = backing.position
    cover.transform = backing.transform
    cover.isGeometryFlipped = backing.isGeometryFlipped
    cover.contentsGravity = backing.contentsGravity
    cover.contentsRect = backing.contentsRect
    cover.contentsScale = backing.contentsScale
    cover.contents = image
    cover.zPosition = -1
    return cover
  }

  // A page can have a mix of empty and finished tiles for several frames.
  // Check that their union covers the visible area before removing either image.
  func visibleTilesReady(at scale: CGFloat) -> Bool {
    guard let page = superview?.layer, let host = page.sublayers?.first(where: {
      $0.zPosition < 0 && !$0.isHidden && $0.backgroundColor == nil && $0.sublayers?.isEmpty == false
    }), let tiles = host.sublayers else { return false }
    let visiblePage = convert(visibleRect, to: superview).intersection(page.bounds)
    let visible = host.convert(visiblePage, from: page).intersection(host.bounds)
    guard !visible.isEmpty else { return false }
    var uncovered = CGPath(rect: visible, transform: nil)
    // PDFKit first draws a coarse grid at the screen's backing scale.
    // Ignore that grid even when it already spans the whole page.
    for tile in tiles where !tile.isHidden && tile.opacity == 1 && tile.contents != nil
      && abs(tile.contentsScale - scale) < 0.01 {
      uncovered = uncovered.subtracting(CGPath(rect: tile.frame.insetBy(dx: -0.1, dy: -0.1), transform: nil))
      if uncovered.isEmpty { return true }
    }
    return false
  }

  private var sheets: [CALayer] {
    (superview?.layer?.sublayers ?? []).filter {
      type(of: $0) == CALayer.self && $0.backgroundColor != nil
    }
  }

  /// Until PDFKit has drawn a page, two plain layers behind the drawing show
  /// through: a white sheet, and in front of it a white low-resolution preview
  /// that starts out blank. Both flash when turning pages. Paint them as paper
  /// and show our own preview on paper as soon as it is ready; PDFKit's is
  /// hidden until then. If PDFKit's private layer layout changes, this does
  /// nothing and the flash returns.
  ///
  /// PDFKit adds the preview at its own pace, so `PencilPDFView` also calls
  /// this just before each screen update. It must change nothing when there is
  /// nothing to fix, or it would trigger another update.
  func paintPageBackground() {
    let sheets = self.sheets
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }

    for sheet in sheets where sheet.backgroundColor != PaperPalette.paper {
      sheet.backgroundColor = PaperPalette.paper
    }

    guard let previewLayer = sheets.dropFirst().first else { return }
    // PDFKit may put its own preview back, for example after zooming.
    let showsPDFKitPreview = previewLayer.contents is NSImage
    if let preview, (previewLayer.contents as AnyObject?) !== preview {
      previewLayer.contents = preview
      previewLayer.isHidden = false
    } else if preview == nil, showsPDFKitPreview, !previewLayer.isHidden {
      previewLayer.isHidden = true
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    // The paper layer is visual only. Selection, drawing, and page navigation
    // must continue to reach PDFView underneath it.
    nil
  }

  func update(visitCount: Int) {
    guard self.visitCount != visitCount else { return }
    self.visitCount = visitCount
    needsDisplay = true
  }

  func update(bindingEdge: PaperEdge, showsGutter: Bool) {
    guard self.bindingEdge != bindingEdge || self.showsGutter != showsGutter else { return }
    self.bindingEdge = bindingEdge
    self.showsGutter = showsGutter
    needsDisplay = true
  }

  func update(stickyMarkers: [StickyMarker]) {
    guard self.stickyMarkers != stickyMarkers else { return }
    self.stickyMarkers = stickyMarkers
    needsDisplay = true
  }

  /// The binding side of a page shown in a book-style spread, where PDFKit puts
  /// the first page alone: on the right normally, on the left in a book bound
  /// on the right.
  static func bindingEdge(forPageAt pageIndex: Int, bindsOnRight: Bool) -> PaperEdge {
    pageIndex.isMultiple(of: 2) != bindsOnRight ? .left : .right
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let context = NSGraphicsContext.current?.cgContext,
      bounds.width > 0,
      bounds.height > 0
    else { return }

    // The overlay's layer does not clip, and the corner gradient would
    // otherwise spill onto the desk beside the page.
    context.clip(to: bounds)
    drawGutterShade(in: context)
    drawHandling(in: context)
    // PDFKit places the native highlight for these glyphs outside the page.
    if !missingSelectionRects.isEmpty {
      context.setFillColor(NSColor.selectedTextBackgroundColor.withAlphaComponent(0.65).cgColor)
      for rect in missingSelectionRects {
        context.fill(CGRect(x: bounds.minX + rect.minX * bounds.width,
                            y: bounds.minY + rect.minY * bounds.height,
                            width: rect.width * bounds.width, height: rect.height * bounds.height))
      }
    }
    drawStickyMarkers(in: context)
  }

  private func drawGutterShade(in context: CGContext) {
    guard showsGutter else { return }
    let depth = bounds.width * 0.07
    guard let gradient = CGGradient(
      colorsSpace: CGColorSpaceCreateDeviceRGB(),
      colors: [
        NSColor(calibratedRed: 0.42, green: 0.37, blue: 0.30, alpha: 0.26).cgColor,
        NSColor(calibratedRed: 0.50, green: 0.45, blue: 0.38, alpha: 0.07).cgColor,
        NSColor(calibratedRed: 0.55, green: 0.50, blue: 0.43, alpha: 0).cgColor,
      ] as CFArray,
      locations: [0, 0.35, 1]
    ) else { return }

    let edgeX = bindingEdge == .left ? bounds.minX : bounds.maxX
    let innerX = bindingEdge == .left ? edgeX + depth : edgeX - depth
    context.drawLinearGradient(
      gradient,
      start: CGPoint(x: edgeX, y: bounds.midY),
      end: CGPoint(x: innerX, y: bounds.midY),
      options: []
    )
  }

  private func drawHandling(in context: CGContext) {
    let alpha = CGFloat(PageWearProfile(visitCount: visitCount).handlingAlpha)
    guard alpha > 0 else { return }

    // Thumbs touch the outer bottom corner when turning a page.
    let outerIsRight = bindingEdge == .left
    let corner = CGPoint(x: outerIsRight ? bounds.maxX : bounds.minX, y: bounds.minY)
    let radius = min(bounds.width, bounds.height) * 0.42
    guard let gradient = CGGradient(
      colorsSpace: CGColorSpaceCreateDeviceRGB(),
      colors: [
        NSColor(calibratedRed: 0.55, green: 0.47, blue: 0.36, alpha: alpha).cgColor,
        NSColor(calibratedRed: 0.60, green: 0.53, blue: 0.43, alpha: alpha * 0.35).cgColor,
        NSColor(calibratedRed: 0.65, green: 0.58, blue: 0.48, alpha: 0).cgColor,
      ] as CFArray,
      locations: [0, 0.45, 1]
    ) else { return }
    context.drawRadialGradient(
      gradient,
      startCenter: corner,
      startRadius: 0,
      endCenter: corner,
      endRadius: radius,
      options: []
    )
  }
}

extension PaperWearOverlayView {
  /// Side of a sticky note marker in page points, so it scales with the page
  /// like a real note stuck on paper.
  static let stickyMarkerSize: CGFloat = 16

  private func drawStickyMarkers(in context: CGContext) {
    let size = Self.stickyMarkerSize
    for marker in stickyMarkers {
      let center = CGPoint(
        x: bounds.minX + marker.location.x * bounds.width,
        y: bounds.minY + marker.location.y * bounds.height
      )
      let rect = CGRect(
        x: center.x - size / 2,
        y: center.y - size / 2,
        width: size,
        height: size
      )

      context.saveGState()
      context.setShadow(
        offset: CGSize(width: 0.6, height: -1),
        blur: 2.5,
        color: NSColor(calibratedWhite: 0, alpha: 0.28).cgColor
      )
      context.setFillColor(NSColor(calibratedRed: 1.0, green: 0.86, blue: 0.34, alpha: 1).cgColor)
      context.fill(rect)
      context.restoreGState()

      // The glued strip along the top edge.
      context.setFillColor(NSColor(calibratedRed: 0.90, green: 0.74, blue: 0.22, alpha: 0.55).cgColor)
      context.fill(CGRect(x: rect.minX, y: rect.maxY - size * 0.22, width: size, height: size * 0.22))

      if marker.isSelected {
        context.setStrokeColor(NSColor.systemOrange.cgColor)
        context.setLineWidth(1.5)
        context.stroke(rect.insetBy(dx: -1.5, dy: -1.5))
      }
    }
  }
}

/// A sticky note on a page, with its location as a fraction of the page size
/// measured from the bottom-left corner.
struct StickyMarker: Equatable {
  var location: CGPoint
  var isSelected: Bool
}

enum PaperEdge {
  case left
  case right
}
