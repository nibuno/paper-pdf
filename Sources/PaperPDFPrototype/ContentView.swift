import AppKit
import PaperPDFCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
  @Environment(\.undoManager) private var undoManager
  @StateObject private var model = ReaderModel()
  @Binding var showsNotesPanel: Bool
  @State private var notesTab = NotesTab.pageNote
  @AppStorage("navigatorTab") private var navigatorTab: NavigatorTab?
  @State private var lastNavigatorTab = NavigatorTab.outline
  @State private var searchFocusRequest = 0

  var body: some View {
    VStack(spacing: 0) {
      Group {
        if model.document == nil {
          emptyState
        } else {
          HSplitView {
            if let navigatorTab {
              navigatorPanel(navigatorTab)
                .frame(minWidth: 210, idealWidth: 260, maxWidth: 420)
            }
            // The rail stays while a PDF is open, even with no notes, so
            // adding the first note does not squeeze the pages sideways.
            HStack(spacing: 0) {
              PDFReaderView(model: model)
                // Narrower beside the navigator, so both panels fit the window.
                .frame(minWidth: navigatorTab == nil ? 548 : 400)
              stickyNoteRail
            }
            .frame(minWidth: navigatorTab == nil ? 620 : 472)
            if showsNotesPanel {
              notesPanel
                .frame(minWidth: 280, idealWidth: 330, maxWidth: 440)
            }
          }
        }
      }
      // Float the message over the page so showing it never resizes the reader.
      .overlay(alignment: .top) {
        if let message = model.statusMessage {
          statusBanner(message)
            .padding(.top, 10)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
      }
      .animation(.easeOut(duration: 0.2), value: model.statusMessage)
    }
    .navigationTitle(model.documentURL?.lastPathComponent ?? "Paper PDF Prototype")
    .navigationSubtitle(pageLabel)
    .toolbar { readerToolbar }
    .onOpenURL { model.handleOpenURL($0) }
    .onAppear { model.openCommandLineDocumentIfNeeded() }
    .focusedSceneValue(\.openPDFAction) {
      choosePDF()
    }
    .focusedSceneValue(\.recentPDFCommandContext, recentPDFCommandContext)
    .focusedSceneValue(\.zoomCommandContext, zoomCommandContext)
    .focusedSceneValue(\.highlightSelectionAction, highlightSelectionAction)
    .focusedSceneValue(\.navigatorCommandContext, navigatorCommandContext)
  }

  private var pageLabel: String {
    model.pageCount > 0 ? "\(model.currentPageIndex + 1) / \(model.pageCount)ページ" : ""
  }

  /// Reader controls live in the window toolbar, only while a PDF is open.
  @ToolbarContentBuilder
  private var readerToolbar: some ToolbarContent {
    if model.document != nil {
      // One icon only: the toolbar has no room to spare at the default width.
      ToolbarItem(placement: .navigation) {
        Button {
          showNavigator(navigatorTab == nil ? lastNavigatorTab : nil)
        } label: {
          Image(systemName: "sidebar.left")
        }
        .accessibilityLabel("目次と検索")
        .help("目次と検索")
      }

      ToolbarItemGroup(placement: .principal) {
        Picker("ツール", selection: $model.interactionMode) {
          ForEach(InteractionMode.allCases) { mode in
            // Names, not icons: several tool icons look alike at this size.
            Text(mode.rawValue)
              .tag(mode)
          }
        }
        .pickerStyle(.segmented)
        .labelsHidden()

        // A fixed slot, so switching tools does not shift the controls.
        toolColor
          .frame(width: 250, alignment: .leading)
      }

      ToolbarItemGroup(placement: .primaryAction) {
        Button {
          undoManager?.undo()
        } label: {
          Image(systemName: "arrow.uturn.backward")
        }
        .accessibilityLabel("取り消す")
        .help("1つ前の操作に戻ります（Command-Z）")

        Button {
          undoManager?.redo()
        } label: {
          Image(systemName: "arrow.uturn.forward")
        }
        .accessibilityLabel("やり直す")
        .help("取り消した操作を1つ先へ進めます（Shift-Command-Z）")

        layoutMenu

        zoomMenu

        Button {
          showsNotesPanel.toggle()
        } label: {
          Label("メモ", systemImage: "sidebar.right")
            .labelStyle(.titleAndIcon)
        }
        .accessibilityLabel(notesPanelAction)
        .help(notesPanelAction)
      }
    }
  }

  @ViewBuilder
  private var toolColor: some View {
    if model.interactionMode.allowsColorSelection {
      ColorPicker("色", selection: drawingColorBinding, supportsOpacity: false)
        .labelsHidden()
        .help("鉛筆とペンの色を選びます")
    } else if model.interactionMode == .highlighter {
      HStack(spacing: 10) {
        HStack(spacing: 6) {
          ForEach(HighlighterInk.allCases) { ink in
            highlighterSwatch(ink)
          }
        }
        Picker("引き方", selection: $model.highlighterFollowsText) {
          Text("手書き").tag(false)
          Text("文字に沿う").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .help("手で自由に引くか、選んだ文字に沿ってまっすぐ引くかを選びます")
      }
    } else {
      Color.clear
    }
  }

  private var notesPanelAction: String {
    showsNotesPanel ? "メモパネルを隠す" : "メモパネルを表示"
  }

  private var emptyState: some View {
    VStack(spacing: 18) {
      // The covers below show what this screen is for; the generic icon is
      // only needed before any PDF has been opened.
      if model.recentPDFs.isEmpty {
        Image(systemName: "book.pages")
          .font(.system(size: 42, weight: .light))
          .foregroundStyle(.secondary)
      }
      VStack(spacing: 6) {
        Text("読む本を選ぶ")
          .font(.title2)
        Text("線やメモは自動で保存されます。元のPDFファイルは変更しません。")
          .foregroundStyle(.secondary)
      }

      if let latest = model.recentPDFs.first {
        HStack(spacing: 22) {
          PDFCoverView(url: latest.url, height: 150)

          VStack(alignment: .leading, spacing: 14) {
            Text("前回の続き")
              .font(.caption)
              .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 4) {
              Text(latest.displayName)
                .font(.headline)
                .lineLimit(2)
              Text(recentPDFDetail(latest))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Button("これを読む") {
              model.openRecentPDF(id: latest.id)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityHint("前回開いていたPDFを開きます")
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
        .frame(maxWidth: 480)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.72))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

        if model.recentPDFs.count > 1 {
          VStack(alignment: .leading, spacing: 6) {
            Text("ほかの最近開いたPDF")
              .font(.caption)
              .foregroundStyle(.secondary)
              .padding(.horizontal, 8)

            ForEach(Array(model.recentPDFs.dropFirst())) { entry in
              recentPDFButton(entry)
            }
          }
          .frame(maxWidth: 480)
        }

        Button("別のPDFを選ぶ…") {
          choosePDF()
        }
      } else {
        Button("PDFを選ぶ") {
          choosePDF()
        }
        .controlSize(.large)
      }
    }
    .padding(28)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func recentPDFButton(_ entry: ResolvedRecentPDF) -> some View {
    Button {
      model.openRecentPDF(id: entry.id)
    } label: {
      HStack(spacing: 10) {
        PDFCoverView(url: entry.url, height: 44)
        VStack(alignment: .leading, spacing: 2) {
          Text(entry.displayName)
            .lineLimit(1)
          Text(recentPDFDetail(entry))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer(minLength: 8)
        Image(systemName: "chevron.right")
          .font(.caption)
          .foregroundStyle(.tertiary)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 7)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    .accessibilityLabel("最近開いたPDF、\(entry.displayName)、\(recentPDFDetail(entry))")
    .help("\(entry.displayName)を開く")
  }

  private var recentPDFCommandContext: RecentPDFCommandContext {
    let readerModel = model
    return RecentPDFCommandContext(
      entries: model.recentPDFs,
      open: { [weak readerModel] id in readerModel?.openRecentPDF(id: id) },
      clear: { [weak readerModel] in readerModel?.clearRecentPDFs() }
    )
  }

  private func recentPDFDetail(_ entry: ResolvedRecentPDF) -> String {
    let date = entry.lastOpenedAt.formatted(
      date: .abbreviated,
      time: .shortened
    )
    return "\(entry.pathHint) ・ \(date)"
  }

  private func choosePDF() {
    NSApplication.shared.activate(ignoringOtherApps: true)

    let panel = NSOpenPanel()
    panel.title = "技術書PDFを開く"
    panel.prompt = "開く"
    panel.allowedContentTypes = [.pdf]
    panel.allowsMultipleSelection = false
    panel.canChooseFiles = true
    panel.canChooseDirectories = false

    if panel.runModal() == .OK, let url = panel.url {
      model.openDocument(at: url)
    }
  }

  private var notesPanel: some View {
    VStack(alignment: .leading, spacing: 14) {
      Picker("表示する内容", selection: $notesTab) {
        ForEach(NotesTab.allCases) { tab in
          Text(tab.rawValue).tag(tab)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()

      switch notesTab {
      case .pageNote:
        pageNoteContent
      case .highlights:
        highlightsContent
      }
    }
    .padding(16)
    .background(Color(nsColor: PaperPalette.notesPanel))
  }

  @ViewBuilder
  private var pageNoteContent: some View {
    Text("\(model.currentPageIndex + 1)ページ目")
      .font(.headline)

    TextEditor(
      text: Binding(
        get: { model.noteText(for: model.currentPageIndex) },
        set: { model.setNoteText($0, for: model.currentPageIndex) }
      )
    )
    .font(.body)
    .scrollContentBackground(.hidden)
    .padding(8)
    .background(Color(nsColor: PaperPalette.notesEditor))
    .clipShape(RoundedRectangle(cornerRadius: 6))
    .overlay {
      RoundedRectangle(cornerRadius: 6)
        .stroke(Color(nsColor: .separatorColor))
    }
    .frame(minHeight: 130)

    Divider()

    stickyNotesSection

    if model.permissions.allowsCopying {
      selectionSection
    }

    Spacer(minLength: 0)
  }

  private var highlightsContent: some View {
    let highlights = model.textHighlights
    return VStack(alignment: .leading, spacing: 8) {
      Text("\(highlights.count)件")
        .font(.caption)
        .foregroundStyle(.secondary)

      if highlights.isEmpty {
        Text("蛍光ペンを「文字に沿う」にして文字を選ぶと、ここに並びます。")
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
      } else {
        ScrollView(.vertical) {
          LazyVStack(alignment: .leading, spacing: 4) {
            ForEach(highlights) { highlight in
              highlightRow(highlight)
            }
          }
        }
      }
    }
  }

  private func highlightRow(_ highlight: InkStroke) -> some View {
    let color = highlight.color ?? .highlighterYellow
    let isCurrentPage = highlight.pageIndex == model.currentPageIndex

    return Button {
      model.navigateToHighlight(highlight)
    } label: {
      HStack(alignment: .top, spacing: 8) {
        RoundedRectangle(cornerRadius: 1.5)
          .fill(Color(red: color.red, green: color.green, blue: color.blue))
          .frame(width: 4)
        VStack(alignment: .leading, spacing: 3) {
          Text("\(highlight.pageIndex + 1)ページ")
            .font(.caption)
            .foregroundStyle(.secondary)
          if let text = highlight.text {
            Text(text)
              .lineLimit(4)
              .multilineTextAlignment(.leading)
          } else {
            Text("このPDFはコピーできないため、文字は残していません")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        Spacer(minLength: 0)
      }
      .padding(8)
      .background(
        Color(nsColor: PaperPalette.notesEditor).opacity(isCurrentPage ? 1 : 0.45),
        in: RoundedRectangle(cornerRadius: 6)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .contextMenu {
      if highlight.text != nil {
        Button("ページメモに写す") {
          model.appendHighlightToPageNote(highlight)
        }
        Button("コピー") {
          model.copyHighlight(highlight)
        }
      }
    }
    .help("\(highlight.pageIndex + 1)ページへ移動")
  }

  private var selectionSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("選択テキスト")
        .font(.headline)

      if model.selectedText.isEmpty {
        Text("PDF本文をドラッグして、引用したい部分を選択してください。")
          .font(.caption)
          .foregroundStyle(.secondary)
      } else {
        Text(model.selectedText)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(4)
      }

      HStack {
        Button("コピー") {
          model.copySelection()
        }
        Button("選択部分をメモへ追加") {
          model.appendSelectionToCurrentNote()
        }
      }
      .disabled(model.selectedText.isEmpty)
    }
  }

  private var stickyNotesSection: some View {
    let notes = model.stickyNotes(for: model.currentPageIndex)
    let selected = model.selectedStickyNote.flatMap { note in
      note.pageIndex == model.currentPageIndex ? note : nil
    }

    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Label("付箋", systemImage: "note.text")
          .font(.headline)
        Spacer()
        Text("このページ: \(notes.count)枚")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      if notes.isEmpty {
        Text("ヘッダーの付箋ツールを選び、ページ上の残したい場所をクリックします。")
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        Picker(
          "編集する付箋",
          selection: Binding<UUID?>(
            get: { selected?.id },
            set: { model.selectStickyNote(id: $0) }
          )
        ) {
          Text("付箋を選択").tag(nil as UUID?)
          ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
            Text(stickyNoteLabel(note, number: index + 1))
              .tag(Optional(note.id))
          }
        }

        if selected != nil {
          TextEditor(
            text: Binding(
              get: { model.selectedStickyNote?.text ?? "" },
              set: { model.updateSelectedStickyNoteText($0) }
            )
          )
          .font(.body)
          .frame(height: 82)
          .scrollContentBackground(.hidden)
          .padding(6)
          .background(Color.yellow.opacity(0.18))
          .clipShape(RoundedRectangle(cornerRadius: 5))
          .overlay {
            RoundedRectangle(cornerRadius: 5)
              .stroke(Color.orange.opacity(0.55))
          }
          .disabled(!model.permissions.allowsCommenting)

          HStack {
            Text("500文字まで")
              .font(.caption2)
              .foregroundStyle(.secondary)
            Spacer()
            Button(role: .destructive) {
              model.deleteSelectedStickyNote(registeringWith: undoManager)
            } label: {
              Label("削除", systemImage: "trash")
            }
            .disabled(!model.permissions.allowsCommenting)
          }
        }
      }
    }
  }

  private var stickyNoteRail: some View {
    VStack(spacing: 0) {
      VStack(spacing: 2) {
        Image(systemName: "note.text")
          .font(.caption)
        Text("\(model.stickyNotes.count)")
          .font(.system(.caption2, design: .monospaced))
      }
      .foregroundStyle(.white.opacity(0.62))
      .padding(.vertical, 8)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("付箋一覧、\(model.stickyNotes.count)枚")

      ScrollView(.vertical) {
        LazyVStack(alignment: .leading, spacing: 6) {
          ForEach(Array(sortedStickyNotes.enumerated()), id: \.element.id) { index, note in
            stickyTab(for: note, number: index + 1)
          }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .scrollIndicators(.hidden)
    }
    .frame(width: 72)
    .background(Color(nsColor: PaperPalette.desk))
    .overlay(alignment: .leading) {
      Rectangle()
        .fill(Color.white.opacity(0.08))
        .frame(width: 1)
    }
  }

  private var sortedStickyNotes: [StickyNote] {
    model.stickyNotes.sorted { lhs, rhs in
      if lhs.pageIndex != rhs.pageIndex {
        return lhs.pageIndex < rhs.pageIndex
      }
      if lhs.position.y != rhs.position.y {
        // PDF coordinates grow upward; higher anchors come first on a page.
        return lhs.position.y > rhs.position.y
      }
      return lhs.createdAt < rhs.createdAt
    }
  }

  private func stickyTab(for note: StickyNote, number: Int) -> some View {
    let isSelected = note.id == model.selectedStickyNoteID
    let isCurrentPage = note.pageIndex == model.currentPageIndex
    let snippet = stickyTabSnippet(note, number: number)
    let tabWidth: CGFloat = isSelected ? 66 : (isCurrentPage ? 62 : 56)

    return Button {
      model.navigateToStickyNote(note)
    } label: {
      VStack(alignment: .leading, spacing: 1) {
        Text("p.\(note.pageIndex + 1)")
          .font(.system(size: 10, weight: .semibold, design: .monospaced))
        Text(snippet)
          .font(.system(size: 9))
          .lineLimit(1)
      }
      .foregroundStyle(Color.black.opacity(0.72))
      .padding(.horizontal, 7)
      .frame(width: tabWidth, height: isSelected ? 42 : 35, alignment: .leading)
      .background(stickyTabColor(isSelected: isSelected, isCurrentPage: isCurrentPage))
      .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
          .stroke(
            isSelected ? Color.orange.opacity(0.9) : Color.white.opacity(isCurrentPage ? 0.36 : 0),
            lineWidth: isSelected ? 2 : 1
          )
      }
    }
    .buttonStyle(.plain)
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityLabel("\(note.pageIndex + 1)ページの付箋、\(snippet)")
    .help("\(note.pageIndex + 1)ページへ移動: \(snippet)")
  }

  private func stickyTabSnippet(_ note: StickyNote, number: Int) -> String {
    let text = note.text
      .split(whereSeparator: \Character.isNewline)
      .map(String.init)
      .joined(separator: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? "付箋 \(number)" : String(text.prefix(16))
  }

  private func stickyTabColor(isSelected: Bool, isCurrentPage: Bool) -> Color {
    if isSelected {
      return Color(red: 1, green: 0.78, blue: 0.16)
    }
    if isCurrentPage {
      return Color(red: 1, green: 0.84, blue: 0.25).opacity(0.94)
    }
    return Color(red: 0.96, green: 0.76, blue: 0.22).opacity(0.78)
  }

  private func stickyNoteLabel(_ note: StickyNote, number: Int) -> String {
    let oneLine = note.text
      .split(whereSeparator: \Character.isNewline)
      .first
      .map(String.init)?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return oneLine.isEmpty ? "付箋 \(number)" : oneLine
  }

  private func highlighterSwatch(_ ink: HighlighterInk) -> some View {
    let isSelected = model.highlighterInk == ink
    return Button {
      model.highlighterInk = ink
    } label: {
      Circle()
        .fill(Color(red: ink.color.red, green: ink.color.green, blue: ink.color.blue))
        .overlay(Circle().strokeBorder(.black.opacity(0.25), lineWidth: 0.5))
        .frame(width: 14, height: 14)
        .padding(2)
        .overlay {
          Circle()
            .strokeBorder(Color.primary.opacity(isSelected ? 0.7 : 0), lineWidth: 1.5)
        }
    }
    .buttonStyle(.plain)
    .accessibilityLabel(ink.rawValue)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .help("蛍光ペンの色: \(ink.rawValue)")
  }

  private var drawingColorBinding: Binding<Color> {
    Binding(
      get: {
        Color(
          red: model.drawingColor.red,
          green: model.drawingColor.green,
          blue: model.drawingColor.blue
        )
      },
      set: { color in
        guard let rgb = NSColor(color).usingColorSpace(.deviceRGB) else { return }
        model.drawingColor = StrokeColor(
          red: Double(rgb.redComponent),
          green: Double(rgb.greenComponent),
          blue: Double(rgb.blueComponent)
        )
      }
    )
  }

  private func navigatorPanel(_ tab: NavigatorTab) -> some View {
    VStack(spacing: 0) {
      Picker("表示する内容", selection: Binding(get: { tab }, set: { showNavigator($0) })) {
        ForEach(NavigatorTab.allCases) { tab in
          Text(tab.label).tag(tab)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .padding([.horizontal, .top], 12)
      .padding(.bottom, 8)

      switch tab {
      case .outline:
        OutlinePanel(
          outline: model.outline,
          currentPageIndex: model.currentPageIndex,
          open: { model.navigateToOutlineEntry($0) }
        )
        // A new PDF starts from its own expansion and scroll position.
        .id(model.documentURL)
      case .search:
        SearchPanel(
          search: model.search,
          isLocked: model.permissions.isLocked,
          focusRequest: searchFocusRequest,
          close: { showNavigator(nil) }
        )
      }
    }
    .background(Color(nsColor: PaperPalette.notesPanel))
  }

  private func showNavigator(_ tab: NavigatorTab?) {
    navigatorTab = tab
    if let tab { lastNavigatorTab = tab }
    if tab == .search {
      searchFocusRequest += 1
    } else {
      model.search.clearSelection()
    }
  }

  private var navigatorCommandContext: NavigatorCommandContext? {
    guard model.document != nil else { return nil }
    return NavigatorCommandContext(
      toggleOutline: { showNavigator(navigatorTab == .outline ? nil : .outline) },
      showSearch: { showNavigator(.search) },
      nextHit: { model.search.selectNext() },
      previousHit: { model.search.selectPrevious() }
    )
  }

  private var highlightSelectionAction: (() -> Void)? {
    guard model.document != nil else { return nil }
    return { model.highlightSelection() }
  }

  private var zoomCommandContext: ZoomCommandContext? {
    guard model.document != nil else { return nil }
    return ZoomCommandContext(
      zoomIn: { model.zoomIn() },
      zoomOut: { model.zoomOut() },
      fitToView: { model.fitToView() }
    )
  }

  private var layoutMenu: some View {
    Menu {
      Picker("表示", selection: $model.readingLayout) {
        ForEach(ReadingLayout.allCases) { layout in
          Text(layout.label).tag(layout)
        }
      }
      .pickerStyle(.inline)
      .labelsHidden()
      Divider()
      Toggle(
        "右綴じ（縦書きの本）",
        isOn: Binding(
          get: { model.bindsOnRight },
          set: { model.setBindsOnRight($0) }
        )
      )
      Divider()
      Menu("カーソルでめくる") {
        Text(model.bindsOnRight ? "左端で進む・右端で戻る" : "右端で進む・左端で戻る")
        Text("紙の端から余白へ、横に振ります")
        Divider()
        Picker("カーソルの速さ", selection: $model.cursorTurnSpeed) {
          ForEach(CursorTurnSpeed.allCases, id: \.self) { speed in
            Text(speed.label).tag(speed)
          }
        }
        .labelsHidden()
        .pickerStyle(.inline)
      }
    } label: {
      Text(model.readingLayout.label)
    }
    .fixedSize()
    .accessibilityLabel("表示、\(model.readingLayout.label)")
    .help("表示形式、本の綴じ方、カーソルでのページ送りを設定します")
  }

  private var zoomMenu: some View {
    Menu {
      Button("拡大（Command-+）") {
        model.zoomIn()
      }
      Button("縮小（Command--）") {
        model.zoomOut()
      }
      Divider()
      Button("画面に合わせる（Command-0）") {
        model.fitToView()
      }
      Button("実寸（100%）") {
        model.setZoomScale(1)
      }
      Divider()
      ForEach([0.5, 0.75, 1.25, 1.5, 2.0], id: \.self) { scale in
        Button("\(Int(scale * 100))%") {
          model.setZoomScale(scale)
        }
      }
    } label: {
      Text("\(Int((model.zoomScaleFactor * 100).rounded()))%")
        .font(.system(.body, design: .monospaced))
    }
    .fixedSize()
    .help("倍率を選びます")
  }

  private func statusBanner(_ message: String) -> some View {
    Text(message)
      .font(.callout)
      .lineLimit(2)
      .padding(.horizontal, 14)
      .padding(.vertical, 7)
      .background(.regularMaterial, in: Capsule())
      .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
      .onTapGesture { model.dismissStatusMessage() }
      .help("クリックで閉じます")
  }
}

private enum NotesTab: String, CaseIterable, Identifiable {
  case pageNote = "ページメモ"
  case highlights = "線を引いたところ"

  var id: Self { self }
}
