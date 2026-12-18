import Testing

@testable import PaperPDFCore

@Test("Wrapped Japanese lines join without spaces")
func textPassageJoinsJapanese() {
  #expect(TextPassage.joining(lines: ["型消去は実行時に", "型情報を残さない。"]) == "型消去は実行時に型情報を残さない。")
}

@Test("Wrapped Latin lines join with a space between words")
func textPassageJoinsLatin() {
  #expect(TextPassage.joining(lines: ["let document =", " PDFDocument(url: url)\n"]) == "let document = PDFDocument(url: url)")
}

@Test("Blank lines are dropped, and nothing left means no passage")
func textPassageDropsBlankLines() {
  #expect(TextPassage.joining(lines: ["一行目", "  ", "二行目"]) == "一行目二行目")
  #expect(TextPassage.joining(lines: ["", " \n"]) == nil)
}
