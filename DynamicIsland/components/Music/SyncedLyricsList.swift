//
//  SyncedLyricsList.swift
//  DynamicIsland
//
//  The scrolling, swept lyrics list shared by the notch's lyrics tab and the
//  expanded lock screen player, so the two cannot drift apart in how they
//  decide what a row is or which one is current.
//

import SwiftUI

/// A row in the lyrics list: either a sung line or a stretch of music with no
/// words, which is shown as a note rather than as blank space.
enum LyricRow: Identifiable {
    case line(index: Int, text: String)
    case instrumental(index: Int)

    /// The index into `syncedLyrics` this row is driven by, which is also what
    /// the scroll position and the current-line highlight key off.
    var index: Int {
        switch self {
        case let .line(index, _), let .instrumental(index): return index
        }
    }

    var id: Int { index }
}

enum SyncedLyricsRows {
    /// Gaps shorter than this are breaths between lines, not instrumental
    /// breaks, and showing a note for them would flicker.
    ///
    /// Read from `MusicManager` rather than restated here. The manager decides
    /// whether playback is *in* a break and this decides which rows are drawn
    /// as one; two copies of the number would let the notes on screen and the
    /// state behind them disagree about what counts as a break.
    static var instrumentalGapThreshold: TimeInterval { MusicManager.instrumentalBreakThreshold }

    /// Builds the display rows, inserting an instrumental marker wherever the
    /// track goes long enough without words.
    ///
    /// LRC marks where singing stops with a bare timestamp, so a gap is the
    /// stretch between such a marker and the next line. The run-up to the first
    /// line is treated the same way, which is what covers a song's intro.
    static func rows(for lines: [LyricLine], duration: TimeInterval) -> [LyricRow] {
        var rows: [LyricRow] = []

        // An intro long enough to sit through gets a marker of its own, keyed to
        // -1 -- the index the current line holds before the first line starts.
        // Decided from the first timestamp alone: keying it off "nothing added
        // yet" missed the case where the first entry is itself a qualifying gap
        // marker, which claims the first row and leaves the intro without one.
        if let first = lines.first, first.timestamp >= instrumentalGapThreshold {
            rows.append(.instrumental(index: -1))
        }

        for (index, lyric) in lines.enumerated() {
            let isBlank = lyric.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            if isBlank {
                let end = index + 1 < lines.count ? lines[index + 1].timestamp : duration
                if end - lyric.timestamp >= instrumentalGapThreshold {
                    rows.append(.instrumental(index: index))
                }
                continue
            }

            rows.append(.line(index: index, text: lyric.text))
        }

        return rows
    }

    /// The sweep pieces of every line that carries its own word timing, by
    /// line index, measured against the same window the sweep's progress is.
    static func timedPieces(for lines: [LyricLine], duration: TimeInterval) -> [Int: [LyricSweepPiece]] {
        var pieces: [Int: [LyricSweepPiece]] = [:]
        for index in lines.indices where lines[index].words != nil {
            pieces[index] = LyricSweepPieces.timed(lineAt: index, in: lines, duration: duration)
        }
        return pieces
    }
}

/// Fixed slots around the existing synchronization index. Missing neighbors stay
/// blank, and gap markers never consume a sung context slot.
enum PinnedLyricsContextRows {
    struct Slot: Equatable {
        let text: String
        let isCurrent: Bool
    }

    static func slots(lines: [LyricLine], duration: TimeInterval, currentIndex: Int,
                      context: PinnedLyricContext) -> [Slot] {
        let rows = SyncedLyricsRows.rows(for: lines, duration: duration)
        // Parallel text at one timestamp belongs to one context slot. Keep the
        // first sung row in source order without guessing its language or
        // removing translations and romanization from the full lyrics panel.
        var timestamps = Set<TimeInterval>()
        let sung = rows.compactMap { row -> (index: Int, timestamp: TimeInterval, text: String)? in
            guard case let .line(index, text) = row,
                  lines[index].isTimed, LyricTextSemantics.isLyric(text),
                  timestamps.insert(lines[index].timestamp).inserted else { return nil }
            return (index, lines[index].timestamp, text)
        }
        let timestamp = lines.indices.contains(currentIndex) ? lines[currentIndex].timestamp : nil
        let radius = context.rawValue / 2
        let previous = Array(sung.filter { row in
            timestamp.map { row.timestamp < $0 } ?? (row.index < currentIndex)
        }.suffix(radius))
        let next = Array(sung.filter { row in
            timestamp.map { row.timestamp > $0 } ?? (row.index > currentIndex)
        }.prefix(radius))
        let current = sung.first { $0.timestamp == timestamp }?.text
        let inGap = rows.contains {
            if case let .instrumental(index) = $0 { return index == currentIndex }
            return false
        }
        let blank = Slot(text: "", isCurrent: false)
        var slots = Array(repeating: blank, count: radius - previous.count)
        slots += previous.map { Slot(text: $0.text, isCurrent: false) }
        slots.append(Slot(text: current ?? (inGap ? "♪" : ""), isCurrent: true))
        slots += next.map { Slot(text: $0.text, isCurrent: false) }
        slots += Array(repeating: blank, count: radius - next.count)
        return slots
    }
}

/// The colours and metrics a host gives the list, so the notch and the lock
/// screen can look like themselves while sharing the behaviour.
struct SyncedLyricsStyle {
    var fontSize: CGFloat = 14
    var currentFontSize: CGFloat?
    var lineSpacing: CGFloat = 8
    var lineLimit: Int = 2
    /// The note glyphs read as decoration rather than as words, so they stay
    /// smaller than the surrounding text.
    var instrumentalFontSize: CGFloat = 12
    var horizontalPadding: CGFloat = 12
    var verticalPadding: CGFloat = 4
    /// Colour a line has already been sung in.
    var sung: Color = .white
    /// Colour the remainder of the current line is drawn in.
    var unsung: Color
    /// Colour every line that is not the current one is drawn in.
    var idle: Color
    /// The host's own accent, at full strength. The gradient highlight runs
    /// from it into `sung` and back, so it needs the colour undimmed rather
    /// than the faded `unsung` the sweep leaves behind it.
    var tint: Color = .white
    /// Shown when the track has no synced lyrics at all.
    var placeholder: String = "Show lyrics here"
    /// Weight of the current line, and of every other line.
    var currentWeight: Font.Weight = .semibold
    var idleWeight: Font.Weight = .regular
    /// Apple Music's motion instead of a plain scrolling list: the current line
    /// sits near the top, the lines spring into place one after another, the
    /// rest are dimmed by distance, and sung words lift and glow.
    var flowing: Bool = false
    /// Where the current line's top sits in a flowing list, as a fraction of
    /// the list's height.
    var currentLineAnchor: CGFloat = 0.18
}

struct SyncedLyricsList: View {
    @ObservedObject var musicManager = MusicManager.shared
    let style: SyncedLyricsStyle

    @State private var lyrics: [LyricRow] = []
    /// Each word-timed line's sweep pieces by line index, worked out when the
    /// rows are rather than on every frame of the sweep.
    @State private var timedPieces: [Int: [LyricSweepPiece]] = [:]

    var body: some View {
        if style.flowing {
            FlowingLyricsList(musicManager: musicManager, style: style)
        } else {
            scrollingList
        }
    }

    private var scrollingList: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                if lyrics.isEmpty {
                    Text(musicManager.currentLyrics.isEmpty ? style.placeholder : musicManager.currentLyrics)
                        .font(.system(size: style.fontSize, weight: .medium))
                        .foregroundStyle(style.idle)
                        .padding(.horizontal, style.horizontalPadding)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    // Redraw at 30fps while playing so the highlight tracks the music
                    // without stepping line by line, matching the lyric sweep rate.
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !musicManager.isPlaying)) { timeline in
                        let current = musicManager.currentLyricIndex
                        let progress = musicManager.currentLyricSweepProgress(at: timeline.date)

                        LazyVStack(alignment: .leading, spacing: style.lineSpacing) {
                            ForEach(lyrics) { row in
                                // Padding inside the width claim, not outside
                                // it: the other order made each row the full
                                // column wide *plus* its own insets, so long
                                // lines ran off the panel instead of wrapping.
                                lyricRow(row, isCurrent: row.index == current, progress: progress)
                                    .padding(.horizontal, style.horizontalPadding)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(row.index)
                            }
                        }
                        .padding(.vertical, style.verticalPadding)
                    }
                }
            }
            .scrollIndicators(.never)
            .onAppear {
                rebuildRows(for: musicManager.syncedLyrics, duration: musicManager.songDuration)
                // Nothing to animate away from: the list has only just appeared.
                DispatchQueue.main.async {
                    scroll(proxy, to: musicManager.currentLyricIndex, animated: false)
                }
            }
            .onChange(of: musicManager.currentLyricIndex) { _, index in
                scroll(proxy, to: index, animated: true)
            }
            // Inside the reader, not outside it. Out there these two had no
            // proxy to scroll with, so a new track rebuilt the rows underneath
            // a list still parked wherever the last one had scrolled it to.
            .onChange(of: musicManager.syncedLyrics) { _, newLyrics in
                rebuildRows(for: newLyrics, duration: musicManager.songDuration)
                // The rows have to exist before anything can be scrolled to
                // them, and they are only built on the line above.
                DispatchQueue.main.async {
                    scroll(proxy, to: musicManager.currentLyricIndex, animated: false)
                }
            }
            .onChange(of: musicManager.songDuration) { _, duration in
                // Duration closes the last line's window, so a trailing outro is only
                // marked once it is known -- and it can arrive after the lyrics do.
                // It also closes the last line's sweep window.
                rebuildRows(for: musicManager.syncedLyrics, duration: duration)
            }
        }
    }

    private func rebuildRows(for lines: [LyricLine], duration: TimeInterval) {
        lyrics = SyncedLyricsRows.rows(for: lines, duration: duration)
        timedPieces = SyncedLyricsRows.timedPieces(for: lines, duration: duration)
    }

    /// Brings the row for `index` into view.
    ///
    /// Not every index has a row of its own. A blank LRC marker too short to
    /// count as an instrumental break has none, and neither does -1 -- the
    /// index a track sits at before its first line -- unless the track opens
    /// with an intro long enough to be marked with notes.
    ///
    /// Mid-track a missing row means staying put, because the words on screen
    /// are still the right ones. Before the first line it means going to the
    /// top, and that is the case that was broken: the guard simply gave up, so
    /// whether a new song rewound the list came down to whether it happened to
    /// open with a long enough intro to have earned a marker.
    private func scroll(_ proxy: ScrollViewProxy, to index: Int, animated: Bool) {
        let target: Int?
        if lyrics.contains(where: { $0.index == index }) {
            target = index
        } else if index < 0 {
            target = lyrics.first?.index
        } else {
            target = nil
        }

        guard let target else { return }

        guard animated else {
            proxy.scrollTo(target, anchor: .center)
            return
        }
        withAnimation(.smooth(duration: 0.3)) {
            proxy.scrollTo(target, anchor: .center)
        }
    }

    @ViewBuilder
    private func lyricRow(_ row: LyricRow, isCurrent: Bool, progress: Double) -> some View {
        let size = isCurrent ? (style.currentFontSize ?? style.fontSize) : style.fontSize

        switch row {
        case let .line(index, text):
            // Word by word rather than one sweep across the whole block: a line
            // that wraps used to light its second row level with its first,
            // since a gradient over a two-line Text runs straight down both.
            SweptLyricText(
                text: text,
                fontSize: size,
                weight: isCurrent ? style.currentWeight : style.idleWeight,
                progress: progress,
                isCurrent: isCurrent,
                sung: style.sung,
                unsung: style.unsung,
                idle: style.idle,
                tint: style.tint,
                timedPieces: timedPieces[index]
            )

        case .instrumental:
            swept(isCurrent: isCurrent, progress: progress) {
                InstrumentalBreakNotes(
                    fontSize: style.instrumentalFontSize,
                    weight: isCurrent ? .semibold : .regular
                )
            }
        }
    }

    @ViewBuilder
    private func swept<Content: View>(
        isCurrent: Bool,
        progress: Double,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .lyricSweep(
                progress: progress,
                isCurrent: isCurrent,
                sung: style.sung,
                unsung: style.unsung,
                idle: style.idle
            )
    }
}

// MARK: - Flowing (Apple Music style)

/// The lyrics laid out the way Apple Music shows them.
///
/// SwiftUI decides what each row shows; the column itself -- where the rows
/// sit, how they move, scroll, blur and fade, and the pointer over them --
/// is AppKit and Core Animation (`FlowingLyricsColumn`).
/// The view's own rectangle, widened by `outset` on the left and right.
private struct HorizontalOutsetRect: Shape {
    let outset: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: -outset, dy: 0))
    }
}

private struct FlowingLyricsList: View {
    @ObservedObject var musicManager: MusicManager
    let style: SyncedLyricsStyle

    @State private var rows: [LyricRow] = []
    /// Each line's timed pieces, worked out once per set of rows rather than
    /// on every frame.
    @State private var syllables: [Int: [LyricSyllable]] = [:]
    @State private var hoveredRow: Int?
    @State private var clock = LyricClock()
    /// The line the layered rows are placed around. It follows the current
    /// line only once the column has finished moving to it: a view added
    /// while the column slides appears where it ends up instead of sliding
    /// with the rest, so rows change between layers and plain text only
    /// when nothing is moving. Nil follows the current line directly.
    @State private var layerFocus: Int?
    @State private var layerFocusTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geo in
            if rows.isEmpty {
                Text(musicManager.currentLyrics.isEmpty ? style.placeholder : musicManager.currentLyrics)
                    .font(.system(size: style.fontSize, weight: style.idleWeight))
                    .foregroundStyle(style.idle)
                    .padding(.horizontal, style.horizontalPadding)
                    .padding(.top, geo.size.height * style.currentLineAnchor)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                    .mask(edgeFade)
            } else {
                column(size: geo.size)
            }
        }
        // Clipped top and bottom only as wide as the hover panel reaches.
        .clipShape(HorizontalOutsetRect(outset: Self.hoverOutset))
        .onAppear {
            rebuildRows()
            layerFocus = focusPosition(for: musicManager.currentLyricIndex)
        }
        .onChange(of: musicManager.syncedLyrics) { _, _ in
            clock.reset()
            layerFocusTask?.cancel()
            rebuildRows()
            layerFocus = focusPosition(for: musicManager.currentLyricIndex)
        }
        .onChange(of: musicManager.currentLyricIndex) { _, _ in
            // Hold the layered rows where they were until the column has
            // settled on the new line, then move them across.
            layerFocusTask?.cancel()
            layerFocusTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.2))
                guard !Task.isCancelled else { return }
                layerFocus = focusPosition(for: musicManager.currentLyricIndex)
            }
        }
        .onChange(of: musicManager.songDuration) { _, _ in
            rebuildRows()
        }
    }

    private func rebuildRows() {
        let lines = musicManager.syncedLyrics
        rows = SyncedLyricsRows.rows(for: lines, duration: musicManager.songDuration)
        var built: [Int: [LyricSyllable]] = [:]
        for row in rows {
            guard case let .line(index, text) = row, lines.indices.contains(index) else { continue }
            built[index] = LyricSyllables.build(
                text: text,
                words: lines[index].words,
                window: musicManager.lyricWindow(at: index),
                lineStart: lines[index].timestamp
            )
        }
        syllables = built
    }

    /// Every row, as the column is to draw it.
    private func column(size: CGSize) -> some View {
        let current = musicManager.currentLyricIndex
        let focus = focusPosition(for: current)
        let layerAnchor = layerFocus ?? focus
        let isMoving = musicManager.isPlaying && musicManager.playbackRate > 0
        let idleFade = Self.fade(from: style.sung, to: style.idle)

        let specs = rows.enumerated().map { position, row -> FlowingColumnRow in
            let isCurrent = row.index == current
            let isHovered = hoveredRow == row.index && !isCurrent && canSeek(to: row)
            // The line being sung, the next to come up and the one just left
            // while it fades and settles are drawn in layers (`LyricLayerLine`).
            let isLayered = position == focus || abs(position - layerAnchor) <= 1
            var pieces: [LyricSyllable] = []
            var isLine = false
            if case let .line(index, _) = row { pieces = syllables[index] ?? []; isLine = true }
            // A plain line is drawn once, in the sung colour, and the column
            // fades it to the idle grey and back as the pointer comes and
            // goes -- a layer's opacity, which the render server animates.
            // Fading the text's colour in SwiftUI repainted the line on the
            // CPU every frame of the fade, the most of what hovering cost.
            let fades = isLine && !isLayered && idleFade != nil
            return FlowingColumnRow(
                id: row.index,
                key: FlowingRowKey(
                    index: row.index,
                    syllables: pieces,
                    isCurrent: isCurrent,
                    isHovered: fades ? false : isHovered,
                    isLayered: isLayered,
                    isPlaying: isMoving,
                    fontSize: style.fontSize,
                    weight: style.currentWeight,
                    sung: style.sung,
                    unsung: style.unsung,
                    idle: style.idle
                ),
                content: { AnyView(rowContent(row, isCurrent: isCurrent, isHovered: isHovered, isLayered: isLayered, paintsSung: fades)) },
                layout: { AnyView(rowContent(row, isCurrent: false, isHovered: false, isLayered: false, paintsSung: false)) },
                isHovered: isHovered,
                idleOpacity: fades ? idleFade : nil
            )
        }

        return FlowingLyricsColumn(
            rows: specs,
            size: size,
            focus: focus,
            lineSpring: lineChangeColumnSpring,
            anchor: style.currentLineAnchor,
            horizontalPadding: style.horizontalPadding,
            lineSpacing: style.lineSpacing,
            fontSize: style.fontSize,
            highlight: style.sung.opacity(0.08),
            hoverOutset: Self.hoverOutset,
            onHover: { row in
                if hoveredRow != row { hoveredRow = row }
            },
            onTap: { index in
                guard let row = rows.first(where: { $0.index == index }) else { return }
                seek(to: row)
            }
        )
        .frame(width: size.width + Self.hoverOutset * 2, height: size.height)
        .padding(.horizontal, -Self.hoverOutset)
    }

    /// How far the hover panel reaches past the lyrics on either side.
    private static let hoverOutset: CGFloat = 8

    /// A row's content. Not moved, blurred or faded here: the column does
    /// that to the whole row.
    @ViewBuilder
    private func rowContent(_ row: LyricRow, isCurrent: Bool, isHovered: Bool, isLayered: Bool, paintsSung: Bool) -> some View {
        switch row {
        case let .line(index, _):
            let pieces = syllables[index] ?? []
            let hasWordTiming = musicManager.syncedLyrics.indices.contains(index)
                && musicManager.syncedLyrics[index].words != nil
            let layout = AppleMusicLyricLine(
                syllables: pieces,
                hasWordTiming: hasWordTiming,
                fontSize: style.fontSize,
                weight: style.currentWeight,
                playback: nil,
                sung: style.sung,
                unsung: style.unsung,
                idle: isHovered || paintsSung ? style.sung : style.idle,
                lineSpacing: style.fontSize * 0.18,
                // Moved as a layer by the column, never redrawn as it
                // moves, so there is no shimmer to rasterize away.
                rasterizes: false,
                // Every line but the layered ones holds still: glyphs only.
                isQuiet: true,
                reportsPieces: isLayered
            )
            if isLayered {
                // Laid out by SwiftUI, unseen; drawn in layers over the top.
                layout
                    .hidden()
                    .overlayPreferenceValue(LyricPieceAnchors.self) { anchors in
                        GeometryReader { proxy in
                            LyricLayerLine(
                                syllables: pieces,
                                emphasized: Set(pieces.indices.filter {
                                    AppleMusicLyricLine.emphasizes(pieces[$0], hasWordTiming: hasWordTiming)
                                }),
                                frames: anchors.mapValues { proxy[$0] },
                                fontSize: style.fontSize,
                                weight: style.currentWeight,
                                sung: style.sung,
                                unsung: style.unsung,
                                idle: style.idle,
                                playback: isCurrent ? playback : nil,
                                isHovered: isHovered,
                                // The column blurs the row around it.
                                blurRadius: 0
                            )
                        }
                    }
            } else {
                layout
            }
        case .instrumental:
            // Paced by the display: a 60 fps sweep judders on a 120 Hz screen.
            TimelineView(.animation(paused: !isCurrent || !musicManager.isPlaying)) { timeline in
                notes(
                    isCurrent: isCurrent,
                    progress: isCurrent ? musicManager.currentLyricSweepProgress(at: timeline.date) : 0
                )
            }
        }
    }

    /// How opaque `idle` is next to `sung` when it is the same colour, only
    /// fainter -- the fade the column gives a plain line out of the
    /// pointer -- or nil when the two are different colours.
    private static func fade(from sung: Color, to idle: Color) -> CGFloat? {
        guard let a = NSColor(sung).usingColorSpace(.sRGB),
              let b = NSColor(idle).usingColorSpace(.sRGB),
              a.alphaComponent > 0,
              abs(a.redComponent - b.redComponent) < 0.01,
              abs(a.greenComponent - b.greenComponent) < 0.01,
              abs(a.blueComponent - b.blueComponent) < 0.01
        else { return nil }
        return b.alphaComponent / a.alphaComponent
    }

    /// Where playback is, for the line being sung.
    private var playback: LyricPlayback {
        let manager = musicManager
        let clock = clock
        return LyricPlayback(
            time: { clock.time(manager.lyricPlaybackPosition(at: $0), isPlaying: manager.isPlaying) },
            isMoving: manager.isPlaying && manager.playbackRate > 0
        )
    }

    private func notes(isCurrent: Bool, progress: Double) -> some View {
        InstrumentalBreakNotes(fontSize: style.instrumentalFontSize, weight: .bold)
            .lyricSweep(
                progress: progress,
                isCurrent: isCurrent,
                sung: style.sung,
                unsung: style.unsung,
                idle: style.idle
            )
    }

    private func canSeek(to row: LyricRow) -> Bool {
        let lines = musicManager.syncedLyrics
        guard row.index >= 0 else { return true }
        return lines.indices.contains(row.index) && lines[row.index].isTimed
    }

    /// Jumps playback to the start of the clicked line. A hair past it, so
    /// the line that becomes current is this one rather than the one before.
    private func seek(to row: LyricRow) {
        guard canSeek(to: row) else { return }
        let start = row.index >= 0 ? musicManager.syncedLyrics[row.index].timestamp : 0
        musicManager.seek(to: max(0, start + 0.01))
        clock.reset()
    }

    /// Position in `rows` of the row the column is anchored to. A blank marker
    /// too short to be drawn has no row, so the last row at or before the
    /// current index stands in; before the first line, the first row does.
    private func focusPosition(for index: Int) -> Int {
        rows.lastIndex(where: { $0.index <= index }) ?? 0
    }

    /// The spring the column moves to a new line on: Music's, chosen by the
    /// gap the singer leaves before it when the words are timed, its fixed
    /// line-change spring otherwise -- as Core Animation takes it.
    private var lineChangeColumnSpring: ColumnSpring {
        let lines = musicManager.syncedLyrics
        let index = musicManager.currentLyricIndex
        guard index > 0, lines.indices.contains(index), let end = lines[index - 1].words?.last?.end else {
            // `AppleMusicLyricMotion.lineChange`: mass 1, stiffness 100, damping 18.
            return ColumnSpring(mass: 1, stiffness: 100, damping: 18)
        }
        let parameters = AppleMusicLyricMotion.lineChangeParameters(gap: lines[index].timestamp - end)
        return ColumnSpring(period: parameters.response, ratio: parameters.dampingFraction)
    }

    private var edgeFade: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: style.currentLineAnchor * 0.75),
                .init(color: .black, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

/// Playback time for the sweep, without the small steps back a refreshed
/// position report makes.
///
/// The position is an estimate between reports from the player, and each new
/// report corrects it -- often by a few tens of milliseconds backwards, which
/// pulled the fill back across a letter it had already lit. Small backward
/// corrections are held until playback catches up; a real jump (a seek, or a
/// correction over a quarter of a second) goes through at once.
final class LyricClock {
    private var last: TimeInterval?

    func time(_ raw: TimeInterval, isPlaying: Bool) -> TimeInterval {
        guard isPlaying, let previous = last, raw < previous else {
            last = raw
            return raw
        }
        // A small step back is held; a real jump back becomes the new
        // baseline, so the corrections that follow it are held in turn.
        if previous - raw < Self.heldCorrection { return previous }
        last = raw
        return raw
    }

    /// Backward corrections smaller than this are held rather than shown.
    static let heldCorrection: TimeInterval = 0.25

    func reset() {
        last = nil
    }
}
