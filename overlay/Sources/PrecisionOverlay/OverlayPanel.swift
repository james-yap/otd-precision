import AppKit

/// Borderless, always-on-top panel that never takes focus from the app you are working in.
final class OverlayPanel: NSPanel {
    init(clickThrough: Bool) {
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
        ignoresMouseEvents = clickThrough
        sharingType = OverlayStyle.hiddenFromScreenCapture ? .none : .readOnly
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The rectangle, which takes mouse events only while the Hold to Drag binding is held, plus the draggable label tab.
@MainActor
final class OverlayController {
    private let rectPanel = OverlayPanel(clickThrough: true)
    private let tabPanel = OverlayPanel(clickThrough: false)
    private let rectView: RectView
    private let tabView: TabView
    private var pointerPoll: Timer?

    /// The plugin's Hold to Drag binding is held.
    var dragHeld = false {
        didSet { updateMovable() }
    }

    init(onDrag: @escaping (NSRect) -> Void) {
        rectView = RectView(onDrag: onDrag)
        rectPanel.contentView = rectView
        tabView = TabView(onDrag: onDrag)
        tabPanel.contentView = tabView
    }

    /// The click-through rectangle gets no mouse-moved events, so poll the pointer instead.
    /// The rectangle is movable while Hold to Drag is held with the pointer inside it, and stays so until the mouse
    /// is released so a drag survives letting go of the binding or outrunning the rectangle.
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

    private func updateMovable() {
        guard pointerPoll != nil, NSEvent.pressedMouseButtons == 0 else { return }
        setMovable(dragHeld && rectPanel.frame.contains(NSEvent.mouseLocation))
    }

    private func setMovable(_ movable: Bool) {
        guard movable != rectView.movable else { return }
        rectView.movable = movable
        rectPanel.ignoresMouseEvents = !movable
    }

    func show(_ rect: NSRect, visible: Bool, showTab: Bool) {
        setPointerPolling(visible)
        guard visible else {
            rectPanel.orderOut(nil)
            tabPanel.orderOut(nil)
            return
        }
        rectView.rect = rect
        tabView.rect = rect
        rectPanel.setFrame(rect, display: true)
        rectPanel.orderFrontRegardless()

        guard showTab else {
            tabPanel.orderOut(nil)
            return
        }
        // Sit above the rectangle's top-left corner like Wacom's, or inside it at the top of a screen.
        let size = tabView.fittingSize
        let screenTop = (NSScreen.screens.first { $0.frame.intersects(rect) } ?? NSScreen.screens[0]).frame.maxY
        let y = rect.maxY + size.height <= screenTop ? rect.maxY : rect.maxY - size.height
        tabPanel.setFrame(NSRect(origin: NSPoint(x: rect.minX, y: y), size: size), display: true)
        tabPanel.orderFrontRegardless()
    }
}
