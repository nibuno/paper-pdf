import AppKit
import PDFKit
import SwiftUI

/// The cover of a PDF, printed on the same paper as the reader, for the
/// start screen. Falls back to a document icon when the file cannot be read,
/// for example while it is still in iCloud.
struct PDFCoverView: View {
  let url: URL
  let height: CGFloat

  @State private var cover: CGImage?
  @State private var didFail = false

  var body: some View {
    Group {
      if let cover {
        Image(decorative: cover, scale: 1)
          .resizable()
          .aspectRatio(contentMode: .fit)
          .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
      } else {
        Image(systemName: "doc.richtext")
          .font(.system(size: height * 0.32, weight: .light))
          .foregroundStyle(.secondary)
          .opacity(didFail ? 1 : 0)
      }
    }
    .frame(width: height * 0.78, height: height)
    .task(id: url) {
      // Render at screen resolution so the cover stays sharp on Retina.
      let scale = NSScreen.main?.backingScaleFactor ?? 2
      cover = await PDFCoverCache.shared.cover(for: url, pixelHeight: height * scale)
      didFail = cover == nil
    }
  }
}

@MainActor
private final class PDFCoverCache {
  static let shared = PDFCoverCache()

  private var covers: [String: CGImage] = [:]

  func cover(for url: URL, pixelHeight: CGFloat) async -> CGImage? {
    let key = "\(url.path)#\(Int(pixelHeight))"
    if let cover = covers[key] { return cover }
    let cover = await Task.detached(priority: .utility) {
      Self.render(url: url, pixelHeight: pixelHeight)
    }.value
    if let cover {
      covers[key] = cover
    }
    return cover
  }

  private nonisolated static func render(url: URL, pixelHeight: CGFloat) -> CGImage? {
    let hasAccess = url.startAccessingSecurityScopedResource()
    defer {
      if hasAccess {
        url.stopAccessingSecurityScopedResource()
      }
    }
    guard let document = PDFDocument(url: url), !document.isLocked else { return nil }
    document.delegate = PaperPageFactory.shared
    guard let page = PDFCover.page(of: document) else { return nil }
    return PaperRenderer.image(of: page, pixelHeight: pixelHeight)
  }
}

enum PDFCover {
  /// How far into the book to look for a page with something on it.
  private static let searchedPages = 10

  /// The first page that is not blank, since some books open with an empty
  /// one. Falls back to the first page.
  static func page(of document: PDFDocument) -> PDFPage? {
    for index in 0..<min(document.pageCount, searchedPages) {
      if let page = document.page(at: index),
        let image = PaperRenderer.image(of: page, pixelHeight: 200),
        !isBlank(image)
      {
        return page
      }
    }
    return document.page(at: 0)
  }

  /// Whether almost all of a page is bare paper. A faint watermark, such as
  /// the buyer's name, does not count as content.
  private static func isBlank(_ image: CGImage) -> Bool {
    guard let data = image.dataProvider?.data as Data?,
      let paper = PaperPalette.paper.components, paper.count >= 3
    else { return false }
    var marked = 0
    for y in 0..<image.height {
      for x in 0..<image.width {
        // PaperRenderer draws alpha first, then red, green and blue.
        let pixel = y * image.bytesPerRow + x * 4
        let isMarked = (0..<3).contains { channel in
          abs(CGFloat(data[pixel + 1 + channel]) / 255 - paper[channel]) > 0.25
        }
        if isMarked { marked += 1 }
      }
    }
    return Double(marked) < Double(image.width * image.height) * 0.002
  }
}
