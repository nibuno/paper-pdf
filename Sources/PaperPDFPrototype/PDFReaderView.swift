import AppKit
import PDFKit
import PaperPDFCore
import SwiftUI

struct PDFReaderView: NSViewRepresentable {
  @ObservedObject var model: ReaderModel

  func makeCoordinator() -> Coordinator {
    Coordinator(model: model)
  }

  func makeNSView(context: Context) -> PDFReaderSurface {
    let surface = PDFReaderSurface()
    let view = surface.pdfView
    view.autoScales = true
    view.displayMode = .singlePageContinuous
    view.displayDirection = .vertical
    view.displaysPageBreaks = true
    view.pageShadowsEnabled = true
    view.minScaleFactor = 0.25
    view.maxScaleFactor = 5
    view.backgroundColor = PaperPalette.desk
    view.pageOverlayViewProvider = view
    context.coordinator.attach(to: surface)
    return surface
  }

  func updateNSView(_ surface: PDFReaderSurface, context: Context) {
    let view = surface.pdfView
    view.isApplyingRepresentableUpdate = true
    defer {
      view.isApplyingRepresentableUpdate = false
      view.isApplyingPreferredLayoutAnchor = false
    }

    if view.document !== model.document {
      let restorePageIndex = model.currentPageIndex
      model.beginRestoringPage(to: restorePageIndex)
      surface.cancelCursorTurn()
      view.prepareForDocumentChange()
      view.document = model.document
      view.sync(strokes: model.strokes)
      view.sync(stickyNotes: model.stickyNotes, selectedID: model.selectedStickyNoteID)

      if let document = model.document,
        let page = document.page(at: restorePageIndex)
      {
        view.go(to: page)
      }
    } else {
      view.sync(strokes: model.strokes)
      view.sync(stickyNotes: model.stickyNotes, selectedID: model.selectedStickyNoteID)
    }

    view.syncPaperWear(pageVisits: model.pageVisits)
    view.interactionMode = model.interactionMode
    view.drawingColor = model.activeDrawingColor
    view.highlighterFollowsText = model.highlighterFollowsText
    view.highlighterInk = model.highlighterInk
    view.apply(
      readingLayout: model.readingLayout,
      bindsOnRight: model.bindsOnRight,
      preferredStickyNote: model.selectedStickyNote
    )
    surface.readingLayout = model.readingLayout
    surface.cursorTurnSpeed = model.cursorTurnSpeed
  }

  @MainActor
  final class Coordinator: NSObject {
    private let model: ReaderModel
    private weak var surface: PDFReaderSurface?

    private var view: PencilPDFView? { surface?.pdfView }

    init(model: ReaderModel) {
      self.model = model
      super.init()
    }

    func attach(to surface: PDFReaderSurface) {
      self.surface = surface
      let view = surface.pdfView
      view.onStrokeFinished = { [weak self] stroke in
        self?.model.addStroke(stroke)
      }
      view.onStrokeRemovalRequested = { [weak self] id in
        self?.model.removeStroke(id: id)
      }
      view.onStrokeRestoreRequested = { [weak self] stroke in
        self?.model.restoreStroke(stroke)
      }
      view.onStickyNotePlaced = { [weak self] note in
        self?.model.addStickyNote(note)
      }
      view.onStickyNoteRemovalRequested = { [weak self] id in
        self?.model.removeStickyNote(id: id)
      }
      view.onStickyNoteRestoreRequested = { [weak self] note in
        self?.model.restoreStickyNote(note)
      }
      view.onStickyNoteSelected = { [weak self] id in
        self?.model.selectStickyNote(id: id)
      }
      view.onLayoutAnchorApplied = { [weak self, weak view] noteID, pageIndex in
        DispatchQueue.main.async { [weak self, weak view] in
          guard let self, let view,
            view.document === self.model.document,
            self.model.selectedStickyNoteID == noteID,
            self.model.selectedStickyNote?.pageIndex == pageIndex
          else { return }
          self.model.setCurrentPage(pageIndex)
        }
      }
      view.onSelectionChanged = { [weak self] text in
        self?.model.updateSelection(text)
      }
      view.onAnnotationPermissionDenied = { [weak self] in
        self?.model.reportAnnotationNotPermitted()
      }
      model.configureZoomActions(
        zoomIn: { [weak view] in view?.zoomInStep() },
        zoomOut: { [weak view] in view?.zoomOutStep() },
        fitToView: { [weak view] in view?.fitToView() },
        setZoom: { [weak view] scale in view?.setZoomScale(scale) }
      )
      model.configureSelectionHighlighting { [weak view] in
        guard let view else { return }
        view.highlightSelection(with: view.highlighterInk)
      }
      model.configurePageNavigation { [weak self, weak view] pageIndex in
        guard let self, let view else { return }
        view.goToPage(at: pageIndex)
        // PDFKit can keep the same currentPage when the target is the other
        // half of an already visible spread. Use the normal model update as a
        // fallback so the matching editor is exposed in two-page mode too.
        self.model.setCurrentPage(pageIndex)
      }
      model.configurePassageNavigation(
        show: { [weak self, weak view] pageIndex, range, movesFocus in
          guard let self, let view else { return }
          view.showPassage(range, onPageAt: pageIndex, movesFocus: movesFocus)
          self.model.setCurrentPage(pageIndex)
        },
        clear: { [weak view] in view?.highlightedSelections = nil }
      )

      let center = NotificationCenter.default
      center.addObserver(
        self,
        selector: #selector(pageDidChange(_:)),
        name: .PDFViewPageChanged,
        object: view
      )
      center.addObserver(
        self,
        selector: #selector(selectionDidChange(_:)),
        name: .PDFViewSelectionChanged,
        object: view
      )
      center.addObserver(
        self,
        selector: #selector(scaleDidChange(_:)),
        name: .PDFViewScaleChanged,
        object: view
      )
      center.addObserver(
        self,
        selector: #selector(visiblePagesDidChange(_:)),
        name: .PDFViewVisiblePagesChanged,
        object: view
      )
    }

    @objc private func visiblePagesDidChange(_ notification: Notification) {
      surface?.invalidateSpreadShadow()
    }

    @objc private func pageDidChange(_ notification: Notification) {
      surface?.invalidateSpreadShadow()
      guard let view,
        let document = view.document,
        let page = view.currentPage
      else { return }
      let pageIndex = document.index(for: page)
      guard view.isApplyingRepresentableUpdate else {
        model.setCurrentPage(pageIndex)
        return
      }
      // A selected sticky note has an explicit deferred synchronization below;
      // ignore PDFKit's intermediate page notifications while rebuilding
      // a two-page spread.
      guard !view.isApplyingPreferredLayoutAnchor else { return }

      DispatchQueue.main.async { [weak self, weak view] in
        guard let self, let view,
          view.document === self.model.document,
          let currentPage = view.currentPage,
          view.document?.index(for: currentPage) == pageIndex
        else { return }
        self.model.setCurrentPage(pageIndex)
      }
    }

    @objc private func selectionDidChange(_ notification: Notification) {
      view?.filterSelectionLayers()
      model.updateSelection(view?.readingSelectionText)
    }

    @objc private func scaleDidChange(_ notification: Notification) {
      surface?.invalidateSpreadShadow()
      guard let view else { return }
      let scale = view.scaleFactor
      guard view.isApplyingRepresentableUpdate else {
        model.updateZoomScale(scale)
        return
      }

      DispatchQueue.main.async { [weak self, weak view] in
        guard let self, let view,
          view.document === self.model.document,
          abs(view.scaleFactor - scale) < 0.0001
        else { return }
        self.model.updateZoomScale(scale)
      }
    }

    deinit {
      NotificationCenter.default.removeObserver(self)
    }
  }
}

@MainActor
final class PDFReaderSurface: NSView {
  let pdfView = PencilPDFView()
  var readingLayout: ReadingLayout = .continuous {
    didSet {
      if readingLayout != oldValue {
        needsLayout = true
      }
    }
  }

  private let spreadShadow = SpreadShadowView()
  private let turnHint = CursorTurnHint()
  private var cursorTurn = CursorPageTurn()
  private var mouseMonitor: Any?
  var cursorTurnSpeed: CursorTurnSpeed = .standard {
    didSet { if oldValue != cursorTurnSpeed { cancelCursorTurn() } }
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.backgroundColor = PaperPalette.desk.cgColor
    addSubview(pdfView)
    addSubview(spreadShadow)
    turnHint.isHidden = true
    addSubview(turnHint)
    addTrackingArea(NSTrackingArea(
      rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
      owner: self, userInfo: nil))
  }

  func cancelCursorTurn() {
    cursorTurn.cancel()
    turnHint.isHidden = true
  }

  override func mouseEntered(with event: NSEvent) {
    cancelCursorTurn()
  }

  override func mouseExited(with event: NSEvent) {
    cancelCursorTurn()
  }

  // PDFKit's nested views handle their own mouse movement. Observe events
  // locally without consuming them or changing the PDF's responder chain.
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if let mouseMonitor {
      NSEvent.removeMonitor(mouseMonitor)
      self.mouseMonitor = nil
    }
    cancelCursorTurn()
    super.viewWillMove(toWindow: newWindow)
    guard let newWindow else { return }
    newWindow.acceptsMouseMovedEvents = true
    let events: NSEvent.EventTypeMask = [
      .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel
    ]
    mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
      MainActor.assumeIsolated {
        guard let self, event.window === self.window else { return }
        if event.type == .mouseMoved {
          self.handlePointer(event)
        } else {
          self.cancelCursorTurn()
        }
      }
      return event
    }
  }

  private func handlePointer(_ event: NSEvent) {
    guard let window, window.isKeyWindow, window.attachedSheet == nil, !isHiddenOrHasHiddenAncestor,
      !(window.firstResponder is NSTextView), pdfView.document != nil,
      cursorTurnSpeed != .off, NSEvent.pressedMouseButtons == 0,
      event.modifierFlags.intersection([.command, .control, .shift, .option]).isEmpty
    else {
      cancelCursorTurn()
      return
    }
    let point = convert(event.locationInWindow, from: nil)
    guard CursorPageTurn.inBand(point, bounds: bounds) else {
      cancelCursorTurn()
      return
    }
    let paper = visiblePaper
    if let edge = cursorTurn.move(
      to: point, at: event.timestamp, in: bounds, paper: paper, speed: cursorTurnSpeed
    ) {
      turnHint.isHidden = true
      pdfView.turnPage(toward: edge)
      return
    }
    let nearEdge = min(point.x - paper.minX, paper.maxX - point.x)
    if nearEdge < CursorPageTurn.rearmDistance {
      turnHint.show(at: point.x < paper.midX ? .left : .right, paper: paper, in: bounds)
    } else {
      turnHint.isHidden = true
    }
  }

  // The two pages form a single target. The centre seam must never turn
  // pages, and zoomed-in content should use the visible viewport edges.
  private var visiblePaper: CGRect {
    let spread = pdfView.visiblePages.reduce(CGRect.null) { rect, page in
      let pageRect = pdfView.convert(page.bounds(for: pdfView.displayBox), from: page)
      return rect.union(pageRect)
    }
    guard !spread.isEmpty else { return bounds }
    let visible = convert(spread, from: pdfView).intersection(bounds)
    return visible.isEmpty ? bounds : visible
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func layout() {
    super.layout()
    // Inset the viewport so PDFKit's fit scale reserves room on the desk
    // without introducing a break between the pages.
    let inset: CGFloat = readingLayout == .twoPage ? 24 : 0
    pdfView.frame = bounds.insetBy(dx: inset, dy: inset)
    spreadShadow.frame = bounds
    updateSpreadShadow()
  }

  func invalidateSpreadShadow() {
    if readingLayout == .twoPage {
      needsLayout = true
    }
  }

  private func updateSpreadShadow() {
    guard readingLayout == .twoPage else {
      spreadShadow.isHidden = true
      return
    }

    let pageRects = pdfView.visiblePages.map { page in
      pdfView.convert(page.bounds(for: pdfView.displayBox), from: page)
    }
    let viewport = pdfView.bounds.insetBy(dx: -1, dy: -1)
    guard !pageRects.isEmpty, pageRects.allSatisfy(viewport.contains) else {
      spreadShadow.isHidden = true
      return
    }

    spreadShadow.show(around: pageRects.map { spreadShadow.convert($0, from: pdfView) })
  }
}

@MainActor
private final class SpreadShadowView: NSView {
  private let shadowLayer = CALayer()
  private let deskMask = CAShapeLayer()

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.addSublayer(shadowLayer)
    layer?.mask = deskMask
    shadowLayer.shadowColor = NSColor.black.cgColor
    shadowLayer.shadowOpacity = 0.48
    shadowLayer.shadowRadius = 8
    shadowLayer.shadowOffset = CGSize(width: 0, height: -3)
    isHidden = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func show(around pages: [CGRect]) {
    let outline = CGMutablePath()
    outline.addRects(pages)

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    shadowLayer.frame = bounds
    shadowLayer.shadowPath = outline
    deskMask.frame = bounds
    deskMask.path = CGPath(rect: bounds, transform: nil).subtracting(outline)
    CATransaction.commit()
    isHidden = false
  }
}

@MainActor
final class PencilPDFView: PDFView, @preconcurrency PDFPageOverlayViewProvider {
  var interactionMode: InteractionMode = .reading
  var drawingColor = StrokeColor.graphite
  var highlighterFollowsText = false
  var highlighterInk = HighlighterInk.yellow
  var onStrokeFinished: ((InkStroke) -> Void)?
  var onStrokeRemovalRequested: ((UUID) -> Void)?
  var onStrokeRestoreRequested: ((InkStroke) -> Void)?
  var onStickyNotePlaced: ((StickyNote) -> Void)?
  var onStickyNoteRemovalRequested: ((UUID) -> Void)?
  var onStickyNoteRestoreRequested: ((StickyNote) -> Void)?
  var onStickyNoteSelected: ((UUID?) -> Void)?
  var onLayoutAnchorApplied: ((UUID, Int) -> Void)?
  var onSelectionChanged: ((String?) -> Void)?
  var onAnnotationPermissionDenied: (() -> Void)?
  var isApplyingRepresentableUpdate = false
  var isApplyingPreferredLayoutAnchor = false

  private var dragStart: VerticalDrag.Endpoint?
  private var repairedDrag: VerticalDrag?
  private var listPreview: (page: Int, rects: [CGRect])?
  // Keep only a couple of spreads, including negative results for horizontal pages.
  private struct Measurement {
    let page: PDFPage
    let crop: CGRect
    let rotation: Int
    let regions: VerticalDrag.Regions?
  }
  private var measurements = [Measurement]()
  private var gestureID = 0
  private var didFinishTextDrag = false
  private var isSelectingTextToHighlight = false
  private var activePage: PDFPage?
  private var activePageIndex: Int?
  private var activePoints: [CGPoint] = []
  private var transientAnnotation: PDFAnnotation?
  private var renderedAnnotations: [UUID: PDFAnnotation] = [:]
  private var storedStrokes: [InkStroke] = []
  private var digitCells: [Int: [(source: CGRect, cell: CGRect)]] = [:]
  private var storedStickyNotes: [StickyNote] = []
  private var selectedStickyNoteID: UUID?
  private var storedPageVisits: [Int: Int] = [:]
  private var paperOverlays: [ObjectIdentifier: PaperWearOverlayView] = [:]
  private(set) var paperPreviews: PaperPreviewCache?
  private var pendingTurn: Int?
  private var turnTask: Task<Void, Never>?
  private(set) var turnCovers: [CALayer] = []
  private var erasedStrokeIDsDuringGesture: Set<UUID> = []
  private var readingLayout: ReadingLayout = .continuous
  private var bindsOnRight = false
  private var scrollDelta: CGFloat = 0
  private var didTurnPageDuringGesture = false
  private var lastWheelPageTurnAt: TimeInterval = 0
  private var screenUpdateObserver: CFRunLoopObserver?

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let screenUpdateObserver {
      CFRunLoopObserverInvalidate(screenUpdateObserver)
      self.screenUpdateObserver = nil
    }
    cancelPageTurn()
    guard window != nil else { return }
    // Core Animation sends layer changes to the screen from a run loop
    // observer of order 2,000,000. Running right before it catches the white
    // sheets PDFKit has added since, before they are ever seen.
    let observer = CFRunLoopObserverCreateWithHandler(
      nil, CFRunLoopActivity([.beforeWaiting, .exit]).rawValue, true, 1_999_999
    ) { [weak self] _, _ in
      MainActor.assumeIsolated {
        self?.repairVisiblePages()
      }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    screenUpdateObserver = observer
  }

  private func regions(for page: PDFPage) -> VerticalDrag.Regions? {
    let crop = page.bounds(for: .cropBox)
    if let hit = measurements.first(where: {
      $0.page === page && $0.rotation == page.rotation && $0.crop == crop
    }) { return hit.regions }
    let result = VerticalDrag.Regions(page)
    if measurements.count >= 4 { measurements.removeFirst() }
    measurements.append(Measurement(page: page, crop: crop, rotation: page.rotation, regions: result))
    return result
  }

  // PDFKit can install selection layers before attaching the page overlay,
  // particularly in the tracking loop or when crossing into a new page.
  fileprivate func filterSelectionLayers() {
    guard let layer else { return }
    var exclusions = [ObjectIdentifier: [CGRect]]()
    var columns = [ObjectIdentifier: ClosedRange<CGFloat>]()
    var replacing: ObjectIdentifier?
    listPreview = nil
    if let start = dragStart, let window,
      let event = NSApp.currentEvent, event.window === window,
      event.type == .leftMouseDragged || event.type == .leftMouseUp
    {
      let point = convert(event.locationInWindow, from: nil)
      if let end = page(for: point, nearest: false), (currentSelection?.pages.count ?? 0) <= 2 {
        let startInfo = regions(for: start.page)
        let endInfo = start.page === end ? startInfo : regions(for: end)
        let inNotes = startInfo?.noteArea?.contains(start.point) == true
          || endInfo?.noteArea?.contains(convert(point, to: end)) == true
        if !inNotes, start.page === end, let doc = document,
          let pageLayer = paperOverlays[ObjectIdentifier(end)]?.superview?.layer,
          let rects = endInfo?.listPreview(
            from: start.point, to: convert(point, to: end), crop: end.bounds(for: .cropBox))
        {
          replacing = ObjectIdentifier(pageLayer)
          listPreview = (doc.index(for: end), rects)
        }
        for page in currentSelection?.pages ?? [] {
          let key = ObjectIdentifier(page)
          guard page === start.page || page === end,
            let regions = page === start.page ? startInfo : endInfo,
            let pageLayer = paperOverlays[key]?.superview?.layer else { continue }
          let crop = page.bounds(for: .cropBox)
          let id = ObjectIdentifier(pageLayer)
          var hidden = regions.margins
          if !inNotes, let area = regions.noteArea { hidden.append(area) }
          if !hidden.isEmpty {
            exclusions[id] = hidden.map { $0.offsetBy(dx: -crop.minX, dy: -crop.minY) }
          }
          if !inNotes, page === start.page, page === end,
            let limits = regions.columnLimits(from: start.point, to: convert(point, to: end))
          {
            columns[id] = (limits.lowerBound - crop.minX)...(limits.upperBound - crop.minX)
          }
        }
      }
    }
    TiltedText.hideSelection(in: layer, excluding: exclusions, columns: columns,
                             replacingSelectionOn: replacing)
  }

  private func repairVisiblePages() {
    // The initial overlay request can precede PDFKit's fit-to-view layout.
    if let paperPreviews, abs(paperPreviews.pixelsPerPoint - previewScale) > 0.0001 {
      refreshPreviews()
    }
    if let repairedDrag, !repairedDrag.matches(currentSelection) { self.repairedDrag = nil }
    if dragStart != nil || currentSelection != nil || highlightedSelections?.isEmpty == false {
      filterSelectionLayers()
    }
    for overlay in paperOverlays.values {
      let missing = listPreview?.page == overlay.pageIndex
        ? listPreview?.rects ?? []
        : repairedDrag?.passages[overlay.pageIndex]?.missingSelectionRects ?? []
      if overlay.missingSelectionRects != missing { overlay.missingSelectionRects = missing }
      overlay.paintPageBackground()
    }
  }

  func zoomInStep() {
    autoScales = false
    zoomIn(nil)
  }

  func zoomOutStep() {
    autoScales = false
    zoomOut(nil)
  }

  func fitToView() {
    autoScales = true
    scaleFactor = scaleFactorForSizeToFit
  }

  func setZoomScale(_ scale: CGFloat) {
    autoScales = false
    scaleFactor = min(max(scale, minScaleFactor), maxScaleFactor)
  }

  func goToPage(at pageIndex: Int) {
    cancelPageTurn()
    guard let document,
      pageIndex >= 0,
      pageIndex < document.pageCount,
      let page = document.page(at: pageIndex)
    else { return }
    go(to: page)
    window?.makeFirstResponder(self)
  }

  /// Marks a passage and scrolls to it, leaving the reader's own text
  /// selection alone.
  func showPassage(_ range: NSRange, onPageAt pageIndex: Int, movesFocus: Bool) {
    cancelPageTurn()
    guard let page = document?.page(at: pageIndex) else { return }
    if let passage = page.selection(for: range) {
      passage.color = NSColor.systemOrange.withAlphaComponent(0.55)
      highlightedSelections = [passage]
      reveal(passage, on: page)
    } else {
      highlightedSelections = nil
      go(to: page)
    }
    if movesFocus {
      window?.makeFirstResponder(self)
    }
  }

  /// Scrolls with some of the preceding text above the passage. PDFKit's own
  /// `go(to:)` puts it at the very top and shifts the page sideways.
  private func reveal(_ passage: PDFSelection, on page: PDFPage) {
    let bounds = passage.bounds(for: page)
    go(to: page)
    let context = self.bounds.height / 4 / max(scaleFactor, minScaleFactor)
    let top = min(bounds.maxY + context, page.bounds(for: displayBox).maxY)
    go(
      to: PDFDestination(
        page: page,
        at: CGPoint(x: kPDFDestinationUnspecifiedValue, y: top)
      ))
    layoutSubtreeIfNeeded()
    // Zoomed in, the passage can still be off to one side.
    if !self.bounds.contains(convert(bounds, from: page)) {
      go(to: passage)
    }
  }

  func apply(
    readingLayout newLayout: ReadingLayout,
    bindsOnRight newBindsOnRight: Bool,
    preferredStickyNote: StickyNote?
  ) {
    guard readingLayout != newLayout || bindsOnRight != newBindsOnRight else { return }
    cancelPageTurn()
    (superview as? PDFReaderSurface)?.cancelCursorTurn()

    if readingLayout == newLayout, newLayout != .twoPage {
      // One page at a time looks the same either way: only the arrow keys and
      // the thumb marks change, so keep the zoom and scroll position.
      bindsOnRight = newBindsOnRight
      updateOverlayBinding()
      return
    }

    let previousVisiblePage = currentPage
    let preferredAnchor: (noteID: UUID, pageIndex: Int, page: PDFPage)? = {
      guard let preferredStickyNote,
        let document,
        preferredStickyNote.pageIndex >= 0,
        preferredStickyNote.pageIndex < document.pageCount,
        let page = document.page(at: preferredStickyNote.pageIndex)
      else { return nil }
      return (preferredStickyNote.id, preferredStickyNote.pageIndex, page)
    }()
    isApplyingPreferredLayoutAnchor = preferredAnchor != nil
    let anchorPage = preferredAnchor?.page ?? previousVisiblePage
    readingLayout = newLayout
    bindsOnRight = newBindsOnRight
    displaysAsBook = newLayout == .twoPage
    displaysRTL = newLayout == .twoPage && newBindsOnRight
    displayMode = switch newLayout {
    case .continuous: .singlePageContinuous
    case .singlePage: .singlePage
    case .twoPage: .twoUp
    }
    if newLayout == .twoPage {
      // The surface provides the outer margin and shadow for the whole spread.
      displaysPageBreaks = true
      pageBreakMargins = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
      pageShadowsEnabled = false
    } else {
      displaysPageBreaks = true
      pageBreakMargins = NSEdgeInsets(top: 4.75, left: 4, bottom: 4.75, right: 4)
      pageShadowsEnabled = true
    }
    updateOverlayBinding()
    displayDirection = .vertical
    autoScales = true
    resetScrollGesture()

    if let anchorPage {
      go(to: anchorPage)
    }
    if let preferredAnchor {
      onLayoutAnchorApplied?(preferredAnchor.noteID, preferredAnchor.pageIndex)
    }
  }

  override func scrollWheel(with event: NSEvent) {
    guard readingLayout.isPaged else {
      super.scrollWheel(with: event)
      return
    }

    // Momentum after a trackpad gesture must not turn several extra pages.
    guard event.momentumPhase.isEmpty else { return }

    if event.phase.contains(.began) {
      resetScrollGesture()
    }

    if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
      resetScrollGesture()
      return
    }

    let delta = event.scrollingDeltaY
    guard delta != 0 else { return }

    if event.phase.isEmpty {
      // A mouse wheel has no gesture phases, so rate-limit its individual ticks.
      guard event.timestamp - lastWheelPageTurnAt > 0.28 else { return }
      lastWheelPageTurnAt = event.timestamp
      turnPage(forward: delta < 0)
      return
    }

    scrollDelta += delta
    guard !didTurnPageDuringGesture, abs(scrollDelta) >= 18 else { return }
    didTurnPageDuringGesture = true
    turnPage(forward: scrollDelta < 0)
  }

  override func keyDown(with event: NSEvent) {
    // Only handle unmodified horizontal arrow keys while the PDF view itself
    // owns keyboard focus. A TextEditor in the memo panel receives its own
    // key events, so its caret movement is left untouched.
    let disallowedModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
    guard event.modifierFlags.intersection(disallowedModifiers).isEmpty else {
      super.keyDown(with: event)
      return
    }

    switch event.keyCode {
    case 123:  // Left Arrow
      turnPage(toward: .left)
    case 124:  // Right Arrow
      turnPage(toward: .right)
    default:
      super.keyDown(with: event)
    }
  }

  override func mouseDown(with event: NSEvent) {
    cancelPageTurn()
    let viewPoint = convert(event.locationInWindow, from: nil)
    let pointedPage = page(for: viewPoint, nearest: false)
    gestureID &+= 1
    didFinishTextDrag = false
    dragStart = nil
    listPreview = nil
    repairedDrag = nil
    if event.clickCount == 1, event.modifierFlags.intersection([.shift, .option, .control]).isEmpty,
      interactionMode == .reading || (interactionMode == .highlighter && highlighterFollowsText),
      let pointedPage
    {
      dragStart = .init(page: pointedPage, point: convert(viewPoint, to: pointedPage))
    }

    // Clicking a note's marker selects it, instead of placing another note.
    if interactionMode == .reading || interactionMode == .stickyNote,
      let pointedPage,
      let note = stickyNote(at: viewPoint, on: pointedPage)
    {
      onStickyNoteSelected?(note.id)
      return
    }

    guard interactionMode.editsAnnotations,
      let document,
      !document.isLocked
    else {
      if interactionMode == .reading {
        onStickyNoteSelected?(nil)
      }
      trackSelection(event)
      return
    }
    guard document.allowsCommenting else {
      onAnnotationPermissionDenied?()
      return
    }

    window?.makeFirstResponder(self)

    // Select text the usual way; the highlight follows the selection on mouse-up.
    if interactionMode == .highlighter, highlighterFollowsText {
      isSelectingTextToHighlight = true
      trackSelection(event)
      return
    }

    guard let page = pointedPage else { return }

    if interactionMode == .stickyNote {
      let note = makeStickyNote(at: convert(viewPoint, to: page), on: page)
      onStickyNotePlaced?(note)
      onStickyNoteSelected?(note.id)
      registerUndoForStickyPlacement(note)
      return
    }

    if interactionMode == .eraser {
      erasedStrokeIDsDuringGesture.removeAll()
      eraseStroke(near: convert(viewPoint, to: page), on: page)
      return
    }

    activePage = page
    activePageIndex = document.index(for: page)
    activePoints = [convert(viewPoint, to: page)]
  }

  private func trackSelection(_ event: NSEvent) {
    super.mouseDown(with: event)
    // PDFKit can run a nested tracking loop and consume mouseUp itself.
    if dragStart != nil, let up = NSApp.currentEvent, up.type == .leftMouseUp, up.window === window {
      finishTextDrag(up, highlight: isSelectingTextToHighlight)
      isSelectingTextToHighlight = false
    }
  }

  override func mouseDragged(with event: NSEvent) {
    if isSelectingTextToHighlight {
      super.mouseDragged(with: event)
      filterSelectionLayers()
      return
    }

    if interactionMode == .stickyNote {
      return
    }

    if interactionMode == .eraser {
      let viewPoint = convert(event.locationInWindow, from: nil)
      guard let page = page(for: viewPoint, nearest: false) else { return }
      eraseStroke(near: convert(viewPoint, to: page), on: page)
      return
    }

    guard interactionMode.isDrawing,
      let page = activePage
    else {
      super.mouseDragged(with: event)
      filterSelectionLayers()
      return
    }

    let viewPoint = convert(event.locationInWindow, from: nil)
    guard self.page(for: viewPoint, nearest: false) === page else { return }

    let point = convert(viewPoint, to: page)
    if event.modifierFlags.contains(.shift), let start = activePoints.first {
      activePoints = [start, point]
    } else {
      activePoints.append(point)
    }
    updateTransientAnnotation(on: page)
  }

  override func mouseUp(with event: NSEvent) {
    if isSelectingTextToHighlight {
      isSelectingTextToHighlight = false
      super.mouseUp(with: event)
      finishTextDrag(event, highlight: true)
      return
    }

    if interactionMode == .stickyNote {
      return
    }

    if interactionMode == .eraser {
      erasedStrokeIDsDuringGesture.removeAll()
      return
    }

    guard interactionMode.isDrawing,
      let page = activePage,
      let pageIndex = activePageIndex
    else {
      super.mouseUp(with: event)
      finishTextDrag(event, highlight: false)
      return
    }

    if let transientAnnotation {
      page.removeAnnotation(transientAnnotation)
    }

    if activePoints.count >= 2,
      let kind = interactionMode.strokeKind
    {
      let stroke = InkStroke(
        pageIndex: pageIndex,
        points: activePoints.map { PDFPoint(x: Double($0.x), y: Double($0.y)) },
        lineWidth: interactionMode.lineWidth,
        kind: kind,
        color: drawingColor
      )
      onStrokeFinished?(stroke)
      registerUndo(for: stroke)
    }

    activePage = nil
    activePageIndex = nil
    activePoints = []
    transientAnnotation = nil
  }

  private var activeRepair: VerticalDrag? {
    guard let repairedDrag, repairedDrag.matches(currentSelection) else { return nil }
    return repairedDrag
  }

  var readingSelectionText: String? {
    activeRepair?.text ?? currentSelection?.string
  }

  // PDFKit normalises a compound selection into file order. Keep visual
  // order for plain-text copying, notes and saved highlights.
  override func copy(_ sender: Any?) {
    guard let repair = activeRepair else {
      super.copy(sender)
      return
    }
    guard document?.allowsCopying == true else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(repair.text, forType: .string)
  }

  private func finishTextDrag(_ event: NSEvent, highlight: Bool) {
    guard !didFinishTextDrag else { return }
    didFinishTextDrag = true
    let start = dragStart
    dragStart = nil
    listPreview = nil
    let point = convert(event.locationInWindow, from: nil)
    let end = page(for: point, nearest: false).map {
      VerticalDrag.Endpoint(page: $0, point: convert(point, to: $0))
    }
    let id = gestureID
    // PDFKit finishes the native selection on the next run-loop turn.
    DispatchQueue.main.async { [weak self] in
      guard let self, self.gestureID == id else { return }
      self.completeTextSelection(from: start, to: end, highlight: highlight)
    }
  }

  func completeTextSelection(
    from start: VerticalDrag.Endpoint?, to end: VerticalDrag.Endpoint?, highlight: Bool
  ) {
    if let start, let end, let document, start.page.document === document,
      let original = currentSelection ?? (start.page.string?.contains("■ ■ ") == true
        ? PDFSelection(document: document) : nil),
      start.page !== end.page || hypot(start.point.x - end.point.x, start.point.y - end.point.y) > 3,
      let repair = VerticalDrag.repair(original, from: start, to: end, measure: regions(for:))
    {
      repairedDrag = repair
      currentSelection = repair.selection
      if highlight {
        // Use the same passages for the ink and the quote even when PDFKit
        // normalises the compound selection during the assignment above.
        highlightSelectedText(color: drawingColor, repaired: repair)
        return
      }
    }
    if highlight {
      highlightSelectedText(color: drawingColor)
    } else {
      onSelectionChanged?(readingSelectionText)
    }
  }

  func turnPage(toward edge: PaperEdge) {
    turnPage(forward: (edge == .left) == bindsOnRight)
  }

  private func turnPage(forward: Bool) {
    guard let document, let currentPage else { return }
    let currentIndex = pendingTurn ?? document.index(for: currentPage)
    let targetIndex: Int

    switch readingLayout {
    case .continuous, .singlePage:
      targetIndex = currentIndex + (forward ? 1 : -1)
    case .twoPage:
      let spreadStart: Int
      if currentIndex == 0 {
        spreadStart = 0
      } else {
        spreadStart = currentIndex.isMultiple(of: 2) ? currentIndex - 1 : currentIndex
      }
      if forward {
        targetIndex = spreadStart == 0 ? 1 : spreadStart + 2
      } else {
        targetIndex = spreadStart <= 1 ? 0 : spreadStart - 2
      }
    }

    guard targetIndex >= 0, targetIndex < document.pageCount else { return }
    requestPageTurn(to: targetIndex, in: document)
  }

  private var previewScale: CGFloat {
    scaleFactor * (window?.backingScaleFactor ?? 1)
  }

  private func prefetch(_ cache: PaperPreviewCache, at index: Int) {
    cache.prefetch(around: index, twoPage: readingLayout == .twoPage, pixelsPerPoint: previewScale)
  }

  private func refreshPreviews() {
    guard let document, let currentPage, let paperPreviews else { return }
    let index = pendingTurn ?? document.index(for: currentPage)
    prefetch(paperPreviews, at: index)
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    cancelPageTurn()
    refreshPreviews()
  }

  private func requestPageTurn(to index: Int, in document: PDFDocument) {
    guard readingLayout.isPaged, pageOverlayViewProvider != nil,
          let cache = paperPreviews(for: document) else {
      cancelPageTurn()
      if let page = document.page(at: index) { go(to: page) }
      return
    }
    // Keep any existing covers until the replacement spread can be shown.
    turnTask?.cancel()
    turnTask = nil
    prefetch(cache, at: index)
    let pages = cache.pages(containing: index, twoPage: readingLayout == .twoPage)
    pendingTurn = index
    if cache.finished(pages) {
      displayTurn(pages, in: document, cache: cache)
      return
    }
    // A jump or very rapid turns can outrun prefetch. Keep the current
    // spread intact while preparing the pair. Never block the main thread
    // or leave navigation stuck on an unreadable or slow page.
    turnTask = Task { [weak self, weak document, weak cache] in
      let deadline = CACurrentMediaTime() + 0.30
      while CACurrentMediaTime() < deadline && cache?.finished(pages) == false {
        do { try await Task.sleep(for: .milliseconds(8)) } catch { return }
      }
      guard !Task.isCancelled, let self, let document, let cache,
            self.document === document, self.paperPreviews === cache, self.pendingTurn == index else { return }
      self.displayTurn(pages, in: document, cache: cache)
    }
  }

  private func displayTurn(_ indices: [Int], in document: PDFDocument, cache: PaperPreviewCache) {
    turnTask = nil
    cancelPageTurn()
    guard let start = indices.first, let page = document.page(at: start) else { return }
    let images = indices.compactMap { cache.image(forPageAt: $0) }
    let scale = cache.pixelsPerPoint
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    go(to: page)
    guard images.count == indices.count else { return }
    layoutSubtreeIfNeeded()
    guard abs(scale - previewScale) < 0.01 else { return }
    let overlays = indices.compactMap { index -> PaperWearOverlayView? in
      guard let page = document.page(at: index) else { return nil }
      return paperOverlays[ObjectIdentifier(page)]
    }
    guard overlays.count == indices.count else { return }
    let covers = zip(overlays, images).compactMap { $0.turnLayer(image: $1) }
    guard covers.count == indices.count else { return }
    for (overlay, cover) in zip(overlays, covers) {
      overlay.superview?.layer?.addSublayer(cover)
    }
    turnCovers = covers
    turnTask = Task { [weak self] in
      let deadline = CACurrentMediaTime() + 0.5
      repeat {
        do { try await Task.sleep(for: .milliseconds(12)) } catch { return }
        guard !Task.isCancelled, let self else { return }
        if abs(self.previewScale - scale) >= 0.01 || overlays.allSatisfy({ $0.visibleTilesReady(at: scale) }) { break }
      } while CACurrentMediaTime() < deadline
      self?.cancelPageTurn()
    }
  }

  private func cancelPageTurn() {
    pendingTurn = nil
    turnTask?.cancel()
    turnTask = nil
    guard !turnCovers.isEmpty else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    turnCovers.forEach { $0.removeFromSuperlayer() }
    turnCovers.removeAll()
    CATransaction.commit()
  }


  private func resetScrollGesture() {
    scrollDelta = 0
    didTurnPageDuringGesture = false
  }

  func prepareForDocumentChange() {
    cancelPageTurn()
    gestureID &+= 1
    didFinishTextDrag = false
    dragStart = nil
    listPreview = nil
    repairedDrag = nil
    measurements.removeAll()
    // The window undo manager also contains sticky-note deletion actions whose
    // target is ReaderModel. Clear the whole document history so an action from
    // the previous PDF can never mutate the newly opened sidecar.
    undoManager?.removeAllActions()
    highlightedSelections = nil
    for annotation in renderedAnnotations.values {
      annotation.page?.removeAnnotation(annotation)
    }
    renderedAnnotations.removeAll()
    storedStrokes = []
    digitCells.removeAll()
    storedStickyNotes = []
    selectedStickyNoteID = nil
    storedPageVisits = [:]
    paperOverlays.removeAll()
    paperPreviews = nil
    erasedStrokeIDsDuringGesture.removeAll()
    transientAnnotation = nil
    activePoints = []
  }

  func sync(strokes: [InkStroke]) {
    storedStrokes = strokes
    let desiredIDs = Set(strokes.map(\.id))
    let removedIDs = renderedAnnotations.keys.filter { !desiredIDs.contains($0) }

    for id in removedIDs {
      guard let annotation = renderedAnnotations[id] else { continue }
      annotation.page?.removeAnnotation(annotation)
      renderedAnnotations.removeValue(forKey: id)
    }

    for stroke in strokes where renderedAnnotations[stroke.id] == nil {
      guard let page = document?.page(at: stroke.pageIndex),
        let annotation = makeAnnotation(for: stroke)
      else { continue }
      page.addAnnotation(annotation)
      renderedAnnotations[stroke.id] = annotation
    }
  }

  func sync(stickyNotes: [StickyNote], selectedID: UUID?) {
    guard storedStickyNotes != stickyNotes || selectedStickyNoteID != selectedID else { return }
    storedStickyNotes = stickyNotes
    selectedStickyNoteID = selectedID

    for overlay in paperOverlays.values {
      overlay.update(stickyMarkers: stickyMarkers(forPageAt: overlay.pageIndex))
    }
  }

  private func stickyMarkers(forPageAt pageIndex: Int) -> [StickyMarker] {
    guard let page = document?.page(at: pageIndex) else { return [] }
    let box = page.bounds(for: displayBox)
    guard box.width > 0, box.height > 0 else { return [] }
    return storedStickyNotes
      .filter { $0.pageIndex == pageIndex }
      .map { note in
        StickyMarker(
          location: CGPoint(
            x: (CGFloat(note.position.x) - box.minX) / box.width,
            y: (CGFloat(note.position.y) - box.minY) / box.height
          ),
          isSelected: note.id == selectedStickyNoteID
        )
      }
  }

  /// The sticky note whose marker is under a point in this view, if any.
  private func stickyNote(at viewPoint: CGPoint, on page: PDFPage) -> StickyNote? {
    guard let pageIndex = document?.index(for: page) else { return nil }
    let point = convert(viewPoint, to: page)
    let reach = PaperWearOverlayView.stickyMarkerSize / 2 + 2
    return storedStickyNotes
      .filter { note in
        note.pageIndex == pageIndex
          && abs(CGFloat(note.position.x) - point.x) <= reach
          && abs(CGFloat(note.position.y) - point.y) <= reach
      }
      .last
  }

  func syncPaperWear(pageVisits: [Int: Int]) {
    guard storedPageVisits != pageVisits else { return }
    storedPageVisits = pageVisits

    for overlay in paperOverlays.values {
      overlay.update(visitCount: pageVisits[overlay.pageIndex, default: 0])
    }
  }

  func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> NSView? {
    guard let document else { return nil }
    let pageIndex = document.index(for: page)
    guard pageIndex >= 0 else { return nil }

    let previews = paperPreviews(for: document)
    if let previews { prefetch(previews, at: pageIndex) }

    let identifier = ObjectIdentifier(page)
    let overlay = paperOverlays[identifier] ?? PaperWearOverlayView(
      pageIndex: pageIndex,
      visitCount: storedPageVisits[pageIndex, default: 0],
      bindingEdge: bindingEdge(forPageAt: pageIndex),
      showsGutter: readingLayout == .twoPage,
      stickyMarkers: stickyMarkers(forPageAt: pageIndex)
    )
    paperOverlays[identifier] = overlay
    overlay.update(preview: previews?.image(forPageAt: pageIndex))
    return overlay
  }

  private func paperPreviews(for document: PDFDocument) -> PaperPreviewCache? {
    if let paperPreviews { return paperPreviews }
    guard let url = document.documentURL else { return nil }
    let previews = PaperPreviewCache(url: url, pageCount: document.pageCount)
    previews.onRender = { [weak self] pageIndex, image in
      guard let self else { return }
      for overlay in self.paperOverlays.values where overlay.pageIndex == pageIndex {
        overlay.update(preview: image)
      }
    }
    paperPreviews = previews
    return previews
  }

  private func bindingEdge(forPageAt pageIndex: Int) -> PaperEdge {
    PaperWearOverlayView.bindingEdge(forPageAt: pageIndex, bindsOnRight: bindsOnRight)
  }

  private func updateOverlayBinding() {
    for overlay in paperOverlays.values {
      overlay.update(
        bindingEdge: bindingEdge(forPageAt: overlay.pageIndex),
        showsGutter: readingLayout == .twoPage
      )
    }
  }

  private func makeStickyNote(at point: CGPoint, on page: PDFPage) -> StickyNote {
    let pageBounds = page.bounds(for: .cropBox)
    let position = CGPoint(
      x: min(max(point.x, pageBounds.minX), pageBounds.maxX),
      y: min(max(point.y, pageBounds.minY), pageBounds.maxY)
    )
    return StickyNote(
      pageIndex: document?.index(for: page) ?? 0,
      position: PDFPoint(x: Double(position.x), y: Double(position.y))
    )
  }

  private func updateTransientAnnotation(on page: PDFPage) {
    if let transientAnnotation {
      page.removeAnnotation(transientAnnotation)
    }

    guard let kind = interactionMode.strokeKind else { return }
    let stroke = InkStroke(
      pageIndex: activePageIndex ?? 0,
      points: activePoints.map { PDFPoint(x: Double($0.x), y: Double($0.y)) },
      lineWidth: interactionMode.lineWidth,
      kind: kind,
      color: drawingColor
    )
    transientAnnotation = makeAnnotation(for: stroke)
    if let transientAnnotation {
      page.addAnnotation(transientAnnotation)
    }
  }

  private func eraseStroke(near point: CGPoint, on page: PDFPage) {
    guard let document else { return }
    let pageIndex = document.index(for: page)
    let viewTolerance = 7 / max(scaleFactor, 0.25)

    let candidate = storedStrokes
      .enumerated()
      .filter { _, stroke in
        stroke.pageIndex == pageIndex
          && !erasedStrokeIDsDuringGesture.contains(stroke.id)
          && (stroke.points.count >= 2 || stroke.followsText)
      }
      .compactMap { index, stroke -> (Int, InkStroke, CGFloat)? in
        let distance = distance(from: point, to: stroke)
        let tolerance = max(CGFloat(stroke.lineWidth) / 2 + viewTolerance, viewTolerance)
        return distance <= tolerance ? (index, stroke, distance) : nil
      }
      .min { lhs, rhs in
        if abs(lhs.2 - rhs.2) < 0.5 {
          return lhs.0 > rhs.0
        }
        return lhs.2 < rhs.2
      }

    guard let (_, stroke, _) = candidate else { return }
    erasedStrokeIDsDuringGesture.insert(stroke.id)
    storedStrokes.removeAll { $0.id == stroke.id }
    if let annotation = renderedAnnotations.removeValue(forKey: stroke.id) {
      annotation.page?.removeAnnotation(annotation)
    }
    onStrokeRemovalRequested?(stroke.id)
    registerUndoForErase(stroke)
  }

  private static let textPadding: CGFloat = 1

  /// Keep the original selection boxes on disk. The Japanese full stop sits
  /// high in its vertical cell, so the usual padding touches the next glyph.
  /// Use the same visible bounds for drawing and erasing old and new marks.
  private func highlightRects(for stroke: InkStroke) -> [CGRect]? {
    guard let lines = stroke.textLines, !lines.isEmpty else { return nil }
    var rects = lines.map(CGRect.init)
    if stroke.text?.contains(where: \.isNumber) != false,
      rects.contains(where: { $0.height > 1.8 * $0.width && $0.height < 4.5 * $0.width }),
      let page = document?.page(at: stroke.pageIndex)
    {
      if digitCells[stroke.pageIndex] == nil {
        digitCells[stroke.pageIndex] = regions(for: page)?.digitCells(padding: Self.textPadding) ?? []
      }
      for (source, cell) in digitCells[stroke.pageIndex] ?? [] {
        let padded = source.insetBy(dx: -0.5, dy: -Self.textPadding)
        if let i = rects.firstIndex(where: {
          abs($0.midX - padded.midX) < 0.1 && abs($0.midY - padded.midY) < 0.1 &&
            abs($0.width - padded.width) < 0.1 && abs($0.height - padded.height) < 0.1
        }) {
          rects[i] = cell.insetBy(dx: -0.5, dy: 0)
        }
      }
    }
    if stroke.text?.last == "。", let last = rects.last,
      last.height >= last.width, rects.contains(where: { $0.height > 1.5 * $0.width })
    {
      let trim = min(Self.textPadding + last.width * 0.08, last.height * 0.2)
      rects[rects.count - 1] = last.divided(atDistance: trim, from: .minYEdge).remainder
    }
    return rects
  }

  private func distance(from point: CGPoint, to stroke: InkStroke) -> CGFloat {
    if let lines = highlightRects(for: stroke) {
      // Zero anywhere inside a highlighted line, so a tap on it erases it.
      return lines.map { rect in
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return hypot(dx, dy)
      }.min() ?? .greatestFiniteMagnitude
    }

    let points = stroke.points.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
    var shortest = CGFloat.greatestFiniteMagnitude
    for (start, end) in zip(points, points.dropFirst()) {
      let segment = end - start
      let lengthSquared = segment.x * segment.x + segment.y * segment.y
      let projection: CGFloat
      if lengthSquared == 0 {
        projection = 0
      } else {
        projection = min(
          max(((point - start).x * segment.x + (point - start).y * segment.y) / lengthSquared, 0),
          1
        )
      }
      let nearest = start + segment * projection
      shortest = min(shortest, hypot(point.x - nearest.x, point.y - nearest.y))
    }
    return shortest
  }

  func makeAnnotation(for stroke: InkStroke) -> PDFAnnotation? {
    if let lines = highlightRects(for: stroke) {
      let vertical = stroke.textLines?.contains { $0.height > $0.width * 1.5 } == true
      return makeTextHighlight(for: stroke, lines: lines, vertical: vertical)
    }
    guard stroke.points.count >= 2 else { return nil }

    let points = stroke.points.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }
    let minX = points.map(\.x).min() ?? 0
    let maxX = points.map(\.x).max() ?? 0
    let minY = points.map(\.y).min() ?? 0
    let maxY = points.map(\.y).max() ?? 0
    let padding = max(CGFloat(stroke.lineWidth) * 2, 3)
    let bounds = CGRect(
      x: minX - padding,
      y: minY - padding,
      width: max(maxX - minX + padding * 2, 1),
      height: max(maxY - minY + padding * 2, 1)
    )

    let path = NSBezierPath()
    path.move(to: CGPoint(x: points[0].x - bounds.minX, y: points[0].y - bounds.minY))
    for point in points.dropFirst() {
      path.line(to: CGPoint(x: point.x - bounds.minX, y: point.y - bounds.minY))
    }

    let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
    let border = PDFBorder()
    border.lineWidth = CGFloat(stroke.lineWidth)
    annotation.border = border
    let storedColor = stroke.color ?? .graphite
    let alpha: CGFloat
    switch stroke.kind ?? .pencil {
    case .pencil: alpha = 0.72
    case .pen: alpha = 0.96
    case .highlighter: alpha = 0.32
    }
    annotation.color = NSColor(
      calibratedRed: CGFloat(storedColor.red),
      green: CGFloat(storedColor.green),
      blue: CGFloat(storedColor.blue),
      alpha: alpha
    )
    annotation.contents = "PaperPDFPrototype:\(stroke.id.uuidString)"
    annotation.add(path)
    return annotation
  }

  private func makeTextHighlight(for stroke: InkStroke, lines: [CGRect], vertical: Bool) -> PDFAnnotation {
    let bounds = lines.dropFirst().reduce(lines[0]) { $0.union($1) }
    let annotation: PDFAnnotation
    if vertical {
      let columns = ColumnHighlightAnnotation(
        bounds: bounds, forType: .highlight, withProperties: nil)
      columns.columns = lines
      annotation = columns
    } else {
      annotation = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
    }
    // One quadrilateral per line, relative to the annotation's origin, in the
    // order PDFKit expects: top left, top right, bottom left, bottom right.
    annotation.quadrilateralPoints = lines.flatMap { line in
      [
        CGPoint(x: line.minX, y: line.maxY),
        CGPoint(x: line.maxX, y: line.maxY),
        CGPoint(x: line.minX, y: line.minY),
        CGPoint(x: line.maxX, y: line.minY),
      ].map { NSValue(point: CGPoint(x: $0.x - bounds.minX, y: $0.y - bounds.minY)) }
    }
    let color = stroke.color ?? .highlighterYellow
    annotation.color = NSColor(
      calibratedRed: CGFloat(color.red),
      green: CGFloat(color.green),
      blue: CGFloat(color.blue),
      alpha: 0.32
    )
    annotation.contents = "PaperPDFPrototype:\(stroke.id.uuidString)"
    return annotation
  }

  /// Highlights text that is already selected, in any mode.
  func highlightSelection(with ink: HighlighterInk) {
    guard let document, !document.isLocked, hasSelectedText else { return }
    guard document.allowsCommenting else {
      onAnnotationPermissionDenied?()
      return
    }
    highlightSelectedText(color: ink.color)
  }

  private var hasSelectedText: Bool {
    currentSelection?.string?.contains { !$0.isWhitespace } == true
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = super.menu(for: event)
    guard let document, !document.isLocked, document.allowsCommenting, hasSelectedText else {
      return menu
    }
    let colors = NSMenu()
    for ink in HighlighterInk.allCases {
      let item = NSMenuItem(
        title: ink.rawValue, action: #selector(highlightFromMenu(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = ink.rawValue
      colors.addItem(item)
    }
    let highlight = NSMenuItem(title: "蛍光ペンを引く", action: nil, keyEquivalent: "")
    highlight.submenu = colors
    let result = menu ?? NSMenu()
    result.insertItem(highlight, at: 0)
    if result.items.count > 1 {
      result.insertItem(.separator(), at: 1)
    }
    return result
  }

  @objc private func highlightFromMenu(_ sender: NSMenuItem) {
    guard let name = sender.representedObject as? String,
      let ink = HighlighterInk(rawValue: name)
    else { return }
    highlightSelection(with: ink)
  }

  /// Turns the current text selection into a highlight on each page it covers.
  private func highlightSelectedText(color: StrokeColor, repaired: VerticalDrag? = nil) {
    guard let document, let selection = repaired?.selection ?? currentSelection else { return }
    defer {
      clearSelection()
      onSelectionChanged?(nil)
    }

    let repair = repaired ?? activeRepair
    for page in selection.pages {
      let pageIndex = document.index(for: page)
      let passage = repair?.passages[pageIndex]
      // Menu actions and double-click selections may have no drag endpoints.
      let regions = passage == nil ? regions(for: page) : nil
      let pageLines = passage == nil ? TiltedText.uprightLines(of: selection, on: page).filter {
        regions?.isMargin($0.bounds(for: page)) != true
      } : []
      let rects = (passage?.columns ?? pageLines.map { $0.bounds(for: page) })
        .map { $0.insetBy(dx: -0.5, dy: -Self.textPadding) }
        .filter { $0.width > 1 && $0.height > 1 }
      guard pageIndex >= 0, !rects.isEmpty else { continue }

      let text = document.allowsCopying
        ? (passage?.text ?? TextPassage.joining(lines: pageLines.compactMap(\.string))) : nil
      let stroke = InkStroke(
        pageIndex: pageIndex,
        points: [],
        lineWidth: 0,
        kind: .highlighter,
        color: color,
        textLines: rects.map(PDFRect.init),
        text: text
      )
      onStrokeFinished?(stroke)
      registerUndo(for: stroke)
    }
  }

  private func registerUndo(for stroke: InkStroke) {
    undoManager?.registerUndo(withTarget: self) { view in
      view.undo(stroke: stroke)
    }
    undoManager?.setActionName("線を引く")
  }

  private func registerUndoForErase(_ stroke: InkStroke) {
    undoManager?.registerUndo(withTarget: self) { view in
      view.undoErase(stroke: stroke)
    }
    undoManager?.setActionName("線を消す")
  }

  private func registerUndoForStickyPlacement(_ note: StickyNote) {
    undoManager?.registerUndo(withTarget: self) { view in
      view.undoStickyPlacement(note)
    }
    undoManager?.setActionName("付箋を置く")
  }

  private func undoStickyPlacement(_ note: StickyNote) {
    // Placement undo may happen after the user has entered text. Preserve the
    // latest sidecar snapshot so redo restores that text, not the empty marker
    // originally created on mouse-down.
    let latestNote = storedStickyNotes.first { $0.id == note.id } ?? note
    onStickyNoteRemovalRequested?(latestNote.id)
    undoManager?.registerUndo(withTarget: self) { view in
      view.redoStickyPlacement(latestNote)
    }
    undoManager?.setActionName("付箋を置く")
  }

  private func redoStickyPlacement(_ note: StickyNote) {
    onStickyNoteRestoreRequested?(note)
    undoManager?.registerUndo(withTarget: self) { view in
      view.undoStickyPlacement(note)
    }
    undoManager?.setActionName("付箋を置く")
  }

  private func undoErase(stroke: InkStroke) {
    onStrokeRestoreRequested?(stroke)
    undoManager?.registerUndo(withTarget: self) { view in
      view.redoErase(stroke: stroke)
    }
    undoManager?.setActionName("線を消す")
  }

  private func redoErase(stroke: InkStroke) {
    onStrokeRemovalRequested?(stroke.id)
    undoManager?.registerUndo(withTarget: self) { view in
      view.undoErase(stroke: stroke)
    }
    undoManager?.setActionName("線を消す")
  }

  private func undo(stroke: InkStroke) {
    onStrokeRemovalRequested?(stroke.id)
    undoManager?.registerUndo(withTarget: self) { view in
      view.redo(stroke: stroke)
    }
    undoManager?.setActionName("線を引く")
  }

  private func redo(stroke: InkStroke) {
    onStrokeRestoreRequested?(stroke)
    undoManager?.registerUndo(withTarget: self) { view in
      view.undo(stroke: stroke)
    }
    undoManager?.setActionName("線を引く")
  }
}

private func - (lhs: CGPoint, rhs: CGPoint) -> CGPoint {
  CGPoint(x: lhs.x - rhs.x, y: lhs.y - rhs.y)
}

private func + (lhs: CGPoint, rhs: CGPoint) -> CGPoint {
  CGPoint(x: lhs.x + rhs.x, y: lhs.y + rhs.y)
}

private func * (lhs: CGPoint, rhs: CGFloat) -> CGPoint {
  CGPoint(x: lhs.x * rhs, y: lhs.y * rhs)
}

extension CGRect {
  init(_ rect: PDFRect) {
    self.init(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
  }
}

extension PDFRect {
  init(_ rect: CGRect) {
    self.init(
      x: Double(rect.minX),
      y: Double(rect.minY),
      width: Double(rect.width),
      height: Double(rect.height)
    )
  }
}
