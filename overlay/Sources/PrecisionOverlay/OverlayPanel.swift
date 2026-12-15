import AppKit
import QuartzCore

extension NSEvent {
    var isPen: Bool { subtype == .tabletPoint || subtype == .tabletProximity }
}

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
/// app's content. When the pen nears an edge, thin click-through edge strips softly illuminate a spotlight around
/// the pen's position. Hovering a corner tab with the mouse (or holding Hold to Drag anywhere inside) reveals the
/// full rectangle panel so it can be dragged.
@MainActor
final class OverlayController: NSObject {
    private let fullPanel = OverlayPanel()
    private let cornerPanels: [(corner: OverlayCorner, panel: OverlayPanel)]
    private let edgePanels: [(edge: OverlayEdge, panel: OverlayPanel, view: EdgeSpotlightView)]
    private var rectView: RectView!
    private var visible = false
    private var movable = false
    /// The pointer last moved with the pen rather than the mouse.
    private var penIsPointer = false

    // Edge spotlight state
    private var penInProximity = false
    private var targetPenPoint = NSPoint.zero
    private var spotCenter = NSPoint.zero
    private var currentEnvelope: CGFloat = 0
    private var lastPenEventTime: TimeInterval = 0
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var displayLink: CADisplayLink?
    private var idleTimer: Timer?

    /// The plugin's Hold to Drag binding is held.
    var dragHeld = false {
        didSet { updateMovable() }
    }

    init(onDrag: @escaping (NSPoint) -> Void) {
        cornerPanels = OverlayCorner.allCases.map { corner in
            let panel = OverlayPanel()
            panel.contentView = CornerView(corner: corner)
            return (corner, panel)
        }
        edgePanels = OverlayEdge.allCases.map { edge in
            let panel = OverlayPanel()
            let view = EdgeSpotlightView(edge: edge)
            panel.contentView = view
            return (edge, panel, view)
        }
        super.init()
        rectView = RectView(
            onDrag: onDrag,
            onDragEnd: { [weak self] in self?.updateMovable(ignoreButtons: true) },
            onPointerMoved: { [weak self] in self?.updateMovable() }
        )
        fullPanel.contentView = rectView
        fullPanel.acceptsMouseMovedEvents = true

        // OTD marks the pen's mouse events as tablet events.
        let events: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp,
            .rightMouseDown, .rightMouseDragged, .otherMouseDown, .otherMouseDragged,
            .tabletProximity,
        ]
        let track: (NSEvent) -> Void = { [weak self] event in
            MainActor.assumeIsolated {
                self?.handlePointerEvent(event)
            }
        }
        NSEvent.addGlobalMonitorForEvents(matching: events, handler: track)
        NSEvent.addLocalMonitorForEvents(matching: events) { track($0); return $0 }
    }

    private func handlePointerEvent(_ event: NSEvent) {
        if event.type == .tabletProximity {
            let entering = event.isEnteringProximity
            penIsPointer = entering
            penInProximity = entering
            if entering {
                targetPenPoint = NSEvent.mouseLocation
                lastPenEventTime = ProcessInfo.processInfo.systemUptime
                scheduleIdleCheck()
            }
            wakeSpotlightIfNeeded()
            updateMovable()
            return
        }

        if event.type != .leftMouseUp {
            penIsPointer = event.isPen
        }

        if event.isPen {
            penInProximity = true
            targetPenPoint = NSEvent.mouseLocation
            lastPenEventTime = ProcessInfo.processInfo.systemUptime
            scheduleIdleCheck()
            wakeSpotlightIfNeeded()
        } else if event.type != .leftMouseUp, penInProximity {
            penInProximity = false
            wakeSpotlightIfNeeded()
        }

        updateMovable(ignoreButtons: event.type == .leftMouseUp)
    }

    /// Reserve corner tabs for the mouse so the pen can draw right up to the edges.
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
            resetSpotlight()
            fullPanel.orderFrontRegardless()
            for item in cornerPanels { item.panel.orderOut(nil) }
        } else {
            for item in cornerPanels { item.panel.orderFrontRegardless() }
            fullPanel.orderOut(nil)
            renderSpotlight()
        }
    }

    func show(_ rect: NSRect, visible: Bool) {
        self.visible = visible
        guard visible else {
            resetSpotlight()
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
        for item in edgePanels {
            item.panel.setFrame(item.edge.frame(in: rect), display: false)
        }
        updateMovable()
        syncPanels()
    }

    // MARK: - Edge Spotlight

    private func spotlightMetrics(in rect: NSRect) -> (threshold: CGFloat, radius: CGFloat) {
        let maxThreshold = min(rect.width, rect.height) * 0.35
        let threshold = min(OverlayStyle.spotlightThreshold, maxThreshold)
        let radius = threshold * (OverlayStyle.spotlightRadius / OverlayStyle.spotlightThreshold)
        return (threshold, radius)
    }

    private func targetSpotlightEnvelope() -> CGFloat {
        guard visible, !movable, !rectView.isDragging, penInProximity else { return 0 }
        let rect = rectView.rect
        guard rect.insetBy(dx: -2, dy: -2).contains(targetPenPoint) else { return 0 }
        let (threshold, _) = spotlightMetrics(in: rect)
        guard threshold > 0 else { return 0 }
        let nearest = min(
            max(0, targetPenPoint.x - rect.minX),
            max(0, rect.maxX - targetPenPoint.x),
            max(0, targetPenPoint.y - rect.minY),
            max(0, rect.maxY - targetPenPoint.y)
        )
        guard nearest < threshold else { return 0 }
        let u = 1 - nearest / threshold
        return u * u * (3 - 2 * u)
    }

    private func wakeSpotlightIfNeeded() {
        let target = targetSpotlightEnvelope()
        guard target > 0 || currentEnvelope > 0.001 else { return }
        if displayLink == nil {
            let link = cornerPanels[0].panel.displayLink(target: self, selector: #selector(stepSpotlight(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        if displayLink?.isPaused == true {
            lastFrameTimestamp = 0
            displayLink?.isPaused = false
        }
    }

    private func pauseDisplayLink() {
        displayLink?.isPaused = true
        lastFrameTimestamp = 0
    }

    private func scheduleIdleCheck(after delay: TimeInterval = OverlayStyle.spotlightIdleDelay) {
        guard idleTimer == nil else { return }
        idleTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkIdleTimeout()
            }
        }
    }

    private func checkIdleTimeout() {
        idleTimer = nil
        guard penInProximity else { return }
        // Keep the spotlight alive while the pen tip is actively pressed down.
        if NSEvent.pressedMouseButtons != 0 {
            scheduleIdleCheck()
            return
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - lastPenEventTime
        let remaining = OverlayStyle.spotlightIdleDelay - elapsed
        if remaining > 0.02 {
            scheduleIdleCheck(after: remaining)
        } else {
            penInProximity = false
            wakeSpotlightIfNeeded()
        }
    }

    @objc private func stepSpotlight(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = lastFrameTimestamp > 0 ? min(max(now - lastFrameTimestamp, 1.0 / 240.0), 0.05) : (1.0 / 60.0)
        lastFrameTimestamp = now

        let target = targetSpotlightEnvelope()

        // When blooming from fully off, anchor directly at the pen so the spotlight doesn't sweep from an old corner.
        if currentEnvelope < 0.002, target > 0 {
            spotCenter = targetPenPoint
        }

        let tau = target >= currentEnvelope ? OverlayStyle.spotlightFadeInTau : OverlayStyle.spotlightFadeOutTau
        currentEnvelope += (target - currentEnvelope) * CGFloat(1 - exp(-dt / tau))

        if target > 0 {
            let posAlpha = CGFloat(1 - exp(-dt / OverlayStyle.spotlightPositionTau))
            spotCenter.x += (targetPenPoint.x - spotCenter.x) * posAlpha
            spotCenter.y += (targetPenPoint.y - spotCenter.y) * posAlpha
        }

        if target == 0, currentEnvelope < 0.002 {
            currentEnvelope = 0
        }

        renderSpotlight()

        let envConverged = abs(target - currentEnvelope) < 0.001
        let posConverged = target == 0 || hypot(targetPenPoint.x - spotCenter.x, targetPenPoint.y - spotCenter.y) < 0.25
        if envConverged && posConverged {
            if target == 0 {
                currentEnvelope = 0
                renderSpotlight()
            }
            pauseDisplayLink()
        }
    }

    private func renderSpotlight() {
        guard visible, !movable, !rectView.isDragging, currentEnvelope > 0.001 else {
            for item in edgePanels { item.panel.orderOut(nil) }
            return
        }
        let rect = rectView.rect
        let (_, radius) = spotlightMetrics(in: rect)
        let anchorWindow = cornerPanels[0].panel.windowNumber

        for item in edgePanels {
            if item.edge.intersects(center: spotCenter, radius: radius, in: rect) {
                let frame = item.edge.frame(in: rect)
                let localCenter = NSPoint(x: spotCenter.x - frame.minX, y: spotCenter.y - frame.minY)
                item.view.update(localCenter: localCenter, radius: radius, envelope: currentEnvelope)
                if !item.panel.isVisible {
                    item.panel.order(.below, relativeTo: anchorWindow)
                }
            } else if item.panel.isVisible {
                item.panel.orderOut(nil)
            }
        }
    }

    private func resetSpotlight() {
        pauseDisplayLink()
        idleTimer?.invalidate()
        idleTimer = nil
        currentEnvelope = 0
        for item in edgePanels { item.panel.orderOut(nil) }
    }
}
