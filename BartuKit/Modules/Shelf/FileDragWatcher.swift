import AppKit

/// Notices a drag (files, links, text, images) approaching the notch while our panel is hidden,
/// so the shelf can open as a drop zone before the pointer arrives.
///
/// Global `leftMouseDragged` / `leftMouseUp` monitors (available with the
/// Accessibility trust the app already has) — they only fire during drags,
/// so the idle cost is zero. The drag pasteboard's types are read once per
/// drag session (its change count), never its contents.
@MainActor
final class FileDragWatcher {
    /// true when a file drag enters the zone, false when it leaves / ends.
    var onNearNotch: ((Bool) -> Void)?
    /// Zone in AppKit screen coordinates (around the notch).
    var zone: () -> CGRect? = { nil }

    private var monitors: [Any] = []
    private var checkedChangeCount = -1
    private var isFileDrag = false
    private var isNear = false

    func start() {
        guard monitors.isEmpty else { return }
        if let drag = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.dragged() }
        }) { monitors.append(drag) }
        if let up = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.ended() }
        }) { monitors.append(up) }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        ended()
    }

    private func dragged() {
        let pasteboard = NSPasteboard(name: .drag)
        if pasteboard.changeCount != checkedChangeCount {
            checkedChangeCount = pasteboard.changeCount
            isFileDrag = Self.isShelfable(pasteboard.types ?? [])
        }
        guard isFileDrag, let zone = zone() else { return }
        let near = zone.contains(NSEvent.mouseLocation)
        guard near != isNear else { return }
        isNear = near
        onNearNotch?(near)
    }

    private func ended() {
        isFileDrag = false
        if isNear {
            isNear = false
            onNearNotch?(false)
        }
    }

    /// Files, links, text and images can all go on the shelf.
    nonisolated static func isShelfable(_ types: [NSPasteboard.PasteboardType]) -> Bool {
        types.contains(.fileURL) || types.contains(.URL) || types.contains(.string)
            || types.contains(.png) || types.contains(.tiff)
    }

    /// Zone around a notch: generous sideways, a band below the menu bar.
    static func zone(for geometry: NotchGeometry) -> CGRect {
        let notch = geometry.notchRect
        return CGRect(x: notch.minX - 140, y: notch.minY - 70, width: notch.width + 280, height: notch.height + 70)
    }
}
