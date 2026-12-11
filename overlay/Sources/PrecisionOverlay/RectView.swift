import AppKit

/// Everything about how the overlay looks.
@MainActor
enum OverlayStyle {
    static let borderColor = NSColor.black.withAlphaComponent(0.75)
    static let borderWidth: CGFloat = 1
    static let fillColor = NSColor.white.withAlphaComponent(0.0)
    /// How far the invisible grab band reaches on each side of the border; the mouse drags the rectangle from there.
    static let grabMargin: CGFloat = 16
    /// Border while the rectangle can be dragged: the pointer is in the grab band, or Hold to Drag is held over it.
    static let movableBorderColor = NSColor.controlAccentColor
    static let movableBorderWidth: CGFloat = 3
    /// Border while the rectangle is being dragged.
    static let draggingBorderColor = NSColor.systemOrange
    static let draggingBorderWidth: CGFloat = 5
    /// Keep the overlay out of screenshots and screen sharing.
    static let hiddenFromScreenCapture = false
}

/// The rectangle, drawn `OverlayStyle.grabMargin` inside the view so the grab band around it takes the mouse.
/// It only receives mouse events while movable; dragging it moves the precision rectangle.
final class RectView: NSView {
    /// The precision rectangle in screen coordinates.
    var rect = NSRect.zero
    /// The rectangle can be dragged: highlight the border.
    var movable = false {
        didSet { needsDisplay = true }
    }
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

    override func mouseDown(with event: NSEvent) {
        dragStart = (NSEvent.mouseLocation, rect)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let mouse = NSEvent.mouseLocation
        onDrag(start.rect.offsetBy(dx: mouse.x - start.mouse.x, dy: mouse.y - start.mouse.y))
    }

    override func mouseUp(with event: NSEvent) {
        dragStart = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let inner = bounds.insetBy(dx: OverlayStyle.grabMargin, dy: OverlayStyle.grabMargin)
        OverlayStyle.fillColor.setFill()
        inner.fill()
        let (width, color) =
            dragStart != nil ? (OverlayStyle.draggingBorderWidth, OverlayStyle.draggingBorderColor)
            : movable ? (OverlayStyle.movableBorderWidth, OverlayStyle.movableBorderColor)
            : (OverlayStyle.borderWidth, OverlayStyle.borderColor)
        let border = NSBezierPath(rect: inner.insetBy(dx: width / 2, dy: width / 2))
        border.lineWidth = width
        color.setStroke()
        border.stroke()
    }
}
