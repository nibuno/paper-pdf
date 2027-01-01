import AppKit
import Combine
import Foundation
import PDFKit
import PaperPDFCore

/// Highlighter colours. A fixed set, so every colour stays light enough to
/// read the text through.
enum HighlighterInk: String, CaseIterable, Identifiable {
  case yellow = "黄"
  case pink = "ピンク"
  case green = "緑"
  case blue = "青"
  case orange = "オレンジ"

  var id: Self { self }

  var color: StrokeColor {
    switch self {
    case .yellow: .highlighterYellow
    case .pink: StrokeColor(red: 1.0, green: 0.42, blue: 0.62)
    case .green: StrokeColor(red: 0.38, green: 0.82, blue: 0.30)
    case .blue: StrokeColor(red: 0.30, green: 0.62, blue: 1.0)
    case .orange: StrokeColor(red: 1.0, green: 0.55, blue: 0.12)
    }
  }
}

enum InteractionMode: String, CaseIterable, Identifiable {
  case reading = "読む"
  case pencil = "鉛筆"
  case pen = "ペン"
  case highlighter = "蛍光ペン"
  case eraser = "消しゴム"
  case stickyNote = "付箋"

  var id: Self { self }

  var isDrawing: Bool {
    switch self {
    case .pencil, .pen, .highlighter: true
    case .reading, .eraser, .stickyNote: false
    }
  }

  var editsAnnotations: Bool {
    self != .reading
  }

  var allowsColorSelection: Bool {
    self == .pencil || self == .pen
  }

  var strokeKind: StrokeKind? {
    switch self {
    case .reading: nil
    case .pencil: .pencil
    case .pen: .pen
    case .highlighter: .highlighter
    case .eraser: nil
    case .stickyNote: nil
    }
  }

  var lineWidth: Double {
    switch self {
    case .reading: 0
    case .pencil: 1.6
    case .pen: 2.4
    case .highlighter: 13
    case .eraser: 0
    case .stickyNote: 0
    }
  }
}

enum ReadingLayout: String, CaseIterable, Identifiable {
  case continuous
  case singlePage
  case twoPage

  var id: Self { self }

  var label: String {
    switch self {
    case .continuous: "連続"
    case .singlePage: "1ページ"
    case .twoPage: "見開き"
    }
  }

  var isPaged: Bool {
    self != .continuous
  }
}

extension PDFDocument {
  /// The reading direction the PDF itself declares. Many vertically set books
  /// leave it out, so the text is judged as well.
  var readsRightToLeft: Bool {
    guard let catalog = documentRef?.catalog else { return false }
    var preferences: CGPDFDictionaryRef?
    guard CGPDFDictionaryGetDictionary(catalog, "ViewerPreferences", &preferences),
      let preferences
    else { return false }
    var direction: UnsafePointer<CChar>?
    guard CGPDFDictionaryGetName(preferences, "Direction", &direction),
      let direction
    else { return false }
    return String(cString: direction) == "R2L"
  }
}

struct PDFPermissionSummary {
  var isEncrypted = false
  var isLocked = false
  var allowsCopying = false
  var allowsCommenting = false
  var allowsDocumentChanges = false
}

@MainActor
final class ReaderModel: ObservableObject {
  @Published private(set) var document: PDFDocument?
  @Published private(set) var documentURL: URL?
  @Published private(set) var sidecarURL: URL?
  @Published private(set) var strokes: [InkStroke] = []
  @Published private(set) var stickyNotes: [StickyNote] = []
  @Published private(set) var selectedStickyNoteID: UUID?
  @Published private(set) var pageNotes: [Int: PageNote] = [:]
  @Published private(set) var pageVisits: [Int: Int] = [:]
  @Published private(set) var currentPageIndex = 0
  @Published private(set) var pageCount = 0
  @Published private(set) var outline = DocumentOutline()
  @Published private(set) var selectedText = ""
  @Published private(set) var permissions = PDFPermissionSummary()
  @Published private(set) var recentPDFs: [ResolvedRecentPDF] = []
  @Published var interactionMode: InteractionMode = .reading {
    didSet {
      if oldValue.allowsColorSelection, let previousKind = oldValue.strokeKind {
        drawingColors[previousKind] = drawingColor
      }
      if interactionMode.allowsColorSelection, let currentKind = interactionMode.strokeKind {
        drawingColor = drawingColors[currentKind] ?? drawingColor
      }
    }
  }
  @Published var drawingColor = StrokeColor.graphite
  @Published var highlighterInk = HighlighterInk.yellow
  /// Whether the highlighter lays a clean line along selected text instead
  /// of following the pointer.
  @Published var highlighterFollowsText = UserDefaults.standard.bool(forKey: "highlighterFollowsText") {
    didSet {
      UserDefaults.standard.set(highlighterFollowsText, forKey: "highlighterFollowsText")
    }
  }
  @Published var cursorTurnSpeed = UserDefaults.standard.string(forKey: "cursorTurnSpeed")
    .flatMap(CursorTurnSpeed.init(rawValue:)) ?? .standard {
    didSet { UserDefaults.standard.set(cursorTurnSpeed.rawValue, forKey: "cursorTurnSpeed") }
  }

  @Published var readingLayout: ReadingLayout {
    didSet {
      UserDefaults.standard.set(readingLayout.rawValue, forKey: "readingLayout")
      if document != nil {
        trackVisit(to: currentPageIndex)
      }
    }
  }
  /// Whether the open book is bound on the right, as vertically set Japanese
  /// books are, so its pages run from right to left.
  @Published private(set) var bindsOnRight = false
  @Published private(set) var zoomScaleFactor: CGFloat = 1
  @Published private(set) var statusMessage: String? {
    didSet { statusDismissalTask?.cancel() }
  }

  /// Observed only by the search panel, so results arriving do not redraw the reader.
  let search = DocumentSearch()

  private let store = SidecarStore()
  private let recentPDFStore: RecentPDFStore
  private var sidecar: DocumentSidecar?
  private var restoreTargetPageIndex: Int?
  private var visitTracker = PageVisitTracker()
  private var visitCountTask: Task<Void, Never>?
  private var bindingDetectionTask: Task<Void, Never>?
  private var statusDismissalTask: Task<Void, Never>?
  private var commandLineDocumentOpenWasChecked = false
  private var securityScopedURL: URL?
  private var hasSecurityScopedAccess = false
  private var drawingColors: [StrokeKind: StrokeColor] = [
    .pencil: .graphite,
    .pen: StrokeColor(red: 0.08, green: 0.28, blue: 0.72),
  ]
  private var highlightSelectionAction: (() -> Void)?
  private var zoomInAction: (() -> Void)?
  private var zoomOutAction: (() -> Void)?
  private var fitToViewAction: (() -> Void)?
  private var setZoomAction: ((CGFloat) -> Void)?
  private var goToPageAction: ((Int) -> Void)?
  private var showPassageAction: ((Int, NSRange, Bool) -> Void)?
  private var clearPassageAction: (() -> Void)?

  init(recentPDFStore: RecentPDFStore = .applicationDefault()) {
    self.recentPDFStore = recentPDFStore
    let layout = UserDefaults.standard.string(forKey: "readingLayout")
      .flatMap(ReadingLayout.init(rawValue:)) ?? .continuous
    _readingLayout = Published(initialValue: layout)
    recentPDFs = recentPDFStore.resolvedEntries()
    search.onSelectionChanged = { [weak self] hit, movesFocus in
      self?.showSearchHit(hit, movesFocus: movesFocus)
    }
  }

  deinit {
    if hasSecurityScopedAccess {
      securityScopedURL?.stopAccessingSecurityScopedResource()
    }
  }

  @discardableResult
  func openDocument(at url: URL) -> Bool {
    let newURLHasSecurityScopedAccess = url.startAccessingSecurityScopedResource()

    guard let loadedDocument = PDFDocument(url: url) else {
      statusMessage = "PDFを開けませんでした: \(url.lastPathComponent)"
      if newURLHasSecurityScopedAccess {
        url.stopAccessingSecurityScopedResource()
      }
      return false
    }
    // Set before any page is requested; PDFDocument creates pages lazily.
    loadedDocument.delegate = PaperPageFactory.shared

    do {
      let (loadedSidecar, location) = try store.load(for: url)

      // Keep the previous document's access alive until the replacement has
      // been fully loaded. Starting first also keeps same-URL reopen calls
      // balanced when the security scope is reference counted by the system.
      if hasSecurityScopedAccess, let securityScopedURL {
        securityScopedURL.stopAccessingSecurityScopedResource()
      }
      securityScopedURL = url
      hasSecurityScopedAccess = newURLHasSecurityScopedAccess

      sidecar = loadedSidecar
      sidecarURL = location
      strokes = loadedSidecar.strokes
      stickyNotes = loadedSidecar.stickyNotes
      selectedStickyNoteID = nil
      pageNotes = loadedSidecar.pageNotes
      pageVisits = loadedSidecar.pageVisits
      currentPageIndex = min(
        max(loadedSidecar.lastPageIndex, 0),
        max(loadedDocument.pageCount - 1, 0)
      )

      let declaresRightToLeft = loadedDocument.readsRightToLeft
      bindsOnRight = loadedSidecar.bindsOnRight
        ?? (declaresRightToLeft || loadedSidecar.hasVerticalText == true)
      documentURL = url
      search.prepare(url: url, pageCount: loadedDocument.pageCount)
      outline = DocumentOutline(loadedDocument)
      document = loadedDocument
      pageCount = loadedDocument.pageCount
      permissions = PDFPermissionSummary(
        isEncrypted: loadedDocument.isEncrypted,
        isLocked: loadedDocument.isLocked,
        allowsCopying: loadedDocument.allowsCopying,
        allowsCommenting: loadedDocument.allowsCommenting,
        allowsDocumentChanges: loadedDocument.allowsDocumentChanges
      )

      statusMessage =
        loadedDocument.isLocked
        ? "このPDFはロックされているため、読み取り専用で開きました"
        : nil
      visitTracker = PageVisitTracker()
      trackVisit(to: currentPageIndex)
      sidecar?.openedCount += 1
      sidecar?.updatedAt = Date()
      saveSidecar()

      bindingDetectionTask?.cancel()
      if loadedSidecar.bindsOnRight == nil, !declaresRightToLeft,
        loadedSidecar.hasVerticalText == nil
      {
        detectBinding(of: loadedDocument, at: url)
      }

      rememberSuccessfulOpen(url)
      return true
    } catch {
      statusMessage = "線やメモの保存先を準備できませんでした: \(error.localizedDescription)"
      if newURLHasSecurityScopedAccess {
        url.stopAccessingSecurityScopedResource()
      }
      return false
    }
  }

  func configureZoomActions(
    zoomIn: @escaping () -> Void,
    zoomOut: @escaping () -> Void,
    fitToView: @escaping () -> Void,
    setZoom: @escaping (CGFloat) -> Void
  ) {
    zoomInAction = zoomIn
    zoomOutAction = zoomOut
    fitToViewAction = fitToView
    setZoomAction = setZoom
  }

  func configureSelectionHighlighting(_ highlight: @escaping () -> Void) {
    highlightSelectionAction = highlight
  }

  /// Highlights the selected text in the highlighter's current colour.
  func highlightSelection() {
    guard !selectedText.isEmpty else {
      showActionResult("蛍光ペンを引く文字を選んでください")
      return
    }
    highlightSelectionAction?()
  }

  func configurePageNavigation(_ goToPage: @escaping (Int) -> Void) {
    goToPageAction = goToPage
  }

  func configurePassageNavigation(
    show: @escaping (_ pageIndex: Int, _ range: NSRange, _ movesFocus: Bool) -> Void,
    clear: @escaping () -> Void
  ) {
    showPassageAction = show
    clearPassageAction = clear
  }

  func navigateToOutlineEntry(_ entry: DocumentOutline.Entry) {
    guard let pageIndex = entry.pageIndex, pageIndex >= 0, pageIndex < pageCount else { return }
    restoreTargetPageIndex = nil
    goToPageAction?(pageIndex)
  }

  private func showSearchHit(_ hit: SearchHit?, movesFocus: Bool) {
    guard let hit else {
      clearPassageAction?()
      return
    }
    restoreTargetPageIndex = nil
    showPassageAction?(hit.pageIndex, hit.match.range, movesFocus)
  }

  func zoomIn() {
    zoomInAction?()
  }

  func zoomOut() {
    zoomOutAction?()
  }

  func fitToView() {
    fitToViewAction?()
  }

  func setZoomScale(_ scale: CGFloat) {
    setZoomAction?(scale)
  }

  func updateZoomScale(_ scale: CGFloat) {
    guard scale.isFinite, scale > 0 else { return }
    zoomScaleFactor = scale
  }

  var activeDrawingColor: StrokeColor {
    interactionMode == .highlighter ? highlighterInk.color : drawingColor
  }

  func openCommandLineDocumentIfNeeded() {
    guard !commandLineDocumentOpenWasChecked else { return }
    commandLineDocumentOpenWasChecked = true

    if let argument = CommandLine.arguments.dropFirst().first(where: {
      URL(fileURLWithPath: $0).pathExtension.lowercased() == "pdf"
    }) {
      let commandLineURL = URL(fileURLWithPath: argument)
      if documentURL?.standardizedFileURL != commandLineURL.standardizedFileURL {
        openDocument(at: commandLineURL)
      }
    }
  }

  func handleOpenURL(_ url: URL) {
    if document != nil,
      documentURL?.standardizedFileURL == url.standardizedFileURL
    {
      return
    }
    openDocument(at: url)
  }

  func openRecentPDF(id: UUID) {
    guard let resolved = recentPDFStore.resolveEntry(id: id) else {
      recentPDFs = recentPDFStore.resolvedEntries()
      statusMessage = "最近開いたPDFを見つけられなかったため、履歴から除外しました"
      return
    }
    openDocument(at: resolved.url)
  }

  func clearRecentPDFs() {
    do {
      try recentPDFStore.clear()
      recentPDFs = []
      showActionResult("最近開いたPDFの履歴を消去しました")
    } catch {
      statusMessage = "最近開いたPDFの履歴を消去できませんでした"
    }
  }

  func setCurrentPage(_ index: Int) {
    guard index >= 0, index < pageCount else { return }
    if let restoreTargetPageIndex {
      guard index == restoreTargetPageIndex else { return }
      self.restoreTargetPageIndex = nil
      // Opening the document already started timing this page. PDFKit emits a
      // second page-change notification while restoring the saved position.
      currentPageIndex = index
      sidecar?.lastPageIndex = index
      return
    }
    guard index != currentPageIndex else { return }

    currentPageIndex = index
    trackVisit(to: index)
    sidecar?.lastPageIndex = index
    sidecar?.updatedAt = Date()
    saveSidecar()
  }

  /// Counts the visible pages as read once they have stayed on screen long
  /// enough. In a spread, both pages are being read.
  private func trackVisit(to index: Int) {
    let visiblePages: Set<Int> = readingLayout == .twoPage
      ? PageVisitTracker.spread(containing: index, pageCount: pageCount)
      : [index]
    visitTracker.show(pageIndices: visiblePages, at: Date())
    visitCountTask?.cancel()
    visitCountTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(PageVisitTracker.minimumDwell))
      guard !Task.isCancelled else { return }
      self?.countVisitIfRead()
    }
  }

  private func countVisitIfRead() {
    let pages = visitTracker.pagesToCount(at: Date())
    guard !pages.isEmpty else { return }
    for index in pages {
      pageVisits[index, default: 0] += 1
    }
    sidecar?.pageVisits = pageVisits
    sidecar?.updatedAt = Date()
    saveSidecar()
  }

  /// Judges the binding side from the text, once per book.
  private func detectBinding(of openedDocument: PDFDocument, at url: URL) {
    bindingDetectionTask = Task { [weak self] in
      let detection = Task.detached(priority: .userInitiated) {
        VerticalTextDetector.isVertical(pdfAt: url)
      }
      let result = await withTaskCancellationHandler {
        await detection.value
      } onCancel: {
        detection.cancel()
      }
      guard let result, !Task.isCancelled, let self, self.document === openedDocument else {
        return
      }
      self.sidecar?.hasVerticalText = result
      // The reader may have chosen a side while the text was being judged.
      if self.sidecar?.bindsOnRight == nil {
        self.bindsOnRight = result
      }
      self.saveSidecar()
    }
  }

  func setBindsOnRight(_ newValue: Bool) {
    guard bindsOnRight != newValue else { return }
    bindsOnRight = newValue
    sidecar?.bindsOnRight = newValue
    saveSidecar()
  }

  func beginRestoringPage(to index: Int) {
    restoreTargetPageIndex = index
  }

  func updateSelection(_ text: String?) {
    selectedText = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
  }

  func addStroke(_ stroke: InkStroke) {
    strokes.append(stroke)
    sidecar?.strokes = strokes
    sidecar?.updatedAt = Date()
    saveSidecar()
  }

  func removeStroke(id: UUID) {
    guard let index = strokes.firstIndex(where: { $0.id == id }) else { return }
    strokes.remove(at: index)
    showActionResult("線を取り消しました")
    persistStrokes()
  }

  func restoreStroke(_ stroke: InkStroke) {
    guard !strokes.contains(where: { $0.id == stroke.id }) else { return }
    strokes.append(stroke)
    showActionResult("線をやり直しました")
    persistStrokes()
  }

  var selectedStickyNote: StickyNote? {
    guard let selectedStickyNoteID else { return nil }
    return stickyNotes.first { $0.id == selectedStickyNoteID }
  }

  func stickyNotes(for pageIndex: Int) -> [StickyNote] {
    stickyNotes.filter { $0.pageIndex == pageIndex }
  }

  func selectStickyNote(id: UUID?) {
    guard id == nil || stickyNotes.contains(where: { $0.id == id }) else { return }
    selectedStickyNoteID = id
  }

  /// Highlights laid along text, in reading order.
  var textHighlights: [InkStroke] {
    strokes.filter(\.followsText).sorted { lhs, rhs in
      if lhs.pageIndex != rhs.pageIndex {
        return lhs.pageIndex < rhs.pageIndex
      }
      // PDF coordinates grow upward; higher lines come first on a page.
      return Self.top(of: lhs) > Self.top(of: rhs)
    }
  }

  private static func top(of highlight: InkStroke) -> Double {
    highlight.textLines?.map { $0.y + $0.height }.max() ?? 0
  }

  func navigateToHighlight(_ highlight: InkStroke) {
    guard highlight.pageIndex >= 0, highlight.pageIndex < pageCount else { return }
    restoreTargetPageIndex = nil
    goToPageAction?(highlight.pageIndex)
  }

  func appendHighlightToPageNote(_ highlight: InkStroke) {
    guard let text = highlight.text else { return }
    let existing = noteText(for: highlight.pageIndex)
    let addition = "> \(text)"
    let updated = existing.isEmpty ? addition : "\(existing)\n\n\(addition)"
    showActionResult("\(highlight.pageIndex + 1)ページ目のメモへ写しました")
    setNoteText(updated, for: highlight.pageIndex)
  }

  func copyHighlight(_ highlight: InkStroke) {
    guard let text = highlight.text else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    showActionResult("線を引いたところをコピーしました")
  }

  func navigateToStickyNote(_ note: StickyNote) {
    guard stickyNotes.contains(where: { $0.id == note.id }),
      note.pageIndex >= 0,
      note.pageIndex < pageCount
    else { return }
    // This is an explicit user navigation, so it supersedes any pending
    // best-effort restoration notification from initial document loading.
    restoreTargetPageIndex = nil
    selectedStickyNoteID = note.id
    showActionResult("\(note.pageIndex + 1)ページ目の付箋へ移動しました")
    goToPageAction?(note.pageIndex)
  }

  func addStickyNote(_ note: StickyNote) {
    guard !stickyNotes.contains(where: { $0.id == note.id }) else { return }
    stickyNotes.append(note)
    selectedStickyNoteID = note.id
    persistStickyNotes()
  }

  func removeStickyNote(id: UUID) {
    guard stickyNotes.contains(where: { $0.id == id }) else { return }
    stickyNotes.removeAll { $0.id == id }
    if selectedStickyNoteID == id {
      selectedStickyNoteID = nil
    }
    showActionResult("付箋を削除しました")
    persistStickyNotes()
  }

  func restoreStickyNote(_ note: StickyNote) {
    guard !stickyNotes.contains(where: { $0.id == note.id }) else { return }
    stickyNotes.append(note)
    selectedStickyNoteID = note.id
    showActionResult("付箋を復元しました")
    persistStickyNotes()
  }

  func updateSelectedStickyNoteText(_ text: String) {
    guard let id = selectedStickyNoteID,
      let index = stickyNotes.firstIndex(where: { $0.id == id })
    else { return }
    stickyNotes[index].text = String(text.prefix(500))
    stickyNotes[index].updatedAt = Date()
    persistStickyNotes()
  }

  func deleteSelectedStickyNote(registeringWith undoManager: UndoManager?) {
    guard let note = selectedStickyNote else { return }
    removeStickyNote(id: note.id)
    guard let undoManager else { return }
    registerStickyPresenceChange(note, shouldExist: true, with: undoManager)
    undoManager.setActionName("付箋を削除")
  }

  private func registerStickyPresenceChange(
    _ note: StickyNote,
    shouldExist: Bool,
    with undoManager: UndoManager
  ) {
    undoManager.registerUndo(withTarget: self) { [weak undoManager] model in
      if shouldExist {
        model.restoreStickyNote(note)
      } else {
        model.removeStickyNote(id: note.id)
      }
      guard let undoManager else { return }
      model.registerStickyPresenceChange(
        note,
        shouldExist: !shouldExist,
        with: undoManager
      )
      undoManager.setActionName("付箋を削除")
    }
  }

  func reportAnnotationNotPermitted() {
    statusMessage = "このPDFには線や付箋を追加できません"
  }

  func noteText(for pageIndex: Int) -> String {
    pageNotes[pageIndex]?.text ?? ""
  }

  func setNoteText(_ text: String, for pageIndex: Int) {
    pageNotes[pageIndex] = PageNote(pageIndex: pageIndex, text: text)
    sidecar?.pageNotes = pageNotes
    sidecar?.updatedAt = Date()
    saveSidecar()
  }

  func appendSelectionToCurrentNote() {
    guard permissions.allowsCopying else {
      statusMessage = "このPDFはテキストのコピーを許可していません"
      return
    }
    guard !selectedText.isEmpty else { return }

    let existing = noteText(for: currentPageIndex)
    let quote =
      selectedText
      .split(whereSeparator: \Character.isNewline)
      .map(String.init)
      .joined(separator: " ")
    let addition = "> \(quote)"
    let updated = existing.isEmpty ? addition : "\(existing)\n\n\(addition)"
    showActionResult("選択テキストをページメモへ追加しました")
    setNoteText(updated, for: currentPageIndex)
  }

  func copySelection() {
    guard permissions.allowsCopying else {
      statusMessage = "このPDFはテキストのコピーを許可していません"
      return
    }
    guard !selectedText.isEmpty else {
      statusMessage = "コピーするテキストを選択してください"
      return
    }

    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(selectedText, forType: .string)
    showActionResult("選択テキストをコピーしました")
  }

  func dismissStatusMessage() {
    statusMessage = nil
  }

  private func showActionResult(_ message: String) {
    statusMessage = message
    statusDismissalTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(4))
      guard !Task.isCancelled else { return }
      self?.statusMessage = nil
    }
  }

  private func persistStrokes() {
    sidecar?.strokes = strokes
    sidecar?.updatedAt = Date()
    saveSidecar()
  }

  private func rememberSuccessfulOpen(_ url: URL) {
    // Bookmark persistence is a convenience feature. Failure must not undo a
    // PDF that is already open and usable.
    try? recentPDFStore.recordSuccessfulOpen(url)
    recentPDFs = recentPDFStore.resolvedEntries()
  }

  private func persistStickyNotes() {
    sidecar?.stickyNotes = stickyNotes
    sidecar?.updatedAt = Date()
    saveSidecar()
  }

  private func saveSidecar() {
    guard var sidecar, let sidecarURL else { return }
    sidecar.sourceFilename = documentURL?.lastPathComponent ?? sidecar.sourceFilename
    sidecar.strokes = strokes
    sidecar.stickyNotes = stickyNotes
    sidecar.pageNotes = pageNotes
    sidecar.pageVisits = pageVisits
    sidecar.lastPageIndex = currentPageIndex
    sidecar.updatedAt = Date()
    self.sidecar = sidecar

    do {
      try store.save(sidecar, to: sidecarURL)
    } catch {
      statusMessage = "線やメモを保存できませんでした: \(error.localizedDescription)"
    }
  }
}
