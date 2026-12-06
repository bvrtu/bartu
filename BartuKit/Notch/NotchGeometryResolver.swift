import AppKit

/// Finds the screen and notch rect to present on.
///
/// Notch dimensions are never hardcoded: on macOS 12+ a notched display
/// reports a non-zero `safeAreaInsets.top` and the two menu-bar areas on
/// either side of the notch through `auxiliaryTopLeftArea` /
/// `auxiliaryTopRightArea`. The notch is whatever lies between them.
@MainActor
enum NotchGeometryResolver {
    /// Picks the geometry to use right now.
    ///
    /// 1. The built-in display, if it has a notch.
    /// 2. Otherwise (clamshell, external monitor, non-notch Mac) a simulated
    ///    island on the main screen — unless the user disabled that.
    static func resolve(
        screens: [NSScreen] = NSScreen.screens,
        noNotchBehavior: NoNotchBehavior,
        choice: IslandDisplayChoice = .automatic,
        disabledDisplays: Set<String> = [],
        pointer: CGPoint = NSEvent.mouseLocation
    ) -> NotchGeometry? {
        let enabled = screens.filter { !disabledDisplays.contains($0.displayUUID ?? "") }
        guard let screen = pickScreen(enabled, choice: choice, pointer: pointer) else { return nil }
        if let geometry = physicalGeometry(for: screen) { return geometry }
        guard noNotchBehavior == .simulatedIsland else { return nil }
        return simulatedGeometry(for: screen)
    }

    /// Display for a choice (among the enabled ones).
    static func pickScreen(_ screens: [NSScreen], choice: IslandDisplayChoice, pointer: CGPoint) -> NSScreen? {
        switch choice {
        case .automatic:
            return screens.first { $0.isBuiltIn && physicalGeometry(for: $0) != nil }
                ?? screens.first { physicalGeometry(for: $0) != nil }
                ?? screens.first { $0 == NSScreen.main }
                ?? screens.first
        case .mainDisplay:
            return screens.first { $0 == NSScreen.main } ?? screens.first
        case .pointerDisplay:
            return screens.first { $0.frame.contains(pointer) } ?? screens.first { $0 == NSScreen.main } ?? screens.first
        }
    }

    static func physicalGeometry(for screen: NSScreen) -> NotchGeometry? {
        guard let rect = notchRect(
            screenFrame: screen.frame,
            safeAreaTop: screen.safeAreaInsets.top,
            auxiliaryLeftWidth: screen.auxiliaryTopLeftArea?.width,
            auxiliaryRightWidth: screen.auxiliaryTopRightArea?.width
        ) else { return nil }

        return NotchGeometry(
            kind: .physical,
            screenFrame: screen.frame,
            visibleFrame: screen.visibleFrame,
            notchRect: rect,
            backingScaleFactor: screen.backingScaleFactor,
            displayID: screen.displayID
        )
    }

    /// Displays without a notch get a floating pill: the "notch" is a
    /// zero-width header row of the MacBook notch height, so compact wings
    /// join into one pill and layouts designed around the notch still fit.
    static func simulatedGeometry(for screen: NSScreen) -> NotchGeometry {
        let height = NotchStyle.pillHeaderHeight
        let rect = CGRect(
            x: screen.frame.midX,
            y: screen.frame.maxY - height,
            width: 0,
            height: height
        )
        return NotchGeometry(
            kind: .simulated,
            screenFrame: screen.frame,
            visibleFrame: screen.visibleFrame,
            notchRect: rect,
            backingScaleFactor: screen.backingScaleFactor,
            displayID: screen.displayID
        )
    }

    /// Pure notch computation (unit tested).
    nonisolated static func notchRect(
        screenFrame: CGRect,
        safeAreaTop: CGFloat,
        auxiliaryLeftWidth: CGFloat?,
        auxiliaryRightWidth: CGFloat?
    ) -> CGRect? {
        guard safeAreaTop > 0,
              let left = auxiliaryLeftWidth, let right = auxiliaryRightWidth,
              left > 0, right > 0 else { return nil }
        let width = screenFrame.width - left - right
        // Sanity check: a notch is a small part of the top edge. Anything else
        // means the display reported something we don't understand.
        guard width > 0, width < screenFrame.width / 2 else { return nil }
        return CGRect(
            x: screenFrame.minX + left,
            y: screenFrame.maxY - safeAreaTop,
            width: width,
            height: safeAreaTop
        )
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// Stable per-display identifier (survives reconnects and reboots).
    var displayUUID: String? {
        guard let displayID, let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    var isBuiltIn: Bool {
        guard let displayID else { return false }
        return CGDisplayIsBuiltin(displayID) != 0
    }
}
