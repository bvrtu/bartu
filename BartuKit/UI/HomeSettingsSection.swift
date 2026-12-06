import SwiftUI

/// Settings › Appearance › Feel & Home.
struct HomeSettingsSection: View {
    let environment: AppEnvironment

    var body: some View {
        @Bindable var settings = environment.settings
        Section("Feel & Home") {
            Toggle("React when the pointer approaches the notch", isOn: $settings.idleNotchHoverEnabled)
            Picker("Notch hover sensitivity", selection: $settings.notchHoverSensitivity) {
                ForEach(NotchHoverSensitivity.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(!settings.idleNotchHoverEnabled)
            Toggle("Open Home after resting on the notch", isOn: $settings.longDwellOpensHome)
                .disabled(!settings.idleNotchHoverEnabled)
            Text("The notch reacts as the pointer approaches from below — before the top edge, so a full-screen app's hidden menu bar stays hidden. It grows slightly, shows a small glance after a moment, and opens Home on click, swipe down or a longer rest. The area below the notch never blocks clicks.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("Interaction feel", selection: $settings.interactionFeel) {
                ForEach(InteractionFeel.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("Density", selection: $settings.density) {
                ForEach(IslandDensity.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            ForEach(settings.homeModuleOrder) { module in
                HStack {
                    Toggle(module.title, isOn: Binding(
                        get: { !settings.hiddenHomeModules.contains(module) },
                        set: { visible in
                            if visible { settings.hiddenHomeModules.remove(module) } else { settings.hiddenHomeModules.insert(module) }
                        }
                    ))
                    Spacer()
                    Button { settings.moveHomeModule(module, by: -1) } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.borderless)
                        .disabled(settings.homeModuleOrder.first == module)
                        .accessibilityLabel("Move \(module.title) up")
                    Button { settings.moveHomeModule(module, by: 1) } label: { Image(systemName: "chevron.down") }
                        .buttonStyle(.borderless)
                        .disabled(settings.homeModuleOrder.last == module)
                        .accessibilityLabel("Move \(module.title) down")
                }
            }
            Text("Home shows up to four of these, in this order, and only when they have something to say.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
