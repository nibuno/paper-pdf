import Testing

@testable import PaperPDFCore

private func sampleOutline() -> DocumentOutline {
  var outline = DocumentOutline()
  outline.append(title: "まえがき", pageIndex: 2, parentID: nil)  // 0
  let part = outline.append(title: "第1部", pageIndex: nil, parentID: nil)  // 1
  let chapter = outline.append(title: "第1章", pageIndex: 10, parentID: part)  // 2
  outline.append(title: "1.1", pageIndex: 10, parentID: chapter)  // 3
  outline.append(title: "1.2", pageIndex: 14, parentID: chapter)  // 4
  outline.append(title: "第2章", pageIndex: 20, parentID: part)  // 5
  return outline
}

@Test("The section being read is the one that starts closest before the page")
func outlineFindsReadingEntry() {
  let outline = sampleOutline()
  #expect(outline.entryID(readingPageAt: 0) == nil)
  #expect(outline.entryID(readingPageAt: 9) == 0)
  #expect(outline.entryID(readingPageAt: 10) == 2)
  #expect(outline.entryID(readingPageAt: 16) == 4)
  #expect(outline.entryID(readingPageAt: 99) == 5)
}

@Test("Collapsed entries hide everything below them")
func outlineHidesCollapsedEntries() {
  let outline = sampleOutline()
  #expect(outline.visibleEntries(expanded: []).map(\.id) == [0, 1])
  #expect(outline.visibleEntries(expanded: [1]).map(\.id) == [0, 1, 2, 5])
  // An open chapter inside a closed part stays hidden.
  #expect(outline.visibleEntries(expanded: [2]).map(\.id) == [0, 1])
}

@Test("A hidden section is represented by its outermost collapsed ancestor")
func outlineFindsVisibleAncestor() {
  let outline = sampleOutline()
  #expect(outline.visibleID(for: 4, expanded: []) == 1)
  #expect(outline.visibleID(for: 4, expanded: [1]) == 2)
  #expect(outline.visibleID(for: 4, expanded: [1, 2]) == 4)
}

@Test("The outline opens down to the section being read, and through a lone title")
func outlineInitialExpansion() {
  #expect(sampleOutline().initialExpansion(readingEntryID: 4) == [1, 2])
  #expect(sampleOutline().initialExpansion(readingEntryID: nil).isEmpty)

  var titled = DocumentOutline()
  let title = titled.append(title: "本の題名", pageIndex: 0, parentID: nil)
  titled.append(title: "第1章", pageIndex: 5, parentID: title)
  #expect(titled.initialExpansion(readingEntryID: nil) == [title])
}
