#if DEBUG
import AppKit
import CoreGraphics

/// DEBUG only: drives the real pointer over the notch so hover, click and
/// scrub can be verified end-to-end (the app is already an Accessibility
/// client, which event posting requires). Screenshots are taken outside the
/// app — it never needs Screen Recording.
///
/// `scripts/debug-command.sh "pointer:move 112 16 wait 0.5 down up"`
/// Offsets are points from the top-center of the notch display. The
/// pointer is restored at the end.
enum DebugPointerDriver {
    static func run(_ script: String) {
        let ops = script.split(separator: " ").map(String.init)
        DispatchQueue.global(qos: .userInitiated).async {
            execute(ops)
        }
    }

    private static func execute(_ input: [String]) {
        guard CGPreflightPostEventAccess() else {
            Log.app.notice("DEBUG pointer: event posting not allowed")
            return
        }
        let screens = NSScreen.screens
        guard let primary = screens.first,
              let builtIn = screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? screens.first else { return }
        let origin = CGPoint(x: builtIn.frame.midX, y: primary.frame.maxY - builtIn.frame.maxY)
        let source = CGEventSource(stateID: .hidSystemState)
        let saved = CGEvent(source: nil)?.location ?? .zero
        var current = saved
        var isDown = false

        func post(_ type: CGEventType, _ point: CGPoint) {
            CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            current = point
        }
        func glide(to target: CGPoint, steps: Int) {
            let start = current
            for i in 1...steps {
                let t = CGFloat(i) / CGFloat(steps)
                post(isDown ? .leftMouseDragged : .mouseMoved,
                     CGPoint(x: start.x + (target.x - start.x) * t, y: start.y + (target.y - start.y) * t))
                usleep(16_000)
            }
        }

        var ops = input
        func next() -> Double { ops.isEmpty ? 0 : Double(ops.removeFirst()) ?? 0 }
        while !ops.isEmpty {
            switch ops.removeFirst() {
            case "move":
                let dx = next(), dy = next()
                glide(to: CGPoint(x: origin.x + dx, y: origin.y + dy), steps: isDown ? 24 : 12)
            case "down":
                isDown = true
                post(.leftMouseDown, current)
            case "up":
                isDown = false
                post(.leftMouseUp, current)
            case "wait":
                usleep(useconds_t(next() * 1_000_000))
            case "hotkeyClipboard":
                // ⌃⌘V (V = 9): caught by our Carbon hot key before any app.
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: down)
                    event?.flags = [.maskControl, .maskCommand]
                    event?.post(tap: .cghidEventTap)
                }
            case "typeApple":
                // Only used while our panel is key (verified by the caller).
                for (code, character) in zip([CGKeyCode(0), 35, 35, 37, 14], Array("apple".utf16)) {
                    for down in [true, false] {
                        let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
                        var unit = character
                        event?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit)
                        event?.post(tap: .cghidEventTap)
                    }
                    usleep(40_000)
                }
            case "arrowDown":
                for down in [true, false] {
                    CGEvent(keyboardEventSource: source, virtualKey: 125, keyDown: down)?.post(tap: .cghidEventTap)
                }
            case "escape":
                for down in [true, false] {
                    CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap)
                }
            case "restore":
                CGWarpMouseCursorPosition(saved)
            default:
                break
            }
        }
        if isDown { post(.leftMouseUp, current) }
    }
}
#endif
