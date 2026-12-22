import PDFKit
import PaperPDFCore
import SwiftUI

enum NavigatorTab: String, CaseIterable, Identifiable {
  case outline
  case search

  var id: Self { self }

  var label: String {
    switch self {
    case .outline: "目次"
    case .search: "検索"
    }
  }
}

extension DocumentOutline {
  init(_ document: PDFDocument) {
    self.init()
    guard let root = document.outlineRoot else { return }
    appendChildren(of: root, parentID: nil, in: document)
  }

  private mutating func appendChildren(
    of outline: PDFOutline,
    parentID: Int?,
    in document: PDFDocument
  ) {
    for index in 0..<outline.numberOfChildren {
      guard let child = outline.child(at: index) else { continue }
      let title = (child.label ?? "")
        .components(separatedBy: .whitespacesAndNewlines)
        .filter { !$0.isEmpty }
        .joined(separator: " ")
      let page = child.destination?.page ?? (child.action as? PDFActionGoTo)?.destination.page
      let pageIndex = page.map(document.index(for:)).flatMap { $0 == NSNotFound ? nil : $0 }
      let id = append(
        title: title.isEmpty ? "（無題）" : title,
        pageIndex: pageIndex,
        parentID: parentID
      )
      appendChildren(of: child, parentID: id, in: document)
    }
  }
}

struct OutlinePanel: View {
  let outline: DocumentOutline
  let currentPageIndex: Int
  let open: (DocumentOutline.Entry) -> Void

  @State private var expanded: Set<Int> = []
  /// The entry last clicked, which wins over others starting on the same page.
  @State private var openedID: Int?

  private var readingID: Int? {
    if let openedID, outline.entries[openedID].pageIndex == currentPageIndex {
      return openedID
    }
    return outline.entryID(readingPageAt: currentPageIndex)
  }

  var body: some View {
    Group {
      if outline.isEmpty {
        Text("このPDFには目次がありません")
          .foregroundStyle(.secondary)
          .padding(16)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        list
      }
    }
  }

  private var list: some View {
    let highlightedID = readingID.map { outline.visibleID(for: $0, expanded: expanded) }
    return ScrollViewReader { proxy in
      ScrollView(.vertical) {
        LazyVStack(alignment: .leading, spacing: 1) {
          ForEach(outline.visibleEntries(expanded: expanded)) { entry in
            row(entry, isReading: entry.id == highlightedID)
          }
        }
        .padding(8)
      }
      .onAppear {
        let readingID = readingID
        expanded = outline.initialExpansion(readingEntryID: readingID)
        guard let readingID else { return }
        // The rows revealed above only exist after the next layout.
        DispatchQueue.main.async {
          proxy.scrollTo(readingID, anchor: .center)
        }
      }
    }
  }

  private func row(_ entry: DocumentOutline.Entry, isReading: Bool) -> some View {
    let isExpanded = expanded.contains(entry.id)
    return HStack(alignment: .firstTextBaseline, spacing: 2) {
      Button {
        toggle(entry.id)
      } label: {
        Image(systemName: "chevron.right")
          .font(.system(size: 9, weight: .semibold))
          .foregroundStyle(.secondary)
          .rotationEffect(.degrees(isExpanded ? 90 : 0))
          .frame(width: 18, height: 18)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .opacity(entry.hasChildren ? 1 : 0)
      .disabled(!entry.hasChildren)
      .accessibilityHidden(!entry.hasChildren)
      .accessibilityLabel(isExpanded ? "\(entry.title)を閉じる" : "\(entry.title)を開く")

      Button {
        if entry.pageIndex == nil {
          toggle(entry.id)
        } else {
          openedID = entry.id
          open(entry)
        }
      } label: {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(entry.title)
            .fontWeight(entry.depth == 0 ? .medium : .regular)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
          Spacer(minLength: 0)
          if let pageIndex = entry.pageIndex {
            Text("\(pageIndex + 1)")
              .font(.caption)
              .monospacedDigit()
              .foregroundStyle(.secondary)
          }
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(isReading ? .isSelected : [])
      .help(entry.title)
    }
    .padding(.vertical, 4)
    .padding(.leading, CGFloat(entry.depth) * 12)
    .padding(.trailing, 8)
    .background(
      Color(nsColor: PaperPalette.notesEditor).opacity(isReading ? 1 : 0),
      in: RoundedRectangle(cornerRadius: 5)
    )
    .id(entry.id)
  }

  private func toggle(_ id: Int) {
    if expanded.remove(id) == nil {
      expanded.insert(id)
    }
  }
}

struct SearchPanel: View {
  @ObservedObject var search: DocumentSearch
  let isLocked: Bool
  let focusRequest: Int
  let close: () -> Void

  @FocusState private var isFieldFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      TextField("PDF内を検索", text: $search.query)
        .textFieldStyle(.roundedBorder)
        .focused($isFieldFocused)
        .onSubmit {
          search.selectNext()
          // Keep the field active, so Return keeps stepping through results.
          isFieldFocused = true
        }
        .onExitCommand(perform: close)
        .padding(.horizontal, 12)

      if let summary {
        HStack(spacing: 6) {
          Text(summary)
            .font(.caption)
            .foregroundStyle(.secondary)
          if search.isSearching {
            ProgressView()
              .controlSize(.mini)
          }
        }
        .padding(.horizontal, 12)
      }

      results
    }
    .onAppear { focusField() }
    .onChange(of: focusRequest) { focusField() }
  }

  private func focusField() {
    // The field has to be in the window before it can take focus.
    DispatchQueue.main.async { isFieldFocused = true }
  }

  private var summary: String? {
    if isLocked { return "ロックされているため検索できません" }
    if search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
    if search.reachedLimit { return "\(DocumentSearch.hitLimit)件以上" }
    if search.isSearching { return search.hits.isEmpty ? "検索中" : "\(search.hits.count)件" }
    if search.hasNoText { return "文字情報がないPDFのため検索できません" }
    return search.hits.isEmpty ? "見つかりませんでした" : "\(search.hits.count)件"
  }

  private var results: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        LazyVStack(alignment: .leading, spacing: 2) {
          ForEach(search.hits) { hit in
            row(hit)
          }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
      }
      .onChange(of: search.selectedHitID) { _, id in
        if let id { proxy.scrollTo(id) }
      }
    }
  }

  private func row(_ hit: SearchHit) -> some View {
    let isSelected = hit.id == search.selectedHitID
    return Button {
      search.select(hit, movesFocus: true)
    } label: {
      VStack(alignment: .leading, spacing: 2) {
        Text("\(hit.pageIndex + 1)ページ")
          .font(.caption)
          .foregroundStyle(.secondary)
        (Text(hit.match.before) + Text(hit.match.matched).bold() + Text(hit.match.after))
          .font(.callout)
          .lineLimit(2)
          .multilineTextAlignment(.leading)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 8)
      .padding(.vertical, 5)
      .background(
        Color(nsColor: PaperPalette.notesEditor).opacity(isSelected ? 1 : 0),
        in: RoundedRectangle(cornerRadius: 5)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .id(hit.id)
  }
}
