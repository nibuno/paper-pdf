import Foundation

/// One page's text, prepared so a search is not thrown off by line wraps,
/// letter case, or full-width and half-width forms.
public struct SearchableText: Sendable {
  public struct Match: Equatable, Sendable {
    /// UTF-16 range in the original page text.
    public let range: NSRange
    public let before: String
    public let matched: String
    public let after: String
  }

  private let original: String
  private var units: [UInt16] = []
  /// For each folded unit, the original character it came from.
  private var starts: [Int32] = []
  private var ends: [Int32] = []

  public init(_ text: String) {
    original = text
    units.reserveCapacity(text.utf16.count)
    var offset = 0
    var hasPendingSpace = false

    for character in text {
      let start = offset
      offset += character.utf16.count
      if character.isWhitespace {
        hasPendingSpace = true
        continue
      }

      let folded: [UInt16]
      if let ascii = character.asciiValue {
        folded = [UInt16(65...90 ~= ascii ? ascii + 32 : ascii)]
      } else {
        // The second pass joins half-width kana with their voicing marks, which
        // the first one leaves apart.
        let compatible = String(character).precomposedStringWithCompatibilityMapping
        folded = Array(compatible.precomposedStringWithCanonicalMapping.lowercased().utf16)
      }
      // A space only separates words in Latin text. Elsewhere it is a line
      // wrap or typesetting.
      if hasPendingSpace, let last = units.last, last < 128, let first = folded.first, first < 128 {
        append([32], from: start, to: start)
      }
      hasPendingSpace = false
      append(folded, from: start, to: offset)
    }
  }

  private mutating func append(_ folded: [UInt16], from start: Int, to end: Int) {
    for unit in folded {
      units.append(unit)
      starts.append(Int32(start))
      ends.append(Int32(end))
    }
  }

  public func matches(of query: SearchableText) -> [Match] {
    let needle = query.units
    guard let first = needle.first, units.count >= needle.count else { return [] }

    var matches: [Match] = []
    var index = 0
    while index <= units.count - needle.count {
      if units[index] == first,
        needle.indices.allSatisfy({ units[index + $0] == needle[$0] })
      {
        matches.append(match(from: index, to: index + needle.count - 1))
        index += needle.count
      } else {
        index += 1
      }
    }
    return matches
  }

  public var isEmpty: Bool { units.isEmpty }

  private func match(from first: Int, to last: Int) -> Match {
    let start = Int(starts[first])
    let end = Int(ends[last])
    let contextStart = Int(starts[max(first - 14, 0)])
    let contextEnd = Int(ends[min(last + 50, ends.count - 1)])
    return Match(
      range: NSRange(location: start, length: end - start),
      before: excerpt(contextStart, start),
      matched: excerpt(start, end),
      after: excerpt(end, contextEnd)
    )
  }

  private func excerpt(_ start: Int, _ end: Int) -> String {
    guard start < end else { return "" }
    let text = (original as NSString).substring(with: NSRange(location: start, length: end - start))
    // Join wrapped lines: with a space in Latin text, directly in Japanese.
    return text
      .replacingOccurrences(
        of: "(?<=[\\x21-\\x7E]|^)\\s*\\R\\s*(?=[\\x21-\\x7E]|$)", with: " ", options: .regularExpression)
      .replacingOccurrences(of: "\\s*\\R\\s*", with: "", options: .regularExpression)
  }
}
