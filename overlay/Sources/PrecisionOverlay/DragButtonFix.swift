import ApplicationServices

// WORKAROUND for an OpenTabletDriver bug (0.6.8.1 on macOS), meant to be deleted once OTD ships the fix
// (upstream PR #5182, "MacOS: Preserve button metadata in drag events"). To remove it: delete this file and the
// `dragButtonFix` lines in App.swift.
//
// OTD posts every drag event from a fresh CGEvent, so its drags lose the button number and click state of the press
// that started them: holding a pen button bound to the middle button and moving sends other-mouse-dragged events
// claiming button 0. Apps that check the button (PDF Expert pans on middle-button drags) ignore them. This event tap
// copies the button number and click state from the press onto such drags. Genuine drags always carry a click state,
// so they pass through untouched. Modifying events needs Accessibility permission; until it is granted the tap is
// retried every few seconds.

@MainActor
final class DragButtonFix {
    private var tap: CFMachPort?
    private var retryTimer: Timer?
    /// The press that started the current drag, per button group: left, right, other.
    private var presses: [(button: Int64, clickState: Int64)?] = [nil, nil, nil]

    func start() {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        guard !install() else { return }
        retryTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.install() else { return }
                self.retryTimer?.invalidate()
                self.retryTimer = nil
            }
        }
    }

    private func install() -> Bool {
        let types: [CGEventType] = [
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged,
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | 1 << $1.rawValue }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                let fix = Unmanaged<DragButtonFix>.fromOpaque(refcon!).takeUnretainedValue()
                MainActor.assumeIsolated { fix.handle(type, event) }
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        self.tap = tap
        return true
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            presses[group(type)] = (
                event.getIntegerValueField(.mouseEventButtonNumber),
                event.getIntegerValueField(.mouseEventClickState)
            )
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            presses[group(type)] = nil
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            guard event.getIntegerValueField(.mouseEventClickState) == 0, let press = presses[group(type)] else { return }
            event.setIntegerValueField(.mouseEventButtonNumber, value: press.button)
            event.setIntegerValueField(.mouseEventClickState, value: press.clickState)
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        default:
            break
        }
    }

    private func group(_ type: CGEventType) -> Int {
        switch type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged: 0
        case .rightMouseDown, .rightMouseUp, .rightMouseDragged: 1
        default: 2
        }
    }
}
