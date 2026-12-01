/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

import AppKit
import Combine
import Foundation

/// What the large lyrics layout may move, given the system's Reduce Motion
/// and Low Power Mode switches.
///
/// Either switch shows the plain lyrics list (the classic panel's swept
/// list, at the large layout's size) in place of the flowing column, and
/// stops the track info from scrolling. Reduce Motion also turns the
/// change between the classic and large layouts into a short crossfade;
/// Low Power Mode leaves that change as it is, since it only runs when
/// asked for.
struct LyricsMotionMode: Equatable {
    var reducesMotion: Bool
    var isLowPower: Bool

    static let full = LyricsMotionMode(reducesMotion: false, isLowPower: false)

    /// The large layout's lyrics use the plain scrolling list: no word lift,
    /// letter swell, distance blur, staggered springs or display link.
    var usesPlainLyrics: Bool { reducesMotion || isLowPower }

    /// The track info stays at the start of its text, its timeline stopped.
    var pausesMarquee: Bool { reducesMotion || isLowPower }

    /// Switching between the classic and large layouts crossfades rather
    /// than moving the content and flying the artwork across.
    var crossfadesLayoutChange: Bool { reducesMotion }
}

/// The one place the lyrics views read `LyricsMotionMode` from, kept up to
/// date while the app runs: both switches take effect without reopening the
/// notch.
@MainActor
final class LyricsMotionPolicy: ObservableObject {
    static let shared = LyricsMotionPolicy()

    @Published private(set) var mode: LyricsMotionMode

    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    private init() {
        mode = Self.currentMode()

        let workspace = NSWorkspace.shared.notificationCenter
        let reduceMotion = workspace.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { LyricsMotionPolicy.shared.refresh() }
        }
        // Posted on whichever thread changed the power state, so handed to
        // the main queue here.
        let power = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { LyricsMotionPolicy.shared.refresh() }
        }
        observers = [(workspace, reduceMotion), (.default, power)]
    }

    private func refresh() {
        let current = Self.currentMode()
        if current != mode { mode = current }
    }

    private static func currentMode() -> LyricsMotionMode {
        LyricsMotionMode(
            reducesMotion: resolve(
                system: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                override: debugOverride(DebugKey.reduceMotion)
            ),
            isLowPower: resolve(
                system: ProcessInfo.processInfo.isLowPowerModeEnabled,
                override: debugOverride(DebugKey.lowPower)
            )
        )
    }

    /// A Debug override, when one is set, wins over the system switch in
    /// either direction.
    nonisolated static func resolve(system: Bool, override: Bool?) -> Bool {
        override ?? system
    }

    /// Debug builds read `-AtollLyricsReduceMotion YES` and
    /// `-AtollLyricsLowPower YES` (or `NO`) from the launch arguments, which
    /// land in the user defaults' argument domain, so the fallback can be
    /// tried without changing a system setting.
    enum DebugKey {
        static let reduceMotion = "AtollLyricsReduceMotion"
        static let lowPower = "AtollLyricsLowPower"
    }

    private static func debugOverride(_ key: String) -> Bool? {
        #if DEBUG
        // A launch argument arrives as the string "YES" or "NO", which
        // `bool(forKey:)` reads but a cast to Bool does not.
        let defaults = UserDefaults.standard
        return defaults.object(forKey: key) == nil ? nil : defaults.bool(forKey: key)
        #else
        return nil
        #endif
    }
}
