import AppKit
import PDFKit
import SwiftUI

/// The first page of a PDF, printed on the same paper as the reader, for the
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
    guard let page = document.page(at: 0) else { return nil }

    // Draw the page ourselves: PDFPage.thumbnail(of:for:) bypasses
    // PaperPage's drawing, so the cover would come out screen white.
    var pageSize = page.bounds(for: .cropBox).size
    if page.rotation % 180 != 0 {
      pageSize = CGSize(width: pageSize.height, height: pageSize.width)
    }
    guard pageSize.width > 0, pageSize.height > 0 else { return nil }
    let scale = pixelHeight / pageSize.height
    let width = Int((pageSize.width * scale).rounded())
    let height = Int(pixelHeight.rounded())
    guard let context = CGContext(
      data: nil,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
    ) else { return nil }

    context.setFillColor(.white)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.scaleBy(x: scale, y: scale)
    page.transform(context, for: .cropBox)
    page.draw(with: .cropBox, to: context)
    return context.makeImage()
  }
}
