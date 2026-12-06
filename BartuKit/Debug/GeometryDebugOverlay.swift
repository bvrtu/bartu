#if DEBUG
import AppKit
import SwiftUI

/// DEBUG-only click-through overlay that outlines the detected notch (red),
/// the screen's center line (blue) and the notch panel frame (green).
@MainActor
final class GeometryDebugOverlay {
    private var panel: NSPanel?
    private let model = OverlayModel()

    @MainActor
    @Observable
    final class OverlayModel {
        var geometry: NotchGeometry?
        var panelFrame: CGRect?
        var overlayFrame: CGRect = .zero
    }

    /// Height of the band at the top of the screen that the overlay covers.
    private let bandHeight: CGFloat = 260

    func update(geometry: NotchGeometry?, panelFrame: CGRect?) {
        model.geometry = geometry
        model.panelFrame = panelFrame
        guard let geometry else {
            panel?.orderOut(nil)
            return
        }
        let frame = CGRect(
            x: geometry.screenFrame.minX,
            y: geometry.screenFrame.maxY - bandHeight,
            width: geometry.screenFrame.width,
            height: bandHeight
        )
        model.overlayFrame = frame
        let panel = panel ?? makePanel()
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NotchPanel()
        panel.level = NSWindow.Level(rawValue: NotchStyle.windowLevel.rawValue + 1)
        panel.ignoresMouseEvents = true
        panel.contentView = NSHostingView(rootView: OverlayView(model: model))
        self.panel = panel
        return panel
    }

    private struct OverlayView: View {
        let model: OverlayModel

        var body: some View {
            Canvas { context, size in
                guard let geometry = model.geometry else { return }
                let origin = model.overlayFrame.origin
                // Screen (AppKit, y up) → view (SwiftUI, y down).
                func convert(_ rect: CGRect) -> CGRect {
                    CGRect(
                        x: rect.minX - origin.x,
                        y: size.height - (rect.maxY - origin.y),
                        width: rect.width,
                        height: rect.height
                    )
                }

                let centerX = geometry.screenFrame.midX - origin.x
                var center = Path()
                center.move(to: CGPoint(x: centerX, y: 0))
                center.addLine(to: CGPoint(x: centerX, y: size.height))
                context.stroke(center, with: .color(.blue), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))

                let notch = convert(geometry.notchRect)
                context.stroke(Path(notch), with: .color(.red), lineWidth: 1)
                var notchCenter = Path()
                notchCenter.move(to: CGPoint(x: notch.midX, y: notch.minY))
                notchCenter.addLine(to: CGPoint(x: notch.midX, y: notch.maxY + 12))
                context.stroke(notchCenter, with: .color(.red), lineWidth: 1)

                if let panelFrame = model.panelFrame {
                    context.stroke(Path(convert(panelFrame)), with: .color(.green), lineWidth: 1)
                }

                let label = "\(geometry.kind.rawValue) notch \(Int(geometry.notchWidth))×\(Int(geometry.notchHeight))pt "
                    + "@\(Int(geometry.backingScaleFactor))x  notchMidX=\(geometry.notchRect.midX) screenMidX=\(geometry.screenFrame.midX)"
                    + (model.panelFrame.map { "  panel=\(Int($0.width))×\(Int($0.height))" } ?? "")
                context.draw(
                    Text(label).font(.system(size: 10, design: .monospaced)).foregroundColor(.red),
                    at: CGPoint(x: size.width / 2, y: size.height - 10)
                )
            }
        }
    }
}
#endif
