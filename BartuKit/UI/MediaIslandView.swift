import AppKit
import SwiftUI

// MARK: - Media

/// One view for all three media states. The artwork and indicator keep
/// their identity and only move / resize between states, so compact →
/// hovered → expanded reads as one object growing, not views swapping.
struct MediaContentView: View {
    let media: NowPlayingContent
    let layout: ActivityLayout
    let coordinator: IslandCoordinator
    let module: NowPlayingModule?
    let image: NSImage?
    let accent: NSColor?
    var lyrics: SyncedLyrics? = nil
    var visualizer: AudioVisualizer? = nil

    @Environment(\.islandMediaOptions) private var options
    @State private var scrubFraction: Double?
    /// Track change: the cover dips and springs back as the new art lands.
    @State private var trackBump = false

    /// White, or the artwork's accent (Artwork Accent / Glow).
    private var tint: Color {
        guard options.appearance != .pureBlack, let accent else { return .white }
        return Color(nsColor: accent)
    }

    private var style: ActivityLayout.Style { layout.style }
    private var inset: CGFloat { layout.flareRadius + IslandSpacing.panelHorizontal }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if style == .mediaPanel, options.appearance == .glow, let image {
                glow(image)
                    .transition(.opacity.animation(IslandMotion.contentIn))
            } else if style == .mediaPanel, options.appearance != .pureBlack, let accent {
                ambient(Color(nsColor: accent))
                    .animation(.easeInOut(duration: 0.6), value: accent)
                    .transition(.opacity.animation(IslandMotion.contentIn))
            }
            artwork
            indicator
            if style == .mediaStrip {
                strip
                    .transition(.opacity.animation(IslandMotion.contentIn))
            }
            if style == .mediaPanel {
                panel
                    .transition(.opacity.animation(IslandMotion.contentIn))
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Now Playing, \(media.player.applicationName)")
    }

    // MARK: Artwork / indicator

    private var artworkFrame: CGRect {
        if style == .mediaPanel {
            let size = MediaMetrics.panelArtwork
            return CGRect(x: inset, y: layout.notchSize.height + IslandSpacing.belowNotch, width: size, height: size)
        }
        let size = MediaMetrics.wingArtwork
        let y = (layout.notchSize.height - size) / 2
        if style == .mediaStrip {
            // Slides out to the strip's text edge: one left edge for art + text.
            return CGRect(x: stripInset, y: y, width: size, height: size)
        }
        let wingMinX = layout.flareRadius + (layout.bodyWidth - layout.notchSize.width) / 2 - layout.wingWidth
        return CGRect(x: wingMinX + (layout.wingWidth - size) / 2, y: y, width: size, height: size)
    }

    /// Horizontal inset of strip content (text, art, indicator).
    private var stripInset: CGFloat { inset + 2 }

    private var artwork: some View {
        let frame = artworkFrame
        return IslandArtwork(image: image, size: frame.width)
            .scaleEffect(trackBump ? 0.88 : 1)
            .onChange(of: media.trackIdentifier) { _, _ in
                withAnimation(.easeIn(duration: 0.1)) { trackBump = true }
                withAnimation(IslandMotion.iconLand.delay(0.1)) { trackBump = false }
            }
            .shadow(color: (accent.map { Color(nsColor: $0) } ?? .clear).opacity(style == .mediaPanel ? 0.55 : 0.4),
                    radius: style == .mediaPanel ? 14 : 5, y: style == .mediaPanel ? 4 : 0)
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
            .onTapGesture {
                if style == .mediaPanel { openPlayer() } else { coordinator.tapped() }
            }
    }

    /// Artwork Glow: the art, blurred, bleeding softly around the cover.
    private func glow(_ image: NSImage) -> some View {
        let frame = artworkFrame
        let size = frame.width * 1.9
        return Image(nsImage: image)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(width: size, height: size)
            .blur(radius: 24)
            .opacity(0.45)
            .id(ObjectIdentifier(image))
            .transition(.opacity.animation(.easeInOut(duration: 0.6)))
            .offset(x: frame.midX - size / 2, y: frame.midY - size / 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// A low wash of the artwork's colour rising from behind the cover:
    /// depth without a visible edge (the top stays black at the bezel).
    private func ambient(_ color: Color) -> some View {
        let frame = artworkFrame
        return RadialGradient(colors: [color.opacity(0.32), color.opacity(0.1), .clear],
                              center: UnitPoint(x: frame.midX / max(layout.size.width, 1), y: 1),
                              startRadius: 4, endRadius: layout.size.width * 0.7)
            .frame(width: layout.size.width, height: layout.size.height)
            .mask(LinearGradient(colors: [.clear, .black], startPoint: .top,
                                 endPoint: UnitPoint(x: 0.5, y: layout.notchSize.height / max(layout.size.height, 1) + 0.25)))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var indicator: some View {
        let wingMaxX = layout.flareRadius + (layout.bodyWidth + layout.notchSize.width) / 2 + layout.wingWidth
        let x = style == .mediaStrip ? layout.size.width - stripInset - 18 : wingMaxX - layout.wingWidth / 2 - 9
        return Group {
            if options.visualizer != .off, media.isPlaying, let visualizer, visualizer.isRunning {
                IslandLevelsView(levels: visualizer.levels, style: options.visualizer,
                                 tint: options.appearance == .pureBlack ? .white : accent.map { Color(nsColor: $0) } ?? .white)
            } else {
                IslandPlaybackIndicator(isPlaying: media.isPlaying, tint: options.appearance == .pureBlack ? .white : (accent ?? .white))
            }
        }
            .frame(width: 22, height: 16)
            .offset(x: x - 2, y: (layout.notchSize.height - 16) / 2)
            .opacity(style == .mediaPanel ? 0 : 1)
            .accessibilityHidden(true)
    }

    // MARK: Hovered strip

    private var strip: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                IslandMarqueeText(text: media.title, font: IslandTypography.font(IslandTypography.stripTitle),
                                  color: .white.opacity(IslandOpacity.primary))
                    .frame(height: 16)
                if let artist = media.artist {
                    Text(artist)
                        .font(IslandTypography.font(IslandTypography.stripSecondary))
                        .foregroundStyle(.white.opacity(IslandOpacity.secondary))
                        .lineLimit(1)
                        .frame(maxWidth: 120, alignment: .trailing)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                }
            }
            progressRow(interactive: false)
        }
        .padding(.horizontal, stripInset)
        .padding(.top, layout.notchSize.height + 6)
        .frame(width: layout.size.width, alignment: .topLeading)
        .contentShape(Rectangle())
        .onTapGesture { coordinator.tapped() }
    }

    // MARK: Expanded panel

    private var panel: some View {
        let artSize = MediaMetrics.panelArtwork
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: IslandSpacing.iconToText + 2) {
                Color.clear.frame(width: artSize, height: artSize) // artwork is drawn above, shared across states
                VStack(alignment: .leading, spacing: IslandSpacing.lineGap) {
                    IslandMarqueeText(text: media.title, font: IslandTypography.font(IslandTypography.title),
                                      color: .white.opacity(IslandOpacity.primary))
                        .frame(height: 20)
                    if let artist = media.artist {
                        Text(artist)
                            .font(IslandTypography.font(IslandTypography.secondary))
                            .foregroundStyle(.white.opacity(IslandOpacity.secondary))
                    }
                    if module?.access == .denied {
                        Button("Allow control in System Settings") { openAutomationSettings() }
                            .buttonStyle(.plain)
                            .font(IslandTypography.font(IslandTypography.metadata))
                            .foregroundStyle(.white.opacity(IslandOpacity.tertiaryHover))
                            .padding(.top, 2)
                    } else {
                        sourceRow
                            .padding(.top, 2)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                controls
            }
            progressRow(interactive: true)
            if let lyrics {
                if coordinator.mediaPanelMode == .lyrics {
                    LyricsFollowView(lyrics: lyrics, media: media, tint: tint)
                        .transition(.opacity)
                } else {
                    lyricsRow(lyrics)
                        .transition(.opacity)
                }
            }
        }
        .padding(.horizontal, inset)
        .padding(.top, layout.notchSize.height + IslandSpacing.belowNotch)
        .frame(width: layout.size.width, alignment: .topLeading)
    }

    /// Only what the source supports — never a dead button.
    private var controls: some View {
        let caps = module?.capabilities ?? .none
        return HStack(spacing: 4) {
            if options.skipButtons, caps.canSkipBackward {
                IslandIconButton(symbol: "gobackward.10", glyphSize: IslandControlSize.secondaryGlyph,
                                 label: "Back 10 seconds") { module?.skipBackward() }
            }
            if caps.canSkipPrevious {
                IslandIconButton(symbol: "backward.fill", glyphSize: IslandControlSize.transportGlyph,
                                 label: "Previous track") { module?.previous() }
            }
            if caps.canPlayPause {
                MediaPlayButton(isPlaying: media.isPlaying, tint: tint) { module?.togglePlayPause() }
            }
            if caps.canSkipNext {
                IslandIconButton(symbol: "forward.fill", glyphSize: IslandControlSize.transportGlyph,
                                 label: "Next track") { module?.next() }
            }
            if options.skipButtons, caps.canSkipForward {
                IslandIconButton(symbol: "goforward.10", glyphSize: IslandControlSize.secondaryGlyph,
                                 label: "Forward 10 seconds") { module?.skipForward() }
            }
        }
    }

    /// `Spotify · 3 of 12` plus the small mode toggles and output picker.
    private var sourceRow: some View {
        let caps = module?.capabilities ?? .none
        return HStack(spacing: 4) {
            IslandSourceLabel(name: media.player.applicationName)
            if caps.hasQueue, let index = media.queueIndex, let count = media.queueCount {
                IslandMetadataLabel(text: "· \(index) of \(count)")
            }
            Spacer(minLength: 4)
            if caps.canShuffle {
                MediaAuxButton(symbol: "shuffle", isActive: media.shuffle != .off && media.shuffle != nil, tint: tint,
                               label: media.shuffle == .off ? "Shuffle off" : "Shuffle on") { module?.toggleShuffle() }
            }
            if caps.canRepeat {
                MediaAuxButton(symbol: media.repeatMode == .one ? "repeat.1" : "repeat",
                               isActive: media.repeatMode != .off && media.repeatMode != nil, tint: tint,
                               label: media.repeatMode == .one ? "Repeat one" : media.repeatMode == .all ? "Repeat all" : "Repeat off") {
                    module?.cycleRepeat()
                }
            }
            if lyrics != nil {
                let showing = coordinator.mediaPanelMode == .lyrics
                MediaAuxButton(symbol: "quote.bubble", isActive: showing, tint: tint,
                               label: showing ? "Hide lyrics" : "Show lyrics") {
                    coordinator.setMediaPanelMode(showing ? .nowPlaying : .lyrics)
                }
            }
            AudioOutputPicker { coordinator.setInteracting($0) }
        }
    }

    // MARK: Lyrics

    /// The current line, pushed up as the song moves on. Ticks only while
    /// the panel is open and the track plays.
    private func lyricsRow(_ lyrics: SyncedLyrics) -> some View {
        TimelineView(.periodic(from: .now, by: media.isPlaying ? 0.25 : 3600)) { context in
            let line = media.elapsed(at: context.date).flatMap { lyrics.line(at: $0) }
            HStack(spacing: 6) {
                Text(line?.text ?? "♪")
                    .font(IslandTypography.font(IslandTypography.secondary))
                    .foregroundStyle(tint.opacity(line == nil ? IslandOpacity.tertiary : IslandOpacity.primary))
                    .lineLimit(1)
                    .id(line?.time ?? -1)
                    .transition(.push(from: .bottom).combined(with: .opacity))
                    .frame(maxWidth: .infinity, alignment: .leading)
                IslandMetadataLabel(text: lyrics.provider)
                    .opacity(0.7)
            }
            .animation(IslandMotion.contentIn, value: line?.time)
            .clipped()
        }
        .id(media.isPlaying)
        .frame(height: 18)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Lyrics")
    }

    // MARK: Progress

    @ViewBuilder
    private func progressRow(interactive: Bool) -> some View {
        if let duration = media.duration, duration > 0, media.position != nil {
            // 1 s ticks only while this row is on screen and the track plays.
            TimelineView(.periodic(from: .now, by: media.isPlaying ? 1 : 3600)) { context in
                let elapsed = scrubFraction.map { $0 * duration } ?? media.elapsed(at: context.date) ?? 0
                HStack(spacing: 8) {
                    IslandMetadataLabel(text: IslandMetadataLabel.time(elapsed))
                        .frame(minWidth: 30, alignment: .leading)
                    IslandProgressBar(
                        progress: elapsed / duration,
                        isEnabled: !interactive || (module?.canSeek ?? false),
                        onScrub: interactive ? { fraction in
                            scrubFraction = fraction
                            coordinator.setInteracting(fraction != nil)
                        } : nil,
                        onSeek: interactive && (module?.canSeek ?? false) ? { module?.seek(toFraction: $0) } : nil,
                        tint: tint,
                        accessibilityValue: "\(IslandMetadataLabel.time(elapsed)) of \(IslandMetadataLabel.time(duration))",
                        accessibilityStep: { module?.step(by: Double($0) * 10) }
                    )
                    .frame(height: interactive ? IslandProgressStyle.hitHeight : 10)
                    IslandMetadataLabel(text: "-" + IslandMetadataLabel.time(max(0, duration - elapsed)))
                        .frame(minWidth: 34, alignment: .trailing)
                }
            }
            // A schedule change isn't picked up by a live TimelineView: rebuild it.
            .id(media.isPlaying)
        } else {
            // No position (Music before Automation access): an empty,
            // disabled track and the total — never a guessed position.
            HStack(spacing: 8) {
                IslandMetadataLabel(text: "–:––")
                    .frame(minWidth: 30, alignment: .leading)
                IslandProgressBar(progress: 0, isEnabled: false, accessibilityValue: "Position unavailable")
                    .frame(height: interactive ? IslandProgressStyle.hitHeight : 10)
                IslandMetadataLabel(text: media.duration.map { IslandMetadataLabel.time($0) } ?? "")
                    .frame(minWidth: 34, alignment: .trailing)
            }
            .opacity(0.7)
        }
    }

    // MARK: Actions

    private func openPlayer() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: media.player.bundleIdentifier) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// The panel's primary control: a lit disc, glyph swapping with a symbol
/// transition, a press that gives.
private struct MediaPlayButton: View {
    let isPlaying: Bool
    let tint: Color
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.black.opacity(0.88))
                .contentTransition(.symbolEffect(.replace.downUp))
                .frame(width: MediaMetrics.playDisc, height: MediaMetrics.playDisc)
                .background(Circle().fill(tint == .white ? Color.white : tint).opacity(isHovered ? 1 : 0.94))
                .shadow(color: tint.opacity(0.45), radius: isHovered ? 10 : 6)
                .scaleEffect(isHovered ? 1.05 : 1)
                .contentShape(Circle())
        }
        .buttonStyle(IslandPressStyle())
        .islandHover { isHovered = $0 }
        .animation(IslandMotion.control, value: isHovered)
        .help(isPlaying ? "Pause" : "Play")
        .accessibilityLabel(isPlaying ? "Pause" : "Play")
    }
}
