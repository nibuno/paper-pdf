import Foundation

public enum TextPassage {
  /// Joins wrapped lines back into one passage: directly between Japanese
  /// characters, with a space between words in Latin text.
  public static func joining(lines: [String]) -> String? {
    let trimmed = lines
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    guard var joined = trimmed.first else { return nil }
    for line in trimmed.dropFirst() {
      let previousIsASCII = joined.last?.isASCII ?? false
      let nextIsASCII = line.first?.isASCII ?? false
      joined += previousIsASCII && nextIsASCII ? " " + line : line
    }
    return joined
  }
}
