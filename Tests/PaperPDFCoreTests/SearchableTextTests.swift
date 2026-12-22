import Foundation
import Testing

@testable import PaperPDFCore

private func matches(_ query: String, in text: String) -> [String] {
  SearchableText(text).matches(of: SearchableText(query)).map {
    (text as NSString).substring(with: $0.range)
  }
}

@Test("A word wrapped onto the next line is still found")
func searchCrossesLineWraps() {
  #expect(matches("データベース", in: "次のデータ\nベースを使う") == ["データ\nベース"])
  #expect(matches("load balancer", in: "a load\nbalancer") == ["load\nbalancer"])
}

@Test("Case, width and compatibility forms do not matter")
func searchFoldsForms() {
  #expect(matches("api", in: "ＡＰＩとAPI") == ["ＡＰＩ", "API"])
  #expect(matches("データ", in: "ﾃﾞｰﾀを送る") == ["ﾃﾞｰﾀ"])
  // Some PDFs store kanji as Kangxi radicals.
  #expect(matches("一", in: "\u{2F00}つ") == ["\u{2F00}"])
}

@Test("Spaces between Japanese and Latin text do not matter, but Latin words stay apart")
func searchTreatsSpaces() {
  #expect(matches("API設計", in: "API 設計") == ["API 設計"])
  #expect(matches("API 設計", in: "API設計") == ["API設計"])
  #expect(matches("database", in: "data base").isEmpty)
}

@Test("Blank queries find nothing, and voiced kana are different letters")
func searchRejectsNonMatches() {
  #expect(matches(" \n", in: "本文").isEmpty)
  #expect(matches("か", in: "が").isEmpty)
}

@Test("A match carries the surrounding text on one line")
func searchProvidesContext() throws {
  let match = try #require(
    SearchableText("前の文。\n型消去は実行時に").matches(of: SearchableText("型消去")).first)
  #expect(match.before == "前の文。")
  #expect(match.matched == "型消去")
  #expect(match.after == "は実行時に")

  let latin = try #require(
    SearchableText("a load\nbalancer for\nデータ\nベース").matches(of: SearchableText("load")).first)
  #expect(latin.after == " balancer forデータベース")
}
