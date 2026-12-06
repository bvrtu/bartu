import Foundation

/// An installed application, identified by the names it may appear under.
struct InstalledApplication: Hashable, Sendable {
    let bundleIdentifier: String
    let url: URL
    let displayName: String
}

/// Maps application *names* (as Notification Center shows them) to installed
/// apps. Notification Center banners usually expose only a localized app
/// name ("Mesajlar", "WhatsApp"), so we index every installed app under its
/// file-system display name, bundle name and localized display name.
enum ApplicationIndex {
    /// Folders scanned (one level of subfolders is followed, e.g.
    /// `/Applications/Microsoft Office/`).
    static var searchDirectories: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            "/Applications",
            "/Applications/Utilities",
            "/System/Applications",
            "/System/Applications/Utilities",
            // Apple agents that post notifications (Software Update, Wi-Fi, …).
            "/System/Library/CoreServices",
            "/System/Library/CoreServices/Applications",
            // Safari and a few others live in a cryptex on modern macOS.
            "/System/Cryptexes/App/System/Applications",
            home.appendingPathComponent("Applications").path,
        ].map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// Builds the name → app index. Runs off the main thread (a few hundred
    /// Info.plist reads, typically well under 100 ms).
    static func build(
        directories: [URL] = searchDirectories,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> [String: InstalledApplication] {
        var index: [String: InstalledApplication] = [:]
        for bundleURL in applicationBundles(in: directories) {
            guard let bundle = Bundle(url: bundleURL), let identifier = bundle.bundleIdentifier else { continue }
            let displayName = FileManager.default.displayName(atPath: bundleURL.path)
                .replacingOccurrences(of: ".app", with: "")
            let app = InstalledApplication(bundleIdentifier: identifier, url: bundleURL, displayName: displayName)

            var names: Set<String> = [displayName, bundleURL.deletingPathExtension().lastPathComponent]
            for dictionary in [bundle.infoDictionary, bundle.localizedInfoDictionary] {
                for key in ["CFBundleDisplayName", "CFBundleName"] {
                    if let name = dictionary?[key] as? String { names.insert(name) }
                }
            }
            names.formUnion(userLanguageNames(of: bundle, preferredLanguages: preferredLanguages))
            for name in names {
                let key = normalize(name)
                // First writer wins: /Applications before system folders.
                if !key.isEmpty, index[key] == nil {
                    index[key] = app
                }
            }
        }
        return index
    }

    /// App names in the *user's* languages.
    ///
    /// `FileManager.displayName` and `Bundle.localizedInfoDictionary` localize
    /// for the calling process, and this app only ships English — so on a
    /// Turkish Mac they return "Script Editor", while Notification Center
    /// shows "Betik Düzenleyici". Modern system apps keep those names in
    /// `InfoPlist.loctable` (one plist keyed by localization); others use
    /// `<lang>.lproj/InfoPlist.strings`.
    static func userLanguageNames(of bundle: Bundle, preferredLanguages: [String]) -> Set<String> {
        let localizations = Bundle.preferredLocalizations(from: bundle.localizations, forPreferences: preferredLanguages)
            .filter { $0 != "Base" }
        var names = Set<String>()
        if let url = bundle.url(forResource: "InfoPlist", withExtension: "loctable"),
           let table = NSDictionary(contentsOf: url) as? [String: Any] {
            names.formUnion(namesFromLoctable(table, localizations: localizations))
        }
        for localization in localizations {
            if let path = bundle.path(forResource: "InfoPlist", ofType: "strings", inDirectory: nil, forLocalization: localization),
               let strings = NSDictionary(contentsOfFile: path) as? [String: Any] {
                names.formUnion(bundleNames(in: strings))
            }
        }
        return names
    }

    /// Pure part of `userLanguageNames` (unit tested).
    static func namesFromLoctable(_ table: [String: Any], localizations: [String]) -> Set<String> {
        var names = Set<String>()
        for localization in localizations {
            if let entries = table[localization] as? [String: Any] {
                names.formUnion(bundleNames(in: entries))
            }
        }
        return names
    }

    private static func bundleNames(in dictionary: [String: Any]) -> Set<String> {
        Set(["CFBundleDisplayName", "CFBundleName"].compactMap { dictionary[$0] as? String })
    }

    static func normalize(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func applicationBundles(in directories: [URL]) -> [URL] {
        let fileManager = FileManager.default
        var result: [URL] = []
        for directory in directories {
            guard let entries = try? fileManager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
            ) else { continue }
            for entry in entries {
                if entry.pathExtension == "app" {
                    result.append(entry)
                } else if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                          let nested = try? fileManager.contentsOfDirectory(
                              at: entry, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
                          ) {
                    result.append(contentsOf: nested.filter { $0.pathExtension == "app" })
                }
            }
        }
        return result
    }
}
