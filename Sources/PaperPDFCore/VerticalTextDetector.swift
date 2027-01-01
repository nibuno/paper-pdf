import Foundation
import PDFKit

/// Tells whether a book is set vertically, from how its Japanese
/// characters are spaced on the page.
public enum VerticalTextDetector {
  /// Body pages looked at. Enough to outvote the odd figure or table.
  static let sampledPages = 10
  /// Characters measured per page, to keep long pages quick.
  static let measuredCharacters = 400
  /// Characters with a clear neighbour a page needs before it gets a vote.
  static let minimumVotes = 20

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
          let vote = isVertical(characterBoxes: japaneseCharacterBoxes(on: page))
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

  public static func isVertical(page: PDFPage) -> Bool {
    isVertical(characterBoxes: japaneseCharacterBoxes(on: page)) == true
  }

  /// One page's vote, or nil when it has too little Japanese text.
  ///
  /// Characters sit closer together along a line than the lines do to each
  /// other, so each character's nearest neighbour is below it in vertical text
  /// and to its right in horizontal text. The order of the characters is not
  /// used: PDFKit reads some vertical pages across the columns.
  /// Boxes are in page coordinates, which grow upward.
  static func isVertical(characterBoxes boxes: [CGRect]) -> Bool? {
    var down = 0
    var across = 0
    for box in boxes {
      let size = max(box.width, box.height)
      guard size > 0 else { continue }
      var nearestBelow = CGFloat.infinity
      var nearestRight = CGFloat.infinity
      for other in boxes {
        let right = (other.midX - box.midX) / size
        let below = (box.midY - other.midY) / size
        if abs(right) < 0.5, below > 0.5 {
          nearestBelow = min(nearestBelow, below)
        } else if abs(below) < 0.5, right > 0.5 {
          nearestRight = min(nearestRight, right)
        }
      }
      // Farther than this is another block, not a neighbour. An even grid
      // tells nothing either way.
      guard min(nearestBelow, nearestRight) < 2.5,
        abs(nearestBelow - nearestRight) > 0.1
      else { continue }
      if nearestBelow < nearestRight {
        down += 1
      } else {
        across += 1
      }
    }
    guard down + across >= minimumVotes else { return nil }
    return down > across
  }

  private static func japaneseCharacterBoxes(on page: PDFPage) -> [CGRect] {
    let text = (page.string ?? "") as NSString
    var boxes: [CGRect] = []
    for index in 0..<text.length where isJapanese(text.character(at: index)) {
      // Not `characterBounds(at:)`, which ignores the rotation PDFKit applies
      // to vertical fonts and reports a horizontal line off the page.
      guard let selection = page.selection(for: NSRange(location: index, length: 1)) else {
        continue
      }
      boxes.append(selection.bounds(for: page))
      if boxes.count == measuredCharacters { break }
    }
    return boxes
  }

  /// Hiragana, katakana and common kanji.
  private static func isJapanese(_ character: UInt16) -> Bool {
    (0x3041...0x30FF).contains(character) || (0x4E00...0x9FFF).contains(character)
  }
}
