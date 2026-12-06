import SwiftUI

/// Shown once after data came over from an earlier product identity.
struct IdentityMigrationNotice {
    let legacyName: String
    /// The old app is still running (it would show a second island).
    var legacyAppRunning: Bool
    let quitLegacyApp: () -> Void
}

struct OnboardingView: View {
    let permissions: AccessibilityPermissionManager
    var migration: IdentityMigrationNotice? = nil
    let onRequest: () -> Void
    let onOpenSettings: () -> Void
    let onClose: () -> Void
    @State private var quitRequested = false

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.top, 28)
                .padding(.bottom, migration == nil ? 20 : 12)

            if let migration {
                migrationNotice(migration)
                    .padding(.horizontal, 32)
                    .padding(.bottom, 14)
            }

            VStack(alignment: .leading, spacing: 14) {
                Text("Notifications in the notch need Accessibility access, to read the banners macOS displays.")
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 8) {
                    bullet("lock.shield", "Notification text is processed locally, on this Mac.")
                    bullet("network.slash", "No analytics or telemetry. Notification content never leaves this Mac; the network is used only for services you can see in Settings (such as official app icons).")
                    bullet("tray", "No notification history is stored.")
                    bullet("hand.raised", "Nothing else is asked now. Other features ask for their permission the first time you use them. Full Disk Access is never requested.")
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 32)

            Spacer(minLength: 20)

            status
                .padding(.horizontal, 32)
                .padding(.bottom, 16)

            footer
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .background(.bar)
        }
        .frame(width: 460, height: migration == nil ? 440 : 580)
    }

    private var header: some View {
        VStack(spacing: 12) {
            BrandAssets.NotchMark(width: 72)
            Text("Allow Accessibility Access")
                .font(.system(size: 20, weight: .semibold))
            Text("\(ProductIdentity.displayName) shows your Mac's notifications in the notch.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var status: some View {
        HStack(spacing: 8) {
            if permissions.isTrusted {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Access granted — you're all set.")
            } else {
                ProgressView().controlSize(.small)
                Text("Waiting for access… Turn on \(ProductIdentity.displayName) in System Settings › Privacy & Security › Accessibility.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
        .animation(.default, value: permissions.isTrusted)
    }

    private var footer: some View {
        HStack {
            Button(permissions.isTrusted ? "Done" : "Not Now", action: onClose)
                .keyboardShortcut(.cancelAction)
            Spacer()
            if !permissions.isTrusted {
                Button("Request Access", action: onRequest)
                Button("Open System Settings", action: onOpenSettings)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func migrationNotice(_ notice: IdentityMigrationNotice) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("\(ProductIdentity.displayName) has a new application identity. macOS may ask you to grant permissions again.",
                  systemImage: "arrow.triangle.2.circlepath")
                .font(.system(size: 12, weight: .semibold))
            Text("Your settings, clipboard history, boards and app icons came over from \(notice.legacyName). Turn on Launch at Login again in Settings › General if you use it.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            if notice.legacyAppRunning, !quitRequested {
                HStack {
                    Text("\(notice.legacyName) is still running.").font(.system(size: 11))
                    Spacer()
                    Button("Quit \(notice.legacyName)") {
                        quitRequested = true
                        notice.quitLegacyApp()
                    }
                    .controlSize(.small)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
    }

    private func bullet(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .frame(width: 16)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
