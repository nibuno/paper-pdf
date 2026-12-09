import Foundation

/// How much handling shows on a page. The paper itself is drawn on every page;
/// rereading only adds a faint thumb mark at the outer bottom corner.
public struct PageWearProfile: Equatable, Sendable {
  /// Visits at which the mark stops growing.
  public static let saturationVisits = 16
  public static let maximumHandlingAlpha = 0.22

  /// 0 for a page read once, rising smoothly to 1 at `saturationVisits`.
  public let handling: Double

  public init(visitCount: Int) {
    let visits = max(visitCount, 0)
    guard visits >= 2 else {
      handling = 0
      return
    }
    // Logarithmic so the first rereads are noticeable and later ones settle,
    // without the jumps between adjacent pages that discrete stages produced.
    let progress = log2(Double(visits)) / log2(Double(Self.saturationVisits))
    handling = min(progress, 1)
  }

  public var handlingAlpha: Double {
    handling * Self.maximumHandlingAlpha
  }
}
