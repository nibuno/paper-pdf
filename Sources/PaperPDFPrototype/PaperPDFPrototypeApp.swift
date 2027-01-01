import PaperPDFCore
import SwiftUI

struct OpenPDFActionKey: FocusedValueKey {
  typealias Value = () -> Void
}

struct RecentPDFCommandContext {
  var entries: [ResolvedRecentPDF]
  var open: (UUID) -> Void
  var clear: () -> Void
}

struct RecentPDFCommandContextKey: FocusedValueKey {
  typealias Value = RecentPDFCommandContext
}

struct ZoomCommandContext {
  var zoomIn: () -> Void
  var zoomOut: () -> Void
  var fitToView: () -> Void
}

struct ZoomCommandContextKey: FocusedValueKey {
  typealias Value = ZoomCommandContext
}

struct NavigatorCommandContext {
  var toggleOutline: () -> Void
  var showSearch: () -> Void
  var nextHit: () -> Void
  var previousHit: () -> Void
}

struct NavigatorCommandContextKey: FocusedValueKey {
  typealias Value = NavigatorCommandContext
}

struct HighlightSelectionActionKey: FocusedValueKey {
  typealias Value = () -> Void
}

extension FocusedValues {
  var highlightSelectionAction: (() -> Void)? {
    get { self[HighlightSelectionActionKey.self] }
    set { self[HighlightSelectionActionKey.self] = newValue }
  }

  var navigatorCommandContext: NavigatorCommandContext? {
    get { self[NavigatorCommandContextKey.self] }
    set { self[NavigatorCommandContextKey.self] = newValue }
  }

  var openPDFAction: (() -> Void)? {
    get { self[OpenPDFActionKey.self] }
    set { self[OpenPDFActionKey.self] = newValue }
  }

  var recentPDFCommandContext: RecentPDFCommandContext? {
    get { self[RecentPDFCommandContextKey.self] }
    set { self[RecentPDFCommandContextKey.self] = newValue }
  }

  var zoomCommandContext: ZoomCommandContext? {
    get { self[ZoomCommandContextKey.self] }
    set { self[ZoomCommandContextKey.self] = newValue }
  }
}

struct ReaderCommands: Commands {
  @FocusedValue(\.openPDFAction) private var openPDF
  @FocusedValue(\.recentPDFCommandContext) private var recentPDFs
  @FocusedValue(\.zoomCommandContext) private var zoom
  @FocusedValue(\.navigatorCommandContext) private var navigator
  @FocusedValue(\.highlightSelectionAction) private var highlightSelection
  @Binding var showsNotesPanel: Bool

  var body: some Commands {
    CommandGroup(replacing: .newItem) {
      Button("PDFを開く…") {
        openPDF?()
      }
      .keyboardShortcut("o", modifiers: [.command])
      .disabled(openPDF == nil)

      Menu("最近開いたPDF") {
        if let recentPDFs, !recentPDFs.entries.isEmpty {
          ForEach(recentPDFs.entries) { entry in
            Button(entry.displayName) {
              recentPDFs.open(entry.id)
            }
            .help(entry.pathHint)
          }
        } else {
          Button("履歴はありません") {}
            .disabled(true)
        }

        Divider()
        Button("履歴を消去") {
          recentPDFs?.clear()
        }
        .disabled(recentPDFs?.entries.isEmpty ?? true)
      }
    }

    CommandGroup(after: .textEditing) {
      Button("選択部分に蛍光ペンを引く") {
        highlightSelection?()
      }
      .keyboardShortcut("h", modifiers: [.command, .shift])
      .disabled(highlightSelection == nil)

      Button("PDF内を検索") {
        navigator?.showSearch()
      }
      .keyboardShortcut("f", modifiers: [.command])
      .disabled(navigator == nil)

      Button("次の検索結果") {
        navigator?.nextHit()
      }
      .keyboardShortcut("g", modifiers: [.command])
      .disabled(navigator == nil)

      Button("前の検索結果") {
        navigator?.previousHit()
      }
      .keyboardShortcut("g", modifiers: [.command, .shift])
      .disabled(navigator == nil)
    }

    CommandGroup(after: .sidebar) {
      Button("目次") {
        navigator?.toggleOutline()
      }
      .keyboardShortcut("t", modifiers: [.command, .option])
      .disabled(navigator == nil)

      Toggle("メモパネル", isOn: $showsNotesPanel)
        .keyboardShortcut("0", modifiers: [.command, .option])

      Divider()
      Button("拡大") {
        zoom?.zoomIn()
      }
      .keyboardShortcut("+", modifiers: [.command])
      .disabled(zoom == nil)

      Button("縮小") {
        zoom?.zoomOut()
      }
      .keyboardShortcut("-", modifiers: [.command])
      .disabled(zoom == nil)

      Button("画面に合わせる") {
        zoom?.fitToView()
      }
      .keyboardShortcut("0", modifiers: [.command])
      .disabled(zoom == nil)
    }
  }
}

@main
struct PaperPDFPrototypeApp: App {
  @AppStorage("showsNotesPanel") private var showsNotesPanel = true

  var body: some Scene {
    WindowGroup("Paper PDF Prototype") {
      ContentView(showsNotesPanel: $showsNotesPanel)
        .frame(minWidth: 980, minHeight: 680)
    }
    .defaultSize(width: 1220, height: 820)
    .commands {
      ReaderCommands(showsNotesPanel: $showsNotesPanel)
    }
  }
}
