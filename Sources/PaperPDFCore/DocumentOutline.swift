import Foundation

/// The table of contents embedded in a PDF, flattened in reading order.
public struct DocumentOutline: Equatable, Sendable {
  public struct Entry: Identifiable, Equatable, Sendable {
    /// Position in `entries`.
    public let id: Int
    public let title: String
    public let depth: Int
    /// Nil when the entry only groups others and points nowhere.
    public let pageIndex: Int?
    public let parentID: Int?
    public fileprivate(set) var hasChildren = false
  }

  public private(set) var entries: [Entry] = []

  public init() {}

  public var isEmpty: Bool { entries.isEmpty }

  /// Adds an entry after everything added so far, so parents come first.
  @discardableResult
  public mutating func append(title: String, pageIndex: Int?, parentID: Int?) -> Int {
    let id = entries.count
    let depth = parentID.map { entries[$0].depth + 1 } ?? 0
    entries.append(
      Entry(id: id, title: title, depth: depth, pageIndex: pageIndex, parentID: parentID)
    )
    if let parentID {
      entries[parentID].hasChildren = true
    }
    return id
  }

  /// The section being read on a page: the one that starts closest before it.
  /// When several start on the same page, the first one.
  public func entryID(readingPageAt pageIndex: Int) -> Int? {
    var best: (id: Int, pageIndex: Int)?
    for entry in entries {
      guard let start = entry.pageIndex, start <= pageIndex else { continue }
      if best.map({ start > $0.pageIndex }) ?? true {
        best = (entry.id, start)
      }
    }
    return best?.id
  }

  public func ancestorIDs(of id: Int) -> [Int] {
    var ancestors: [Int] = []
    var next = entries[id].parentID
    while let parent = next {
      ancestors.append(parent)
      next = entries[parent].parentID
    }
    return ancestors
  }

  public func visibleEntries(expanded: Set<Int>) -> [Entry] {
    var visible = Set<Int>()
    return entries.filter { entry in
      let isVisible = entry.parentID.map { visible.contains($0) && expanded.contains($0) } ?? true
      if isVisible { visible.insert(entry.id) }
      return isVisible
    }
  }

  /// The entry itself, or the collapsed ancestor that currently hides it.
  public func visibleID(for id: Int, expanded: Set<Int>) -> Int {
    ancestorIDs(of: id).last { !expanded.contains($0) } ?? id
  }

  /// Chapters only, plus the way down to the section being read.
  public func initialExpansion(readingEntryID: Int?) -> Set<Int> {
    var expanded = Set(readingEntryID.map(ancestorIDs) ?? [])
    // Some books put every chapter under a single title entry.
    let topLevel = entries.filter { $0.parentID == nil }
    if topLevel.count == 1, topLevel[0].hasChildren {
      expanded.insert(topLevel[0].id)
    }
    return expanded
  }
}
