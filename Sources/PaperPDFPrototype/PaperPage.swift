import AppKit
import PDFKit

/// Shared colours for the reading surface around and on the page.
enum PaperPalette {
  /// A warm dark desk instead of neutral grey, so the sheet reads as paper.
  static let desk = NSColor(calibratedRed: 0.175, green: 0.160, blue: 0.145, alpha: 1)
  /// Unbleached paper. Multiplied onto the PDF, so white becomes this colour.
  static let paper = CGColor(red: 0.965, green: 0.945, blue: 0.905, alpha: 1)
  /// Pure black ink is lifted to this warm dark grey to soften the contrast.
  static let ink = CGColor(red: 0.150, green: 0.135, blue: 0.120, alpha: 1)

  static let notesPanel = notesSurface(light: 0.82, dark: 0.04)
  static let notesEditor = notesSurface(light: 0.91, dark: 0.09)

  private static func notesSurface(light: CGFloat, dark: CGFloat) -> NSColor {
    NSColor(name: nil) { appearance in
      let fraction = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
      let paperColor = NSColor(cgColor: paper) ?? .white
      return desk.blended(withFraction: fraction, of: paperColor) ?? desk
    }
  }
}

/// A PDF page that is printed on paper rather than shown on a white screen.
///
/// The paper has to be blended into the page's own drawing: an overlay view
/// above PDFView cannot multiply with the PDF beneath it, so a tint there
/// would only wash over the text.
final class PaperPage: PDFPage {
  override func draw(with box: PDFDisplayBox, to context: CGContext) {
    super.draw(with: box, to: context)

    let pageBounds = bounds(for: box)
    context.saveGState()
    // PDFPage.draw applies the box origin and rotation to the PDF itself.
    // Map the paper overlay into that same space independently.
    context.concatenate(transform(for: box))
    context.clip(to: pageBounds)
    context.setBlendMode(.lighten)
    context.setFillColor(PaperPalette.ink)
    context.fill(pageBounds)
    context.setBlendMode(.multiply)
    context.setFillColor(PaperPalette.paper)
    context.fill(pageBounds)
    drawGrain(in: context, pageBounds: pageBounds)
    context.restoreGState()
  }

  private func drawGrain(in context: CGContext, pageBounds: CGRect) {
    // Draw one tile pixel per device pixel so the grain keeps its size at every
    // zoom level instead of growing with the page.
    let deviceTransform = context.userSpaceToDeviceSpaceTransform
    let deviceScale = hypot(deviceTransform.a, deviceTransform.b)
    guard deviceScale > 0 else { return }

    let tile = PaperGrain.image
    let tileSize = CGFloat(tile.width)
    // Shift the pattern per page so neighbouring pages do not match.
    let pageIndex = document?.index(for: self) ?? 0
    let offset = CGFloat((pageIndex * 97) % tile.width)

    context.saveGState()
    context.translateBy(x: pageBounds.minX, y: pageBounds.minY)
    context.scaleBy(x: 1 / deviceScale, y: 1 / deviceScale)
    context.translateBy(x: -offset, y: -offset)
    context.draw(tile, in: CGRect(x: 0, y: 0, width: tileSize, height: tileSize), byTiling: true)
    context.restoreGState()
  }
}

/// Draws a page on paper into an image. PDFKit's own thumbnails skip
/// `PaperPage`'s drawing, so they come out screen white.
enum PaperRenderer {
  static func image(of page: PDFPage, pixelHeight: CGFloat) -> CGImage? {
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
    // PDFPage.draw already handles the crop box and page rotation.
    page.draw(with: .cropBox, to: context)
    return context.makeImage()
  }
}

/// Makes every page of a document a `PaperPage`. PDFDocument keeps its delegate
/// weakly, so documents share this one instance.
final class PaperPageFactory: NSObject, PDFDocumentDelegate, Sendable {
  static let shared = PaperPageFactory()

  func classForPage() -> AnyClass {
    PaperPage.self
  }
}

/// A seamless grain tile: per-pixel grain plus a very weak cloudiness.
private enum PaperGrain {
  static let image: CGImage = makeImage(pixelSize: 256)

  private static func makeImage(pixelSize: Int) -> CGImage {
    var generator = SplitMix64(seed: 42)
    // A coarse lattice, interpolated, gives the cloudiness. It wraps so the
    // tile repeats without seams.
    let cell = 8
    let lattice = pixelSize / cell
    let low = (0..<(lattice * lattice)).map { _ in generator.unit() }
    var bytes = [UInt8](repeating: 0, count: pixelSize * pixelSize)
    for y in 0..<pixelSize {
      for x in 0..<pixelSize {
        let x0 = (x / cell) % lattice
        let y0 = (y / cell) % lattice
        let x1 = (x0 + 1) % lattice
        let y1 = (y0 + 1) % lattice
        let fx = Double(x % cell) / Double(cell)
        let fy = Double(y % cell) / Double(cell)
        let top = low[y0 * lattice + x0] * (1 - fx) + low[y0 * lattice + x1] * fx
        let bottom = low[y1 * lattice + x0] * (1 - fx) + low[y1 * lattice + x1] * fx
        let mottle = top * (1 - fy) + bottom * fy
        let value = 1 - generator.unit() * 0.035 - mottle * 0.012
        bytes[y * pixelSize + x] = UInt8(max(0, min(255, (value * 255).rounded())))
      }
    }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(
      width: pixelSize,
      height: pixelSize,
      bitsPerComponent: 8,
      bitsPerPixel: 8,
      bytesPerRow: pixelSize,
      space: CGColorSpaceCreateDeviceGray(),
      bitmapInfo: CGBitmapInfo(rawValue: 0),
      provider: provider,
      decode: nil,
      shouldInterpolate: false,
      intent: .defaultIntent
    )!
  }
}

private struct SplitMix64 {
  private var state: UInt64

  init(seed: UInt64) {
    state = seed
  }

  mutating func unit() -> Double {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    value ^= value >> 31
    return Double(value >> 11) / 9_007_199_254_740_992
  }
}
