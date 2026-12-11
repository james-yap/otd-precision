import AppKit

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
    private static let areaFractions: [(title: String, value: CGFloat)] = [
        ("1/2 of screen", 1.0 / 2), ("1/3 of screen", 1.0 / 3), ("1/4 of screen", 1.0 / 4),
    ]

    private let defaults = UserDefaults.standard
    private let bridge = BridgeClient()
    private let dragButtonFix = DragButtonFix()  // OTD workaround, see DragButtonFix.swift
    private var overlay: OverlayController!
    private var statusItem: NSStatusItem!
    private var toggleItem: NSMenuItem!
    private var areaItems: [NSMenuItem] = []
    private var tabItem: NSMenuItem!

    private var active: Bool {
        didSet { defaults.set(active, forKey: "active"); stateChanged() }
    }
    private var fraction: CGFloat {
        didSet { defaults.set(Double(fraction), forKey: "fraction") }
    }
    private var showTab: Bool {
        didSet { defaults.set(showTab, forKey: "showTab"); stateChanged() }
    }
    private var rect: NSRect {
        didSet { defaults.set(NSStringFromRect(rect), forKey: "rect") }
    }

    override init() {
        active = defaults.object(forKey: "active") as? Bool ?? true
        fraction = CGFloat(defaults.object(forKey: "fraction") as? Double ?? 1.0 / 2)
        rect = defaults.string(forKey: "rect").map(NSRectFromString) ?? .zero
        showTab = defaults.bool(forKey: "showTab")
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        overlay = OverlayController { [weak self] proposed in self?.move(to: proposed) }
        buildMenu()
        rect = fitted(rect.isEmpty ? centered(on: NSScreen.screens[0]) : rect)

        bridge.onConnect = { [weak self] in self?.sendState() }
        bridge.onDragHeld = { [weak self] held in self?.overlay.dragHeld = held }
        bridge.start()
        dragButtonFix.start()

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.rect = self.fitted(self.rect)
                self.stateChanged()
            }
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

        tabItem = menu.addItem(withTitle: "Show Label Tab", action: #selector(toggleTab), keyEquivalent: "")
        tabItem.target = self
        let center = menu.addItem(withTitle: "Center on Screen", action: #selector(centerOnScreen), keyEquivalent: "")
        center.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    @objc private func toggleActive() { active.toggle() }
    @objc private func toggleTab() { showTab.toggle() }

    @objc private func chooseArea(_ sender: NSMenuItem) {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        fraction = Self.areaFractions[sender.tag].value
        rect = fitted(NSRect(x: center.x - 1, y: center.y - 1, width: 2, height: 2))
        stateChanged()
    }

    @objc private func centerOnScreen() {
        rect = centered(on: screen(for: rect))
        stateChanged()
    }

    private func move(to proposed: NSRect) {
        rect = fitted(proposed)
        stateChanged()
    }

    private func stateChanged() {
        toggleItem.state = active ? .on : .off
        tabItem.state = showTab ? .on : .off
        statusItem.button?.appearsDisabled = !active
        for item in areaItems {
            item.state = abs(Self.areaFractions[item.tag].value - fraction) < 0.001 ? .on : .off
        }
        overlay.show(rect, visible: active, showTab: showTab)
        sendState()
    }

    private func sendState() {
        // CoreGraphics global coordinates: origin at the top-left of the main display, y down.
        let mainHeight = NSScreen.screens[0].frame.height
        let r = [rect.minX, mainHeight - rect.maxY, rect.width, rect.height].map { Double($0) }
        bridge.send(#"{"active":\#(active),"rect":[\#(r[0]),\#(r[1]),\#(r[2]),\#(r[3])]}"#)
    }

    /// Sizes the rectangle to `fraction` of the screen under its center and keeps it on that screen.
    private func fitted(_ proposed: NSRect) -> NSRect {
        let frame = screen(for: proposed).frame
        let size = NSSize(width: (frame.width * fraction).rounded(), height: (frame.height * fraction).rounded())
        let x = min(max(proposed.midX - size.width / 2, frame.minX), frame.maxX - size.width)
        let y = min(max(proposed.midY - size.height / 2, frame.minY), frame.maxY - size.height)
        return NSRect(origin: NSPoint(x: x.rounded(), y: y.rounded()), size: size)
    }

    private func centered(on screen: NSScreen) -> NSRect {
        let frame = screen.frame
        return fitted(NSRect(x: frame.midX - 1, y: frame.midY - 1, width: 2, height: 2))
    }

    private func screen(for rect: NSRect) -> NSScreen {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let screens = NSScreen.screens
        return screens.first { $0.frame.contains(center) }
            ?? screens.min { distance(center, $0.frame) < distance(center, $1.frame) }!
    }

    private func distance(_ point: NSPoint, _ frame: NSRect) -> CGFloat {
        hypot(point.x - min(max(point.x, frame.minX), frame.maxX), point.y - min(max(point.y, frame.minY), frame.maxY))
    }
}
