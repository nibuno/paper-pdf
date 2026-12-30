import Foundation
import PDFKit

/// Tells whether a book is set vertically, from the direction its Japanese
/// characters run on the page.
public enum VerticalTextDetector {
  /// Body pages looked at. Enough to outvote the odd figure or table.
  static let sampledPages = 10
  /// Characters measured per page, to keep long pages quick.
  static let measuredCharacters = 400
  /// Steps between characters a page needs before it gets a vote.
  static let minimumSteps = 20

  /// Whether most sampled body pages run vertically. Nil if the PDF could not
  /// be read; false if it has no text to judge by, such as a scanned book.
  ///
  /// Opens its own copy, so it can run off the main thread.
  public static func isVertical(pdfAt url: URL) -> Bool? {
    let hasAccess = url.startAccessingSecurityScopedResource()
    defer {
      if hasAccess { url.stopAccessingSecurityScopedResource() }
    }
    guard let document = PDFDocument(url: url), !document.isLocked else { return nil }

    var votes: [Bool] = []
    for index in sampleIndices(pageCount: document.pageCount) {
      if Task.isCancelled { return nil }
      autoreleasepool {
        guard let page = document.page(at: index),
          let vote = isVertical(characters: characters(on: page))
        else { return }
        votes.append(vote)
      }
    }
    return votes.count(where: { $0 }) * 2 > votes.count
  }

  /// Pages spread over the body, leaving out covers, contents and index.
  static func sampleIndices(pageCount: Int) -> [Int] {
    guard pageCount > sampledPages else { return Array(0..<max(pageCount, 0)) }
    let first = pageCount / 10
    let span = pageCount - first * 2
    return (0..<min(sampledPages, span)).map { first + $0 * span / min(sampledPages, span) }
  }

  /// One page's vote, or nil when it has too little Japanese text.
  /// Bounds are in page coordinates, which grow upward.
  static func isVertical(characters: [(character: UInt16, bounds: CGRect)]) -> Bool? {
    var down = 0
    var across = 0
    for (previous, next) in zip(characters, characters.dropFirst()) {
      guard isJapanese(previous.character), isJapanese(next.character) else { continue }
      let size = max(
        previous.bounds.width, previous.bounds.height, next.bounds.width, next.bounds.height)
      guard size > 0 else { continue }
      let right = (next.bounds.midX - previous.bounds.midX) / size
      let below = (previous.bounds.midY - next.bounds.midY) / size
      // Neighbours only: a jump to another line counts for neither direction.
      if abs(right) < 0.5, below > 0.5, below < 2.5 {
        down += 1
      } else if abs(below) < 0.5, right > 0.5, right < 2.5 {
        across += 1
      }
    }
    guard down + across >= minimumSteps else { return nil }
    return down > across
  }

  private static func characters(on page: PDFPage) -> [(character: UInt16, bounds: CGRect)] {
    let text = (page.string ?? "") as NSString
    let count = min(text.length, page.numberOfCharacters)
    var characters: [(character: UInt16, bounds: CGRect)] = []
    for index in 0..<count {
      let character = text.character(at: index)
      // PDFKit may put spaces or line breaks between vertical characters.
      if let scalar = Unicode.Scalar(character),
        CharacterSet.whitespacesAndNewlines.contains(scalar)
      {
        continue
      }
      characters.append((character, page.characterBounds(at: index)))
      if characters.count == measuredCharacters { break }
    }
    return characters
  }

  /// Hiragana, katakana and common kanji.
  private static func isJapanese(_ character: UInt16) -> Bool {
    (0x3041...0x30FF).contains(character) || (0x4E00...0x9FFF).contains(character)
  }
}
