import AppKit
import ApplicationServices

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

/// The rectangle. It stays click-through to scrolling and other events by intercepting only left-mouse drags via an
/// event tap when armed: either after hovering a corner tab with the mouse, or immediately anywhere inside the
/// rectangle while Hold to Drag is held. Falls back to toggling `ignoresMouseEvents` if Accessibility permission has
/// not been granted yet.
@MainActor
final class OverlayController {
    private let panel = OverlayPanel()
    private let rectView: RectView
    private var pointerPoll: Timer?
    private var dragTap: CFMachPort?
    private var tapRetryTimer: Timer?
    /// Monotonic uptime when the mouse entered a corner tab; nil while outside.
    private var cornerEnteredAt: TimeInterval?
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

        startDragTap()
    }

    private func startDragTap() {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        guard !installDragTap() else { return }
        tapRetryTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.installDragTap() else { return }
                self.tapRetryTimer?.invalidate()
                self.tapRetryTimer = nil
            }
        }
    }

    private func installDragTap() -> Bool {
        let types: [CGEventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                let controller = Unmanaged<OverlayController>.fromOpaque(refcon!).takeUnretainedValue()
                let consumed = MainActor.assumeIsolated { controller.handleTap(type, event) }
                return consumed ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        dragTap = tap
        panel.ignoresMouseEvents = true
        return true
    }

    private func handleTap(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let dragTap { CGEvent.tapEnable(tap: dragTap, enable: true) }
            return false
        case .leftMouseDown:
            guard pointerPoll != nil, rectView.movable || dragHeld else { return false }
            let mouse = appKitPoint(from: event.location)
            let isPen = isTabletEvent(event)
            if isPen { penIsPointer = true }
            guard canGrab(at: mouse, isPen: isPen || penIsPointer) else {
                cornerEnteredAt = nil
                setMovable(false)
                return false
            }
            setMovable(true)
            rectView.beginDrag(at: mouse)
            return true
        case .leftMouseDragged:
            guard rectView.isDragging else { return false }
            rectView.continueDrag(to: appKitPoint(from: event.location))
            return true
        case .leftMouseUp:
            guard rectView.isDragging else { return false }
            rectView.endDrag()
            if !canGrab(at: appKitPoint(from: event.location), isPen: penIsPointer) {
                cornerEnteredAt = nil
                setMovable(false)
            }
            return true
        default:
            return false
        }
    }

    /// The click-through panel gets no mouse-moved events, so poll the pointer instead.
    /// The rectangle stays movable until the mouse is released so a drag survives letting go of the binding or
    /// outrunning the rectangle.
    private func setPointerPolling(_ on: Bool) {
        guard on != (pointerPoll != nil) else { return }
        pointerPoll?.invalidate()
        pointerPoll = nil
        cornerEnteredAt = nil
        rectView.endDrag()
        setMovable(false)
        guard on else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMovable() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pointerPoll = timer
    }

    /// Only the mouse can use the corner tabs: in precision mode the pen is mapped inside the rectangle, so grabbing
    /// corners would keep it from drawing near them, and dragging with it would move the rectangle under the pen and
    /// run away. The pen drags with Hold to Drag, which maps it to the whole display.
    private func updateMovable() {
        guard pointerPoll != nil, !rectView.isDragging, NSEvent.pressedMouseButtons == 0 else { return }
        let mouse = NSEvent.mouseLocation
        let inPanel = panel.frame.contains(mouse)
        let inCorner = !penIsPointer && inCornerTab(mouse)
        let now = ProcessInfo.processInfo.systemUptime
        cornerEnteredAt = inCorner ? (cornerEnteredAt ?? now) : nil
        let cornerArmed = cornerEnteredAt.map { now - $0 >= OverlayStyle.hoverDelay } ?? false
        setMovable((inPanel && dragHeld) || cornerArmed)
    }

    private func canGrab(at mouse: NSPoint, isPen: Bool) -> Bool {
        guard panel.frame.contains(mouse) else { return false }
        if dragHeld { return true }
        return !isPen && inCornerTab(mouse)
    }

    private func inCornerTab(_ point: NSPoint) -> Bool {
        guard panel.frame.contains(point) else { return false }
        let r = rectView.rect
        let len = min(OverlayStyle.cornerLength, r.width / 4, r.height / 4)
        return (point.x <= r.minX + len || point.x >= r.maxX - len)
            && (point.y <= r.minY + len || point.y >= r.maxY - len)
    }

    private func setMovable(_ movable: Bool) {
        guard movable != rectView.movable else { return }
        rectView.movable = movable
        if dragTap == nil { panel.ignoresMouseEvents = !movable }
    }

    private func appKitPoint(from cgPoint: CGPoint) -> NSPoint {
        guard let mainHeight = NSScreen.screens.first?.frame.height else { return NSEvent.mouseLocation }
        return NSPoint(x: cgPoint.x, y: mainHeight - cgPoint.y)
    }

    private func isTabletEvent(_ event: CGEvent) -> Bool {
        let subtype = event.getIntegerValueField(.mouseEventSubtype)
        return subtype == Int64(CGEventMouseSubtype.tabletPoint.rawValue)
            || subtype == Int64(CGEventMouseSubtype.tabletProximity.rawValue)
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
