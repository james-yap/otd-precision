import AppKit

/// Everything about how the overlay looks.
@MainActor
enum OverlayStyle {
    /// Dual-tone corner bracket colors: light outer line + dark inner line so the corners stay visible on any background.
    static let cornerOuterColor = NSColor.white.withAlphaComponent(0.9)
    static let cornerInnerColor = NSColor.black.withAlphaComponent(0.85)
    /// Width of each stroke in the dual-tone corner bracket (total thickness is `2 * cornerStrokeWidth`).
    static let cornerStrokeWidth: CGFloat = 1
    /// Length of each arm of the corner brackets drawn when the overlay is at rest.
    static let cornerLength: CGFloat = 24
    static let fillColor = NSColor.white.withAlphaComponent(0.0)
    /// Border while the rectangle can be dragged: the pointer is over a corner tab, or Hold to Drag is held over it.
    static let movableBorderColor = NSColor.controlAccentColor
    static let movableBorderWidth: CGFloat = 3
    /// Border while the rectangle is being dragged.
    static let draggingBorderColor = NSColor.systemOrange
    static let draggingBorderWidth: CGFloat = 5
    /// Soft edge spotlight that illuminates approaching borders when the pen nears the boundary.
    static let spotlightColor = NSColor.controlAccentColor
    /// Pen distance from an edge where the spotlight begins to illuminate (capped to 35% of the shorter side).
    static let spotlightThreshold: CGFloat = 96
    /// Radius of the radial spotlight falloff along the edge (scaled proportionally when threshold is capped).
    static let spotlightRadius: CGFloat = 128
    /// Inward depth of the soft edge wash.
    static let spotlightDepth: CGFloat = 22
    /// Width of the crisp illuminated line along the exact boundary.
    static let spotlightLineWidth: CGFloat = 2
    static let spotlightLineAlpha: CGFloat = 0.85
    static let spotlightWashAlpha: CGFloat = 0.24
    /// Seconds of pen stillness (with tip lifted) before the spotlight fades out.
    static let spotlightIdleDelay: TimeInterval = 1.2
    /// Exponential smoothing time constants (seconds) for spotlight fade-in, fade-out, and position tracking.
    static let spotlightFadeInTau: TimeInterval = 0.07
    static let spotlightFadeOutTau: TimeInterval = 0.20
    static let spotlightPositionTau: TimeInterval = 0.05
    /// Keep the overlay out of screenshots and screen sharing.
    static let hiddenFromScreenCapture = false
}

/// The precision rectangle shown while movable or being dragged.
final class RectView: NSView {
    /// The precision rectangle in screen coordinates.
    var rect = NSRect.zero
    var isDragging: Bool { dragStart != nil }
    private let onDrag: (NSPoint) -> Void
    private let onDragEnd: () -> Void
    private let onPointerMoved: () -> Void
    private var dragStart: (mouse: NSPoint, center: NSPoint)? {
        didSet { if (dragStart == nil) != (oldValue == nil) { needsDisplay = true } }
    }

    init(
        onDrag: @escaping (NSPoint) -> Void,
        onDragEnd: @escaping () -> Void,
        onPointerMoved: @escaping () -> Void
    ) {
        self.onDrag = onDrag
        self.onDragEnd = onDragEnd
        self.onPointerMoved = onPointerMoved
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    func endDrag() {
        dragStart = nil
    }

    override func mouseMoved(with event: NSEvent) {
        onPointerMoved()
    }

    override func mouseExited(with event: NSEvent) {
        onPointerMoved()
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = (NSEvent.mouseLocation, rect.center)
    }

    override func mouseDragged(with event: NSEvent) {
        // OTD sends the pen's drag center separately from its mapped cursor.
        guard !event.isPen, let start = dragStart else { return }
        let mouse = NSEvent.mouseLocation
        onDrag(NSPoint(x: start.center.x + mouse.x - start.mouse.x, y: start.center.y + mouse.y - start.mouse.y))
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragStart = nil
        onDragEnd()
    }

    override func draw(_ dirtyRect: NSRect) {
        OverlayStyle.fillColor.setFill()
        bounds.fill()
        let (width, color) = dragStart != nil
            ? (OverlayStyle.draggingBorderWidth, OverlayStyle.draggingBorderColor)
            : (OverlayStyle.movableBorderWidth, OverlayStyle.movableBorderColor)
        let border = NSBezierPath(rect: bounds.insetBy(dx: width / 2, dy: width / 2))
        border.lineWidth = width
        color.setStroke()
        border.stroke()
    }
}

/// Which corner of the precision rectangle a `CornerView` draws.
enum OverlayCorner: CaseIterable {
    case bottomLeft, bottomRight, topRight, topLeft

    @MainActor func frame(in rect: NSRect) -> NSRect {
        let len = min(OverlayStyle.cornerLength, rect.width / 4, rect.height / 4)
        switch self {
        case .bottomLeft: return NSRect(x: rect.minX, y: rect.minY, width: len, height: len)
        case .bottomRight: return NSRect(x: rect.maxX - len, y: rect.minY, width: len, height: len)
        case .topRight: return NSRect(x: rect.maxX - len, y: rect.maxY - len, width: len, height: len)
        case .topLeft: return NSRect(x: rect.minX, y: rect.maxY - len, width: len, height: len)
        }
    }
}

/// A single dual-tone L-shaped corner bracket, hosted in its own tiny click-through panel at rest.
final class CornerView: NSView {
    private let corner: OverlayCorner

    init(corner: OverlayCorner) {
        self.corner = corner
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        let w = OverlayStyle.cornerStrokeWidth
        strokeBracket(inset: w / 2, width: w, color: OverlayStyle.cornerOuterColor)
        strokeBracket(inset: w * 1.5, width: w, color: OverlayStyle.cornerInnerColor)
    }

    private func strokeBracket(inset: CGFloat, width: CGFloat, color: NSColor) {
        let path = NSBezierPath()
        switch corner {
        case .bottomLeft:
            path.move(to: NSPoint(x: inset, y: bounds.maxY))
            path.line(to: NSPoint(x: inset, y: inset))
            path.line(to: NSPoint(x: bounds.maxX, y: inset))
        case .bottomRight:
            path.move(to: NSPoint(x: bounds.minX, y: inset))
            path.line(to: NSPoint(x: bounds.maxX - inset, y: inset))
            path.line(to: NSPoint(x: bounds.maxX - inset, y: bounds.maxY))
        case .topRight:
            path.move(to: NSPoint(x: bounds.maxX - inset, y: bounds.minY))
            path.line(to: NSPoint(x: bounds.maxX - inset, y: bounds.maxY - inset))
            path.line(to: NSPoint(x: bounds.minX, y: bounds.maxY - inset))
        case .topLeft:
            path.move(to: NSPoint(x: bounds.maxX, y: bounds.maxY - inset))
            path.line(to: NSPoint(x: inset, y: bounds.maxY - inset))
            path.line(to: NSPoint(x: inset, y: bounds.minY))
        }
        path.lineWidth = width
        color.setStroke()
        path.stroke()
    }
}

/// Which edge of the precision rectangle an `EdgeSpotlightView` illuminates.
enum OverlayEdge: CaseIterable {
    case left, right, bottom, top

    @MainActor func frame(in rect: NSRect) -> NSRect {
        let depth = min(OverlayStyle.spotlightDepth, rect.width / 4, rect.height / 4)
        switch self {
        case .left: return NSRect(x: rect.minX, y: rect.minY, width: depth, height: rect.height)
        case .right: return NSRect(x: rect.maxX - depth, y: rect.minY, width: depth, height: rect.height)
        case .bottom: return NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: depth)
        case .top: return NSRect(x: rect.minX, y: rect.maxY - depth, width: rect.width, height: depth)
        }
    }

    /// Whether a spotlight disc centered at `center` with `radius` reaches this edge strip.
    @MainActor func intersects(center: NSPoint, radius: CGFloat, in rect: NSRect) -> Bool {
        let f = frame(in: rect)
        let dx = center.x - min(max(center.x, f.minX), f.maxX)
        let dy = center.y - min(max(center.y, f.minY), f.maxY)
        return dx * dx + dy * dy < radius * radius
    }
}

/// Click-through edge strip that renders a soft inward wash and crisp boundary filament
/// masked by a radial spotlight centered on the pen. Each edge is clipped to a 45° mitered
/// trapezoid so adjacent edges meet seamlessly at corners with no overlap.
final class EdgeSpotlightView: NSView {
    private let edge: OverlayEdge
    private var localCenter = NSPoint.zero
    private var radius: CGFloat = 0
    private var envelope: CGFloat = 0

    init(edge: OverlayEdge) {
        self.edge = edge
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(localCenter: NSPoint, radius: CGFloat, envelope: CGFloat) {
        self.localCenter = localCenter
        self.radius = radius
        self.envelope = envelope
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard envelope > 0.001, radius > 0, bounds.width > 0, bounds.height > 0,
              let ctx = NSGraphicsContext.current?.cgContext
        else { return }

        let baseColor = OverlayStyle.spotlightColor.usingColorSpace(.sRGB) ?? OverlayStyle.spotlightColor
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)

        // Clip to a 45° mitered trapezoid so orthogonal edge panels never double-draw at corners.
        ctx.addPath(miterPath())
        ctx.clip()

        // 1. Soft inward wash decaying quadratically from the edge inward.
        let washMax = OverlayStyle.spotlightWashAlpha * envelope
        let washLocations: [CGFloat] = [0.0, 0.25, 0.50, 0.75, 1.0]
        let washColors = washLocations.map { t -> CGColor in
            let falloff = (1 - t) * (1 - t)
            return baseColor.withAlphaComponent(washMax * falloff).cgColor
        } as CFArray
        if let washGradient = CGGradient(colorsSpace: colorSpace, colors: washColors, locations: washLocations) {
            let (start, end) = inwardGradientEndpoints()
            ctx.drawLinearGradient(washGradient, start: start, end: end, options: [])
        }

        // 2. Crisp illuminated filament right along the precision boundary.
        ctx.setBlendMode(.copy)
        ctx.setFillColor(baseColor.withAlphaComponent(OverlayStyle.spotlightLineAlpha * envelope).cgColor)
        ctx.fill(filamentRect())

        // 3. Radial spotlight mask centered on the smoothed pen position (same screen-space gradient
        //    across adjacent edges, so corners blend seamlessly).
        ctx.setBlendMode(.destinationIn)
        let maskLocations: [CGFloat] = [0.0, 0.25, 0.50, 0.75, 1.0]
        let maskColors = maskLocations.map { t -> CGColor in
            let k = 1 - t * t
            return NSColor.white.withAlphaComponent(k * k).cgColor
        } as CFArray
        if let maskGradient = CGGradient(colorsSpace: colorSpace, colors: maskColors, locations: maskLocations) {
            ctx.drawRadialGradient(
                maskGradient,
                startCenter: localCenter,
                startRadius: 0,
                endCenter: localCenter,
                endRadius: radius,
                options: [.drawsAfterEndLocation]
            )
        }

        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    private func miterPath() -> CGPath {
        let path = CGMutablePath()
        let w = bounds.width
        let h = bounds.height
        switch edge {
        case .left:
            let d = min(w, h / 2)
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: d, y: d))
            path.addLine(to: CGPoint(x: d, y: h - d))
            path.addLine(to: CGPoint(x: 0, y: h))
        case .right:
            let d = min(w, h / 2)
            path.move(to: CGPoint(x: w, y: 0))
            path.addLine(to: CGPoint(x: w, y: h))
            path.addLine(to: CGPoint(x: w - d, y: h - d))
            path.addLine(to: CGPoint(x: w - d, y: d))
        case .bottom:
            let d = min(h, w / 2)
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: w, y: 0))
            path.addLine(to: CGPoint(x: w - d, y: d))
            path.addLine(to: CGPoint(x: d, y: d))
        case .top:
            let d = min(h, w / 2)
            path.move(to: CGPoint(x: 0, y: h))
            path.addLine(to: CGPoint(x: d, y: h - d))
            path.addLine(to: CGPoint(x: w - d, y: h - d))
            path.addLine(to: CGPoint(x: w, y: h))
        }
        path.closeSubpath()
        return path
    }

    private func inwardGradientEndpoints() -> (CGPoint, CGPoint) {
        switch edge {
        case .left: return (CGPoint(x: 0, y: 0), CGPoint(x: bounds.width, y: 0))
        case .right: return (CGPoint(x: bounds.width, y: 0), CGPoint(x: 0, y: 0))
        case .bottom: return (CGPoint(x: 0, y: 0), CGPoint(x: 0, y: bounds.height))
        case .top: return (CGPoint(x: 0, y: bounds.height), CGPoint(x: 0, y: 0))
        }
    }

    private func filamentRect() -> CGRect {
        let lw = min(OverlayStyle.spotlightLineWidth, bounds.width, bounds.height)
        switch edge {
        case .left: return CGRect(x: 0, y: 0, width: lw, height: bounds.height)
        case .right: return CGRect(x: bounds.width - lw, y: 0, width: lw, height: bounds.height)
        case .bottom: return CGRect(x: 0, y: 0, width: bounds.width, height: lw)
        case .top: return CGRect(x: 0, y: bounds.height - lw, width: bounds.width, height: lw)
        }
    }
}
