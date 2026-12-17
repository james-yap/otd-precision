import AppKit
import CoreGraphics

extension NSRect {
    var center: NSPoint { NSPoint(x: midX, y: midY) }
}

@main
struct PrecisionOverlayMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let controller = AppController()
        app.delegate = controller
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(controller) { app.run() }
    }
}

@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private struct Placement: Codable, Equatable, Sendable {
        var displayUUID: String?
        var relativeX: CGFloat
        var relativeY: CGFloat
        var fallbackCenterX: CGFloat
        var fallbackCenterY: CGFloat
    }

    private static let areaFractions: [(title: String, value: CGFloat)] = [
        ("1/2 of screen", 1.0 / 2), ("1/3 of screen", 1.0 / 3), ("1/4 of screen", 1.0 / 4),
    ]

    private let defaults = UserDefaults.standard
    private let bridge = BridgeClient()
    private var overlay: OverlayController!
    private var statusItem: NSStatusItem!
    private var toggleItem: NSMenuItem!
    private var areaItems: [NSMenuItem] = []

    private var active: Bool {
        didSet { defaults.set(active, forKey: "active"); stateChanged() }
    }
    private var fraction: CGFloat {
        didSet { defaults.set(Double(fraction), forKey: "fraction") }
    }
    private var rect: NSRect
    private var currentScreen: NSScreen?
    private var placement: Placement? {
        didSet {
            guard let placement, let data = try? JSONEncoder().encode(placement) else { return }
            defaults.set(data, forKey: "placement")
        }
    }

    override init() {
        active = defaults.object(forKey: "active") as? Bool ?? true
        fraction = CGFloat(defaults.object(forKey: "fraction") as? Double ?? 1.0 / 2)
        rect = defaults.string(forKey: "rect").map(NSRectFromString) ?? .zero
        if let data = defaults.data(forKey: "placement") {
            placement = try? JSONDecoder().decode(Placement.self, from: data)
        } else {
            placement = nil
        }
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        overlay = OverlayController { [weak self] center in self?.move(to: center) }
        buildMenu()
        resolvePlacement()

        bridge.onConnect = { [weak self] in self?.sendState() }
        bridge.onDragHeld = { [weak self] held in self?.overlay.dragHeld = held }
        bridge.onPenDrag = { [weak self] center in
            guard let self, self.active, let mainScreen = NSScreen.screens.first else { return }
            let y = mainScreen.frame.height - center.y
            self.move(to: NSPoint(x: center.x, y: y))
        }
        bridge.start()

        let applyReflow: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                self?.applyResolvedPlacement()
            }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main,
            using: applyReflow
        )
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: name,
                object: nil,
                queue: .main,
                using: applyReflow
            )
        }
        stateChanged()
    }

    private func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "scope", accessibilityDescription: "Precision mode")

        let menu = NSMenu()
        toggleItem = menu.addItem(withTitle: "Precision Mode", action: #selector(toggleActive), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(.separator())

        let areaMenu = NSMenu()
        for (index, option) in Self.areaFractions.enumerated() {
            let item = areaMenu.addItem(withTitle: option.title, action: #selector(chooseArea(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            areaItems.append(item)
        }
        menu.addItem(withTitle: "Area", action: nil, keyEquivalent: "").submenu = areaMenu

        let center = menu.addItem(withTitle: "Center on Screen", action: #selector(centerOnScreen), keyEquivalent: "")
        center.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    @objc private func toggleActive() { active.toggle() }

    @objc private func chooseArea(_ sender: NSMenuItem) {
        fraction = Self.areaFractions[sender.tag].value
        applyResolvedPlacement()
    }

    @objc private func centerOnScreen() {
        guard let target = currentScreen ?? screen(for: rect.center) else { return }
        move(to: target.frame.center)
    }

    private func move(to center: NSPoint) {
        guard let targetScreen = screen(for: center) else { return }
        let next = fitted(center, on: targetScreen)
        let nextPlacement = makePlacement(for: next.center, on: targetScreen)
        guard next != rect || nextPlacement != placement || targetScreen !== currentScreen else { return }
        placement = nextPlacement
        rect = next
        currentScreen = targetScreen
        defaults.set(NSStringFromRect(rect), forKey: "rect")
        stateChanged()
    }

    private func stateChanged() {
        toggleItem.state = active ? .on : .off
        statusItem.button?.appearsDisabled = !active
        for item in areaItems {
            item.state = abs(Self.areaFractions[item.tag].value - fraction) < 0.001 ? .on : .off
        }
        overlay.show(rect, on: currentScreen, visible: active)
        sendState()
    }

    private func sendState() {
        // CoreGraphics global coordinates: origin at the top-left of the main display, y down.
        guard let mainScreen = NSScreen.screens.first, let targetScreen = currentScreen else { return }
        let mainHeight = mainScreen.frame.height
        let r = cgRect(rect, mainHeight: mainHeight)
        let s = cgRect(targetScreen.frame, mainHeight: mainHeight)
        bridge.send(
            #"{"active":\#(active),"rect":[\#(r[0]),\#(r[1]),\#(r[2]),\#(r[3])],"screen":[\#(s[0]),\#(s[1]),\#(s[2]),\#(s[3])]}"#
        )
    }

    private func cgRect(_ r: NSRect, mainHeight: CGFloat) -> [Double] {
        [r.minX, mainHeight - r.maxY, r.width, r.height].map { Double($0) }
    }

    private func applyResolvedPlacement() {
        resolvePlacement()
        stateChanged()
    }

    /// Derives the active rectangle from the persisted display-relative anchor without mutating it.
    private func resolvePlacement() {
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            currentScreen = nil
            return
        }

        if let placement {
            let targetScreen: NSScreen
            if let uuid = placement.displayUUID,
               let matched = screens.first(where: { displayUUID(for: $0) == uuid })
            {
                targetScreen = matched
            } else {
                let fallbackPoint = NSPoint(x: placement.fallbackCenterX, y: placement.fallbackCenterY)
                targetScreen = screen(for: fallbackPoint, in: screens)
            }
            let frame = targetScreen.frame
            let center = NSPoint(
                x: frame.minX + placement.relativeX * frame.width,
                y: frame.minY + placement.relativeY * frame.height
            )
            rect = fitted(center, on: targetScreen)
            currentScreen = targetScreen
            return
        }

        let initialCenter = rect.isEmpty ? screens[0].frame.center : rect.center
        let initialScreen = screen(for: initialCenter, in: screens)
        let initialRect = fitted(initialCenter, on: initialScreen)
        rect = initialRect
        currentScreen = initialScreen
        placement = makePlacement(for: initialRect.center, on: initialScreen)
        defaults.set(NSStringFromRect(initialRect), forKey: "rect")
    }

    private func makePlacement(for center: NSPoint, on screen: NSScreen) -> Placement {
        let frame = screen.frame
        let relX = frame.width > 0 ? min(max((center.x - frame.minX) / frame.width, 0), 1) : 0.5
        let relY = frame.height > 0 ? min(max((center.y - frame.minY) / frame.height, 0), 1) : 0.5
        return Placement(
            displayUUID: displayUUID(for: screen),
            relativeX: relX,
            relativeY: relY,
            fallbackCenterX: center.x,
            fallbackCenterY: center.y
        )
    }

    private func displayUUID(for screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else {
            return nil
        }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    /// Sizes the rectangle to `fraction` of `screen` and keeps its center on that screen.
    private func fitted(_ center: NSPoint, on screen: NSScreen) -> NSRect {
        let frame = screen.frame
        let size = NSSize(width: (frame.width * fraction).rounded(), height: (frame.height * fraction).rounded())
        let minX = ceil(frame.minX - size.width / 2)
        let maxX = ceil(frame.maxX - size.width / 2) - 1
        let minY = ceil(frame.minY - size.height / 2)
        let maxY = ceil(frame.maxY - size.height / 2) - 1
        let x = min(max((center.x - size.width / 2).rounded(), minX), maxX)
        let y = min(max((center.y - size.height / 2).rounded(), minY), maxY)
        return NSRect(origin: NSPoint(x: x, y: y), size: size)
    }

    private func screen(for center: NSPoint) -> NSScreen? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        return screen(for: center, in: screens)
    }

    private func screen(for center: NSPoint, in screens: [NSScreen]) -> NSScreen {
        screens.first { $0.frame.contains(center) }
            ?? screens.min { distance(center, $0.frame) < distance(center, $1.frame) }!
    }

    private func distance(_ point: NSPoint, _ frame: NSRect) -> CGFloat {
        hypot(point.x - min(max(point.x, frame.minX), frame.maxX), point.y - min(max(point.y, frame.minY), frame.maxY))
    }
}
