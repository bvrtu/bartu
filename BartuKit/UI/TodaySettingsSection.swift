import SwiftUI

/// Settings › Extensions: the local activity API and which apps may use it.
struct ActivityAPISettingsSection: View {
    let environment: AppEnvironment

    var body: some View {
        @Bindable var settings = environment.settings
        let hub = environment.extensions
        Section("Agents & Activity API") {
            Toggle("Let apps and agents show activities", isOn: $settings.activityAPIEnabled)
            Text("Tools such as Claude Code or Codex can post their status (working, waiting, done, failed, needs approval) through a local socket, e.g. with scripts/notch-activity from their hooks. A tool registers once — the notch asks you to allow it — and then signs every request with its own secret token. Only text is accepted, nothing is executed, and these activities never cover notifications.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if settings.activityAPIEnabled {
                LabeledContent("Socket") {
                    Text(environment.activityServer.path).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
            ForEach(hub.registry.integrations.values.sorted { $0.createdAt < $1.createdAt }) { integration in
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: integration.isRevoked ? "nosign" : "checkmark.seal.fill")
                        .foregroundStyle(integration.isRevoked ? .red : .green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(integration.name)
                        Text(Self.detail(integration)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !integration.isRevoked {
                        Button("Revoke") { hub.revoke(integration.id) }
                            .help("Its token stops working at once; it has to register again")
                    }
                    Button("Forget") { hub.forget(integration.id) }
                }
                .help(integration.identity.binding)
            }
        }
    }
}

extension ActivityAPISettingsSection {
    static func detail(_ integration: Integration) -> String {
        var parts = ["via \(integration.identity.displayName)"]
        if integration.isRevoked {
            parts.append("revoked")
        } else if let used = integration.lastUsedAt {
            parts.append("last used " + used.formatted(.relative(presentation: .named)))
        } else {
            parts.append("not used yet")
        }
        return parts.joined(separator: " · ")
    }
}

/// Settings › Tools.
struct StatsToolsSettingsSection: View {
    let environment: AppEnvironment

    var body: some View {
        @Bindable var settings = environment.settings
        Section("Stats & Tools") {
            Toggle("CPU and memory beside the notch", isOn: $settings.showStatsBesideNotch)
            Text("Stats are measured only while the Stats tab is open (every second) or while this option is on (every 3 seconds). Nothing is sampled otherwise.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle(isOn: $settings.productivityShortcutsEnabled) {
                SettingLabel("Translate, dictate, text from screen", shortcut: "⌃⌥⌘T · ⌃⌥⌘D · ⌃⌥⌘O")
            }
            Toggle("Paste dictated text into the frontmost app", isOn: $settings.dictationPastesText)
            Text("Translation uses Apple's on-device languages (System Settings › General › Language & Region › Translation Languages) and reads only the selected text. Dictation is on-device and runs only while \"Listening\" shows. Screenshots and text recognition use the system's selection tool; macOS asks for screen-recording access the first time.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Color picker", isOn: $settings.colorPickerEnabled)
            Toggle(isOn: $settings.mirrorEnabled) { SettingLabel("Camera mirror", permission: environment.permission("camera")) }
            Text("The mirror asks for camera access the first time you start it, runs only while the Tools tab is open, and stops the moment you leave it, close the island or the Mac sleeps. Nothing is recorded.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Settings › Appearance › Today & Timers.
struct TodaySettingsSection: View {
    let environment: AppEnvironment
    @State private var cityQuery = ""
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        @Bindable var settings = environment.settings
        let calendar = environment.calendarModule
        let weather = environment.weather
        Section("Today & Timers") {
            Toggle("Timers beside the notch", isOn: $settings.timersEnabled)
            Text("Start timers, a stopwatch or 25-minute focus sessions from the Timers tab (menu bar › Open Timers). A finished timer plays a sound and shows briefly.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle(isOn: $settings.calendarEnabled) {
                SettingLabel("Calendar & Reminders", permission: environment.permission("calendars"))
            }
            if settings.calendarEnabled {
                switch calendar.access {
                case .granted:
                    Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                case .denied:
                    Button("Access denied — Open Privacy Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                case .notDetermined:
                    Button("Connect Calendar & Reminders…") { Task { await calendar.requestAccess() } }
                }
            }
            Text("Today's events, all-day items and due reminders appear in the Today tab; a short heads-up shows 10 minutes before an event and when it starts. Read on this Mac only.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Weather", isOn: $settings.weatherEnabled)
            if settings.weatherEnabled {
                HStack {
                    TextField("City", text: $cityQuery, prompt: Text(settings.weatherPlace?.displayName ?? "Search a city"))
                        .onSubmit { Task { await weather.search(cityQuery) } }
                    Button("Search") { Task { await weather.search(cityQuery) } }
                        .disabled(cityQuery.trimmingCharacters(in: .whitespaces).count < 2)
                }
                ForEach(weather.searchResults) { place in
                    Button(place.displayName) {
                        settings.weatherPlace = place
                        cityQuery = ""
                        Task { await weather.refreshIfNeeded(force: true) }
                    }
                    .buttonStyle(.link)
                }
                if let place = settings.weatherPlace {
                    Label(place.displayName, systemImage: "mappin.and.ellipse").foregroundStyle(.secondary)
                }
                Toggle("Show temperature beside the notch", isOn: $settings.showWeatherBesideNotch)
                    .disabled(settings.weatherPlace == nil)
            }
            Text("Weather comes from Apple Weather. Only the city you choose — rounded to about 1 km — is sent to Apple, at most every 30 minutes and only while weather is on; city search uses Apple Maps. No location permission is used.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if settings.weatherEnabled {
                WeatherAttributionView(attribution: weather.attribution, onDarkBackground: colorScheme == .dark,
                                       markHeight: 13)
                    .task { if weather.attribution == nil { await weather.refreshAttribution() } }
            }
        }
    }
}
