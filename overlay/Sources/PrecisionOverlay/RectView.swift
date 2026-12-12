import AppKit

/// Everything about how the overlay looks.
@MainActor
enum OverlayStyle {
    static let borderColor = NSColor.black.withAlphaComponent(0.85)
    static let borderWidth: CGFloat = 3
    /// Length of each arm of the corner brackets drawn when the overlay is at rest.
    static let cornerLength: CGFloat = 24
    /// Frosted glass material used for the corner brackets at rest.
    static let cornerMaterial: NSVisualEffectView.Material = .hudWindow
    static let fillColor = NSColor.white.withAlphaComponent(0.0)
    /// How far the invisible grab zone reaches outside each corner tab; the mouse drags the rectangle from there.
    static let grabMargin: CGFloat = 16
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

/// A single L-shaped corner bracket, hosted in its own tiny click-through panel so nothing sits over the content at rest.
final class CornerView: NSVisualEffectView {
    private let corner: OverlayCorner
    private var maskedSize = NSSize.zero

    init(corner: OverlayCorner) {
        self.corner = corner
        super.init(frame: .zero)
        material = OverlayStyle.cornerMaterial
        blendingMode = .behindWindow
        state = .active
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        guard bounds.size != maskedSize else { return }
        maskedSize = bounds.size
        maskImage = makeMaskImage()
    }

    private func makeMaskImage() -> NSImage? {
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let corner = self.corner
        let width = OverlayStyle.borderWidth
        return NSImage(size: bounds.size, flipped: false) { rect in
            let half = width / 2
            let path = NSBezierPath()
            switch corner {
            case .bottomLeft:
                path.move(to: NSPoint(x: half, y: rect.maxY))
                path.line(to: NSPoint(x: half, y: half))
                path.line(to: NSPoint(x: rect.maxX, y: half))
            case .bottomRight:
                path.move(to: NSPoint(x: rect.minX, y: half))
                path.line(to: NSPoint(x: rect.maxX - half, y: half))
                path.line(to: NSPoint(x: rect.maxX - half, y: rect.maxY))
            case .topRight:
                path.move(to: NSPoint(x: rect.maxX - half, y: rect.minY))
                path.line(to: NSPoint(x: rect.maxX - half, y: rect.maxY - half))
                path.line(to: NSPoint(x: rect.minX, y: rect.maxY - half))
            case .topLeft:
                path.move(to: NSPoint(x: rect.maxX, y: rect.maxY - half))
                path.line(to: NSPoint(x: half, y: rect.maxY - half))
                path.line(to: NSPoint(x: half, y: rect.minY))
            }
            path.lineWidth = width
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
    }
}
