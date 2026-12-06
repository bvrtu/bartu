import SwiftUI

/// Pure lyrics tracking (tested): which line is being sung and which lines
/// surround it.
struct LyricsFollow: Equatable, Sendable {
    let lines: [SyncedLyrics.Line]

    /// Index of the line whose time has come (instrumental gaps included,
    /// so the highlight doesn't jump back), nil before the first line.
    func currentIndex(at elapsed: Double) -> Int? {
        lines.lastIndex { $0.time <= elapsed }
    }

    /// previous, current, next, next + 1 — clamped to the song.
    func window(at elapsed: Double, before: Int = 1, after: Int = 2) -> Range<Int> {
        guard !lines.isEmpty else { return 0..<0 }
        let current = currentIndex(at: elapsed) ?? 0
        return max(0, current - before)..<min(lines.count, current + after + 1)
    }
}

/// Expanded player › Lyrics: the whole song, the current line prominent and
/// centered, neighbors dimmed. Scrolling by hand pauses following; Resume
/// brings it back. Ticks only while the panel is open and the track plays.
struct LyricsFollowView: View {
    let lyrics: SyncedLyrics
    let media: NowPlayingContent
    var tint: Color = .white

    @State private var followPaused = false
    @State private var lastIndex: Int?
    @Environment(\.islandStaticLayout) private var staticLayout

    private var follow: LyricsFollow { LyricsFollow(lines: lyrics.lines) }

    /// Offscreen renders can't draw scroll views: show the visible window.
    private var staticWindow: some View {
        let elapsed = media.elapsed(at: Date()) ?? 0
        let current = follow.currentIndex(at: elapsed)
        return VStack(alignment: .leading, spacing: LyricsMetrics.lineSpacing) {
            ForEach(Array(follow.window(at: elapsed)), id: \.self) { index in
                Text(lyrics.lines[index].text.isEmpty ? "♪" : lyrics.lines[index].text)
                    .font(IslandTypography.font(index == current ? IslandTypography.title : IslandTypography.secondary))
                    .foregroundStyle((index == current ? tint : .white).opacity(Self.opacity(index: index, current: current)))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if staticLayout {
                staticWindow
            } else {
                followingScroll
            }
            if followPaused {
                Button("Resume") { followPaused = false }
                    .buttonStyle(IslandSurfaceStyle(kind: .capsule, horizontalPadding: 10, height: 22))
                    .font(IslandTypography.font(IslandTypography.metadata))
                    .transition(.opacity)
            }
        }
        .frame(height: LyricsMetrics.height)
        .overlay(alignment: .topTrailing) {
            IslandMetadataLabel(text: lyrics.provider).opacity(0.6)
        }
        .animation(IslandMotion.control, value: followPaused)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lyrics from \(lyrics.provider)")
    }

    private var followingScroll: some View {
        Group {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    TimelineView(.periodic(from: .now, by: media.isPlaying ? 0.25 : 3600)) { context in
                        let current = media.elapsed(at: context.date).flatMap(follow.currentIndex(at:))
                        VStack(alignment: .leading, spacing: LyricsMetrics.lineSpacing) {
                            ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { index, line in
                                Text(line.text.isEmpty ? "♪" : line.text)
                                    .font(IslandTypography.font(index == current ? IslandTypography.title : IslandTypography.secondary))
                                    .foregroundStyle((index == current ? tint : .white).opacity(Self.opacity(index: index, current: current)))
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(index)
                                    .animation(IslandMotion.value, value: current)
                            }
                        }
                        .padding(.vertical, LyricsMetrics.height / 2 - 10)
                        .onChange(of: current) { _, index in
                            lastIndex = index
                            guard !followPaused, let index else { return }
                            withAnimation(MotionPreset.mediaTrackChange.animation) { proxy.scrollTo(index, anchor: .center) }
                        }
                    }
                }
                .onScrollPhaseChange { _, phase in
                    // A hand on the trackpad / wheel: stop following.
                    if phase == .interacting { followPaused = true }
                }
                .onChange(of: followPaused) { _, paused in
                    guard !paused, let lastIndex else { return }
                    withAnimation(MotionPreset.mediaTrackChange.animation) { proxy.scrollTo(lastIndex, anchor: .center) }
                }
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.2),
                                         .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
        }
    }

    /// Current line full, neighbors fading with distance.
    static func opacity(index: Int, current: Int?) -> Double {
        guard let current else { return IslandOpacity.tertiary }
        switch abs(index - current) {
        case 0: return IslandOpacity.primary
        case 1: return IslandOpacity.secondary
        default: return IslandOpacity.tertiary * 0.8
        }
    }
}

enum LyricsMetrics {
    /// Visible lyrics area in the expanded player (≈ 4 lines).
    static let height: CGFloat = 96
    static let lineSpacing: CGFloat = 6
}
