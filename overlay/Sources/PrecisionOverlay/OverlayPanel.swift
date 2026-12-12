import AppKit

/// Borderless, always-on-top, click-through panel that never takes focus from the app you are working in.
final class OverlayPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isFloatingPanel = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true
        acceptsMouseMovedEvents = false
        disableCursorRects()
        sharingType = OverlayStyle.hiddenFromScreenCapture ? .none : .readOnly
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The precision rectangle. At rest, only 4 tiny corner panels are on screen so nothing sits over the underlying
/// app's content. Hovering a corner tab with the mouse (or holding Hold to Drag anywhere inside) reveals the full
/// rectangle panel so it can be dragged.
@MainActor
final class OverlayController {
    private let fullPanel = OverlayPanel()
    private let cornerPanels: [(corner: OverlayCorner, panel: OverlayPanel)]
    private var rectView: RectView!
    private var visible = false
    private var movable = false
    /// The pointer last moved with the pen rather than the mouse.
    private var penIsPointer = false

    /// The plugin's Hold to Drag binding is held.
    var dragHeld = false {
        didSet { updateMovable() }
    }

    init(onDrag: @escaping (NSRect) -> Void) {
        cornerPanels = OverlayCorner.allCases.map { corner in
            let panel = OverlayPanel()
            panel.contentView = CornerView(corner: corner)
            return (corner, panel)
        }
        rectView = RectView(
            onDrag: onDrag,
            onDragEnd: { [weak self] in self?.updateMovable(ignoreButtons: true) },
            onPointerMoved: { [weak self] in self?.updateMovable() }
        )
        fullPanel.contentView = rectView
        fullPanel.acceptsMouseMovedEvents = true

        // OTD marks the pen's mouse events as tablet events.
        let events: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .leftMouseUp,
        ]
        let track: (NSEvent) -> Void = { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                if event.type != .leftMouseUp {
                    self.penIsPointer = event.subtype == .tabletPoint || event.subtype == .tabletProximity
                }
                self.updateMovable(ignoreButtons: event.type == .leftMouseUp)
            }
        }
        NSEvent.addGlobalMonitorForEvents(matching: events, handler: track)
        NSEvent.addLocalMonitorForEvents(matching: events) { track($0); return $0 }
    }

    /// Only the mouse can use the corner tabs: in precision mode the pen is mapped inside the rectangle, so grabbing
    /// corners would keep it from drawing near them, and dragging with it would move the rectangle under the pen and
    /// run away. The pen drags with Hold to Drag, which maps it to the whole display.
    private func updateMovable(ignoreButtons: Bool = false) {
        guard visible, !rectView.isDragging else { return }
        guard ignoreButtons || NSEvent.pressedMouseButtons == 0 else { return }
        setMovable(canGrab(at: NSEvent.mouseLocation, isPen: penIsPointer))
    }

    private func canGrab(at mouse: NSPoint, isPen: Bool) -> Bool {
        guard rectView.rect.contains(mouse) else { return false }
        if dragHeld { return true }
        return !isPen && inCornerTab(mouse)
    }

    private func inCornerTab(_ point: NSPoint) -> Bool {
        let r = rectView.rect
        let len = min(OverlayStyle.cornerLength, r.width / 4, r.height / 4)
        return (point.x <= r.minX + len || point.x >= r.maxX - len)
            && (point.y <= r.minY + len || point.y >= r.maxY - len)
    }

    private func setMovable(_ movable: Bool) {
        guard movable != self.movable else { return }
        self.movable = movable
        fullPanel.ignoresMouseEvents = !movable
        syncPanels()
    }

    private func syncPanels() {
        guard visible else { return }
        if movable || rectView.isDragging {
            fullPanel.orderFrontRegardless()
            for item in cornerPanels { item.panel.orderOut(nil) }
        } else {
            for item in cornerPanels { item.panel.orderFrontRegardless() }
            fullPanel.orderOut(nil)
        }
    }

    func show(_ rect: NSRect, visible: Bool) {
        self.visible = visible
        guard visible else {
            rectView.endDrag()
            setMovable(false)
            fullPanel.orderOut(nil)
            for item in cornerPanels { item.panel.orderOut(nil) }
            return
        }
        rectView.rect = rect
        fullPanel.setFrame(rect, display: true)
        for item in cornerPanels {
            item.panel.setFrame(item.corner.frame(in: rect), display: true)
        }
        updateMovable()
        syncPanels()
    }
}
