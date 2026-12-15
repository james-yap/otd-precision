import AppKit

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
    private var rect: NSRect {
        didSet { defaults.set(NSStringFromRect(rect), forKey: "rect") }
    }

    override init() {
        active = defaults.object(forKey: "active") as? Bool ?? true
        fraction = CGFloat(defaults.object(forKey: "fraction") as? Double ?? 1.0 / 2)
        rect = defaults.string(forKey: "rect").map(NSRectFromString) ?? .zero
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        overlay = OverlayController { [weak self] center in self?.move(to: center) }
        buildMenu()
        rect = fitted(rect.isEmpty ? NSScreen.screens[0].frame.center : rect.center)

        bridge.onConnect = { [weak self] in self?.sendState() }
        bridge.onDragHeld = { [weak self] held in self?.overlay.dragHeld = held }
        bridge.onPenDrag = { [weak self] center in
            guard let self, self.active else { return }
            let y = NSScreen.screens[0].frame.height - center.y
            self.move(to: NSPoint(x: center.x, y: y))
        }
        bridge.start()

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.rect = self.fitted(self.rect.center)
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

        let center = menu.addItem(withTitle: "Center on Screen", action: #selector(centerOnScreen), keyEquivalent: "")
        center.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    @objc private func toggleActive() { active.toggle() }

    @objc private func chooseArea(_ sender: NSMenuItem) {
        fraction = Self.areaFractions[sender.tag].value
        rect = fitted(rect.center)
        stateChanged()
    }

    @objc private func centerOnScreen() {
        move(to: screen(for: rect.center).frame.center)
    }

    private func move(to center: NSPoint) {
        let next = fitted(center)
        guard next != rect else { return }
        rect = next
        stateChanged()
    }

    private func stateChanged() {
        toggleItem.state = active ? .on : .off
        statusItem.button?.appearsDisabled = !active
        for item in areaItems {
            item.state = abs(Self.areaFractions[item.tag].value - fraction) < 0.001 ? .on : .off
        }
        overlay.show(rect, on: screen(for: rect.center).frame, visible: active)
        sendState()
    }

    private func sendState() {
        // CoreGraphics global coordinates: origin at the top-left of the main display, y down.
        let mainHeight = NSScreen.screens[0].frame.height
        let r = cgRect(rect, mainHeight: mainHeight)
        let s = cgRect(screen(for: rect.center).frame, mainHeight: mainHeight)
        bridge.send(
            #"{"active":\#(active),"rect":[\#(r[0]),\#(r[1]),\#(r[2]),\#(r[3])],"screen":[\#(s[0]),\#(s[1]),\#(s[2]),\#(s[3])]}"#
        )
    }

    private func cgRect(_ r: NSRect, mainHeight: CGFloat) -> [Double] {
        [r.minX, mainHeight - r.maxY, r.width, r.height].map { Double($0) }
    }

    /// Sizes the rectangle to `fraction` of the screen under its center and keeps its center on that screen.
    private func fitted(_ center: NSPoint) -> NSRect {
        let frame = screen(for: center).frame
        let size = NSSize(width: (frame.width * fraction).rounded(), height: (frame.height * fraction).rounded())
        let minX = ceil(frame.minX - size.width / 2)
        let maxX = ceil(frame.maxX - size.width / 2) - 1
        let minY = ceil(frame.minY - size.height / 2)
        let maxY = ceil(frame.maxY - size.height / 2) - 1
        let x = min(max((center.x - size.width / 2).rounded(), minX), maxX)
        let y = min(max((center.y - size.height / 2).rounded(), minY), maxY)
        return NSRect(origin: NSPoint(x: x, y: y), size: size)
    }

    private func screen(for center: NSPoint) -> NSScreen {
        let screens = NSScreen.screens
        return screens.first { $0.frame.contains(center) }
            ?? screens.min { distance(center, $0.frame) < distance(center, $1.frame) }!
    }

    private func distance(_ point: NSPoint, _ frame: NSRect) -> CGFloat {
        hypot(point.x - min(max(point.x, frame.minX), frame.maxX), point.y - min(max(point.y, frame.minY), frame.maxY))
    }
}
