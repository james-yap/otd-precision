import AppKit

/// Everything about how the overlay looks.
@MainActor
enum OverlayStyle {
    static let borderColor = NSColor.black.withAlphaComponent(0.75)
    static let borderWidth: CGFloat = 1
    static let fillColor = NSColor.white.withAlphaComponent(0.0)
    static let label = "Precision mode"
    static let labelFont = NSFont.systemFont(ofSize: 11)
    static let labelColor = NSColor.black
    static let tabColor = NSColor.white
    static let tabPadding = NSSize(width: 6, height: 2)
    /// Keep the overlay out of screenshots and screen sharing.
    static let hiddenFromScreenCapture = false
}

/// Drags the precision rectangle with the mouse.
class DragView: NSView {
    var rect = NSRect.zero
    private let onDrag: (NSRect) -> Void
    private var dragStart: (mouse: NSPoint, rect: NSRect)?

    init(onDrag: @escaping (NSRect) -> Void) {
        self.onDrag = onDrag
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        dragStart = (NSEvent.mouseLocation, rect)
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let mouse = NSEvent.mouseLocation
        onDrag(start.rect.offsetBy(dx: mouse.x - start.mouse.x, dy: mouse.y - start.mouse.y))
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragStart = nil
        NSCursor.pop()
    }
}

/// The rectangle itself; it only receives mouse events while Command is held, so Cmd-drag moves it.
final class RectView: DragView {
    override func draw(_ dirtyRect: NSRect) {
        OverlayStyle.fillColor.setFill()
        bounds.fill()
        let border = NSBezierPath(rect: bounds.insetBy(dx: OverlayStyle.borderWidth / 2, dy: OverlayStyle.borderWidth / 2))
        border.lineWidth = OverlayStyle.borderWidth
        OverlayStyle.borderColor.setStroke()
        border.stroke()
    }
}

/// The label tab; dragging it moves the precision rectangle.
final class TabView: DragView {
    private static let attributes: [NSAttributedString.Key: Any] = [
        .font: OverlayStyle.labelFont, .foregroundColor: OverlayStyle.labelColor,
    ]

    override var fittingSize: NSSize {
        let text = (OverlayStyle.label as NSString).size(withAttributes: Self.attributes)
        return NSSize(
            width: ceil(text.width) + OverlayStyle.tabPadding.width * 2,
            height: ceil(text.height) + OverlayStyle.tabPadding.height * 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        OverlayStyle.tabColor.setFill()
        bounds.fill()
        OverlayStyle.borderColor.setStroke()
        let border = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = OverlayStyle.borderWidth
        border.stroke()
        (OverlayStyle.label as NSString).draw(
            at: NSPoint(x: OverlayStyle.tabPadding.width, y: OverlayStyle.tabPadding.height),
            withAttributes: Self.attributes)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
}
