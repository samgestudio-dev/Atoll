/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import Defaults
import SwiftUI

// MARK: - Slots

/// Parts of the large lyrics row's player drawn in a layer above the row
/// (`LyricsHeroLayer`) rather than in place. The player only marks out where
/// each goes (`lyricsHeroSlot`).
///
/// Drawn above the row so the track info can run back under the artwork --
/// a scrolling line slides in behind the artwork and disappears into its
/// glow, as in Apple Music -- and so the artwork's glow can spread past the
/// player's column without sizing it.
///
/// Only the large layout uses this. The classic layout and the home view
/// without lyrics draw the standard player (`MusicPlayerView`) in place.
enum LyricsHeroSlot: Hashable {
    case artwork
    case trackInfo
    case progress
}

struct LyricsHeroSlotsKey: PreferenceKey {
    static var defaultValue: [LyricsHeroSlot: Anchor<CGRect>] = [:]

    static func reduce(value: inout [LyricsHeroSlot: Anchor<CGRect>], nextValue: () -> [LyricsHeroSlot: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { $1 })
    }
}

extension View {
    /// Marks this view's bounds as where `slot` is drawn.
    func lyricsHeroSlot(_ slot: LyricsHeroSlot) -> some View {
        anchorPreference(key: LyricsHeroSlotsKey.self, value: .bounds) { [slot: $0] }
    }
}

/// Sizes the large layout's slots are given, so a slot is as tall as what
/// is drawn into it.
enum LyricsHeroMetrics {
    /// A 17pt title over a 13pt subtitle, 2pt apart.
    static let largeTrackInfoHeight: CGFloat = 39
}

private struct LyricsProgressEngagedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while the progress bar is hovered or dragged.
    var lyricsProgressEngaged: Bool {
        get { self[LyricsProgressEngagedKey.self] }
        set { self[LyricsProgressEngagedKey.self] = newValue }
    }
}

extension View {
    /// Blurs this behind the progress bar's times while the bar is in use
    /// (`engaged`), and brings it back into focus after; only where `active`.
    func progressEngagedBlur(_ engaged: Bool, active: Bool = true) -> some View {
        blur(radius: active && engaged ? 6 : 0)
            .animation(.easeInOut(duration: CompactProgressBar.transitionDuration), value: engaged)
    }
}

// MARK: - Layer

/// Draws the large lyrics row's artwork, track info and progress bar into
/// the slots its player marks out. Positioned within the row, so the slot
/// rectangles are in its space.
struct LyricsHeroLayer: View {
    @EnvironmentObject private var vm: DynamicIslandViewModel
    @ObservedObject private var musicManager = MusicManager.shared
    @ObservedObject private var motion = LyricsMotionPolicy.shared
    @Default(.lightingEffect) private var lightingEffect
    /// Stands in for `albumArtNamespace` under Reduce Motion, so the artwork
    /// is matched with nothing and fades with the layout change instead of
    /// flying to the classic player's artwork.
    @Namespace private var unmatchedArtwork

    let rects: [LyricsHeroSlot: CGRect]
    let albumArtNamespace: Namespace.ID
    @Binding var isProgressEngaged: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            // The track info goes under the artwork, which it scrolls behind.
            if let rect = rects[.trackInfo] {
                trackInfo(in: rect)
            }
            if let rect = rects[.artwork] {
                artwork(in: rect)
            }
            // On top: the elapsed time is drawn just above the bar's leading
            // end, across the artwork's bottom edge and into its glow. Under
            // them, the blurred artwork and the screened glow covered it.
            if let rect = rects[.progress] {
                progress(in: rect)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Artwork

    private func artwork(in rect: CGRect) -> some View {
        // The source app is named beside the artwork, so no icon on it; the
        // glow is `ArtworkGlow` below; the artwork simply swaps to the new
        // one on a track change, as Apple Music's does, rather than flipping.
        AlbumArtView(
            vm: vm,
            albumArtNamespace: motion.mode.crossfadesLayoutChange ? unmatchedArtwork : albumArtNamespace,
            showsAppIcon: false,
            showsLightingEffect: false,
            flipsOnTrackChange: false
        )
        // Behind the progress bar's times, which run across the header
        // beside it. On the artwork alone: blurring with the glow would draw
        // the glow into a layer of its own, away from the black it blends
        // with.
        .progressEngagedBlur(isProgressEngaged)
        .frame(width: rect.width, height: rect.height)
        // The glow is sized from the artwork's frame. A background, so its
        // blur margin never sizes the artwork: in a stack beside it, the
        // margin made the stack -- and with it the artwork -- far larger
        // than the slot.
        .background {
            if lightingEffect {
                ArtworkGlow(size: rect.size)
                    .id(ObjectIdentifier(musicManager.albumArt))
                    .transition(.opacity)
            }
        }
        // A new track's glow fades in over the old one's.
        .animation(.easeInOut(duration: 0.6), value: ObjectIdentifier(musicManager.albumArt))
        .position(x: rect.midX, y: rect.midY)
    }

    // MARK: Track info

    /// The track info runs back under the artwork, so a scrolling line slides
    /// behind it; how far is the gap from the artwork's leading edge to where
    /// the text rests.
    private func underlap(for rect: CGRect) -> CGFloat {
        guard let artwork = rects[.artwork] else { return 0 }
        return max(0, rect.minX - artwork.minX)
    }

    private func trackInfo(in rect: CGRect) -> some View {
        let underlap = underlap(for: rect)
        let rowWidth = rect.width + underlap
        return CompactTrackMarquee(
            title: .init(
                text: musicManager.songTitle,
                fontSize: 17,
                weight: .bold,
                color: .white,
                badge: musicManager.isCurrentTrackExplicit
                    ? AnyView(MusicExplicitBadge(fontSize: 9, height: 14))
                    : nil
            ),
            subtitle: .init(
                text: artistAndAlbum,
                fontSize: 13,
                weight: .regular,
                color: .white.opacity(0.85)
            ),
            rowWidth: rowWidth,
            leadingInset: underlap,
            lineSpacing: 2,
            leadingFade: CompactTrackMarquee.defaultLeadingFade,
            isPaused: motion.mode.pausesMarquee
        )
        .frame(width: rowWidth, height: rect.height, alignment: .topLeading)
        // Behind the progress bar's times.
        .progressEngagedBlur(isProgressEngaged)
        .position(x: rect.minX - underlap + rowWidth / 2, y: rect.midY)
    }

    /// Artist and album on one line, as Apple Music writes them.
    private var artistAndAlbum: String {
        let artist = musicManager.artistName.trimmingCharacters(in: .whitespaces)
        let album = musicManager.album.trimmingCharacters(in: .whitespaces)
        guard !album.isEmpty, album != artist else { return artist }
        return artist.isEmpty ? album : "\(artist) — \(album)"
    }

    // MARK: Progress

    private func progress(in rect: CGRect) -> some View {
        CompactProgressBar(isEngaged: $isProgressEngaged)
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
    }
}

// MARK: - Artwork glow

/// The large layout's light behind the artwork: a blurred copy of the art.
/// Everything about it -- its frame, its blur, the margin the blur spreads
/// into -- is a fixed proportion of the artwork's size. The standard player
/// keeps its own glow (`AlbumArtView`'s lighting effect).
///
/// The copy's lightness is evened out (`artworkGlowTone`, ArtworkGlow.metal)
/// so every cover glows about as strongly, then screened over the notch.
/// It used to be brightened and blended hard light, which over black shows
/// only colour channels brighter than mid-grey: a blue or purple cover kept
/// one dim channel and barely glowed, while a red or white one kept all of
/// its light and glowed far too strongly.
struct ArtworkGlow: View {
    @ObservedObject private var musicManager = MusicManager.shared
    let size: CGSize

    /// Blur, as a fraction of the artwork's width (12pt on a 68pt artwork).
    private static let blurRatio: CGFloat = 12.0 / 68.0
    /// Corner radius, as a fraction of the artwork's width.
    private static let cornerRatio: CGFloat = 10.0 / 68.0
    /// How bright, in relative luminance, every colour's glow should look.
    private static let targetLuminance: Float = 0.3
    /// How much more saturated the glow is than the art.
    private static let chromaBoost: Float = 1.4
    /// The most a dark colour's glow is thickened.
    private static let maxGain: Float = 4

    var body: some View {
        let blur = size.width * Self.blurRatio
        Image(nsImage: musicManager.albumArt)
            .resizable()
            .aspectRatio(contentMode: .fill)
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: size.width * Self.cornerRatio, style: .continuous))
            // Room for the blur to spread inside the view's own bounds. The
            // effects below draw the copy into a layer the size of those
            // bounds, and without the margin the blur was cut off square at
            // the artwork's edge.
            .padding(blur * 3)
            .blur(radius: blur)
            .colorEffect(ShaderLibrary.artworkGlowTone(
                .float(Self.targetLuminance),
                .float(Self.chromaBoost),
                .float(Self.maxGain)
            ))
            // Half as strong while paused.
            .opacity(musicManager.isPlaying ? 0.8 : 0.4)
            .blendMode(.screen)
            .animation(.easeInOut(duration: 0.4), value: musicManager.isPlaying)
            .allowsHitTesting(false)
    }
}

// MARK: - Type

/// A system font whose size animates, so text can grow or shrink smoothly
/// rather than switch size in one frame.
struct AnimatableSystemFont: ViewModifier, Animatable {
    var size: CGFloat
    let weight: Font.Weight

    var animatableData: CGFloat {
        get { size }
        set { size = newValue }
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight))
    }
}
