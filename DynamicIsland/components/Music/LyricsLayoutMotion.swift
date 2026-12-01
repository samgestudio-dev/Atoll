/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import SwiftUI

/// How the notch changes size when the lyrics layout switches between the
/// classic layout and the large row.
///
/// The layouts themselves swap with the home view's own content transition
/// (the one it runs when lyrics are switched on or off): the classic layout
/// is the standard player, drawn exactly as without the large layout, so
/// nothing is shared between the two to morph.
///
/// Under Reduce Motion (`LyricsMotionMode.crossfadesLayoutChange`) the
/// change is a short crossfade: the notch eases to its new size without a
/// spring, the layouts fade into each other without moving, and the
/// artwork fades with them rather than flying across (`LyricsHeroLayer`).
enum LyricsLayoutMotion {
    /// The spring the notch resizes on.
    static let resize = Animation.spring(response: 0.5, dampingFraction: 0.88)
    /// How long the resize is treated as running: the window keeps room for
    /// both layouts until then (`DynamicIslandViewModel.applyLyricsLayout`).
    static let resizeDuration: TimeInterval = 0.5

    /// Length of the Reduce Motion crossfade, and of the resize under it.
    static let crossfadeDuration: TimeInterval = 0.2

    static func resize(for mode: LyricsMotionMode) -> Animation {
        mode.crossfadesLayoutChange ? .easeInOut(duration: crossfadeDuration) : resize
    }

    static func resizeDuration(for mode: LyricsMotionMode) -> TimeInterval {
        mode.crossfadesLayoutChange ? crossfadeDuration : resizeDuration
    }

    /// How the home view's content comes and goes: fading in from above,
    /// or only fading under Reduce Motion.
    static func contentTransition(for mode: LyricsMotionMode) -> AnyTransition {
        if mode.crossfadesLayoutChange {
            return .opacity.animation(.easeInOut(duration: crossfadeDuration))
        }
        return .opacity.animation(.smooth.speed(0.9))
            .combined(with: .move(edge: .top))
    }
}
