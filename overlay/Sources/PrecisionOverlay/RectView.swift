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
