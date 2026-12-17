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

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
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
    private weak var currentScreen: NSScreen?
    private var screenFrame = NSRect.zero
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

    // Edge spotlight & dragging magnetic bow state
    private var penInProximity = false
    private var targetPenPoint = NSPoint.zero
    private var spotCenter = NSPoint.zero
    private var currentEnvelope: CGFloat = 0
    private var penPresence: CGFloat = 0
    private var lastPenEventTime: TimeInterval = 0
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var displayLink: CADisplayLink?
    private weak var displayLinkScreen: NSScreen?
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
        guard rectView.rect.contains(mouse), screenFrame.contains(mouse) else { return false }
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
            if item.corner.frame(in: rectView.rect).intersects(screenFrame) {
                if !item.panel.isVisible {
                    item.panel.orderFrontRegardless()
                }
                item.panel.alphaValue = max(0, 1 - hoverProgress * 1.4)
            } else if item.panel.isVisible {
                item.panel.orderOut(nil)
            }
        }
        if movable || rectView.isDragging || hoverProgress > 0.001 {
            if !fullPanel.isVisible {
                fullPanel.orderFrontRegardless()
            }
            let localPointer = hasPointerPoint
                ? NSPoint(x: smoothedPointer.x - rectView.rect.minX, y: smoothedPointer.y - rectView.rect.minY)
                : nil
            let localPen = penPresence > 0.001
                ? NSPoint(x: spotCenter.x - rectView.rect.minX, y: spotCenter.y - rectView.rect.minY)
                : nil
            rectView.updateAnimation(
                hover: hoverProgress,
                drag: dragProgress,
                pointerLocal: localPointer,
                penLocal: localPen,
                penPresence: penPresence
            )
        } else if fullPanel.isVisible {
            fullPanel.orderOut(nil)
        }
        renderSpotlight()
    }

    func show(_ rect: NSRect, on screen: NSScreen?, visible: Bool) {
        self.currentScreen = screen
        self.screenFrame = screen?.frame ?? .zero
        self.visible = visible && screen != nil
        guard self.visible else {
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
        updateMovable()
        wakeAnimationIfNeeded()
        syncPanels()
    }

    // MARK: - Animations & Edge Spotlight

    private func targetSpotlightEnvelope() -> CGFloat {
        guard visible, penInProximity else { return 0 }
        let rect = rectView.rect
        guard rect.insetBy(dx: -2, dy: -2).contains(targetPenPoint) else { return 0 }
        let (threshold, _) = MagneticBow.spotlightMetrics(in: rect)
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

    private func targetMagneticPresence() -> CGFloat {
        guard visible, penInProximity else { return 0 }
        let rect = rectView.rect
        guard rect.insetBy(dx: -2, dy: -2).contains(targetPenPoint) else { return 0 }
        let (threshold, _) = MagneticBow.dragMetrics(in: rect)
        guard threshold > 0 else { return 0 }
        let nearest = min(
            max(0, targetPenPoint.x - rect.minX),
            max(0, rect.maxX - targetPenPoint.x),
            max(0, targetPenPoint.y - rect.minY),
            max(0, rect.maxY - targetPenPoint.y)
        )
        return nearest < threshold ? 1 : 0
    }

    private func wakeAnimationIfNeeded() {
        let targetHover: CGFloat = (visible && (movable || rectView.isDragging)) ? 1 : 0
        let targetDrag: CGFloat = (visible && rectView.isDragging) ? 1 : 0
        let targetSpot = targetSpotlightEnvelope()
        let targetPresence = targetMagneticPresence()

        let needsHoverOrDrag = abs(targetHover - hoverProgress) > 0.001
            || abs(targetDrag - dragProgress) > 0.001
            || (targetHover > 0 && hasPointerPoint
                && hypot(targetPointerPoint.x - smoothedPointer.x, targetPointerPoint.y - smoothedPointer.y) > 0.25)
        let needsEdge = targetSpot > 0 || targetPresence > 0 || currentEnvelope > 0.001 || penPresence > 0.001

        guard needsHoverOrDrag || needsEdge else { return }
        if let screen = currentScreen ?? NSScreen.main ?? NSScreen.screens.first,
           displayLink == nil || displayLinkScreen !== screen {
            displayLink?.invalidate()
            let link = screen.displayLink(target: self, selector: #selector(stepAnimations(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
            displayLinkScreen = screen
            lastFrameTimestamp = 0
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

        // 2. Pen edge spotlight (at rest) & magnetic bow (while dragging with the pen)
        let targetSpot = targetSpotlightEnvelope()
        let targetPresence = targetMagneticPresence()
        let edgeActive = targetSpot > 0 || targetPresence > 0

        if currentEnvelope < 0.002, penPresence < 0.002, edgeActive {
            spotCenter = targetPenPoint
        }

        let spotTau = targetSpot >= currentEnvelope ? OverlayStyle.spotlightFadeInTau : OverlayStyle.spotlightFadeOutTau
        currentEnvelope += (targetSpot - currentEnvelope) * CGFloat(1 - exp(-dt / spotTau))

        let bowTau = targetPresence >= penPresence ? OverlayStyle.spotlightFadeInTau : OverlayStyle.spotlightFadeOutTau
        penPresence += (targetPresence - penPresence) * CGFloat(1 - exp(-dt / bowTau))

        if edgeActive {
            let posAlpha = CGFloat(1 - exp(-dt / OverlayStyle.spotlightPositionTau))
            spotCenter.x += (targetPenPoint.x - spotCenter.x) * posAlpha
            spotCenter.y += (targetPenPoint.y - spotCenter.y) * posAlpha
        }

        if targetSpot == 0, currentEnvelope < 0.002 {
            currentEnvelope = 0
        }
        if targetPresence == 0, penPresence < 0.002 {
            penPresence = 0
        }

        syncPanels()

        let hoverConverged = abs(targetHover - hoverProgress) < 0.001
        let dragConverged = abs(targetDrag - dragProgress) < 0.001
        let ptrConverged = targetHover == 0 || !hasPointerPoint
            || hypot(targetPointerPoint.x - smoothedPointer.x, targetPointerPoint.y - smoothedPointer.y) < 0.25
        let envConverged = abs(targetSpot - currentEnvelope) < 0.001
        let bowConverged = abs(targetPresence - penPresence) < 0.001
        let posConverged = !edgeActive
            || hypot(targetPenPoint.x - spotCenter.x, targetPenPoint.y - spotCenter.y) < 0.25

        if hoverConverged && dragConverged && ptrConverged && envConverged && bowConverged && posConverged {
            if targetHover == 0 { hoverProgress = 0 }
            if targetDrag == 0 { dragProgress = 0 }
            if targetSpot == 0 { currentEnvelope = 0 }
            if targetPresence == 0 { penPresence = 0 }
            syncPanels()
            pauseDisplayLink()
        }
    }

    private func renderSpotlight() {
        let restAlpha = max(0, 1 - hoverProgress * 1.4)
        guard visible, currentEnvelope > 0.001, restAlpha > 0.001 else {
            for item in edgePanels { item.panel.orderOut(nil) }
            return
        }
        let rect = rectView.rect
        let (_, radius) = MagneticBow.spotlightMetrics(in: rect)
        let anchorWindow = cornerPanels.first { $0.panel.isVisible }?.panel.windowNumber

        for item in edgePanels {
            let frame = item.edge.frame(in: rect)
            if frame.intersects(screenFrame), item.edge.intersects(center: spotCenter, radius: radius, in: rect) {
                let localCenter = NSPoint(x: spotCenter.x - frame.minX, y: spotCenter.y - frame.minY)
                item.view.update(localCenter: localCenter, radius: radius, envelope: currentEnvelope * restAlpha)
                if !item.panel.isVisible {
                    if let anchorWindow {
                        item.panel.order(.below, relativeTo: anchorWindow)
                    } else {
                        item.panel.orderFrontRegardless()
                    }
                }
            } else if item.panel.isVisible {
                item.panel.orderOut(nil)
            }
        }
    }

    private func resetAnimations() {
        pauseDisplayLink()
        idleTimer?.invalidate()
        idleTimer = nil
        hoverProgress = 0
        dragProgress = 0
        currentEnvelope = 0
        penPresence = 0
        for item in edgePanels { item.panel.orderOut(nil) }
    }
}
