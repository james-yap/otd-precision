import AppKit

/// Everything about how the overlay looks.
@MainActor
enum OverlayStyle {
    static let borderColor = NSColor.black.withAlphaComponent(0.85)
    static let borderWidth: CGFloat = 3
    /// Length of each arm of the corner brackets drawn when the overlay is at rest.
    static let cornerLength: CGFloat = 24
    static let fillColor = NSColor.white.withAlphaComponent(0.0)
    /// How far the invisible grab zone reaches outside each corner tab; the mouse drags the rectangle from there.
    static let grabMargin: CGFloat = 16
    /// How long the mouse must stay over a corner tab before the border highlights and accepts drags.
    static let hoverDelay: TimeInterval = 0.2
    /// Border while the rectangle can be dragged: the pointer is over a corner tab, or Hold to Drag is held over it.
    static let movableBorderColor = NSColor.controlAccentColor
    static let movableBorderWidth: CGFloat = 3
    /// Border while the rectangle is being dragged.
    static let draggingBorderColor = NSColor.systemOrange
    static let draggingBorderWidth: CGFloat = 5
    /// Keep the overlay out of screenshots and screen sharing.
    static let hiddenFromScreenCapture = false
}

/// The rectangle, drawn `OverlayStyle.grabMargin` inside the view so the grab band around it frames the border.
/// Normally driven by `OverlayController`'s event tap so the panel stays click-through to scrolling; the AppKit mouse
/// overrides serve as a fallback when Accessibility permission has not been granted.
final class RectView: NSView {
    /// The precision rectangle in screen coordinates.
    var rect = NSRect.zero
    /// The rectangle can be dragged: highlight the border.
    var movable = false {
        didSet { needsDisplay = true }
    }
    var isDragging: Bool { dragStart != nil }
    private let onDrag: (NSRect) -> Void
    private var dragStart: (mouse: NSPoint, rect: NSRect)? {
        didSet { if (dragStart == nil) != (oldValue == nil) { needsDisplay = true } }
    }

    init(onDrag: @escaping (NSRect) -> Void) {
        self.onDrag = onDrag
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func beginDrag(at mouse: NSPoint) {
        dragStart = (mouse, rect)
    }

    func continueDrag(to mouse: NSPoint) {
        guard let start = dragStart else { return }
        onDrag(start.rect.offsetBy(dx: mouse.x - start.mouse.x, dy: mouse.y - start.mouse.y))
    }

    func endDrag() {
        dragStart = nil
    }

    override func mouseDown(with event: NSEvent) {
        beginDrag(at: NSEvent.mouseLocation)
    }

    override func mouseDragged(with event: NSEvent) {
        continueDrag(to: NSEvent.mouseLocation)
    }

    override func mouseUp(with event: NSEvent) {
        endDrag()
    }

    override func draw(_ dirtyRect: NSRect) {
        let inner = bounds.insetBy(dx: OverlayStyle.grabMargin, dy: OverlayStyle.grabMargin)
        OverlayStyle.fillColor.setFill()
        inner.fill()
        let (width, color, fullBorder) =
            dragStart != nil ? (OverlayStyle.draggingBorderWidth, OverlayStyle.draggingBorderColor, true)
            : movable ? (OverlayStyle.movableBorderWidth, OverlayStyle.movableBorderColor, true)
            : (OverlayStyle.borderWidth, OverlayStyle.borderColor, false)
        let frame = inner.insetBy(dx: width / 2, dy: width / 2)
        let border = fullBorder ? NSBezierPath(rect: frame) : cornerBrackets(in: frame)
        border.lineWidth = width
        color.setStroke()
        border.stroke()
    }

    private func cornerBrackets(in rect: NSRect) -> NSBezierPath {
        let len = min(OverlayStyle.cornerLength, rect.width / 4, rect.height / 4)
        let path = NSBezierPath()
        // Bottom-left
        path.move(to: NSPoint(x: rect.minX, y: rect.minY + len))
        path.line(to: NSPoint(x: rect.minX, y: rect.minY))
        path.line(to: NSPoint(x: rect.minX + len, y: rect.minY))
        // Bottom-right
        path.move(to: NSPoint(x: rect.maxX - len, y: rect.minY))
        path.line(to: NSPoint(x: rect.maxX, y: rect.minY))
        path.line(to: NSPoint(x: rect.maxX, y: rect.minY + len))
        // Top-right
        path.move(to: NSPoint(x: rect.maxX, y: rect.maxY - len))
        path.line(to: NSPoint(x: rect.maxX, y: rect.maxY))
        path.line(to: NSPoint(x: rect.maxX - len, y: rect.maxY))
        // Top-left
        path.move(to: NSPoint(x: rect.minX + len, y: rect.maxY))
        path.line(to: NSPoint(x: rect.minX, y: rect.maxY))
        path.line(to: NSPoint(x: rect.minX, y: rect.maxY - len))
        return path
    }
}
