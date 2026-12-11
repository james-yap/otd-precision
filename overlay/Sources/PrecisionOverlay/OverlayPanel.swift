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

/// The rectangle, which takes mouse events only while Command is held, plus the draggable label tab.
@MainActor
final class OverlayController {
    private let rectPanel = OverlayPanel(clickThrough: true)
    private let tabPanel = OverlayPanel(clickThrough: false)
    private let rectView: RectView
    private let tabView: TabView
    private var commandPoll: Timer?

    init(onDrag: @escaping (NSRect) -> Void) {
        rectView = RectView(onDrag: onDrag)
        rectPanel.contentView = rectView
        tabView = TabView(onDrag: onDrag)
        tabPanel.contentView = tabView
        allowCursorChangesInBackground()
    }

    /// Watching Command with an event monitor needs Accessibility access, so poll the modifier state instead.
    /// The rectangle stays clickable until the mouse is released so a Cmd-drag survives letting go of Command.
    private func setCommandPolling(_ on: Bool) {
        guard on != (commandPoll != nil) else { return }
        commandPoll?.invalidate()
        commandPoll = nil
        setMovable(false)
        guard on else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard NSEvent.pressedMouseButtons == 0 else { return }
                self?.setMovable(NSEvent.modifierFlags.contains(.command))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        commandPoll = timer
    }

    private func setMovable(_ movable: Bool) {
        guard movable != rectView.movable else { return }
        rectView.movable = movable
        rectPanel.ignoresMouseEvents = !movable
        // Pressing or releasing Command without moving the pointer sends no mouse event, so update the cursor here.
        if rectPanel.frame.contains(NSEvent.mouseLocation) { (movable ? NSCursor.openHand : .arrow).set() }
    }

    func show(_ rect: NSRect, visible: Bool) {
        setCommandPolling(visible)
        guard visible else {
            rectPanel.orderOut(nil)
            tabPanel.orderOut(nil)
            return
        }
        rectView.rect = rect
        tabView.rect = rect
        rectPanel.setFrame(rect, display: true)

        // Sit above the rectangle's top-left corner like Wacom's, or inside it at the top of a screen.
        let size = tabView.fittingSize
        let screenTop = (NSScreen.screens.first { $0.frame.intersects(rect) } ?? NSScreen.screens[0]).frame.maxY
        let y = rect.maxY + size.height <= screenTop ? rect.maxY : rect.maxY - size.height
        tabPanel.setFrame(NSRect(origin: NSPoint(x: rect.minX, y: y), size: size), display: true)

        rectPanel.orderFrontRegardless()
        tabPanel.orderFrontRegardless()
    }
}

/// The overlay app is never frontmost, and the window server ignores cursor changes from background apps
/// unless the connection opts in. There is no public API for this; without it the hand cursor never shows.
@_silgen_name("_CGSDefaultConnection") private func _CGSDefaultConnection() -> Int32
@_silgen_name("CGSSetConnectionProperty")
private func CGSSetConnectionProperty(_ connection: Int32, _ target: Int32, _ key: CFString, _ value: CFTypeRef) -> Int32

private func allowCursorChangesInBackground() {
    let connection = _CGSDefaultConnection()
    _ = CGSSetConnectionProperty(connection, connection, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
}
