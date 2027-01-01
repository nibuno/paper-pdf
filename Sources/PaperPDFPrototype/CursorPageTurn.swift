import AppKit

enum CursorTurnSpeed: String, CaseIterable {
  case off, gentle, standard, fast

  var label: String {
    switch self {
    case .off: "オフ"
    case .gentle: "軽い動きで"
    case .standard: "標準"
    case .fast: "速い動きだけ"
    }
  }

  var pointsPerSecond: CGFloat {
    switch self {
    case .off: .infinity
    case .gentle: 300
    case .standard: 500
    case .fast: 950
    }
  }
}

/// Use the outside edges of the visible paper, including the desk beyond
/// them. Positions and speeds are in view points, independent of zoom.
struct CursorPageTurn {
  static let edgeWidth: CGFloat = 48
  static let rearmDistance: CGFloat = 96
  private var samples: [(point: CGPoint, time: TimeInterval)] = []
  private var latched: (edge: PaperEdge, x: CGFloat)?
  private var lastTurn = -TimeInterval.infinity

  mutating func cancel() {
    samples.removeAll(keepingCapacity: true)
    latched = nil
  }

  static func inBand(_ point: CGPoint, bounds: CGRect) -> Bool {
    bounds.contains(point) && abs(point.y - bounds.midY) <= bounds.height * 0.38
  }

  mutating func move(
    to point: CGPoint, at time: TimeInterval, in bounds: CGRect,
    paper: CGRect? = nil, speed: CursorTurnSpeed
  ) -> PaperEdge? {
    guard speed != .off, Self.inBand(point, bounds: bounds) else {
      cancel()
      return nil
    }
    // Keep following the stroke through a wide margin. Only an inward
    // return can unlock the next turn, even if the user pauses at the edge.
    if let lock = latched {
      let sign: CGFloat = lock.edge == .left ? 1 : -1
      let inward = (point.x - lock.x) * sign
      if inward < 0 { latched = (lock.edge, point.x) }
      guard inward >= Self.rearmDistance else { return nil }
      latched = nil
    }
    if let last = samples.last, time < last.time { cancel() }
    samples.removeAll { time - $0.time > 0.20 }
    samples.append((point, time))

    // Keep testing as the pointer accelerates through the edge region.
    let page = paper ?? bounds
    let side: PaperEdge = point.x < page.midX ? .left : .right
    let distance = side == .left ? point.x - page.minX : page.maxX - point.x
    guard distance <= min(Self.edgeWidth, page.width * 0.15) else { return nil }
    let sign: CGFloat = side == .left ? -1 : 1
    guard samples.contains(where: { sample in
      let dx = (point.x - sample.point.x) * sign
      let dt = time - sample.time
      return dt > 0 && dx >= 44 && dx > abs(point.y - sample.point.y) * 1.4
        && dx >= speed.pointsPerSecond * dt
    }) else { return nil }
    samples.removeAll(keepingCapacity: true)
    latched = (side, point.x)
    guard time - lastTurn >= 0.32 else { return nil }
    lastTurn = time
    return side
  }
}

/// A quiet edge cue that never intercepts a click or a pen stroke.
@MainActor
final class CursorTurnHint: NSView {
  private var side: PaperEdge = .left

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func show(at side: PaperEdge, paper: CGRect, in area: CGRect) {
    let x = side == .left ? max(area.minX + 4, paper.minX - 28)
      : min(area.maxX - 24, paper.maxX + 8)
    let target = CGRect(x: x, y: area.midY - 23, width: 20, height: 46)
    guard isHidden || self.side != side || frame != target else { return }
    self.side = side
    frame = target
    needsDisplay = true
    isHidden = false
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.black.withAlphaComponent(0.32).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
    let mark = NSBezierPath()
    let offset: CGFloat = side == .left ? 2.5 : -2.5
    mark.move(to: CGPoint(x: bounds.midX + offset, y: bounds.midY - 5))
    mark.line(to: CGPoint(x: bounds.midX - offset, y: bounds.midY))
    mark.line(to: CGPoint(x: bounds.midX + offset, y: bounds.midY + 5))
    mark.lineWidth = 1.8
    mark.lineCapStyle = .round
    mark.lineJoinStyle = .round
    NSColor.white.withAlphaComponent(0.88).setStroke()
    mark.stroke()
  }
}
