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
import XCTest
@testable import Atoll

final class LyricsMotionTests: XCTestCase {

    // MARK: Syllables

    func testSpaceAfterCJKIsKept() {
        let syllables = LyricSyllables.build(text: "你 and 我", words: nil, window: (0, 3))
        XCTAssertEqual(syllables.map(\.text).joined(), "你 and 我")
    }

    func testMissingWindowStartsAtTheLine() throws {
        let syllables = LyricSyllables.build(text: "last line", words: nil, window: nil, lineStart: 30)
        let first = try XCTUnwrap(syllables.first)
        XCTAssertEqual(first.start, 30, accuracy: 0.0001)
        XCTAssertGreaterThan(syllables.last?.end ?? 0, 30)
    }

    func testGivenWindowIsUsed() throws {
        let syllables = LyricSyllables.build(text: "a b", words: nil, window: (10, 12), lineStart: 99)
        XCTAssertEqual(try XCTUnwrap(syllables.first).start, 10, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(syllables.last).end, 12, accuracy: 0.0001)
    }

    // MARK: Line blur

    func testCurrentLineIsSharp() {
        XCTAssertEqual(AppleMusicLyricMotion.blurRadius(forDistance: 0, fontSize: 20), 0)
    }

    func testBlurGrowsWithDistanceEitherWay() {
        let one = AppleMusicLyricMotion.blurRadius(forDistance: 1, fontSize: 20)
        let two = AppleMusicLyricMotion.blurRadius(forDistance: 2, fontSize: 20)
        XCTAssertGreaterThan(one, 0)
        XCTAssertGreaterThan(two, one)
        XCTAssertEqual(AppleMusicLyricMotion.blurRadius(forDistance: -2, fontSize: 20), two)
    }

    func testBlurStopsGrowingPastTheLimit() {
        let limit = AppleMusicLyricMotion.maximumBlurLines
        XCTAssertEqual(
            AppleMusicLyricMotion.blurRadius(forDistance: limit + 5, fontSize: 20),
            AppleMusicLyricMotion.blurRadius(forDistance: limit, fontSize: 20)
        )
    }

    // MARK: Held words

    func testLetterStaggerIsFourTenthsOfALettersShare() {
        XCTAssertEqual(AppleMusicWordMotion.letterStagger(duration: 1.2, letters: 4), 0.12, accuracy: 0.0001)
    }

    func testLetterStaggerStopsAtFourTenthsOfASecond() {
        XCTAssertEqual(AppleMusicWordMotion.letterStagger(duration: 9, letters: 2), 0.4, accuracy: 0.0001)
        XCTAssertEqual(AppleMusicWordMotion.letterStagger(duration: 1, letters: 0), 0)
    }

    func testLettersSwellInTurnAndSettle() {
        // 4 letters over 1.2 s: each starts 0.12 s after the last, is sent
        // back down 0.6 s later, and has settled well after that.
        let swell = { (letter: Int, at: TimeInterval) in
            AppleMusicWordMotion.swell(letter: letter, of: 4, duration: 1.2, elapsed: at)
        }
        XCTAssertEqual(swell(0, -0.01), 0)
        XCTAssertEqual(swell(1, 0.1), 0)
        XCTAssertGreaterThan(swell(0, 0.3), 0.3)
        XCTAssertGreaterThan(swell(1, 0.6), swell(3, 0.6))
        XCTAssertLessThan(swell(0, 3.5), 0.01)
    }

    func testZeroLengthWordNeverSwells() {
        XCTAssertEqual(AppleMusicWordMotion.swell(letter: 0, of: 3, duration: 0, elapsed: 0), 0)
    }

    func testGlowRisesThroughTheWordAndFadesAfterIt() {
        XCTAssertEqual(AppleMusicWordMotion.glow(duration: 1.2, elapsed: -0.1), 0)
        let atEnd = AppleMusicWordMotion.glow(duration: 1.2, elapsed: 1.2)
        XCTAssertGreaterThan(atEnd, 0.9)
        XCTAssertLessThan(AppleMusicWordMotion.glow(duration: 1.2, elapsed: 2.0), atEnd)
        XCTAssertLessThan(AppleMusicWordMotion.glow(duration: 1.2, elapsed: 5.0), 0.01)
    }

    // MARK: Springs

    func testSpringStartsAtRestAndArrives() {
        for curve in [AppleMusicWordMotion.liftCurve, SpringStep(response: 0.5, dampingFraction: 1), SpringStep(response: 0.5, dampingFraction: 1.4)] {
            XCTAssertEqual(curve.value(at: 0), 0)
            XCTAssertEqual(curve.value(at: -1), 0)
            XCTAssertEqual(curve.value(at: 10), 1, accuracy: 0.001)
        }
    }

    /// Mass 1, stiffness 14, damping 7: worked by hand from the step
    /// response of an under-damped spring.
    func testLiftFollowsMusicsSpring() {
        XCTAssertEqual(AppleMusicWordMotion.lift(elapsed: 0.5), 0.581, accuracy: 0.005)
        XCTAssertEqual(AppleMusicWordMotion.lift(elapsed: 0.9), 0.879, accuracy: 0.005)
    }

    func testFullyDampedSpringNeverOvershoots() {
        let curve = SpringStep(response: 0.8, dampingFraction: 1)
        for step in 0...400 {
            XCTAssertLessThanOrEqual(curve.value(at: Double(step) * 0.01), 1.0000001)
        }
    }

    // MARK: Layer line

    func testSweepStartsBeforeThePieceAndEndsPastIt() {
        let start = LyricLayerTiming.sweep(width: 100, feather: 10, progress: 0)
        XCTAssertEqual(start.fill, 0)
        XCTAssertEqual(start.edge, -10, accuracy: 0.0001)
        let end = LyricLayerTiming.sweep(width: 100, feather: 10, progress: 1)
        XCTAssertEqual(end.fill, 100, accuracy: 0.0001)
        XCTAssertEqual(end.edge, 100, accuracy: 0.0001)
    }

    func testLayerLettersSwellInTurn() {
        // 4 letters over 1.2 s: each starts 0.12 s after the last and stays
        // up for 0.6 s.
        let swollen = { (letter: Int, at: TimeInterval) in
            LyricLayerTiming.isLetterSwollen(letter, of: 4, duration: 1.2, elapsed: at)
        }
        XCTAssertFalse(swollen(0, -0.01))
        XCTAssertTrue(swollen(0, 0))
        XCTAssertFalse(swollen(1, 0.1))
        XCTAssertTrue(swollen(1, 0.13))
        XCTAssertFalse(swollen(0, 0.61))
        XCTAssertFalse(swollen(3, 0.97))
    }

    func testPeriodSpringMatchesSwiftUIs() {
        // mass 1, stiffness (2π/p)², critical damping 2√k.
        let spring = LyricLayerTiming.spring(period: 1.5)
        XCTAssertEqual(spring.mass, 1)
        XCTAssertEqual(spring.stiffness, pow(2 * .pi / 1.5, 2), accuracy: 0.0001)
        XCTAssertEqual(spring.damping, 2 * spring.stiffness.squareRoot(), accuracy: 0.0001)
        XCTAssertEqual(SpringStep(mass: spring.mass, stiffness: spring.stiffness, damping: spring.damping).zeta, 1, accuracy: 0.0001)
    }

    // MARK: Music's numbers

    func testEveryHeldWordIsEmphasisedFully() {
        XCTAssertEqual(AppleMusicLyricMetrics.emphasisIntensity(duration: 0.8), 0)
        XCTAssertEqual(AppleMusicLyricMetrics.emphasisIntensity(duration: 1.0), 1)
        XCTAssertEqual(AppleMusicLyricMetrics.emphasisIntensity(duration: 1.2), 1)
        XCTAssertEqual(AppleMusicLyricMetrics.emphasisIntensity(duration: 1.5), 1)
        XCTAssertEqual(AppleMusicLyricMetrics.emphasisIntensity(duration: 4), 1)
    }

    func testLineChangeSpringFollowsTheGap() {
        let tight = AppleMusicLyricMotion.lineChangeParameters(gap: 0.1)
        XCTAssertEqual(tight.response, 0.48, accuracy: 0.0001)
        XCTAssertEqual(tight.dampingFraction, 0.9, accuracy: 0.0001)
        let loose = AppleMusicLyricMotion.lineChangeParameters(gap: 2)
        XCTAssertEqual(loose.response, 0.75, accuracy: 0.0001)
        XCTAssertEqual(loose.dampingFraction, 0.78, accuracy: 0.0001)
        let middle = AppleMusicLyricMotion.lineChangeParameters(gap: 0.475)
        XCTAssertEqual(middle.response, 0.615, accuracy: 0.0001)
    }

    // MARK: Clock

    func testSmallStepBackIsHeld() {
        let clock = LyricClock()
        XCTAssertEqual(clock.time(10, isPlaying: true), 10)
        XCTAssertEqual(clock.time(9.9, isPlaying: true), 10)
    }

    func testJumpBackBecomesTheNewBaseline() {
        let clock = LyricClock()
        _ = clock.time(10, isPlaying: true)
        XCTAssertEqual(clock.time(2, isPlaying: true), 2)
        XCTAssertEqual(clock.time(2.1, isPlaying: true), 2.1)
        // A small correction after the jump is held against the new baseline.
        XCTAssertEqual(clock.time(2.05, isPlaying: true), 2.1)
    }

    // MARK: Lyrics layout

    func testLyricsLayoutDefaultsToClassic() {
        // Updating must leave existing lyrics users on the standard player.
        XCTAssertEqual(Defaults.Keys.lyricsLayout.defaultValue, .classic)
    }

    func testLyricsLayoutIsNotOfferedInTheSlotPicker() {
        // The slots are shared with the lock screen panel and the
        // minimalistic player, which have no lyrics layout.
        XCTAssertFalse(MusicControlButton.pickerOptions.contains(.lyricsLayout))
    }

    func testClassicLayoutSizesTheNotchAsBefore() {
        withLyricsSettings(layout: .classic, calendarBesidePlayer: true) {
            let base = CGSize(width: 640, height: 200)
            XCTAssertEqual(inlineLyricsLineHeight, 18)
            XCTAssertEqual(inlineLyricsAdjustedNotchSize(from: base, isHomeTabActive: true).height, 218)
            XCTAssertEqual(lyricsRowAdjustedNotchSize(from: base, isHomeTabActive: true), base)
            XCTAssertFalse(lyricsRowActive())
        }
        withLyricsSettings(layout: .classic, calendarBesidePlayer: false) {
            // The standard player beside the classic panel, as before.
            let expected = SideLyricsLayout.minimumPlayerWidth
                + max(0, Defaults[.lyricsPanelWidth])
                + SideLyricsLayout.hStackSpacing
                + abs(Defaults[.lyricsPanelOffset])
                + SideLyricsLayout.combinedInset
            XCTAssertEqual(sideLyricsRequiredNotchWidth(), expected)
        }
    }

    func testLargeLayoutOnlySizesTheNotchForItsRow() {
        withLyricsSettings(layout: .large, calendarBesidePlayer: true) {
            let base = CGSize(width: 640, height: 200)
            XCTAssertTrue(lyricsRowActive())
            XCTAssertEqual(inlineLyricsAdjustedNotchSize(from: base, isHomeTabActive: true), base)
            XCTAssertEqual(
                lyricsRowAdjustedNotchSize(from: base, isHomeTabActive: true).height,
                200 + SideLyricsLayout.lyricsRowExtraHeight
            )
        }
    }

    func testLyricsOffIgnoresTheLayout() {
        for layout in LyricsLayoutStyle.allCases {
            withLyricsSettings(layout: layout, calendarBesidePlayer: true, lyricsEnabled: false) {
                let base = CGSize(width: 640, height: 200)
                XCTAssertFalse(lyricsRowActive())
                XCTAssertEqual(inlineLyricsAdjustedNotchSize(from: base, isHomeTabActive: true), base)
                XCTAssertEqual(lyricsRowAdjustedNotchSize(from: base, isHomeTabActive: true), base)
                XCTAssertEqual(sideLyricsRequiredNotchWidth(), 0)
            }
        }
    }

    /// Runs `body` with the settings the home view's lyrics sizing reads, and
    /// puts them back afterwards.
    private func withLyricsSettings(
        layout: LyricsLayoutStyle,
        calendarBesidePlayer: Bool,
        lyricsEnabled: Bool = true,
        _ body: () -> Void
    ) {
        let saved = (
            Defaults[.lyricsLayout], Defaults[.enableLyrics], Defaults[.showCalendar],
            Defaults[.showCalendarBesideMusicPlayer], Defaults[.enableMinimalisticUI],
            Defaults[.showStandardMediaControls], Defaults[.autoHideInactiveNotchMediaPlayer],
            Defaults[.showMirror]
        )
        defer {
            Defaults[.lyricsLayout] = saved.0
            Defaults[.enableLyrics] = saved.1
            Defaults[.showCalendar] = saved.2
            Defaults[.showCalendarBesideMusicPlayer] = saved.3
            Defaults[.enableMinimalisticUI] = saved.4
            Defaults[.showStandardMediaControls] = saved.5
            Defaults[.autoHideInactiveNotchMediaPlayer] = saved.6
            Defaults[.showMirror] = saved.7
        }
        Defaults[.lyricsLayout] = layout
        Defaults[.enableLyrics] = lyricsEnabled
        Defaults[.showCalendar] = calendarBesidePlayer
        Defaults[.showCalendarBesideMusicPlayer] = calendarBesidePlayer
        Defaults[.enableMinimalisticUI] = false
        Defaults[.showStandardMediaControls] = true
        Defaults[.autoHideInactiveNotchMediaPlayer] = false
        Defaults[.showMirror] = false
        body()
    }

    // MARK: Apple Music local lyrics

    func testLocalLyricsTrackMustMatchArtistAndAlbum() {
        let started = AppleMusicLocalLyrics.Track(title: "Home", artist: "A", album: "One")
        XCTAssertTrue(started.matches(.init(title: "home", artist: "a", album: "One ")))
        XCTAssertFalse(started.matches(.init(title: "Home", artist: "B", album: "One")))
        XCTAssertFalse(started.matches(.init(title: "Home", artist: "A", album: "Two")))
    }

    // MARK: Seek feedback

    @MainActor
    func testReportSampledBeforeASeekDoesNotPullPlaybackBack() {
        let manager = MusicManager(startsControllerSetup: false)
        defer { manager.destroy() }
        var state = PlaybackState(bundleIdentifier: "test.player", title: "Song", artist: "Artist",
                                  album: "Album", currentTime: 60, duration: 180, lastUpdated: Date())
        manager.updateFromPlaybackState(state)
        XCTAssertEqual(manager.elapsedTime, 60)

        let clickedAt = Date()
        manager.seek(to: 10)
        XCTAssertEqual(manager.elapsedTime, 10)

        // A read that started before the click lands afterwards.
        state.currentTime = 61
        state.lastUpdated = clickedAt.addingTimeInterval(-0.1)
        manager.updateFromPlaybackState(state)
        XCTAssertEqual(manager.elapsedTime, 10)

        // The player's report of the new position goes through.
        state.currentTime = 10.2
        state.lastUpdated = Date().addingTimeInterval(0.01)
        manager.updateFromPlaybackState(state)
        XCTAssertEqual(manager.elapsedTime, 10.2)
    }

    @MainActor
    func testDelayedArtworkDoesNotPullPlaybackBackAfterASeek() {
        let manager = MusicManager(startsControllerSetup: false)
        defer { manager.destroy() }
        let readAt = Date()
        var state = PlaybackState(bundleIdentifier: "com.apple.Music", title: "Song", artist: "Artist",
                                  album: "Album", currentTime: 60, duration: 180, lastUpdated: readAt)
        manager.updateFromPlaybackState(state)

        manager.seek(to: 10)

        // The catalog artwork lands, republishing the position read before
        // the seek alongside it.
        state.artwork = Data("catalog-artwork".utf8)
        manager.updateFromPlaybackState(state)
        XCTAssertEqual(manager.elapsedTime, 10)
    }

    // MARK: Reduce Motion and Low Power Mode

    func testEitherSwitchShowsThePlainListAndStopsTheMarquee() {
        let cases: [(LyricsMotionMode, Bool)] = [
            (.full, false),
            (LyricsMotionMode(reducesMotion: true, isLowPower: false), true),
            (LyricsMotionMode(reducesMotion: false, isLowPower: true), true),
            (LyricsMotionMode(reducesMotion: true, isLowPower: true), true),
        ]
        for (mode, reduced) in cases {
            XCTAssertEqual(mode.usesPlainLyrics, reduced, "\(mode)")
            XCTAssertEqual(mode.pausesMarquee, reduced, "\(mode)")
        }
    }

    func testOnlyReduceMotionCrossfadesTheLayoutChange() {
        XCTAssertFalse(LyricsMotionMode.full.crossfadesLayoutChange)
        XCTAssertTrue(LyricsMotionMode(reducesMotion: true, isLowPower: false).crossfadesLayoutChange)
        XCTAssertFalse(LyricsMotionMode(reducesMotion: false, isLowPower: true).crossfadesLayoutChange)
        XCTAssertTrue(LyricsMotionMode(reducesMotion: true, isLowPower: true).crossfadesLayoutChange)
    }

    func testDebugOverrideWinsEitherWay() {
        XCTAssertFalse(LyricsMotionPolicy.resolve(system: false, override: nil))
        XCTAssertTrue(LyricsMotionPolicy.resolve(system: true, override: nil))
        XCTAssertTrue(LyricsMotionPolicy.resolve(system: false, override: true))
        XCTAssertFalse(LyricsMotionPolicy.resolve(system: true, override: false))
    }

    @MainActor
    func testLargeLayoutFallsBackToThePlainListAtItsOwnSize() {
        let flowing = LargeLyricsPanelView.lyricsStyle(tint: .red, mode: .full)
        let lowPower = LargeLyricsPanelView.lyricsStyle(
            tint: .red,
            mode: LyricsMotionMode(reducesMotion: false, isLowPower: true)
        )
        let reduced = LargeLyricsPanelView.lyricsStyle(
            tint: .red,
            mode: LyricsMotionMode(reducesMotion: true, isLowPower: false)
        )
        XCTAssertTrue(flowing.flowing)
        XCTAssertFalse(lowPower.flowing)
        XCTAssertFalse(reduced.flowing)
        for plain in [lowPower, reduced] {
            XCTAssertEqual(plain.fontSize, flowing.fontSize)
            XCTAssertEqual(plain.lineSpacing, flowing.lineSpacing)
            XCTAssertEqual(plain.instrumentalFontSize, flowing.instrumentalFontSize)
            XCTAssertEqual(plain.currentWeight, flowing.currentWeight)
            XCTAssertEqual(plain.idleWeight, flowing.idleWeight)
            XCTAssertEqual(plain.sung, flowing.sung)
            XCTAssertEqual(plain.unsung, flowing.unsung)
        }
    }

    func testLayoutChangeIsShortOnlyUnderReduceMotion() {
        XCTAssertEqual(LyricsLayoutMotion.resizeDuration(for: .full), LyricsLayoutMotion.resizeDuration)
        XCTAssertEqual(
            LyricsLayoutMotion.resizeDuration(for: LyricsMotionMode(reducesMotion: false, isLowPower: true)),
            LyricsLayoutMotion.resizeDuration
        )
        XCTAssertEqual(
            LyricsLayoutMotion.resizeDuration(for: LyricsMotionMode(reducesMotion: true, isLowPower: false)),
            LyricsLayoutMotion.crossfadeDuration
        )
        XCTAssertLessThan(LyricsLayoutMotion.crossfadeDuration, LyricsLayoutMotion.resizeDuration)
        XCTAssertEqual(LyricsLayoutMotion.resize(for: .full), LyricsLayoutMotion.resize)
        XCTAssertNotEqual(
            LyricsLayoutMotion.resize(for: LyricsMotionMode(reducesMotion: true, isLowPower: false)),
            LyricsLayoutMotion.resize
        )
    }
}
