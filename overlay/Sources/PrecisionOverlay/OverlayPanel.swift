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
        sharingType = OverlayStyle.hiddenFromScreenCapture ? .none : .readOnly
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The rectangle. It passes clicks through except in an invisible grab band straddling its border, which the mouse
/// (not the pen) can drag it by, or anywhere in it while the Hold to Drag binding is held.
@MainActor
final class OverlayController {
    private let panel = OverlayPanel()
    private let rectView: RectView
    private var pointerPoll: Timer?
    /// The pointer last moved with the pen rather than the mouse.
    private var penIsPointer = false

    /// The plugin's Hold to Drag binding is held.
    var dragHeld = false {
        didSet { updateMovable() }
    }

    init(onDrag: @escaping (NSRect) -> Void) {
        rectView = RectView(onDrag: onDrag)
        panel.contentView = rectView

        // OTD marks the pen's mouse events as tablet events.
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        let track: (NSEvent) -> Void = { [weak self] event in
            MainActor.assumeIsolated {
                self?.penIsPointer = event.subtype == .tabletPoint || event.subtype == .tabletProximity
            }
        }
        NSEvent.addGlobalMonitorForEvents(matching: moves, handler: track)
        NSEvent.addLocalMonitorForEvents(matching: moves) { track($0); return $0 }
    }

    /// The click-through panel gets no mouse-moved events, so poll the pointer instead.
    /// The rectangle stays movable until the mouse is released so a drag survives letting go of the binding or
    /// outrunning the rectangle.
    private func setPointerPolling(_ on: Bool) {
        guard on != (pointerPoll != nil) else { return }
        pointerPoll?.invalidate()
        pointerPoll = nil
        setMovable(false)
        guard on else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMovable() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pointerPoll = timer
    }

    /// Only the mouse can use the grab band: in precision mode the pen is mapped inside the rectangle, so the band
    /// would keep it from drawing near the rectangle's edges, and dragging with it would move the rectangle under the
    /// pen and run away. The pen drags with Hold to Drag, which maps it to the whole display.
    private func updateMovable() {
        guard pointerPoll != nil, NSEvent.pressedMouseButtons == 0 else { return }
        let mouse = NSEvent.mouseLocation
        let margin = OverlayStyle.grabMargin
        let inBand = !penIsPointer && !rectView.rect.insetBy(dx: margin, dy: margin).contains(mouse)
        setMovable(panel.frame.contains(mouse) && (dragHeld || inBand))
    }

    private func setMovable(_ movable: Bool) {
        guard movable != rectView.movable else { return }
        rectView.movable = movable
        panel.ignoresMouseEvents = !movable
    }

    func show(_ rect: NSRect, visible: Bool) {
        setPointerPolling(visible)
        guard visible else {
            panel.orderOut(nil)
            return
        }
        rectView.rect = rect
        let margin = OverlayStyle.grabMargin
        panel.setFrame(rect.insetBy(dx: -margin, dy: -margin), display: true)
        panel.orderFrontRegardless()
    }
}
