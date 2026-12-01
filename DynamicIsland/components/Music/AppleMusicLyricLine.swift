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

// MARK: - Timing

/// A piece of a lyric line that lights up on its own: a word or a syllable
/// with its time span. `text` keeps any trailing space, which is also what
/// spaces it from the next piece when laid out.
struct LyricSyllable: Equatable {
    let text: String
    let start: TimeInterval
    let end: TimeInterval
    /// Whether the line may wrap after this piece.
    let breaksAfter: Bool

    var duration: TimeInterval { max(0, end - start) }
}

enum LyricSyllables {
    /// The pieces of a line, timed by the source when it can, otherwise
    /// spread over the line's window by length.
    ///
    /// The estimate is only that -- lrclib and plain LRC time lines, not
    /// words -- but it estimates in reading order, which is what a sweep needs.
    static func build(
        text: String,
        words: [LyricWord]?,
        window: (start: TimeInterval, end: TimeInterval)?,
        lineStart: TimeInterval = 0
    ) -> [LyricSyllable] {
        if let words, !words.isEmpty {
            return timed(words)
        }
        // With no window -- the last line of a stream that reports no
        // duration -- estimate from the line's own start, at an easy reading
        // pace, rather than from the top of the track, which marked the whole
        // line as long since sung the moment it came up.
        let fallback = (lineStart, lineStart + max(2, Double(text.count) * 0.25))
        return estimated(text: text, window: window ?? fallback)
    }

    private static func timed(_ words: [LyricWord]) -> [LyricSyllable] {
        var pieces: [LyricSyllable] = []
        for (position, word) in words.enumerated() {
            var text = word.text
            // A space served at the front of a word belongs to the piece
            // before it, where it separates the two.
            if text.first?.isWhitespace == true, let previous = pieces.popLast() {
                pieces.append(LyricSyllable(text: previous.text + " ", start: previous.start, end: previous.end, breaksAfter: true))
                text = String(text.drop(while: \.isWhitespace))
            }
            guard !text.isEmpty else { continue }

            let next = position + 1 < words.count ? words[position + 1].text : nil
            let endsWithSpace = text.last?.isWhitespace == true
            if endsWithSpace {
                text = String(text.reversed().drop(while: \.isWhitespace).reversed()) + " "
            }
            let breaks = endsWithSpace
                || text.last.map(isCJK) == true
                || next?.first.map(isCJK) == true
                || next?.first?.isWhitespace == true
                || next == nil
            pieces.append(LyricSyllable(text: text, start: word.start, end: max(word.end, word.start), breaksAfter: breaks))
        }
        return pieces
    }

    private static func estimated(text: String, window: (start: TimeInterval, end: TimeInterval)) -> [LyricSyllable] {
        // Words, except that CJK text -- which has no spaces -- lights and
        // wraps one character at a time.
        var tokens: [String] = []
        var current = ""
        for character in text {
            if character.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current + " ")
                    current = ""
                } else if let last = tokens.last, last.last?.isWhitespace == false {
                    // A space after a CJK character ("你 and 我") belongs to
                    // that character's token, or it would be lost.
                    tokens[tokens.count - 1] = last + " "
                }
            } else if isCJK(character) {
                if !current.isEmpty { tokens.append(current); current = "" }
                tokens.append(String(character))
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        guard !tokens.isEmpty else { return [] }

        let weights = tokens.map { Double($0.trimmingCharacters(in: .whitespaces).count) + 1 }
        let total = weights.reduce(0, +)
        let span = max(window.end - window.start, 0.001)
        var cursor = window.start
        return zip(tokens, weights).map { token, weight in
            let start = cursor
            cursor += span * weight / total
            return LyricSyllable(text: token, start: start, end: cursor, breaksAfter: true)
        }
    }

    static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3040...0x30FF, // Hiragana, Katakana
                 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, // CJK ideographs
                 0xAC00...0xD7AF, // Hangul syllables
                 0x3000...0x303F, 0xFF00...0xFFEF: // CJK punctuation, full-width forms
                return true
            default:
                return false
            }
        }
    }
}

// MARK: - Look

/// The sizes behind Apple Music's lyric motion, from Music.app's own
/// `LyricsSpecs` (`LyricsX.framework`, `LyricsSpecs.init(configure:)`).
/// Music sets its lyrics at 28 pt in a panel the width of the notch's (24,
/// 28, 38 or 50 pt by width), and its specs are points at that size; here
/// they are scaled with the font.
enum AppleMusicLyricMetrics {
    /// The size Music's specs are given at.
    static let musicFontSize: CGFloat = 28
    /// `lineProgressionGradientFeather`, 30 pt: the soft edge between sung
    /// and unsung.
    static let featherEm: CGFloat = 30 / musicFontSize
    /// `syllableLift`, 2 pt: how far a word rises as it is sung.
    static let liftEm: CGFloat = 2 / musicFontSize
    /// Music emphasises a word held longer than a second, and fewer than
    /// eight letters long, drawing it letter by letter, each letter swelling
    /// and glowing in turn.
    static let emphasisMinimumDuration: TimeInterval = 1.0
    static let emphasisMaximumLetters = 7
    /// The extra size a letter reaches at the top of its swell. Music's
    /// `emphasizingScaleRange` is 1...1.14, scaled down by how long the word
    /// is held; that left a word held under 1.5 s barely moving, so every
    /// emphasised word swells fully here, as in the earlier version.
    static let emphasisScale: CGFloat = 0.12
    /// How far a swelling letter also rises, in ems.
    static let emphasisLiftEm: CGFloat = 0.06
    /// The glow (a shadow) round a swelling letter, at its strongest.
    /// Stronger than Music's `glowRange` 0...0.4 and `glowRadius` 5 pt, by
    /// choice: those read as no glow at the notch's size -- and raised again
    /// from 0.35 em at 0.8, which still read faint on the notch's black.
    static let glowRadiusEm: CGFloat = 0.42
    static let glowOpacity: Double = 1

    /// How strongly a held word is emphasised, 0...1: fully, for every word
    /// held long enough to be emphasised at all. (Music scales it by
    /// min(length, 2 s) - 1, which hid the wave on most held words.)
    static func emphasisIntensity(duration: TimeInterval) -> CGFloat {
        duration >= emphasisMinimumDuration ? 1 : 0
    }
}

// MARK: - Word motion

/// How Apple Music moves a word and the letters of a held word, read from
/// `LyricsX.framework` in Music.app: springs that start when a word (or a
/// letter) begins and settle on their own.
///
/// Music hands those springs to Core Animation, which runs them outside the
/// app. SwiftUI runs its animations itself, at the full rate of the display,
/// and has no way to ask for less -- so while a line is being sung its
/// springs are worked out here, from the same parameters, on the line's own
/// 30 fps clock (`AppleMusicLyricMotion.frameInterval`). Only when a line is
/// left do they hand over to SwiftUI, to settle back.
///
/// How far things move (the lift, the swell, the glow) comes from a specs
/// struct that was not recovered; those stay in `AppleMusicLyricMetrics`.
enum AppleMusicWordMotion {
    /// A word rises on a slow, soft spring the moment it starts
    /// (`CASpringAnimation` mass 1, stiffness 14, damping 7: a response of
    /// about 1.7 s, lightly under-damped).
    static let liftCurve = SpringStep(mass: 1, stiffness: 14, damping: 7)
    /// The same spring, for settling back when the line is left.
    static let lift = Animation.interpolatingSpring(mass: 1, stiffness: 14, damping: 7)

    /// Music builds its springs from a period: mass 1, stiffness
    /// (2π / period)², damping `ratio` × critical. The swell and glow of a
    /// held word use the word's length as the period, up to 3 s, fully
    /// damped.
    static func emphasisPeriod(duration: TimeInterval) -> TimeInterval {
        max(0.05, min(duration, 3))
    }

    static func emphasisCurve(duration: TimeInterval) -> SpringStep {
        SpringStep(response: emphasisPeriod(duration: duration), dampingFraction: 1)
    }

    /// The same spring, for settling back when the line is left.
    static func emphasisSpring(duration: TimeInterval) -> Animation {
        .spring(response: emphasisPeriod(duration: duration), dampingFraction: 1)
    }

    /// The glow fades on a fixed 1.5 s period.
    static let glowFadeCurve = SpringStep(response: 1.5, dampingFraction: 1)
    static let glowFade = Animation.spring(response: 1.5, dampingFraction: 1)

    /// Delay between one letter's swell and the next: 0.4 of a letter's
    /// share of the word, at most 0.4 s.
    static func letterStagger(duration: TimeInterval, letters: Int) -> TimeInterval {
        guard letters > 0 else { return 0 }
        return min(0.4 * duration / Double(letters), 0.4)
    }

    /// How far a word has risen, 0...~1, `elapsed` seconds after it began.
    static func lift(elapsed: TimeInterval) -> Double {
        liftCurve.value(at: elapsed)
    }

    /// How swollen a letter of a held word is, 0...~1, `elapsed` seconds
    /// into the word. Each letter springs up at its stagger and is sent
    /// back down twice its share of the word later, on the word's spring --
    /// the second spring subtracting from the first, as a spring retargeted
    /// part way through does.
    static func swell(letter index: Int, of letters: Int, duration: TimeInterval, elapsed: TimeInterval) -> Double {
        guard letters > 0, duration > 0 else { return 0 }
        let curve = emphasisCurve(duration: duration)
        let start = Double(index) * letterStagger(duration: duration, letters: letters)
        let hold = 2 * duration / Double(letters)
        return curve.value(at: elapsed - start) - curve.value(at: elapsed - start - hold)
    }

    /// How strongly a held word glows, 0...1: up on the word's spring from
    /// its start, then fading on a 1.5 s one from its end.
    static func glow(duration: TimeInterval, elapsed: TimeInterval) -> Double {
        guard elapsed >= 0 else { return 0 }
        let curve = emphasisCurve(duration: duration)
        guard elapsed >= duration else { return curve.value(at: elapsed) }
        return curve.value(at: duration) * (1 - glowFadeCurve.value(at: elapsed - duration))
    }
}

/// The position of a spring released from rest at 0 towards 1, `t`
/// seconds after release: the motion `CASpringAnimation` and SwiftUI's
/// springs produce, worked out directly so it can be sampled at any rate.
struct SpringStep {
    /// Undamped angular frequency, in radians per second.
    let omega: Double
    /// Damping as a fraction of critical damping.
    let zeta: Double

    init(mass: Double, stiffness: Double, damping: Double) {
        omega = (stiffness / mass).squareRoot()
        zeta = damping / (2 * (stiffness * mass).squareRoot())
    }

    /// SwiftUI's `spring(response:dampingFraction:)`: the response is the
    /// period of the undamped spring.
    init(response: Double, dampingFraction: Double) {
        omega = 2 * .pi / response
        zeta = dampingFraction
    }

    func value(at t: Double) -> Double {
        guard t > 0 else { return 0 }
        if zeta < 1 {
            let damped = omega * (1 - zeta * zeta).squareRoot()
            return 1 - exp(-zeta * omega * t) * (cos(damped * t) + zeta * omega / damped * sin(damped * t))
        }
        if zeta == 1 {
            return 1 - exp(-omega * t) * (1 + omega * t)
        }
        let root = (zeta * zeta - 1).squareRoot()
        let fast = -omega * (zeta + root)
        let slow = -omega * (zeta - root)
        return 1 + (fast * exp(slow * t) - slow * exp(fast * t)) / (slow - fast)
    }
}

// MARK: - Line motion

/// The timings Apple Music's own lyrics code uses for a line as a whole,
/// read from `LyricsX.framework` in Music.app (`SyncedLyricsLineLayer`,
/// its `TextLayer`s and their `CASpringAnimation`s / `CABasicAnimation`s).
///
/// Curves and springs are Apple's numbers. The blur radii come from a specs
/// struct filled in elsewhere in the app, which was not recovered, so those
/// are tuned by eye against the Mac app.
enum AppleMusicLyricMotion {
    /// The rate the line being sung is redrawn at. The notch is small, and
    /// a sweep across a word or a rise of a few points reads as smooth at 30
    /// frames a second; full rate is kept for the moments the whole column
    /// moves -- a new line, or the reader scrolling -- which SwiftUI animates.
    static let frameInterval: TimeInterval = 1.0 / 30.0

    /// `CAMediaTimingFunction(controlPoints: 0.33, 0, 0.67, 1)`, the curve on
    /// every blur filter animation of a lyric line.
    static func standard(duration: TimeInterval) -> Animation {
        .timingCurve(0.33, 0, 0.67, 1, duration: duration)
    }

    /// A line coming into focus sheds its blur at once, over 0.23 s.
    static let focusBlur = standard(duration: 0.23)
    /// A line leaving focus blurs over 0.32 s, 0.15 s after the change, so
    /// the new line is already sharp before the old one goes soft.
    static let unfocusBlur = standard(duration: 0.32).delay(0.15)

    /// The rounded background behind a line under the pointer: it comes in
    /// on an ease-out (0, 0, 0.55, 1) over 0.2 s and leaves on the standard
    /// ease (0.25, 0.1, 0.25, 1) over 0.3 s.
    static let highlightIn = Animation.timingCurve(0, 0, 0.55, 1, duration: 0.2)
    static let highlightOut = Animation.timingCurve(0.25, 0.1, 0.25, 1, duration: 0.3)
    /// The line's content follows the highlight on a spring: a light, quick
    /// one on the way in and a heavier, fully damped one on the way out.
    static let highlightSpringIn = Animation.interpolatingSpring(mass: 1, stiffness: 322, damping: 24)
    static let highlightSpringOut = Animation.interpolatingSpring(mass: 2, stiffness: 300, damping: 50)

    /// Music's spring for moving the column to the next line (`LyricsSpecs`:
    /// mass 1, stiffness 100, damping 18).
    static let lineChange = Animation.interpolatingSpring(mass: 1, stiffness: 100, damping: 18)

    /// With timed words, Music picks the spring by the gap before the next
    /// line: quicker and firmer after a short gap, slower and looser (down
    /// to 0.78 of critical damping) after one of 0.75 s or more.
    static func lineChangeParameters(gap: TimeInterval) -> (response: TimeInterval, dampingFraction: Double) {
        let reach = gap < 0.2 ? 0 : (min(gap, 0.75) - 0.2) / 0.55
        return (0.48 + 0.27 * reach, 0.78 + 0.12 * (1 - reach))
    }

    static func lineChange(gap: TimeInterval) -> Animation {
        let spring = lineChangeParameters(gap: gap)
        return .spring(response: spring.response, dampingFraction: spring.dampingFraction)
    }

    /// Blur on a line `distance` lines from the current one, as a fraction
    /// of the font size per line, up to `maximumBlurLines` lines away.
    static let blurPerLineEm: CGFloat = 0.03
    static let maximumBlurLines = 4

    static func blurRadius(forDistance distance: Int, fontSize: CGFloat) -> CGFloat {
        let lines = min(abs(distance), maximumBlurLines)
        return fontSize * blurPerLineEm * CGFloat(lines)
    }

    /// Lines below the current one come closer to it and sharpen; lines
    /// above have just been left behind and soften.
    static func blurAnimation(forDistance distance: Int) -> Animation {
        distance >= 0 ? focusBlur : unfocusBlur
    }
}

// MARK: - Line

/// One lyric line drawn the way Apple Music draws it.
struct AppleMusicLyricLine: View {
    let syllables: [LyricSyllable]
    /// Whether the syllables were timed by the source rather than estimated.
    /// Only real timing drives the letter-by-letter emphasis.
    let hasWordTiming: Bool
    let fontSize: CGFloat
    let weight: Font.Weight
    /// Where playback is, while this is the current line; nil otherwise.
    let playback: LyricPlayback?
    let sung: Color
    let unsung: Color
    let idle: Color
    let lineSpacing: CGFloat
    /// Draw each piece once and move it as a picture. Text redrawn at a new
    /// fractional position every frame -- the lift, the swell -- shimmers as
    /// its glyphs snap to the pixel grid; a picture glides. Only worth it
    /// for lines near the current one, which are the only ones that move.
    var rasterizes: Bool = false
    /// A line well away from the one being sung, which nothing will move
    /// until the column scrolls: drawn as its glyphs alone, in the same
    /// layout, without the layers, masks and springs a sung line needs.
    /// SwiftUI revisits every view in the window on every frame anything in
    /// it changes, so each view left out of a still line is time saved 30
    /// times a second.
    var isQuiet: Bool = false
    /// Report where each piece (and each letter of a held one) is laid out,
    /// as `LyricPieceAnchors`, for a line drawn in layers over this one.
    var reportsPieces: Bool = false

    private var isCurrent: Bool { playback != nil }

    /// While this is the line being sung, it redraws itself on its own clock
    /// at `AppleMusicLyricMotion.frameInterval`: the sweep, the rise of each
    /// word and the swell of a held one are all worked out from the song
    /// position at that moment. Nothing redraws while playback is paused,
    /// and no other line redraws at all.
    var body: some View {
        if isQuiet && !isCurrent {
            quietBody
        } else {
            liveBody
        }
    }

    /// The same pieces in the same layout, so the line wraps and sits
    /// exactly where its full form will when it comes up.
    private var quietBody: some View {
        let lines = LyricFlowLayout(lineSpacing: lineSpacing) {
            ForEach(Array(indexedGroups.enumerated()), id: \.offset) { _, group in
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    ForEach(group, id: \.index) { piece in
                        LyricGlyphs(
                            syllable: piece.syllable,
                            index: piece.index,
                            splitsLetters: emphasizes(piece.syllable),
                            fontSize: fontSize,
                            weight: weight,
                            color: idle,
                            reportsFrames: reportsPieces
                        )
                    }
                }
            }
        }
        return Group {
            if rasterizes {
                lines.drawingGroup()
            } else {
                lines
            }
        }
    }

    private var liveBody: some View {
        TimelineView(.animation(minimumInterval: AppleMusicLyricMotion.frameInterval, paused: !(playback?.isMoving ?? false))) { context in
            let time = playback?.time(context.date)
            LyricFlowLayout(lineSpacing: lineSpacing) {
                ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        ForEach(Array(group.enumerated()), id: \.offset) { _, syllable in
                            LyricSyllableView(
                                syllable: syllable,
                                emphasizes: emphasizes(syllable),
                                fontSize: fontSize,
                                weight: weight,
                                time: time,
                                sung: sung,
                                unsung: unsung,
                                idle: idle,
                                rasterizes: rasterizes
                            )
                        }
                    }
                }
            }
        }
        // Leaving, the whole line fades from white to grey at once and its
        // words settle back down together. Arriving is immediate: the first
        // word's fill should not also fade in.
        .animation(isCurrent ? nil : .easeInOut(duration: 0.5), value: isCurrent)
    }

    /// Pieces that must stay together on one row: the syllables of one word.
    private var groups: [[LyricSyllable]] {
        var groups: [[LyricSyllable]] = []
        var current: [LyricSyllable] = []
        for syllable in syllables {
            current.append(syllable)
            if syllable.breaksAfter {
                groups.append(current)
                current = []
            }
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    /// The same pieces as `groups`, each with its place in `syllables`.
    private var indexedGroups: [[(index: Int, syllable: LyricSyllable)]] {
        var groups: [[(index: Int, syllable: LyricSyllable)]] = []
        var current: [(index: Int, syllable: LyricSyllable)] = []
        for (index, syllable) in syllables.enumerated() {
            current.append((index, syllable))
            if syllable.breaksAfter {
                groups.append(current)
                current = []
            }
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    private func emphasizes(_ syllable: LyricSyllable) -> Bool {
        Self.emphasizes(syllable, hasWordTiming: hasWordTiming)
    }

    /// Whether a piece is held long enough, and short enough, to be drawn
    /// letter by letter, each letter swelling and glowing in turn.
    static func emphasizes(_ syllable: LyricSyllable, hasWordTiming: Bool) -> Bool {
        guard hasWordTiming, syllable.duration >= AppleMusicLyricMetrics.emphasisMinimumDuration else { return false }
        let letters = syllable.text.trimmingCharacters(in: .whitespaces).count
        return (1...AppleMusicLyricMetrics.emphasisMaximumLetters).contains(letters)
    }
}

// MARK: - Playback

/// Where playback is, for the line being sung.
struct LyricPlayback {
    /// Song position at a moment. Read once a frame, in order, so it may
    /// hold back small backward corrections (see `LyricClock`).
    let time: (Date) -> TimeInterval
    /// Whether the position is moving -- playing at a rate above zero.
    let isMoving: Bool
}

// MARK: - Syllable

private struct LyricSyllableView: View {
    let syllable: LyricSyllable
    let emphasizes: Bool
    let fontSize: CGFloat
    let weight: Font.Weight
    /// Song position this frame, while this is the current line.
    let time: TimeInterval?
    let sung: Color
    let unsung: Color
    let idle: Color
    let rasterizes: Bool

    private var isCurrent: Bool { time != nil }

    /// 0 before the syllable, 1 once it has been sung. Off the current line
    /// it reads as fully sung: the white layer is hidden by its opacity
    /// there, and leaving it filled is what lets a finished line fade out
    /// whole instead of having its fill run back.
    private var progress: Double {
        guard let time else { return 1 }
        guard syllable.duration > 0 else { return time >= syllable.start ? 1 : 0 }
        return min(max((time - syllable.start) / syllable.duration, 0), 1)
    }

    /// Seconds since the syllable started, while this is the current line.
    private var elapsed: TimeInterval? {
        time.map { $0 - syllable.start }
    }

    /// How far the word has risen: Music's spring, sampled at this frame.
    private var lift: Double {
        elapsed.map(AppleMusicWordMotion.lift(elapsed:)) ?? 0
    }

    /// How strongly a held syllable glows.
    private var glow: Double {
        guard emphasizes, let elapsed else { return 0 }
        return AppleMusicWordMotion.glow(duration: syllable.duration, elapsed: elapsed)
    }

    var body: some View {
        let progress = self.progress

        ZStack(alignment: .topLeading) {
            glyphs(color: isCurrent ? unsung : idle)

            glowing(
                glyphs(color: sung)
                    .mask {
                        GeometryReader { proxy in
                            Self.fill(width: proxy.size.width, progress: progress, fontSize: fontSize)
                        }
                        // The fill follows playback directly and is never
                        // animated: when the line changes, only the fade runs.
                        .transaction { $0.animation = nil }
                    }
            )
            .opacity(isCurrent ? 1 : 0)
        }
        .subpixelOffset(y: -fontSize * AppleMusicLyricMetrics.liftEm * CGFloat(lift))
        // While the line is sung the rise is sampled frame by frame; when it
        // is left, SwiftUI settles the word back down on the same spring.
        .animation(isCurrent ? nil : AppleMusicWordMotion.lift, value: isCurrent)
    }

    /// Only an emphasised syllable carries a shadow, and it carries one for
    /// as long as it exists. A shadow that came and went with the glow
    /// changed how the line was composited each time, and the words around
    /// it were redrawn a fraction of a pixel over -- the jitter in the
    /// unsung words. The glow comes in on the held word's own spring and
    /// fades on a 1.5 s one, as Music animates its layer's shadow opacity.
    @ViewBuilder
    private func glowing<Content: View>(_ content: Content) -> some View {
        if emphasizes {
            content
                .shadow(
                    color: sung.opacity(max(0.001, AppleMusicLyricMetrics.glowOpacity * glow)),
                    radius: fontSize * AppleMusicLyricMetrics.glowRadiusEm
                )
                .animation(isCurrent ? nil : AppleMusicWordMotion.glowFade, value: isCurrent)
        } else {
            content
        }
    }

    /// The sung colour up to the edge, clear after it, with a soft edge
    /// `featherEm` wide that travels from just before the syllable to just
    /// past it -- so the syllable starts fully unsung and ends fully sung.
    private static func fill(width: CGFloat, progress: Double, fontSize: CGFloat) -> some View {
        let feather = fontSize * AppleMusicLyricMetrics.featherEm
        let safeWidth = max(width, 1)
        let center = -feather / 2 + CGFloat(progress) * (safeWidth + feather)
        return LinearGradient(
            colors: [.black, .clear],
            startPoint: UnitPoint(x: (center - feather / 2) / safeWidth, y: 0.5),
            endPoint: UnitPoint(x: (center + feather / 2) / safeWidth, y: 0.5)
        )
    }

    @ViewBuilder
    private func glyphs(color: Color) -> some View {
        if emphasizes {
            let letters = Array(syllable.text)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                ForEach(Array(letters.enumerated()), id: \.offset) { index, letter in
                    let swell = CGFloat(swell(letter: index, of: letters.count))
                    rasterized(
                        Text(String(letter))
                            .font(.system(size: fontSize, weight: weight))
                            .foregroundStyle(color)
                    )
                    .scaleEffect(1 + AppleMusicLyricMetrics.emphasisScale * swell, anchor: .bottom)
                    .subpixelOffset(y: -fontSize * AppleMusicLyricMetrics.emphasisLiftEm * swell)
                    .animation(isCurrent ? nil : AppleMusicWordMotion.emphasisSpring(duration: syllable.duration), value: isCurrent)
                }
            }
        } else {
            rasterized(
                Text(syllable.text)
                    .font(.system(size: fontSize, weight: weight))
                    .foregroundStyle(color)
            )
        }
    }

    @ViewBuilder
    private func rasterized<Content: View>(_ content: Content) -> some View {
        if rasterizes {
            content.drawingGroup()
        } else {
            content
        }
    }

    /// Each letter of a held word swells in turn and settles again, as
    /// Music does it: a stagger of 0.4 of a letter's share of the word (at
    /// most 0.4 s), held for twice that share, on the word's spring.
    private func swell(letter index: Int, of count: Int) -> Double {
        guard let elapsed else { return 0 }
        return AppleMusicWordMotion.swell(letter: index, of: count, duration: syllable.duration, elapsed: elapsed)
    }
}

/// A piece's glyphs and nothing else, for a quiet line. A held syllable
/// is split into letters as its full form splits it, so the two measure the
/// same.
private struct LyricGlyphs: View {
    let syllable: LyricSyllable
    let index: Int
    let splitsLetters: Bool
    let fontSize: CGFloat
    let weight: Font.Weight
    let color: Color
    let reportsFrames: Bool

    var body: some View {
        if splitsLetters {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                ForEach(Array(Array(syllable.text).enumerated()), id: \.offset) { letterIndex, letter in
                    reporting(LyricPieceKey(syllable: index, letter: letterIndex), glyphs(String(letter)))
                }
            }
        } else {
            reporting(LyricPieceKey(syllable: index, letter: nil), glyphs(syllable.text))
        }
    }

    private func glyphs(_ text: String) -> some View {
        Text(text)
            .font(.system(size: fontSize, weight: weight))
            .foregroundStyle(color)
    }

    @ViewBuilder
    private func reporting(_ key: LyricPieceKey, _ content: some View) -> some View {
        if reportsFrames {
            content.anchorPreference(key: LyricPieceAnchors.self, value: .bounds) { [key: $0] }
        } else {
            content
        }
    }
}

/// A piece of a line, or one letter of a held piece.
struct LyricPieceKey: Hashable {
    let syllable: Int
    let letter: Int?
}

/// Where each piece of a line is laid out.
struct LyricPieceAnchors: PreferenceKey {
    static let defaultValue: [LyricPieceKey: Anchor<CGRect>] = [:]

    static func reduce(value: inout [LyricPieceKey: Anchor<CGRect>], nextValue: () -> [LyricPieceKey: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, next in next }
    }
}

// MARK: - Sub-pixel motion

/// Moves a view by a fraction of a pixel.
///
/// `.offset` moves the view's frame, and frames are rounded to the pixel
/// grid, so a line drifting up 30 points over half a second climbed in
/// one-pixel steps. This applies the move as a render transform instead,
/// which the compositor draws at fractional positions -- and, being
/// animatable, follows the spring frame by frame.
struct SubpixelOffset: GeometryEffect {
    var x: CGFloat = 0
    var y: CGFloat = 0

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(x, y) }
        set { x = newValue.first; y = newValue.second }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: x, y: y))
    }
}

extension View {
    func subpixelOffset(x: CGFloat = 0, y: CGFloat = 0) -> some View {
        modifier(SubpixelOffset(x: x, y: y))
    }
}

// MARK: - Layout

/// Wraps its subviews the way text wraps. Spacing between pieces comes from
/// the pieces themselves (a word keeps its trailing space), so CJK text,
/// which has none, packs tight.
private struct LyricFlowLayout: Layout {
    let lineSpacing: CGFloat

    private func wrapWidth(_ proposal: ProposedViewSize) -> CGFloat {
        proposal.replacingUnspecifiedDimensions(
            by: CGSize(width: CGFloat.greatestFiniteMagnitude, height: 0)
        ).width
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = wrapWidth(proposal)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                widest = max(widest, x)
                y += rowHeight + lineSpacing
                x = 0
                rowHeight = 0
            }
            x += size.width
            rowHeight = max(rowHeight, size.height)
        }
        widest = max(widest, x)
        return CGSize(width: min(widest, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = min(wrapWidth(proposal), bounds.width)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                y += rowHeight + lineSpacing
                x = 0
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: bounds.minX + x, y: bounds.minY + y),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            x += size.width
            rowHeight = max(rowHeight, size.height)
        }
    }
}
