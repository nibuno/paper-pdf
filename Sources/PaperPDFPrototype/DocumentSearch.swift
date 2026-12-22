import Combine
import Foundation
import PDFKit
import PaperPDFCore

struct SearchHit: Identifiable, Equatable {
  let id: Int
  let pageIndex: Int
  let match: SearchableText.Match
}

/// Searches the open PDF, adding results as pages are read.
@MainActor
final class DocumentSearch: ObservableObject {
  /// Enough to see the word is too common to browse one by one.
  static let hitLimit = 1000
  private static let pagesPerBatch = 16

  @Published var query = "" {
    didSet {
      if query != oldValue { restart(after: .milliseconds(250)) }
    }
  }
  @Published private(set) var hits: [SearchHit] = []
  @Published private(set) var selectedHitID: Int?
  @Published private(set) var isSearching = false
  /// Set once a finished read turns up no text at all, as in scanned books.
  @Published private(set) var hasNoText = false

  /// Called with the hit to show, and whether the page should take the keyboard.
  var onSelectionChanged: ((SearchHit?, Bool) -> Void)?

  private var index: PageTextIndex?
  private var pageCount = 0
  private var task: Task<Void, Never>?
  /// Return was pressed before any result had arrived.
  private var selectsFirstHit = false

  var reachedLimit: Bool { hits.count >= Self.hitLimit }

  func prepare(url: URL, pageCount: Int) {
    index = PageTextIndex(url: url)
    self.pageCount = pageCount
    hasNoText = false
    query = ""
    restart(after: .zero)
  }

  func select(_ hit: SearchHit, movesFocus: Bool) {
    selectedHitID = hit.id
    onSelectionChanged?(hit, movesFocus)
  }

  func selectNext() {
    guard !hits.isEmpty else {
      selectsFirstHit = isSearching
      return
    }
    select(hits[selectedHitID.map { ($0 + 1) % hits.count } ?? 0], movesFocus: false)
  }

  func selectPrevious() {
    guard !hits.isEmpty else { return }
    let last = hits.count - 1
    select(hits[selectedHitID.map { $0 == 0 ? last : $0 - 1 } ?? last], movesFocus: false)
  }

  func clearSelection() {
    guard selectedHitID != nil else { return }
    selectedHitID = nil
    onSelectionChanged?(nil, false)
  }

  private func restart(after delay: Duration) {
    task?.cancel()
    clearSelection()
    selectsFirstHit = false
    hits = []
    let needle = SearchableText(query)
    guard let index, !needle.isEmpty else {
      isSearching = false
      return
    }

    isSearching = true
    let pageCount = pageCount
    task = Task { [weak self] in
      // Wait for a pause in typing.
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }

      for start in stride(from: 0, to: pageCount, by: Self.pagesPerBatch) {
        let pages = start..<min(start + Self.pagesPerBatch, pageCount)
        let found = await index.matches(of: needle, in: pages)
        guard !Task.isCancelled, let self else { return }
        self.append(found)
        if self.reachedLimit { break }
      }

      let hasNoText = await index.hasNoText(pageCount: pageCount)
      guard !Task.isCancelled, let self else { return }
      self.hasNoText = hasNoText
      self.isSearching = false
    }
  }

  private func append(_ found: [(pageIndex: Int, match: SearchableText.Match)]) {
    guard !found.isEmpty else { return }
    let room = Self.hitLimit - hits.count
    let firstID = hits.count
    hits += found.prefix(room).enumerated().map { offset, item in
      SearchHit(id: firstID + offset, pageIndex: item.pageIndex, match: item.match)
    }
    if selectsFirstHit {
      selectsFirstHit = false
      selectNext()
    }
  }
}

/// Reads page text from its own copy of the PDF, off the main thread, and
/// keeps it so only the first search has to wait for PDFKit.
private actor PageTextIndex {
  private let url: URL
  private lazy var document = PDFDocument(url: url)
  private var pages: [Int: SearchableText] = [:]

  init(url: URL) {
    self.url = url
  }

  func matches(
    of needle: SearchableText,
    in range: Range<Int>
  ) -> [(pageIndex: Int, match: SearchableText.Match)] {
    range.flatMap { pageIndex in
      Task.isCancelled
        ? [] : text(at: pageIndex).matches(of: needle).map { (pageIndex: pageIndex, match: $0) }
    }
  }

  func hasNoText(pageCount: Int) -> Bool {
    pages.count == pageCount && pages.values.allSatisfy(\.isEmpty)
  }

  private func text(at pageIndex: Int) -> SearchableText {
    if let known = pages[pageIndex] { return known }
    let text = autoreleasepool {
      SearchableText(document?.page(at: pageIndex)?.string ?? "")
    }
    pages[pageIndex] = text
    return text
  }
}
