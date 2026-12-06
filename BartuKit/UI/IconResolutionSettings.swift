import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Notifications › Enhanced iPhone App Identification (opt-in).
struct EnhancedIPhoneIdentificationSection: View {
    let environment: AppEnvironment

    var body: some View {
        @Bindable var settings = environment.settings
        let availability = environment.remoteIdentity.availability
        Section {
            Toggle("Enhanced iPhone App Identification", isOn: $settings.enhancedIPhoneIdentification)
                .onChange(of: settings.enhancedIPhoneIdentification) { _, _ in refresh() }
            Text("Allows the app to read macOS's local iPhone notification app catalog so mirrored notifications can be matched to their exact iOS application and official icon. Notification content is not uploaded.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if settings.enhancedIPhoneIdentification {
                switch availability {
                case .available:
                    Label("Reading the catalog: \(environment.remoteIdentity.catalogBundleIdentifiers.count) iPhone apps", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                case .permissionRequired:
                    HStack {
                        Label("Full Disk Access Required", systemImage: "lock.fill").foregroundStyle(.orange)
                        Spacer()
                        Button("Open System Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                    Text("macOS protects this catalog. Add \(ProductIdentity.displayName) under Privacy & Security › Full Disk Access; the app only reads the catalog, never writes to it. Notifications work without it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case .unavailable(let reason):
                    Text("No iPhone notification catalog on this Mac (\(reason)).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("iPhone apps")
        }
        .onAppear { Task { await environment.remoteIdentity.refreshAvailability() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        Task {
            await environment.remoteIdentity.refreshAvailability(force: true)
            await environment.permissionFlow.prewarmOfficialIcons()
        }
    }
}

/// One Applications row: icon, name, plain status, and Resolve for apps
/// still without real artwork.
struct ApplicationIconRow: View {
    let environment: AppEnvironment
    let app: ObservedApplication
    @State private var resolving = false

    var body: some View {
        let _ = environment.officialIcons.revision // refresh after changes
        let resolved = environment.resolver.resolve(appName: app.displayName, bundleIdentifier: app.bundleIdentifier)
        let status = resolved.iconSource.status
        let failure = environment.officialIcons.failure(for: app.displayName)
        HStack(spacing: 8) {
            AppIconView(icon: resolved.icon, appName: app.displayName, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.displayName)
                HStack(spacing: 4) {
                    Text(status.label)
                        .foregroundStyle(status == .fallback ? .orange : .secondary)
                    if status == .fallback, let failure {
                        Text(verbatim: "·").foregroundStyle(.tertiary)
                        Text(failure.label).foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                #if DEBUG
                Text(verbatim: "\(resolved.iconSource.rawValue) · \(resolved.bundleIdentifier ?? resolved.remoteBundleIdentifier ?? "-") · \(resolved.confidence)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                #endif
            }
            Spacer(minLength: 8)
            if resolved.bundleIdentifier == nil, status == .fallback || status == .custom || status == .userVerified {
                Button(status == .fallback ? "Resolve…" : "Change…") { resolving = true }
                    .controlSize(.small)
            }
        }
        .sheet(isPresented: $resolving) {
            IconResolveSheet(environment: environment, appName: app.displayName) { resolving = false }
        }
    }
}

/// "Find Official Icon…": App Store candidates for the name; the user picks
/// once, the choice is remembered. Or a custom icon for apps that aren't on
/// the App Store.
struct IconResolveSheet: View {
    let environment: AppEnvironment
    let appName: String
    let done: () -> Void

    @State private var term = ""
    @State private var candidates: [AppStoreApp] = []
    @State private var isSearching = false
    @State private var note: String?

    private var service: OfficialAppIconService { environment.officialIcons }
    private var hasUserChoice: Bool { service.mappings.mapping(for: appName)?.source.isUserChoice == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Find the official icon for “\(appName)”").font(.headline)
            Text("Pick the app that sends these notifications. Only the search text goes to Apple's App Store — never notification content. Your choice is remembered on this Mac.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                TextField("App name", text: $term)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(search)
                Button("Search", action: search).disabled(term.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Group {
                if isSearching {
                    ProgressView().frame(maxWidth: .infinity)
                } else if candidates.isEmpty {
                    Text("No results.").foregroundStyle(.secondary).frame(maxWidth: .infinity)
                } else {
                    List(candidates, id: \.bundleId) { app in
                        HStack(spacing: 10) {
                            AsyncImage(url: (app.artworkUrl100 ?? app.artworkUrl60).flatMap(URL.init(string:))) { image in
                                image.resizable()
                            } placeholder: {
                                RoundedRectangle(cornerRadius: 7).fill(.quaternary)
                            }
                            .frame(width: 32, height: 32)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            VStack(alignment: .leading) {
                                Text(app.trackName).lineLimit(1)
                                Text(app.sellerName ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button("Use This App") { choose(app) }
                        }
                    }
                    .frame(minHeight: 220)
                }
            }
            .frame(minHeight: 220)
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button("Choose Custom Icon…", action: chooseCustomIcon)
                if hasUserChoice {
                    Button("Reset", role: .destructive) {
                        service.resetUserChoice(for: appName)
                        done()
                    }
                }
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            term = appName
            search()
        }
    }

    private func search() {
        let query = term.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        isSearching = true
        Task {
            candidates = await service.searchCandidates(for: query)
            isSearching = false
        }
    }

    private func choose(_ app: AppStoreApp) {
        Task {
            if await service.adoptUserChoice(app, for: appName) != nil {
                done()
            } else {
                note = "Couldn't download that app's icon. Check your connection and try again."
            }
        }
    }

    /// PNG, JPEG, ICNS, or an installed app bundle (its icon).
    private func chooseCustomIcon() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .icns, .application]
        panel.prompt = "Use Icon"
        panel.message = "Choose an image or an app for “\(appName)”"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let isApp = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)?.conforms(to: .application) == true
        guard let image = isApp ? NSWorkspace.shared.icon(forFile: url.path) : NSImage(contentsOf: url) else {
            note = "That file isn't an image."
            return
        }
        do {
            try service.setCustomIcon(image, for: appName)
            done()
        } catch {
            note = "Couldn't save the icon."
        }
    }
}
