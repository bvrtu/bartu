import AppKit

/// An Apple system component that posts notifications through a bundle in
/// `/System/Library/UserNotifications/Bundles` (Software Update, Focus,
/// Low Battery, Wi-Fi, Login Items, …). These aren't apps, but each one
/// declares the artwork its banner shows in `UNUserNotificationCenter`:
///
///     UNNotificationIcons = {
///         UNNotificationIconApplicationIdentifier = com.apple.AppStore   // an app's icon
///         UNNotificationIconDefault = LowBattery                         // image in Assets.car
///     }
struct SystemNotificationBundle: Sendable, Hashable {
    enum IconReference: Sendable, Hashable {
        /// Use the icon of this application.
        case application(String)
        /// Named image in the bundle's resources / asset catalog.
        case asset(String)
        /// No declared artwork.
        case none
    }

    let bundleIdentifier: String
    let url: URL
    let displayName: String
    let icon: IconReference
}

enum SystemNotificationBundleIndex {
    static let directory = URL(fileURLWithPath: "/System/Library/UserNotifications/Bundles", isDirectory: true)

    /// Normalized display name (incl. the user's languages) → bundle.
    static func build(
        directory: URL = directory,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> [String: SystemNotificationBundle] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        var index: [String: SystemNotificationBundle] = [:]
        for url in entries where url.pathExtension == "bundle" {
            guard let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier else { continue }
            let info = bundle.infoDictionary ?? [:]
            var names = Set<String>()
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let name = info[key] as? String, isHumanName(name, identifier: identifier) { names.insert(name) }
            }
            names.formUnion(ApplicationIndex.userLanguageNames(of: bundle, preferredLanguages: preferredLanguages)
                .filter { isHumanName($0, identifier: identifier) })
            guard let display = names.sorted().first else { continue }
            let record = SystemNotificationBundle(
                bundleIdentifier: identifier, url: url, displayName: display, icon: iconReference(info)
            )
            for name in names {
                let key = ApplicationIndex.normalize(name)
                if !key.isEmpty, index[key] == nil { index[key] = record }
            }
        }
        return index
    }

    static func iconReference(_ info: [String: Any]) -> SystemNotificationBundle.IconReference {
        let center = info["UNUserNotificationCenter"] as? [String: Any]
        let icons = center?["UNNotificationIcons"] as? [String: Any]
        if let application = icons?["UNNotificationIconApplicationIdentifier"] as? String, !application.isEmpty {
            return .application(application)
        }
        if let name = icons?["UNNotificationIconDefault"] as? String, !name.isEmpty {
            return .asset(name)
        }
        if let name = (info["CFBundleIconName"] ?? info["CFBundleIconFile"]) as? String, !name.isEmpty {
            return .asset(name)
        }
        return .none
    }

    /// Bundle names like "com.apple.battery-monitor" are identifiers, not
    /// something a banner would display.
    static func isHumanName(_ name: String, identifier: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return !trimmed.isEmpty && trimmed != identifier && !trimmed.hasPrefix("com.apple.")
    }

    /// Real artwork for a system bundle, or `nil` if it declares none.
    @MainActor
    static func icon(for bundle: SystemNotificationBundle) -> NSImage? {
        let image: NSImage?
        switch bundle.icon {
        case .application(let identifier):
            image = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
        case .asset(let name):
            image = Bundle(url: bundle.url)?.image(forResource: name)
        case .none:
            image = nil
        }
        image?.size = NSSize(width: 128, height: 128)
        return image
    }
}
