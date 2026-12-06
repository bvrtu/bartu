import SwiftUI
import UniformTypeIdentifiers

/// The user-opened dashboard below the notch. Each tab sizes the shell to
/// its content (`DashboardSizing`); switching tabs morphs the shell and the
/// selected-tab highlight slides between tabs.
struct DashboardView: View {
    let tab: DashboardTab
    let layout: ActivityLayout
    let coordinator: IslandCoordinator
    let services: DashboardServices
    @Namespace private var tabNamespace

    private var inset: CGFloat { layout.flareRadius + IslandSpacing.panelHorizontal }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            tabBar
            Group {
                switch tab {
                case .home:
                    HomeView(services: services, coordinator: coordinator, nowPlaying: services.nowPlaying, power: services.power)
                case .shelf: ShelfView(coordinator: coordinator, services: services)
                case .clipboard: ClipboardView(services: services, hasKeyFocus: coordinator.wantsKeyFocus)
                case .calendar: CalendarView(services: services)
                case .today: TodayView(services: services)
                case .timers:
                    if let timers = services.timers { TimersView(timers: timers) }
                case .stats:
                    if let stats = services.stats { StatsView(stats: stats) }
                case .tools: ToolsView(services: services)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .id(tab)
            .transition(.opacity.animation(IslandMotion.contentIn))
        }
        .padding(.horizontal, inset)
        .padding(.top, layout.notchSize.height + IslandSpacing.belowNotch)
        .padding(.bottom, IslandSpacing.panelBottom)
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .onExitCommand { coordinator.closeDashboard() }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(DashboardTab.allCases) { item in
                Button {
                    coordinator.openDashboard(item, keyFocus: coordinator.wantsKeyFocus || item == .clipboard)
                } label: {
                    // All tabs fit because only the selected one shows its title;
                    // the selection pill morphs between tabs.
                    HStack(spacing: 5) {
                        Image(systemName: item.symbol)
                            .symbolEffect(.bounce.up.byLayer, value: item == tab)
                        if item == tab { Text(item.title).transition(.opacity) }
                    }
                    .font(IslandTypography.font(IslandTypography.stripTitle))
                    .foregroundStyle(.white.opacity(item == tab ? IslandOpacity.primary : IslandOpacity.tertiary))
                    .padding(.horizontal, item == tab ? 10 : 7)
                    .frame(height: DashboardMetrics.tabBarHeight)
                    .background {
                        if item == tab {
                            Capsule()
                                .fill(LinearGradient(colors: [.white.opacity(0.2), .white.opacity(0.1)], startPoint: .top, endPoint: .bottom))
                                .overlay(Capsule().strokeBorder(LinearGradient(colors: [.white.opacity(0.2), .white.opacity(0.03)],
                                                                               startPoint: .top, endPoint: .bottom), lineWidth: 0.7))
                                .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
                                .matchedGeometryEffect(id: "tab", in: tabNamespace)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(IslandPressStyle())
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(item == tab ? .isSelected : [])
            }
            Spacer(minLength: 0)
            if tab == .shelf { ShelfActions(services: services) }
        }
    }
}
