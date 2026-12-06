import Foundation

/// A small, deliberately short list of apps whose notifications commonly
/// arrive *mirrored from the iPhone*, where the Mac has no app bundle to take
/// an icon from (e.g. WhatsApp or Instagram installed only on the phone).
///
/// Only used after every system lookup failed (see `AppIdentityResolution`).
/// Icons are drawn locally from a brand color + SF Symbol glyph; nothing is
/// downloaded and no third-party artwork is bundled.
struct KnownAppIdentity: Sendable, Equatable {
    let canonicalName: String
    /// Mac and iOS bundle identifiers.
    let bundleIdentifiers: [String]
    /// Names as they may appear in Notification Center (compared normalized).
    let aliases: [String]
    /// SF Symbol names, first available wins.
    let glyphs: [String]
    /// Background gradient, top-leading → bottom-trailing (RGB hex).
    let colors: [UInt32]
    let glyphColor: UInt32
    /// Sender + subject layout.
    let isMail: Bool

    init(
        _ canonicalName: String,
        bundleIdentifiers: [String],
        aliases: [String] = [],
        glyphs: [String],
        colors: [UInt32],
        glyphColor: UInt32 = 0xFFFFFF,
        isMail: Bool = false
    ) {
        self.canonicalName = canonicalName
        self.bundleIdentifiers = bundleIdentifiers
        self.aliases = [canonicalName] + aliases
        self.glyphs = glyphs
        self.colors = colors
        self.glyphColor = glyphColor
        self.isMail = isMail
    }

    static let whatsApp = KnownAppIdentity(
        "WhatsApp", bundleIdentifiers: ["net.whatsapp.WhatsApp", "desktop.WhatsApp"],
        aliases: ["WhatsApp Messenger"],
        glyphs: ["phone.bubble.fill", "phone.circle.fill", "phone.fill"],
        colors: [0x5DF27D, 0x25C04B]
    )
    static let whatsAppBusiness = KnownAppIdentity(
        "WhatsApp Business", bundleIdentifiers: ["net.whatsapp.WhatsAppSMB"],
        glyphs: ["phone.bubble.fill", "phone.fill"],
        colors: [0x3DD26A, 0x17A146]
    )
    static let telegram = KnownAppIdentity(
        "Telegram", bundleIdentifiers: ["ru.keepcoder.Telegram", "org.telegram.desktop", "ph.telegra.Telegraph"],
        glyphs: ["paperplane.fill"],
        colors: [0x3FB6EC, 0x1C93D3]
    )
    static let instagram = KnownAppIdentity(
        "Instagram", bundleIdentifiers: ["com.burbn.instagram"],
        glyphs: ["camera", "camera.fill"],
        colors: [0x7B3FD0, 0xD62C79, 0xF5823A, 0xFBCB5C]
    )
    static let gmail = KnownAppIdentity(
        "Gmail", bundleIdentifiers: ["com.google.Gmail"],
        glyphs: ["envelope.fill"],
        colors: [0xFFFFFF, 0xEDEDED], glyphColor: 0xE0463A, isMail: true
    )
    static let outlook = KnownAppIdentity(
        "Outlook", bundleIdentifiers: ["com.microsoft.Outlook", "com.microsoft.Office.Outlook"],
        aliases: ["Microsoft Outlook"],
        glyphs: ["envelope.fill"],
        colors: [0x1C8CE3, 0x0A5DB3], isMail: true
    )
    static let messenger = KnownAppIdentity(
        "Messenger", bundleIdentifiers: ["com.facebook.Messenger", "com.facebook.archon"],
        glyphs: ["bubble.left.fill", "message.fill"],
        colors: [0x2E8BFF, 0xA43DF2]
    )
    static let discord = KnownAppIdentity(
        "Discord", bundleIdentifiers: ["com.hnc.Discord"],
        glyphs: ["gamecontroller.fill"],
        colors: [0x6A76F5, 0x4A55D8]
    )
    static let slack = KnownAppIdentity(
        "Slack", bundleIdentifiers: ["com.tinyspeck.slackmacgap", "com.tinyspeck.chatlyio"],
        glyphs: ["number"],
        colors: [0x5A1F5C, 0x3E0F40]
    )
    static let signal = KnownAppIdentity(
        "Signal", bundleIdentifiers: ["org.whispersystems.signal-desktop", "org.whispersystems.signal"],
        glyphs: ["bubble.left.fill"],
        colors: [0x4A86F5, 0x2B63D9]
    )

    static let all: [KnownAppIdentity] = [
        .whatsApp, .whatsAppBusiness, .telegram, .instagram, .gmail, .outlook, .messenger, .discord, .slack, .signal,
    ]

    /// Mail clients installed on Macs (their notifications are sender + subject).
    static let macMailBundleIdentifiers: Set<String> = [
        "com.apple.mail", "com.readdle.smartemail-Mac", "it.bloop.airmail2", "com.superhuman.electron",
    ]

    /// Identity by bundle identifier first, then by (normalized) name.
    static func match(appName: String?, bundleIdentifier: String?) -> KnownAppIdentity? {
        if let bundleIdentifier, let identity = all.first(where: { $0.bundleIdentifiers.contains(bundleIdentifier) }) {
            return identity
        }
        guard let appName, !appName.isEmpty else { return nil }
        let key = ApplicationIndex.normalize(appName)
        return all.first { identity in identity.aliases.contains { ApplicationIndex.normalize($0) == key } }
    }

    static func isMailApp(appName: String?, bundleIdentifier: String?) -> Bool {
        if let bundleIdentifier, macMailBundleIdentifiers.contains(bundleIdentifier) { return true }
        return match(appName: appName, bundleIdentifier: bundleIdentifier)?.isMail ?? false
    }
}

/// Decides *where* an app's identity comes from, before any icon is loaded.
/// Pure (lookups are injected) so the order is unit tested.
enum AppIdentityResolution: Equatable {
    /// A real app bundle on this Mac.
    case installed(bundleIdentifier: String)
    /// An Apple system notification bundle (Software Update, Focus, …).
    case systemBundle(bundleIdentifier: String)
    /// Not installed, but a known app: official artwork via its iOS bundle
    /// id if possible, otherwise the drawn fallback.
    case known(KnownAppIdentity)
    /// Nothing known: official artwork via verified App Store search if
    /// possible, otherwise the monogram.
    case monogram

    /// 1. bundle identifier of an installed app                    (exact)
    /// 2. app name → running / installed app (localized names)     (high)
    /// 3. app name → system notification bundle                    (high)
    /// 4. known identity → any of its bundle identifiers installed (high)
    /// 5. known identity (not installed)                           (inferred)
    /// 6. monogram                                                  (unknown)
    static func resolve(
        appName: String?,
        bundleIdentifier: String?,
        isInstalled: (String) -> Bool,
        bundleIdentifierForName: (String) -> String?,
        systemBundleForName: (String) -> String? = { _ in nil }
    ) -> AppIdentityResolution {
        if let bundleIdentifier, isInstalled(bundleIdentifier) {
            return .installed(bundleIdentifier: bundleIdentifier)
        }
        if let appName, !appName.isEmpty, let found = bundleIdentifierForName(appName) {
            return .installed(bundleIdentifier: found)
        }
        if let appName, !appName.isEmpty, let system = systemBundleForName(appName) {
            return .systemBundle(bundleIdentifier: system)
        }
        if let identity = KnownAppIdentity.match(appName: appName, bundleIdentifier: bundleIdentifier) {
            if let installed = identity.bundleIdentifiers.first(where: isInstalled) {
                return .installed(bundleIdentifier: installed)
            }
            return .known(identity)
        }
        return .monogram
    }

    /// Confidence of this plan's identity. `requested` is the bundle id the
    /// notification itself carried, if any.
    func confidence(requestedBundleIdentifier requested: String?) -> IdentityConfidence {
        switch self {
        case .installed(let identifier): identifier == requested ? .exact : .high
        case .systemBundle: .high
        case .known: .inferred
        case .monogram: .unknown
        }
    }
}
