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
    private let arcPanel = OverlayPanel()
    private let arcView = TeslaArcView()
    private var rectView: RectView!
    private var visible = false
    private var movable = false
    /// The pointer last moved with the pen rather than the mouse.
    private var penIsPointer = false

    // Hover & drag animation state
    private var hoverProgress: CGFloat = 0
    private var dragProgress: CGFloat = 0
    private var targetPointerPoint = NSPoint.zero
    private var smoothedPointer = NSPoint.zero
    private var hasPointerPoint = false

    // Edge spotlight & Tesla arc state
    private var penInProximity = false
    private var targetPenPoint = NSPoint.zero
    private var spotCenter = NSPoint.zero
    private var currentEnvelope: CGFloat = 0
    private var arcPresence: CGFloat = 0
    private var animationTime: CFTimeInterval = 0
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
            onDragStateChanged: { [weak self] in self?.wakeAnimationIfNeeded() },
            onPointerMoved: { [weak self] in self?.updateMovable() }
        )
        fullPanel.contentView = rectView
        fullPanel.acceptsMouseMovedEvents = true
        arcPanel.contentView = arcView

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
        let location = NSEvent.mouseLocation
        targetPointerPoint = location
        if !hasPointerPoint {
            smoothedPointer = location
            hasPointerPoint = true
        }

        if event.type == .tabletProximity {
            let entering = event.isEnteringProximity
            penIsPointer = entering
            penInProximity = entering
            if entering {
                targetPenPoint = location
                lastPenEventTime = ProcessInfo.processInfo.systemUptime
                scheduleIdleCheck()
            }
            wakeAnimationIfNeeded()
            updateMovable()
            return
        }

        if event.type != .leftMouseUp {
            penIsPointer = event.isPen
        }

        if event.isPen {
            penInProximity = true
            targetPenPoint = location
            lastPenEventTime = ProcessInfo.processInfo.systemUptime
            scheduleIdleCheck()
            wakeAnimationIfNeeded()
        } else if event.type != .leftMouseUp, penInProximity {
            penInProximity = false
            wakeAnimationIfNeeded()
        } else if movable || rectView.isDragging || hoverProgress > 0.001 {
            wakeAnimationIfNeeded()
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
        // Restore click-through immediately when leaving movable state, even while the retract animation finishes.
        fullPanel.ignoresMouseEvents = !movable
        wakeAnimationIfNeeded()
        syncPanels()
    }

    private func syncPanels() {
        guard visible else { return }
        for item in cornerPanels {
            if !item.panel.isVisible {
                item.panel.orderFrontRegardless()
            }
            item.panel.alphaValue = max(0, 1 - hoverProgress * 1.4)
        }
        if movable || rectView.isDragging || hoverProgress > 0.001 {
            if !fullPanel.isVisible {
                fullPanel.orderFrontRegardless()
            }
            let localPointer = hasPointerPoint
                ? NSPoint(x: smoothedPointer.x - rectView.rect.minX, y: smoothedPointer.y - rectView.rect.minY)
                : nil
            rectView.updateAnimation(hover: hoverProgress, drag: dragProgress, pointerLocal: localPointer)
        } else if fullPanel.isVisible {
            fullPanel.orderOut(nil)
        }
        renderSpotlight()
    }

    func show(_ rect: NSRect, visible: Bool) {
        self.visible = visible
        guard visible else {
            resetAnimations()
            rectView.endDrag()
            setMovable(false)
            fullPanel.orderOut(nil)
            for item in cornerPanels { item.panel.orderOut(nil) }
            return
        }
        let oldRect = rectView.rect
        if !oldRect.isEmpty {
            let dx = rect.minX - oldRect.minX
            let dy = rect.minY - oldRect.minY
            if dx != 0 || dy != 0 {
                spotCenter.x += dx
                spotCenter.y += dy
                smoothedPointer.x += dx
                smoothedPointer.y += dy
            }
        }
        rectView.rect = rect
        fullPanel.setFrame(rect, display: true)
        for item in cornerPanels {
            item.panel.setFrame(item.corner.frame(in: rect), display: true)
        }
        for item in edgePanels {
            item.panel.setFrame(item.edge.frame(in: rect), display: false)
        }
        arcPanel.setFrame(rect, display: false)
        updateMovable()
        wakeAnimationIfNeeded()
        syncPanels()
    }

    // MARK: - Animations & Edge Spotlight

    private func spotlightMetrics(in rect: NSRect) -> (threshold: CGFloat, radius: CGFloat) {
        let maxThreshold = min(rect.width, rect.height) * 0.35
        let threshold = min(OverlayStyle.spotlightThreshold, maxThreshold)
        let radius = threshold * (OverlayStyle.spotlightRadius / OverlayStyle.spotlightThreshold)
        return (threshold, radius)
    }

    private func targetSpotlightEnvelope() -> CGFloat {
        guard visible, penInProximity else { return 0 }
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

    private func wakeAnimationIfNeeded() {
        let targetHover: CGFloat = (visible && (movable || rectView.isDragging)) ? 1 : 0
        let targetDrag: CGFloat = (visible && rectView.isDragging) ? 1 : 0
        let targetSpot = targetSpotlightEnvelope()

        let needsHoverOrDrag = abs(targetHover - hoverProgress) > 0.001
            || abs(targetDrag - dragProgress) > 0.001
            || (targetHover > 0 && hasPointerPoint
                && hypot(targetPointerPoint.x - smoothedPointer.x, targetPointerPoint.y - smoothedPointer.y) > 0.25)
        let needsSpot = targetSpot > 0 || currentEnvelope > 0.001 || arcPresence > 0.001

        guard needsHoverOrDrag || needsSpot else { return }
        if displayLink == nil {
            let link = cornerPanels[0].panel.displayLink(target: self, selector: #selector(stepAnimations(_:)))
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
            wakeAnimationIfNeeded()
        }
    }

    @objc private func stepAnimations(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = lastFrameTimestamp > 0 ? min(max(now - lastFrameTimestamp, 1.0 / 240.0), 0.05) : (1.0 / 60.0)
        lastFrameTimestamp = now

        // 1. Hover & drag state transitions
        let targetHover: CGFloat = (visible && (movable || rectView.isDragging)) ? 1 : 0
        let targetDrag: CGFloat = (visible && rectView.isDragging) ? 1 : 0

        if hoverProgress < 0.002, targetHover > 0, hasPointerPoint {
            smoothedPointer = targetPointerPoint
        }

        let hoverTau = targetHover >= hoverProgress ? OverlayStyle.hoverInTau : OverlayStyle.hoverOutTau
        hoverProgress += (targetHover - hoverProgress) * CGFloat(1 - exp(-dt / hoverTau))
        if targetHover == 0, hoverProgress < 0.002 { hoverProgress = 0 }
        if targetHover == 1, hoverProgress > 0.998 { hoverProgress = 1 }

        let dragTau = targetDrag >= dragProgress ? OverlayStyle.dragInTau : OverlayStyle.dragOutTau
        dragProgress += (targetDrag - dragProgress) * CGFloat(1 - exp(-dt / dragTau))
        if targetDrag == 0, dragProgress < 0.002 { dragProgress = 0 }
        if targetDrag == 1, dragProgress > 0.998 { dragProgress = 1 }

        if targetHover > 0, hasPointerPoint {
            let ptrAlpha = CGFloat(1 - exp(-dt / OverlayStyle.spotlightPositionTau))
            smoothedPointer.x += (targetPointerPoint.x - smoothedPointer.x) * ptrAlpha
            smoothedPointer.y += (targetPointerPoint.y - smoothedPointer.y) * ptrAlpha
        }

        // 2. Pen edge spotlight & Tesla arc (active both while writing and while dragging with the pen)
        animationTime = now
        let targetSpot = targetSpotlightEnvelope()
        let targetPresence: CGFloat = targetSpot > 0 ? 1 : 0

        if currentEnvelope < 0.002, arcPresence < 0.002, targetSpot > 0 {
            spotCenter = targetPenPoint
        }

        let spotTau = targetSpot >= currentEnvelope ? OverlayStyle.spotlightFadeInTau : OverlayStyle.spotlightFadeOutTau
        currentEnvelope += (targetSpot - currentEnvelope) * CGFloat(1 - exp(-dt / spotTau))

        let arcTau = targetPresence >= arcPresence ? OverlayStyle.spotlightFadeInTau : OverlayStyle.spotlightFadeOutTau
        arcPresence += (targetPresence - arcPresence) * CGFloat(1 - exp(-dt / arcTau))

        if targetSpot > 0 {
            let posAlpha = CGFloat(1 - exp(-dt / OverlayStyle.spotlightPositionTau))
            spotCenter.x += (targetPenPoint.x - spotCenter.x) * posAlpha
            spotCenter.y += (targetPenPoint.y - spotCenter.y) * posAlpha
        }

        if targetSpot == 0, currentEnvelope < 0.002 {
            currentEnvelope = 0
        }
        if targetPresence == 0, arcPresence < 0.002 {
            arcPresence = 0
        }

        syncPanels()

        let hoverConverged = abs(targetHover - hoverProgress) < 0.001
        let dragConverged = abs(targetDrag - dragProgress) < 0.001
        let ptrConverged = targetHover == 0 || !hasPointerPoint
            || hypot(targetPointerPoint.x - smoothedPointer.x, targetPointerPoint.y - smoothedPointer.y) < 0.25
        let envConverged = abs(targetSpot - currentEnvelope) < 0.001
        let posConverged = targetSpot == 0
            || hypot(targetPenPoint.x - spotCenter.x, targetPenPoint.y - spotCenter.y) < 0.25
        // Keep the display link alive while the Tesla arc is visible so it crackles continuously.
        let arcIdle = targetPresence == 0 && arcPresence < 0.002

        if hoverConverged && dragConverged && ptrConverged && envConverged && posConverged && arcIdle {
            if targetHover == 0 { hoverProgress = 0 }
            if targetDrag == 0 { dragProgress = 0 }
            if targetSpot == 0 { currentEnvelope = 0 }
            arcPresence = 0
            syncPanels()
            pauseDisplayLink()
        }
    }

    private func renderSpotlight() {
        let rect = rectView.rect
        let (threshold, radius) = spotlightMetrics(in: rect)
        let aboveFull = fullPanel.isVisible
        let anchorWindow = aboveFull ? fullPanel.windowNumber : cornerPanels[0].panel.windowNumber

        if visible, currentEnvelope > 0.001 {
            for item in edgePanels {
                if item.edge.intersects(center: spotCenter, radius: radius, in: rect) {
                    let frame = item.edge.frame(in: rect)
                    let localCenter = NSPoint(x: spotCenter.x - frame.minX, y: spotCenter.y - frame.minY)
                    item.view.update(localCenter: localCenter, radius: radius, envelope: currentEnvelope)
                    item.panel.order(aboveFull ? .above : .below, relativeTo: anchorWindow)
                } else if item.panel.isVisible {
                    item.panel.orderOut(nil)
                }
            }
        } else {
            for item in edgePanels { item.panel.orderOut(nil) }
        }

        if visible, arcPresence > 0.001 {
            let localPen = NSPoint(x: spotCenter.x - rect.minX, y: spotCenter.y - rect.minY)
            arcView.update(localPen: localPen, threshold: threshold, presence: arcPresence, time: animationTime)
            arcPanel.order(.above, relativeTo: anchorWindow)
        } else if arcPanel.isVisible {
            arcPanel.orderOut(nil)
        }
    }

    private func resetAnimations() {
        pauseDisplayLink()
        idleTimer?.invalidate()
        idleTimer = nil
        hoverProgress = 0
        dragProgress = 0
        currentEnvelope = 0
        arcPresence = 0
        for item in edgePanels { item.panel.orderOut(nil) }
        arcPanel.orderOut(nil)
    }
}
