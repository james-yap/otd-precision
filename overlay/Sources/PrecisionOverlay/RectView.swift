import AppKit

/// Everything about how the overlay looks.
@MainActor
enum OverlayStyle {
    /// Dual-tone corner bracket colors: light outer line + dark inner line so the corners stay visible on any background.
    static let cornerOuterColor = NSColor.white.withAlphaComponent(0.9)
    static let cornerInnerColor = NSColor.black.withAlphaComponent(0.85)
    /// Width of each stroke in the dual-tone corner bracket (total thickness is `2 * cornerStrokeWidth`).
    static let cornerStrokeWidth: CGFloat = 1
    /// Length of each arm of the corner brackets drawn when the overlay is at rest.
    static let cornerLength: CGFloat = 24
    static let fillColor = NSColor.white.withAlphaComponent(0.0)
    /// Border while the rectangle can be dragged: the pointer is over a corner tab, or Hold to Drag is held over it.
    static let movableBorderColor = NSColor.controlAccentColor
    static let movableBorderWidth: CGFloat = 3
    /// Soft inward border wash while hovering / movable.
    static let movableWashDepth: CGFloat = 12
    static let movableWashAlpha: CGFloat = 0.09
    /// Border while the rectangle is being dragged.
    static let draggingBorderColor = NSColor.systemOrange
    static let draggingBorderWidth: CGFloat = 5
    /// Soft inward border wash while actively dragging.
    static let draggingWashDepth: CGFloat = 18
    static let draggingWashAlpha: CGFloat = 0.16
    /// Subtle specular sheen along the hovered/dragged border tracking the pointer.
    static let borderSheenRadius: CGFloat = 110
    static let borderSheenAlpha: CGFloat = 0.32
    /// Exponential smoothing time constants (seconds) for hover and drag state transitions.
    static let hoverInTau: TimeInterval = 0.06
    static let hoverOutTau: TimeInterval = 0.14
    static let dragInTau: TimeInterval = 0.045
    static let dragOutTau: TimeInterval = 0.12
    /// Soft edge spotlight that illuminates approaching borders when the pen nears the boundary.
    static let spotlightColor = NSColor.controlAccentColor
    /// Pen distance from an edge where the spotlight begins to illuminate (capped to 35% of the shorter side).
    static let spotlightThreshold: CGFloat = 96
    /// Radius of the radial spotlight falloff along the edge (scaled proportionally when threshold is capped).
    static let spotlightRadius: CGFloat = 128
    /// Inward depth of the soft edge wash.
    static let spotlightDepth: CGFloat = 22
    /// Width of the crisp illuminated line along the exact boundary.
    static let spotlightLineWidth: CGFloat = 2
    static let spotlightLineAlpha: CGFloat = 0.85
    static let spotlightWashAlpha: CGFloat = 0.24
    /// Seconds of pen stillness (with tip lifted) before the spotlight fades out.
    static let spotlightIdleDelay: TimeInterval = 1.2
    /// Exponential smoothing time constants (seconds) for spotlight fade-in, fade-out, and position tracking.
    static let spotlightFadeInTau: TimeInterval = 0.07
    static let spotlightFadeOutTau: TimeInterval = 0.20
    static let spotlightPositionTau: TimeInterval = 0.05
    /// Tesla coil arc attractor styling when the pen nears an edge.
    static let arcOuterColor = NSColor(srgbRed: 0.05, green: 0.45, blue: 1.0, alpha: 1.0)
    static let arcMidColor = NSColor(srgbRed: 0.35, green: 0.82, blue: 1.0, alpha: 1.0)
    static let arcCoreColor = NSColor.white
    /// Crackle refresh rate (Hz) for discrete plasma channel snaps.
    static let arcCrackleHz: Double = 24
    /// Keep the overlay out of screenshots and screen sharing.
    static let hiddenFromScreenCapture = false
}

/// The precision rectangle shown while movable or being dragged.
final class RectView: NSView {
    /// The precision rectangle in screen coordinates.
    var rect = NSRect.zero
    var isDragging: Bool { dragStart != nil }
    private let onDrag: (NSPoint) -> Void
    private let onDragEnd: () -> Void
    private let onDragStateChanged: () -> Void
    private let onPointerMoved: () -> Void
    private var hoverProgress: CGFloat = 0
    private var dragProgress: CGFloat = 0
    private var pointerLocal: NSPoint?
    private var dragStart: (mouse: NSPoint, center: NSPoint)? {
        didSet {
            if (dragStart == nil) != (oldValue == nil) {
                onDragStateChanged()
                needsDisplay = true
            }
        }
    }

    init(
        onDrag: @escaping (NSPoint) -> Void,
        onDragEnd: @escaping () -> Void,
        onDragStateChanged: @escaping () -> Void,
        onPointerMoved: @escaping () -> Void
    ) {
        self.onDrag = onDrag
        self.onDragEnd = onDragEnd
        self.onDragStateChanged = onDragStateChanged
        self.onPointerMoved = onPointerMoved
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    func updateAnimation(hover: CGFloat, drag: CGFloat, pointerLocal: NSPoint?) {
        self.hoverProgress = hover
        self.dragProgress = drag
        self.pointerLocal = pointerLocal
        needsDisplay = true
    }

    func endDrag() {
        dragStart = nil
    }

    override func mouseMoved(with event: NSEvent) {
        onPointerMoved()
    }

    override func mouseExited(with event: NSEvent) {
        onPointerMoved()
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = (NSEvent.mouseLocation, rect.center)
    }

    override func mouseDragged(with event: NSEvent) {
        // OTD sends the pen's drag center separately from its mapped cursor.
        guard !event.isPen, let start = dragStart else { return }
        let mouse = NSEvent.mouseLocation
        onDrag(NSPoint(x: start.center.x + mouse.x - start.mouse.x, y: start.center.y + mouse.y - start.mouse.y))
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragStart = nil
        onDragEnd()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hoverProgress > 0.001, bounds.width > 0, bounds.height > 0,
              let ctx = NSGraphicsContext.current?.cgContext
        else { return }

        OverlayStyle.fillColor.setFill()
        bounds.fill()

        let easedHover = hoverProgress * hoverProgress * (3 - 2 * hoverProgress)
        let color = blendColor(
            from: OverlayStyle.movableBorderColor,
            to: OverlayStyle.draggingBorderColor,
            t: dragProgress
        )
        let width = OverlayStyle.movableBorderWidth
            + (OverlayStyle.draggingBorderWidth - OverlayStyle.movableBorderWidth) * dragProgress
        let washDepth = min(
            OverlayStyle.movableWashDepth
                + (OverlayStyle.draggingWashDepth - OverlayStyle.movableWashDepth) * dragProgress,
            bounds.width / 4,
            bounds.height / 4
        )
        let washAlpha = (OverlayStyle.movableWashAlpha
            + (OverlayStyle.draggingWashAlpha - OverlayStyle.movableWashAlpha) * dragProgress) * easedHover

        // 1. Soft inward border wash along all 4 mitered sides.
        if washAlpha > 0.001, washDepth > 0 {
            drawInwardWash(in: ctx, color: color, depth: washDepth, maxAlpha: washAlpha)
        }

        // 2. Border stroke extending smoothly from the 4 corners into the full rectangle.
        let insetRect = bounds.insetBy(dx: width / 2, dy: width / 2)
        let borderPath = animatedBorderPath(in: insetRect, progress: easedHover)
        let strokeAlpha = min(1, easedHover * 1.15)

        ctx.saveGState()
        ctx.addPath(borderPath)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.miter)
        ctx.setStrokeColor(color.withAlphaComponent(strokeAlpha).cgColor)
        ctx.strokePath()
        ctx.restoreGState()

        // 3. Subtle pointer-tracking specular sheen restricted strictly to the border stroke.
        if let pointer = pointerLocal, easedHover > 0.05 {
            let sheenAlpha = (OverlayStyle.borderSheenAlpha + 0.10 * dragProgress) * easedHover
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let locations: [CGFloat] = [0.0, 0.35, 0.7, 1.0]
            let colors = locations.map { t -> CGColor in
                let k = 1 - t * t
                return NSColor.white.withAlphaComponent(sheenAlpha * k * k).cgColor
            } as CFArray
            if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) {
                ctx.saveGState()
                ctx.addPath(borderPath)
                ctx.setLineWidth(width)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.miter)
                ctx.replacePathWithStrokedPath()
                ctx.clip()
                ctx.drawRadialGradient(
                    gradient,
                    startCenter: pointer,
                    startRadius: 0,
                    endCenter: pointer,
                    endRadius: OverlayStyle.borderSheenRadius,
                    options: []
                )
                ctx.restoreGState()
            }
        }
    }

    private func animatedBorderPath(in r: NSRect, progress: CGFloat) -> CGPath {
        if progress >= 0.999 {
            return CGPath(rect: r, transform: nil)
        }
        let halfW = r.width / 2
        let halfH = r.height / 2
        let minArmX = min(OverlayStyle.cornerLength, halfW)
        let minArmY = min(OverlayStyle.cornerLength, halfH)
        let armX = minArmX + (halfW - minArmX) * progress
        let armY = minArmY + (halfH - minArmY) * progress

        let path = CGMutablePath()
        // Bottom-left
        path.move(to: CGPoint(x: r.minX, y: r.minY + armY))
        path.addLine(to: CGPoint(x: r.minX, y: r.minY))
        path.addLine(to: CGPoint(x: r.minX + armX, y: r.minY))
        // Bottom-right
        path.move(to: CGPoint(x: r.maxX - armX, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY + armY))
        // Top-right
        path.move(to: CGPoint(x: r.maxX, y: r.maxY - armY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        path.addLine(to: CGPoint(x: r.maxX - armX, y: r.maxY))
        // Top-left
        path.move(to: CGPoint(x: r.minX + armX, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        path.addLine(to: CGPoint(x: r.minX, y: r.maxY - armY))
        return path
    }

    private func drawInwardWash(in ctx: CGContext, color: NSColor, depth: CGFloat, maxAlpha: CGFloat) {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let locations: [CGFloat] = [0.0, 0.3, 0.65, 1.0]
        let colors = locations.map { t -> CGColor in
            let falloff = (1 - t) * (1 - t)
            return color.withAlphaComponent(maxAlpha * falloff).cgColor
        } as CFArray
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) else { return }

        let w = bounds.width
        let h = bounds.height
        let sides: [(points: [CGPoint], start: CGPoint, end: CGPoint)] = [
            // Left
            ([CGPoint(x: 0, y: 0), CGPoint(x: depth, y: depth), CGPoint(x: depth, y: h - depth), CGPoint(x: 0, y: h)],
             CGPoint(x: 0, y: 0), CGPoint(x: depth, y: 0)),
            // Right
            ([CGPoint(x: w, y: 0), CGPoint(x: w, y: h), CGPoint(x: w - depth, y: h - depth), CGPoint(x: w - depth, y: depth)],
             CGPoint(x: w, y: 0), CGPoint(x: w - depth, y: 0)),
            // Bottom
            ([CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w - depth, y: depth), CGPoint(x: depth, y: depth)],
             CGPoint(x: 0, y: 0), CGPoint(x: 0, y: depth)),
            // Top
            ([CGPoint(x: 0, y: h), CGPoint(x: depth, y: h - depth), CGPoint(x: w - depth, y: h - depth), CGPoint(x: w, y: h)],
             CGPoint(x: 0, y: h), CGPoint(x: 0, y: h - depth)),
        ]

        for side in sides {
            ctx.saveGState()
            let clip = CGMutablePath()
            clip.addLines(between: side.points)
            clip.closeSubpath()
            ctx.addPath(clip)
            ctx.clip()
            ctx.drawLinearGradient(gradient, start: side.start, end: side.end, options: [])
            ctx.restoreGState()
        }
    }

    private func blendColor(from a: NSColor, to b: NSColor, t: CGFloat) -> NSColor {
        let ca = a.usingColorSpace(.sRGB) ?? a
        let cb = b.usingColorSpace(.sRGB) ?? b
        let clamped = min(max(t, 0), 1)
        return NSColor(
            srgbRed: ca.redComponent + (cb.redComponent - ca.redComponent) * clamped,
            green: ca.greenComponent + (cb.greenComponent - ca.greenComponent) * clamped,
            blue: ca.blueComponent + (cb.blueComponent - ca.blueComponent) * clamped,
            alpha: ca.alphaComponent + (cb.alphaComponent - ca.alphaComponent) * clamped
        )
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

/// A single dual-tone L-shaped corner bracket, hosted in its own tiny click-through panel at rest.
final class CornerView: NSView {
    private let corner: OverlayCorner

    init(corner: OverlayCorner) {
        self.corner = corner
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        let w = OverlayStyle.cornerStrokeWidth
        strokeBracket(inset: w / 2, width: w, color: OverlayStyle.cornerOuterColor)
        strokeBracket(inset: w * 1.5, width: w, color: OverlayStyle.cornerInnerColor)
    }

    private func strokeBracket(inset: CGFloat, width: CGFloat, color: NSColor) {
        let path = NSBezierPath()
        switch corner {
        case .bottomLeft:
            path.move(to: NSPoint(x: inset, y: bounds.maxY))
            path.line(to: NSPoint(x: inset, y: inset))
            path.line(to: NSPoint(x: bounds.maxX, y: inset))
        case .bottomRight:
            path.move(to: NSPoint(x: bounds.minX, y: inset))
            path.line(to: NSPoint(x: bounds.maxX - inset, y: inset))
            path.line(to: NSPoint(x: bounds.maxX - inset, y: bounds.maxY))
        case .topRight:
            path.move(to: NSPoint(x: bounds.maxX - inset, y: bounds.minY))
            path.line(to: NSPoint(x: bounds.maxX - inset, y: bounds.maxY - inset))
            path.line(to: NSPoint(x: bounds.minX, y: bounds.maxY - inset))
        case .topLeft:
            path.move(to: NSPoint(x: bounds.maxX, y: bounds.maxY - inset))
            path.line(to: NSPoint(x: inset, y: bounds.maxY - inset))
            path.line(to: NSPoint(x: inset, y: bounds.minY))
        }
        path.lineWidth = width
        color.setStroke()
        path.stroke()
    }
}

/// Which edge of the precision rectangle an `EdgeSpotlightView` illuminates.
enum OverlayEdge: CaseIterable {
    case left, right, bottom, top

    @MainActor func frame(in rect: NSRect) -> NSRect {
        let depth = min(OverlayStyle.spotlightDepth, rect.width / 4, rect.height / 4)
        switch self {
        case .left: return NSRect(x: rect.minX, y: rect.minY, width: depth, height: rect.height)
        case .right: return NSRect(x: rect.maxX - depth, y: rect.minY, width: depth, height: rect.height)
        case .bottom: return NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: depth)
        case .top: return NSRect(x: rect.minX, y: rect.maxY - depth, width: rect.width, height: depth)
        }
    }

    /// Whether a spotlight disc centered at `center` with `radius` reaches this edge strip.
    @MainActor func intersects(center: NSPoint, radius: CGFloat, in rect: NSRect) -> Bool {
        let f = frame(in: rect)
        let dx = center.x - min(max(center.x, f.minX), f.maxX)
        let dy = center.y - min(max(center.y, f.minY), f.maxY)
        return dx * dx + dy * dy < radius * radius
    }
}

/// Click-through edge strip that renders a soft inward wash and crisp boundary filament
/// masked by a radial spotlight centered on the pen. Each edge is clipped to a 45° mitered
/// trapezoid so adjacent edges meet seamlessly at corners with no overlap.
final class EdgeSpotlightView: NSView {
    private let edge: OverlayEdge
    private var localCenter = NSPoint.zero
    private var radius: CGFloat = 0
    private var envelope: CGFloat = 0

    init(edge: OverlayEdge) {
        self.edge = edge
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(localCenter: NSPoint, radius: CGFloat, envelope: CGFloat) {
        self.localCenter = localCenter
        self.radius = radius
        self.envelope = envelope
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard envelope > 0.001, radius > 0, bounds.width > 0, bounds.height > 0,
              let ctx = NSGraphicsContext.current?.cgContext
        else { return }

        let baseColor = OverlayStyle.spotlightColor.usingColorSpace(.sRGB) ?? OverlayStyle.spotlightColor
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)

        // Clip to a 45° mitered trapezoid so orthogonal edge panels never double-draw at corners.
        ctx.addPath(miterPath())
        ctx.clip()

        // 1. Soft inward wash decaying quadratically from the edge inward.
        let washMax = OverlayStyle.spotlightWashAlpha * envelope
        let washLocations: [CGFloat] = [0.0, 0.25, 0.50, 0.75, 1.0]
        let washColors = washLocations.map { t -> CGColor in
            let falloff = (1 - t) * (1 - t)
            return baseColor.withAlphaComponent(washMax * falloff).cgColor
        } as CFArray
        if let washGradient = CGGradient(colorsSpace: colorSpace, colors: washColors, locations: washLocations) {
            let (start, end) = inwardGradientEndpoints()
            ctx.drawLinearGradient(washGradient, start: start, end: end, options: [])
        }

        // 2. Crisp illuminated filament right along the precision boundary.
        ctx.setBlendMode(.copy)
        ctx.setFillColor(baseColor.withAlphaComponent(OverlayStyle.spotlightLineAlpha * envelope).cgColor)
        ctx.fill(filamentRect())

        // 3. Radial spotlight mask centered on the smoothed pen position (same screen-space gradient
        //    across adjacent edges, so corners blend seamlessly).
        ctx.setBlendMode(.destinationIn)
        let maskLocations: [CGFloat] = [0.0, 0.25, 0.50, 0.75, 1.0]
        let maskColors = maskLocations.map { t -> CGColor in
            let k = 1 - t * t
            return NSColor.white.withAlphaComponent(k * k).cgColor
        } as CFArray
        if let maskGradient = CGGradient(colorsSpace: colorSpace, colors: maskColors, locations: maskLocations) {
            ctx.drawRadialGradient(
                maskGradient,
                startCenter: localCenter,
                startRadius: 0,
                endCenter: localCenter,
                endRadius: radius,
                options: [.drawsAfterEndLocation]
            )
        }

        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    private func miterPath() -> CGPath {
        let path = CGMutablePath()
        let w = bounds.width
        let h = bounds.height
        switch edge {
        case .left:
            let d = min(w, h / 2)
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: d, y: d))
            path.addLine(to: CGPoint(x: d, y: h - d))
            path.addLine(to: CGPoint(x: 0, y: h))
        case .right:
            let d = min(w, h / 2)
            path.move(to: CGPoint(x: w, y: 0))
            path.addLine(to: CGPoint(x: w, y: h))
            path.addLine(to: CGPoint(x: w - d, y: h - d))
            path.addLine(to: CGPoint(x: w - d, y: d))
        case .bottom:
            let d = min(h, w / 2)
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: w, y: 0))
            path.addLine(to: CGPoint(x: w - d, y: d))
            path.addLine(to: CGPoint(x: d, y: d))
        case .top:
            let d = min(h, w / 2)
            path.move(to: CGPoint(x: 0, y: h))
            path.addLine(to: CGPoint(x: d, y: h - d))
            path.addLine(to: CGPoint(x: w - d, y: h - d))
            path.addLine(to: CGPoint(x: w, y: h))
        }
        path.closeSubpath()
        return path
    }

    private func inwardGradientEndpoints() -> (CGPoint, CGPoint) {
        switch edge {
        case .left: return (CGPoint(x: 0, y: 0), CGPoint(x: bounds.width, y: 0))
        case .right: return (CGPoint(x: bounds.width, y: 0), CGPoint(x: 0, y: 0))
        case .bottom: return (CGPoint(x: 0, y: 0), CGPoint(x: 0, y: bounds.height))
        case .top: return (CGPoint(x: 0, y: bounds.height), CGPoint(x: 0, y: 0))
        }
    }

    private func filamentRect() -> CGRect {
        let lw = min(OverlayStyle.spotlightLineWidth, bounds.width, bounds.height)
        switch edge {
        case .left: return CGRect(x: 0, y: 0, width: lw, height: bounds.height)
        case .right: return CGRect(x: bounds.width - lw, y: 0, width: lw, height: bounds.height)
        case .bottom: return CGRect(x: 0, y: 0, width: bounds.width, height: lw)
        case .top: return CGRect(x: 0, y: bounds.height - lw, width: bounds.width, height: lw)
        }
    }
}

/// Click-through overlay that draws electric Tesla-coil arcs from any approaching edge(s)
/// of the precision rectangle to the pen position.
final class TeslaArcView: NSView {
    private var localPen = NSPoint.zero
    private var threshold: CGFloat = 0
    private var presence: CGFloat = 0
    private var time: CFTimeInterval = 0

    func update(localPen: NSPoint, threshold: CGFloat, presence: CGFloat, time: CFTimeInterval) {
        self.localPen = localPen
        self.threshold = threshold
        self.presence = presence
        self.time = time
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard presence > 0.001, threshold > 0, bounds.width > 0, bounds.height > 0,
              let ctx = NSGraphicsContext.current?.cgContext
        else { return }

        let px = min(max(localPen.x, 0), bounds.width)
        let py = min(max(localPen.y, 0), bounds.height)
        let pen = CGPoint(x: px, y: py)

        let edges: [(index: UInt64, distance: CGFloat, anchor: CGPoint, tangent: CGPoint)] = [
            (0, px, CGPoint(x: 0, y: py), CGPoint(x: 0, y: 1)),
            (1, bounds.width - px, CGPoint(x: bounds.width, y: py), CGPoint(x: 0, y: 1)),
            (2, py, CGPoint(x: px, y: 0), CGPoint(x: 1, y: 0)),
            (3, bounds.height - py, CGPoint(x: px, y: bounds.height), CGPoint(x: 1, y: 0)),
        ]

        let bucket = UInt64(max(0, time * OverlayStyle.arcCrackleHz))
        var maxStrength: CGFloat = 0

        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        for e in edges where e.distance < threshold {
            let u = 1 - e.distance / threshold
            let strength = u * u * (3 - 2 * u) * presence
            guard strength > 0.01 else { continue }
            maxStrength = max(maxStrength, strength)

            // Contact flare where the arc strikes the boundary edge.
            drawFlare(in: ctx, at: e.anchor, radius: 13 * (0.45 + 0.55 * strength), alpha: 0.85 * strength)

            if e.distance >= 3 {
                var rng = SplitMix64(seed: (bucket &* 0x9E37_79B9_7F4A_7C15) ^ (e.index &+ 1) &* 0xBF58_476D_1CE4_E5B9)
                let primary = buildBolt(from: e.anchor, to: pen, roughness: 0.24, rng: &rng)
                strokeBolt(primary, in: ctx, strength: strength, scale: 1.0)

                // Secondary forked tendril once the pen gets close.
                if strength > 0.45, e.distance >= 10 {
                    let tendrilStrength = min(1, (strength - 0.45) / 0.55) * strength
                    let shift = CGFloat(rng.nextSignedUnit()) * min(16, e.distance * 0.45)
                    let altAnchor = CGPoint(
                        x: min(max(e.anchor.x + e.tangent.x * shift, 0), bounds.width),
                        y: min(max(e.anchor.y + e.tangent.y * shift, 0), bounds.height)
                    )
                    let secondary = buildBolt(from: altAnchor, to: pen, roughness: 0.34, rng: &rng)
                    strokeBolt(secondary, in: ctx, strength: tendrilStrength * 0.65, scale: 0.65)
                }
            }
        }

        if maxStrength > 0.01 {
            drawFlare(in: ctx, at: pen, radius: 5.5 * (0.5 + 0.5 * maxStrength), alpha: 0.45 * maxStrength)
        }

        ctx.restoreGState()
    }

    private func buildBolt(from a: CGPoint, to b: CGPoint, roughness: CGFloat, rng: inout SplitMix64) -> CGPath {
        let length = hypot(b.x - a.x, b.y - a.y)
        let subdivisions = length >= 36 ? 4 : 3
        var points = [a, b]
        var amplitude = length * roughness

        for _ in 0..<subdivisions {
            var next: [CGPoint] = []
            next.reserveCapacity(points.count * 2 - 1)
            for i in 0..<(points.count - 1) {
                let p = points[i]
                let q = points[i + 1]
                let dx = q.x - p.x
                let dy = q.y - p.y
                let segLen = hypot(dx, dy)
                var mid = CGPoint(x: (p.x + q.x) * 0.5, y: (p.y + q.y) * 0.5)
                if segLen > 0.001 {
                    let nx = -dy / segLen
                    let ny = dx / segLen
                    let offset = CGFloat(rng.nextSignedUnit()) * amplitude
                    mid.x += nx * offset
                    mid.y += ny * offset
                }
                next.append(p)
                next.append(mid)
            }
            next.append(points[points.count - 1])
            points = next
            amplitude *= 0.54
        }

        let path = CGMutablePath()
        path.addLines(between: points)
        return path
    }

    private func strokeBolt(_ path: CGPath, in ctx: CGContext, strength: CGFloat, scale: CGFloat) {
        // 1. Rich outer electric-blue halo (high contrast on white pages, dark mode, and orange drag borders).
        ctx.addPath(path)
        ctx.setLineWidth(7.5 * scale)
        ctx.setStrokeColor(OverlayStyle.arcOuterColor.withAlphaComponent(0.32 * strength).cgColor)
        ctx.strokePath()

        // 2. Bright electric-cyan plasma sheath.
        ctx.addPath(path)
        ctx.setLineWidth(3.0 * scale)
        ctx.setStrokeColor(OverlayStyle.arcMidColor.withAlphaComponent(0.75 * strength).cgColor)
        ctx.strokePath()

        // 3. Razor-sharp hot white core.
        ctx.addPath(path)
        ctx.setLineWidth(1.2 * scale)
        ctx.setStrokeColor(OverlayStyle.arcCoreColor.withAlphaComponent(0.95 * strength).cgColor)
        ctx.strokePath()
    }

    private func drawFlare(in ctx: CGContext, at center: CGPoint, radius: CGFloat, alpha: CGFloat) {
        guard radius > 0.5, alpha > 0.005 else { return }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let locations: [CGFloat] = [0.0, 0.35, 0.7, 1.0]
        let colors: [CGColor] = [
            OverlayStyle.arcCoreColor.withAlphaComponent(alpha).cgColor,
            OverlayStyle.arcMidColor.withAlphaComponent(alpha * 0.65).cgColor,
            OverlayStyle.arcOuterColor.withAlphaComponent(alpha * 0.25).cgColor,
            OverlayStyle.arcOuterColor.withAlphaComponent(0).cgColor,
        ]
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: locations) else {
            return
        }
        ctx.drawRadialGradient(
            gradient,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: radius,
            options: []
        )
    }
}

private struct SplitMix64 {
    var state: UInt64

    init(seed: UInt64) {
        state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform random value in [-1, 1].
    mutating func nextSignedUnit() -> Double {
        let unit = Double(next() >> 11) * (1.0 / Double(1 << 53))
        return unit * 2.0 - 1.0
    }
}
