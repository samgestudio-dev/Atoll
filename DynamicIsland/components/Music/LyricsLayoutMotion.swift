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
enum LyricsLayoutMotion {
    /// The spring the notch resizes on.
    static let resize = Animation.spring(response: 0.5, dampingFraction: 0.88)
    /// How long the resize is treated as running: the window keeps room for
    /// both layouts until then (`DynamicIslandViewModel.applyLyricsLayout`).
    static let resizeDuration: TimeInterval = 0.5
}
