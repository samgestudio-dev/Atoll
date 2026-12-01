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
import QuartzCore
import SwiftUI

// MARK: - SwiftUI side

/// What makes a row look the way it does. When it is unchanged the row's
/// content is left alone.
struct FlowingRowKey: Equatable {
    var index: Int
    var syllables: [LyricSyllable]
    var isCurrent: Bool
    var isHovered: Bool
    var isLayered: Bool
    var isPlaying: Bool
    var fontSize: CGFloat
    var weight: Font.Weight
    var sung: Color
    var unsung: Color
    var idle: Color

    /// What a row's height depends on: its words and the face they are
    /// set in, not whether it is being sung, hovered or drawn in layers.
    fileprivate var measure: MeasureKey {
        MeasureKey(syllables: syllables, fontSize: fontSize, weight: weight)
    }
}

private struct MeasureKey: Equatable {
    var syllables: [LyricSyllable]
    var fontSize: CGFloat
    var weight: Font.Weight
    var width: CGFloat = 0
}

/// A row of the lyrics, in order.
struct FlowingColumnRow {
    let id: Int
    let key: FlowingRowKey
    /// The row as it is drawn. Built only when `key` changes and the row is
    /// in or near view.
    let content: () -> AnyView
    /// The row laid out as plain glyphs, to measure its height by -- the
    /// same layout as `content`, without the layers a sung line carries.
    let layout: () -> AnyView
    /// Whether the pointer is over the row, which can be clicked to jump to.
    let isHovered: Bool
    /// For a row drawn in the sung colour, how faded it is when the pointer
    /// is not on it; nil for a row that draws its own colours.
    let idleOpacity: CGFloat?
}

/// A spring, as `CASpringAnimation` takes it.
struct ColumnSpring: Equatable {
    var mass: Double
    var stiffness: Double
    var damping: Double
    /// Speed at the start, as `CASpringAnimation` takes it: in distances a
    /// second, towards the end.
    var initialVelocity: Double = 0

    init(mass: Double, stiffness: Double, damping: Double, initialVelocity: Double = 0) {
        self.mass = mass
        self.stiffness = stiffness
        self.damping = damping
        self.initialVelocity = initialVelocity
    }

    /// A spring that eases out and nothing else: critically damped, and
    /// already moving at the start at the speed that makes the whole move a
    /// single exponential slow-down -- no wind-up, no swing past the end.
    static func easeOut(period: TimeInterval) -> ColumnSpring {
        var spring = ColumnSpring(period: period, ratio: 1)
        spring.initialVelocity = 2 * .pi / period
        return spring
    }

    /// Music's period form: mass 1, stiffness (2π/period)², damping `ratio`
    /// × critical.
    init(period: TimeInterval, ratio: Double) {
        let spring = LyricLayerTiming.spring(period: period, ratio: ratio)
        self.init(mass: spring.mass, stiffness: spring.stiffness, damping: spring.damping)
    }
}

/// The flowing lyrics column, laid out, scrolled and moved by AppKit and
/// Core Animation.
///
/// Each row is SwiftUI in a hosting view of its own, and SwiftUI only draws
/// it. Everything that moves is native:
/// - The reader scrolls an `NSScrollView`: its wheel, momentum and
///   elastic stretch past either end, and its spring back, are the system's.
/// - Following the line being sung -- the column moving to the new line,
///   each row a beat after the one above -- is `CASpringAnimation`s the
///   render server runs, the way Music moves its `SyncedLyricsLineLayer`s.
/// - The blur and fade by distance are Core Animation filters and
///   animations; the edge fade is a gradient mask.
/// - Hover and clicks are a tracking area and mouse events.
struct FlowingLyricsColumn: NSViewRepresentable {
    let rows: [FlowingColumnRow]
    let size: CGSize
    /// Position in `rows` of the row the column follows. A change of it is a
    /// line change: the rows move to it on `lineSpring`, staggered.
    let focus: Int
    let lineSpring: ColumnSpring
    /// Where the current line's top sits, as a fraction of the height.
    let anchor: CGFloat
    let horizontalPadding: CGFloat
    let lineSpacing: CGFloat
    let fontSize: CGFloat
    let highlight: Color
    /// How far the hover panel reaches past the column on either side. The
    /// view is this much wider on each side than `size`, with the rows kept
    /// at `size`, so the panel is not clipped; whoever places the column
    /// lets it hang out by as much.
    let hoverOutset: CGFloat
    let onHover: (Int?) -> Void
    let onTap: (Int) -> Void

    func makeNSView(context: Context) -> FlowingLyricsColumnView {
        FlowingLyricsColumnView()
    }

    func updateNSView(_ view: FlowingLyricsColumnView, context: Context) {
        view.apply(self)
    }

    static func dismantleNSView(_ view: FlowingLyricsColumnView, coordinator: ()) {
        view.tearDown()
    }
}

// MARK: - Motion rules

private enum ColumnMotion {
    /// Rows below the current one follow it in turn; rows above leave at
    /// once.
    static func delay(forDistance distance: Int) -> TimeInterval {
        guard distance > 0 else { return 0 }
        return min(Double(distance) * 0.045, 0.27)
    }

    /// Apple Music keeps every other line at one grey and lets the edge
    /// fade do the rest; only lines already sung dim a little further.
    static func opacity(forDistance distance: Int) -> Float {
        distance < 0 ? 0.7 : 1
    }

    /// The column coming back to the line being sung after the reader
    /// scrolled away, or was sent there by a click: setting off at once and
    /// slowing into place.
    static let returnSpring = ColumnSpring.easeOut(period: 0.7)

    /// How long after the reader stops scrolling the column goes back to
    /// the line being sung, as Music does.
    static let returnDelay: TimeInterval = 3
}

// MARK: - AppKit side

private final class FlowingRowView: NSView {
    let host = NSHostingController(rootView: AnyView(EmptyView()))
    let highlight = CALayer()
    var key: FlowingRowKey?
    var width: CGFloat = 0
    var blur: CGFloat = 0
    var isHighlighted = false
    var contentOpacity: Float = 1

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerUsesCoreImageFilters = true
        layer?.masksToBounds = false
        highlight.opacity = 0
        highlight.cornerCurve = .continuous
        highlight.actions = ["opacity": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
        layer?.addSublayer(highlight)
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.view.wantsLayer = true
        addSubview(host.view)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Clicks, hover and the wheel belong to the column.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The scroll view, telling the column about every turn of the wheel: the
/// one sure sign that the reader, not the column, is moving the lyrics.
private final class FlowingScrollView: NSScrollView {
    var onWheel: ((NSEvent) -> Void)?

    override func scrollWheel(with event: NSEvent) {
        onWheel?(event)
        super.scrollWheel(with: event)
    }
}

/// The scrolled content: the rows at their places, one under the other.
private final class FlowingDocumentView: NSView {
    weak var column: FlowingLyricsColumnView?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        column?.pointerMoved(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        column?.pointerMoved(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        column?.pointerMoved(to: nil)
    }

    override func mouseDown(with event: NSEvent) {
        // Taken here so the click is the column's, answered on release.
    }

    override func mouseUp(with event: NSEvent) {
        column?.clicked(at: convert(event.locationInWindow, from: nil))
    }
}

final class FlowingLyricsColumnView: NSView {
    private let scrollView = FlowingScrollView()
    private let document = FlowingDocumentView()
    private let fade = CAGradientLayer()
    /// Lays rows out unseen to measure them.
    private let measurer = NSHostingController(rootView: AnyView(EmptyView()))

    private var spec: FlowingLyricsColumn?
    private var rows: [FlowingColumnRow] = []
    private var positionOf: [Int: Int] = [:]
    private var measured: [Int: (key: MeasureKey, height: CGFloat)] = [:]
    /// The top of every row in the document, and the bottom of the last.
    private var tops: [CGFloat] = [0]
    private var rowViews: [Int: FlowingRowView] = [:]
    /// Row views scrolled out of reach, kept to show the next rows that
    /// come into it: a row view is a hosting controller and its SwiftUI
    /// graph, too dear to build and throw away for every row a flick passes.
    private var spareRows: [FlowingRowView] = []
    private static let maximumSpareRows = 12

    private var lastFocus: Int?
    /// Set while the reader scrolls, until the column goes back to the
    /// line being sung: the column stays where the reader put it, and every
    /// line reads sharp.
    private var isReading = false
    private var returnWork: DispatchWorkItem?
    /// From the moment the reader's fingers move the column to the moment
    /// its momentum and any spring back from an end have run out: the
    /// scroll view is theirs, and the column never scrolls itself.
    private var isLiveScrolling = false
    /// Set while the wheel is turning, until it has been still a moment --
    /// a mouse wheel says nothing of when a scroll starts or ends.
    private var isWheeling = false
    /// The stretch of the document a move of the column passes over, kept
    /// drawn until the move has settled: the rows in it are on screen
    /// part of the way, though neither where the column starts nor where
    /// it ends.
    private var transit: (low: CGFloat, high: CGFloat)?
    /// After a click, the position of the row clicked: the column stays
    /// where it is while that row is the one being sung, and moves on with
    /// the next line -- or, if none comes, `returnDelay` later.
    private var heldFocus: Int?
    private var holdEnd: DispatchWorkItem?
    private var transitEnd: DispatchWorkItem?
    private var wheelIdle: DispatchWorkItem?
    private var hoveredRow: Int?
    private var pointer: CGPoint?
    private var bottomFade: CGFloat = -1
    private var observers: [NSObjectProtocol] = []

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true

        scrollView.drawsBackground = false
        scrollView.contentView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.verticalScrollElasticity = .allowed
        scrollView.horizontalScrollElasticity = .none
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.wantsLayer = true
        document.column = self
        document.wantsLayer = true
        scrollView.documentView = document
        addSubview(scrollView)

        measurer.sizingOptions = []
        measurer.safeAreaRegions = []

        fade.actions = ["colors": NSNull(), "locations": NSNull(), "bounds": NSNull(), "position": NSNull()]
        fade.startPoint = CGPoint(x: 0.5, y: 0)
        fade.endPoint = CGPoint(x: 0.5, y: 1)
        layer?.mask = fade

        scrollView.onWheel = { [weak self] _ in self?.wheelTurned() }
        let clip = scrollView.contentView
        clip.postsBoundsChangedNotifications = true
        // Delivered on the posting thread (no queue), so a bounds change is
        // handled before the move that caused it returns.
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.scrolled() }
            },
            center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scrollView, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isLiveScrolling = true
                    self?.startReading()
                }
            },
            center.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: scrollView, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isLiveScrolling = false
                    self?.scheduleReturn()
                    self?.refreshHover(force: true)
                }
            }
        ]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func tearDown() {
        returnWork?.cancel()
        holdEnd?.cancel()
        wheelIdle?.cancel()
        transitEnd?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    private var offset: CGFloat { scrollView.contentView.bounds.origin.y }
    private var height: CGFloat { spec?.size.height ?? bounds.height }
    private var contentBottom: CGFloat { max(0, (tops.last ?? 0) - (spec?.lineSpacing ?? 0)) }

    // MARK: Update

    fileprivate func apply(_ spec: FlowingLyricsColumn) {
        let widthChanged = self.spec?.size.width != spec.size.width
        self.spec = spec
        rows = spec.rows
        positionOf = Dictionary(rows.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let outer = CGSize(width: spec.size.width + spec.hoverOutset * 2, height: spec.size.height)
        scrollView.frame = CGRect(origin: .zero, size: outer)
        fade.frame = CGRect(origin: .zero, size: outer)

        layOut(width: spec.size.width)
        let anchorPoint = spec.size.height * spec.anchor
        if scrollView.contentInsets.top != anchorPoint {
            scrollView.contentInsets = NSEdgeInsets(top: anchorPoint, left: 0, bottom: 0, right: 0)
        }

        let isLineChange = lastFocus.map { $0 != spec.focus } ?? false
        let isFirst = lastFocus == nil
        lastFocus = spec.focus
        // The clicked line becoming current leaves the column where it is,
        // and the line after it coming up ends the hold and moves the
        // column as usual. Any other change while held is ignored: a
        // position the player sampled before the seek can still arrive
        // after it, and briefly makes the old line current again -- which,
        // taken as a line change, sent the column back to the old line and
        // then down again to the clicked one.
        if let held = heldFocus, isLineChange, spec.focus == held + 1 {
            endHold()
        }

        if !isReading, !isLiveScrolling, heldFocus == nil {
            let target = followOffset()
            if isLineChange {
                scroll(to: target, spring: spec.lineSpring, staggered: true)
            } else if isFirst || widthChanged || abs(target - offset) > 0.5 {
                // The column's own place changed under it -- a row measured
                // taller, the panel resized: it simply goes there.
                setOffset(target)
            }
        }
        updateRows(animated: !isFirst)
        CATransaction.commit()
        refreshHover()
    }

    /// Measures the rows whose words or face changed, and places every row
    /// under the one before.
    private func layOut(width: CGFloat) {
        guard let spec else { return }
        let contentWidth = max(width, 1)
        var tops: [CGFloat] = [0]
        tops.reserveCapacity(rows.count + 1)
        for row in rows {
            var key = row.key.measure
            key.width = contentWidth
            let height: CGFloat
            if let cached = measured[row.id], cached.key == key {
                height = cached.height
            } else {
                measurer.rootView = AnyView(
                    row.layout()
                        .padding(.horizontal, spec.horizontalPadding)
                        .frame(width: contentWidth, alignment: .leading)
                )
                let size = measurer.sizeThatFits(in: CGSize(width: contentWidth, height: .greatestFiniteMagnitude))
                height = ceil(size.height * 2) / 2
                measured[row.id] = (key, height)
            }
            tops.append(tops[tops.count - 1] + height + spec.lineSpacing)
        }
        self.tops = tops
        let frame = CGRect(x: 0, y: 0, width: contentWidth + spec.hoverOutset * 2, height: max(contentBottom, 1))
        if document.frame != frame { document.frame = frame }
    }

    /// Where the column sits while it follows the line being sung: that line
    /// at the anchor -- except near the end, where the column stops once the
    /// last line reaches the bottom, rather than run out above an empty panel.
    private func followOffset() -> CGFloat {
        guard let spec, !rows.isEmpty else { return 0 }
        let anchorPoint = spec.size.height * spec.anchor
        let focus = min(max(spec.focus, 0), rows.count - 1)
        let lowest = -anchorPoint
        let highest = max(lowest, contentBottom - spec.size.height)
        return min(max(tops[focus] - anchorPoint, lowest), highest)
    }

    /// Scrolls the column itself, within the range the scroll view allows.
    private func setOffset(_ y: CGFloat) {
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// Moves the column to `target` and lets each row catch up on a spring
    /// from where it is on screen -- staggered for a line change, so each row
    /// below the current one follows a beat after the one above.
    private func scroll(to target: CGFloat, spring: ColumnSpring, staggered: Bool) {
        var start = offset
        guard abs(target - start) > 0.5 else { return }
        // A long way back is travelled unseen up to three panels short of
        // the line, and only that last stretch is animated: every row the
        // move passes over has to be drawn for it, and a reader can be
        // dozens of rows away.
        let reach = height * 3
        if abs(target - start) > reach {
            for view in rowViews.values { view.layer?.removeAnimation(forKey: "move") }
            start = target - (target > start ? reach : -reach)
            setOffset(start)
            start = offset
        }
        // Every row on the way is made before the move and kept until it
        // has settled -- dropping the rows the column has just left, as the
        // move itself scrolled them out of reach, blanked the panel for a
        // moment before the rows came sliding back into it.
        let settle = { () -> TimeInterval in
            let probe = CASpringAnimation()
            probe.mass = spring.mass
            probe.stiffness = spring.stiffness
            probe.damping = spring.damping
            probe.initialVelocity = spring.initialVelocity
            return probe.settlingDuration
        }() + (staggered ? 0.27 : 0)
        holdTransit(from: start, to: target, for: settle)
        setOffset(target)
        let shift = offset - start
        guard abs(shift) > 0.5 else { return }
        let focus = spec?.focus ?? 0
        for (id, view) in rowViews {
            guard let layer = view.layer, let position = positionOf[id] else { continue }
            let onScreen = (layer.presentation()?.value(forKeyPath: "transform.translation.y") as? CGFloat) ?? 0
            let animation = CASpringAnimation(keyPath: "transform.translation.y")
            animation.mass = spring.mass
            animation.stiffness = spring.stiffness
            animation.damping = spring.damping
            animation.initialVelocity = spring.initialVelocity
            animation.fromValue = onScreen + shift
            animation.toValue = 0
            animation.duration = animation.settlingDuration
            animation.fillMode = .backwards
            let delay = staggered ? ColumnMotion.delay(forDistance: position - focus) : 0
            if delay > 0 {
                animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
            }
            layer.add(animation, forKey: "move")
        }
    }

    // MARK: Rows

    private func install(_ row: FlowingColumnRow, in view: FlowingRowView) {
        guard let spec else { return }
        view.key = row.key
        view.width = spec.size.width
        view.host.rootView = AnyView(
            row.content()
                .padding(.horizontal, spec.horizontalPadding)
                .frame(width: max(spec.size.width, 1), alignment: .leading)
        )
    }

    /// Makes the rows in and near view, drops the ones well out of it, and
    /// brings each one's look up to date.
    private func updateRows(animated: Bool) {
        updateVisibleRows()
        guard let spec else { return }
        let focus = spec.focus
        for (id, view) in rowViews {
            guard let position = positionOf[id] else { continue }
            let row = rows[position]
            let distance = position - focus
            if view.key != row.key || view.width != spec.size.width {
                install(row, in: view)
            }
            place(view, at: position)
            // Apple Music softens every line but the current one by its
            // distance. The blur drops while the reader scrolls the lyrics,
            // and from a line under the pointer, so the line about to be
            // clicked -- and its panel -- read sharp.
            let blur = isReading || row.isHovered
                ? 0
                : AppleMusicLyricMotion.blurRadius(forDistance: distance, fontSize: spec.fontSize)
            blurRow(view, to: blur, animated: animated)
            fadeRow(view, to: ColumnMotion.opacity(forDistance: distance), animated: animated, delay: ColumnMotion.delay(forDistance: distance))
            highlightRow(view, on: row.isHovered, color: spec.highlight, animated: animated)
            lightRow(view, row, animated: animated)
        }
        updateFade(animated: animated)
    }

    /// Keeps a view for every row within half a panel of the visible part
    /// (and, while the column moves, of where it is coming from).
    /// Keeps the rows between `start` and `target` (and a panel around
    /// them) drawn for `duration`.
    private func holdTransit(from start: CGFloat, to target: CGFloat, for duration: TimeInterval) {
        transit = (min(start, target), max(start, target))
        updateVisibleRows()
        transitEnd?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.transit = nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.updateVisibleRows()
            CATransaction.commit()
        }
        transitEnd = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.1, execute: work)
    }

    private func updateVisibleRows() {
        guard let spec, !rows.isEmpty else {
            rowViews.values.forEach { $0.removeFromSuperview() }
            rowViews = [:]
            return
        }
        // Made within half a panel of the visible part, and kept until a
        // whole panel away, so a row at the edge is not made and dropped
        // over and over as the column moves back and forth across it.
        let from = min(offset, transit?.low ?? offset)
        let to = max(offset, transit?.high ?? offset)
        let low = from - height * 0.5
        let high = to + height * 1.5
        let keepLow = from - height
        let keepHigh = to + height * 2
        var keep = Set<Int>()
        var needed: [(position: Int, row: FlowingColumnRow)] = []
        for (position, row) in rows.enumerated() {
            let top = tops[position], bottom = tops[position + 1]
            if rowViews[row.id] != nil {
                if bottom >= keepLow, top <= keepHigh { keep.insert(row.id) }
            } else if bottom >= low, top <= high {
                keep.insert(row.id)
                needed.append((position, row))
            }
        }
        // Rows going out of reach first, so the rows coming in can take
        // their views.
        for (id, view) in rowViews where !keep.contains(id) {
            rowViews[id] = nil
            retire(view)
        }
        for (position, row) in needed {
            let view = spareRows.popLast() ?? FlowingRowView()
            document.addSubview(view)
            rowViews[row.id] = view
            install(row, in: view)
            place(view, at: position)
            let distance = position - spec.focus
            view.layer?.opacity = ColumnMotion.opacity(forDistance: distance)
            let blur = isReading || row.isHovered
                ? 0
                : AppleMusicLyricMotion.blurRadius(forDistance: distance, fontSize: spec.fontSize)
            blurRow(view, to: blur, animated: false)
            lightRow(view, row, animated: false)
        }
    }

    /// Takes a row view out of the column and, while there is room, keeps
    /// it -- reset to a still, unblurred, unlit row -- for the next row.
    private func retire(_ view: FlowingRowView) {
        view.removeFromSuperview()
        guard spareRows.count < Self.maximumSpareRows else { return }
        view.layer?.removeAllAnimations()
        view.layer?.filters = nil
        view.layer?.opacity = 1
        view.blur = 0
        view.highlight.removeAllAnimations()
        view.highlight.opacity = 0
        view.isHighlighted = false
        view.host.view.layer?.removeAllAnimations()
        view.host.view.layer?.opacity = 1
        view.contentOpacity = 1
        spareRows.append(view)
    }

    private func place(_ view: FlowingRowView, at position: Int) {
        guard let spec else { return }
        let height = measured[rows[position].id]?.height ?? 0
        let frame = CGRect(x: spec.hoverOutset, y: tops[position], width: spec.size.width, height: height)
        if view.frame != frame {
            view.frame = frame
            view.host.view.frame = view.bounds
        }
        view.highlight.frame = CGRect(
            x: spec.horizontalPadding * 0.5 - spec.hoverOutset,
            y: -spec.lineSpacing * 0.5,
            width: max(0, spec.size.width - spec.horizontalPadding + spec.hoverOutset * 2),
            height: height + spec.lineSpacing
        )
        view.highlight.cornerRadius = spec.fontSize * 0.5
    }

    private func fadeRow(_ view: FlowingRowView, to opacity: Float, animated: Bool, delay: TimeInterval) {
        guard let layer = view.layer, layer.opacity != opacity else { return }
        let from = layer.presentation()?.opacity ?? layer.opacity
        layer.opacity = opacity
        guard animated, let spring = spec?.lineSpring else { return }
        let animation = CASpringAnimation(keyPath: "opacity")
        animation.mass = spring.mass
        animation.stiffness = spring.stiffness
        animation.damping = spring.damping
        animation.fromValue = from
        animation.toValue = opacity
        animation.duration = animation.settlingDuration
        animation.fillMode = .backwards
        if delay > 0 {
            animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        }
        layer.add(animation, forKey: "opacity")
    }

    /// Music's blur curve: a line coming into focus sharpens at once over
    /// 0.23 s; one leaving it softens over 0.32 s, 0.15 s later, so the new
    /// line is sharp before the old one goes soft.
    private func blurRow(_ view: FlowingRowView, to radius: CGFloat, animated: Bool) {
        guard let layer = view.layer else { return }
        let hasFilter = layer.filters?.isEmpty == false
        guard radius != view.blur || (!hasFilter && radius > 0.01) else { return }
        let from = hasFilter
            ? ((layer.presentation()?.value(forKeyPath: "filters.blur.inputRadius") as? CGFloat) ?? view.blur)
            : 0
        view.blur = radius
        if !hasFilter {
            guard radius > 0.01, let filter = CIFilter(name: "CIGaussianBlur") else { return }
            filter.setValue("blur", forKey: "name")
            filter.setValue(animated ? from : radius, forKey: kCIInputRadiusKey)
            layer.filters = [filter]
        }
        layer.setValue(radius, forKeyPath: "filters.blur.inputRadius")
        guard animated else {
            if radius <= 0.01 { layer.filters = nil }
            return
        }
        let sharpening = radius < from
        let animation = CABasicAnimation(keyPath: "filters.blur.inputRadius")
        animation.fromValue = from
        animation.toValue = radius
        animation.duration = sharpening ? 0.23 : 0.32
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.33, 0, 0.67, 1)
        animation.fillMode = .backwards
        if !sharpening {
            animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + 0.15
        }
        if radius <= 0.01 {
            // A blur of nothing still costs a pass; drop it once sharp.
            animation.delegate = AnimationEnd { [weak view] finished in
                guard finished, let view, view.blur <= 0.01 else { return }
                view.layer?.filters = nil
            }
        }
        layer.add(animation, forKey: "blur")
    }

    /// A plain line drawn in the sung colour lights to it under the pointer
    /// and fades back to the idle grey after, on Music's highlight springs
    /// -- quick and light on the way in, heavier on the way out.
    private func lightRow(_ view: FlowingRowView, _ row: FlowingColumnRow, animated: Bool) {
        guard let layer = view.host.view.layer else { return }
        let target = Float(row.idleOpacity.map { row.isHovered ? 1 : $0 } ?? 1)
        guard target != view.contentOpacity else { return }
        let from = layer.presentation()?.opacity ?? layer.opacity
        view.contentOpacity = target
        layer.opacity = target
        // Only a line already drawn for fading eases; a row changing how it
        // is drawn (into layers, or out of them) takes its opacity at once.
        guard animated, row.idleOpacity != nil else {
            layer.removeAnimation(forKey: "light")
            return
        }
        let animation = CASpringAnimation(keyPath: "opacity")
        let lighting = target > from
        animation.mass = lighting ? 1 : 2
        animation.stiffness = lighting ? 322 : 300
        animation.damping = lighting ? 24 : 50
        animation.fromValue = from
        animation.toValue = target
        animation.duration = animation.settlingDuration
        layer.add(animation, forKey: "light")
    }

    /// The faint rounded panel behind a line under the pointer: in on an
    /// ease-out over 0.2 s, out on the standard ease over 0.3 s.
    private func highlightRow(_ view: FlowingRowView, on: Bool, color: Color, animated: Bool) {
        view.highlight.backgroundColor = NSColor(color).cgColor
        guard on != view.isHighlighted else { return }
        view.isHighlighted = on
        let from = view.highlight.presentation()?.opacity ?? view.highlight.opacity
        view.highlight.opacity = on ? 1 : 0
        guard animated else { return }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from
        animation.toValue = view.highlight.opacity
        animation.duration = on ? 0.2 : 0.3
        animation.timingFunction = on
            ? CAMediaTimingFunction(controlPoints: 0, 0, 0.55, 1)
            : CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
        view.highlight.add(animation, forKey: "opacity")
    }

    /// The column fades in at the top and, while lyrics run on below the
    /// panel, out at the bottom -- easing off as the last line comes up, so
    /// the end of the song is not left half faded.
    private func updateFade(animated: Bool) {
        guard let spec else { return }
        let below = contentBottom - (offset + spec.size.height)
        let bottom = spec.size.height > 0 ? min(max(below / (spec.size.height * 0.3), 0), 1) : 1
        fade.locations = [0, NSNumber(value: Double(spec.anchor * 0.75)), 0.7, 1]
        guard abs(bottom - bottomFade) > 0.001 else { return }
        let colors = [
            CGColor(gray: 0, alpha: 0),
            CGColor(gray: 0, alpha: 1),
            CGColor(gray: 0, alpha: 1),
            CGColor(gray: 0, alpha: 1 - bottom)
        ]
        let from = fade.presentation()?.colors ?? fade.colors
        let animates = animated && bottomFade >= 0
        bottomFade = bottom
        fade.colors = colors
        guard animates else { return }
        let animation = CABasicAnimation(keyPath: "colors")
        animation.fromValue = from
        animation.toValue = colors
        animation.duration = 0.5
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        fade.add(animation, forKey: "colors")
    }

    // MARK: Reading

    /// The column moved, whoever moved it: the rows coming into view are
    /// made, and the bottom fade follows. Whether the reader is reading is
    /// decided by the wheel alone (`startReading`), not here.
    private func scrolled() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateVisibleRows()
        updateFade(animated: false)
        CATransaction.commit()
        refreshHover()
    }

    /// The reader has taken the column: it stays where they put it, every
    /// line sharpens, and it goes back to the line being sung a few seconds
    /// after they let it go.
    private func startReading() {
        endHold()
        if !isReading {
            isReading = true
            for view in rowViews.values { blurRow(view, to: 0, animated: true) }
        }
        scheduleReturn()
    }

    /// Goes back to the line being sung `returnDelay` after the wheel last
    /// moved -- counted again from the end of a live scroll, momentum and
    /// spring back included, so a flick is never cut short.
    private func scheduleReturn() {
        returnWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.returnToCurrentLine() }
        returnWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + ColumnMotion.returnDelay, execute: work)
    }

    private func returnToCurrentLine() {
        returnWork?.cancel()
        returnWork = nil
        guard isReading, !isLiveScrolling else { return }
        isReading = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scroll(to: followOffset(), spring: ColumnMotion.returnSpring, staggered: false)
        updateRows(animated: true)
        CATransaction.commit()
        refreshHover()
    }

    // MARK: Pointer

    /// The row whose box holds `point` (in the document), with each row
    /// where it is going rather than where its spring has carried it.
    private func row(at point: CGPoint) -> Int? {
        guard !rows.isEmpty,
              let position = (0..<rows.count).last(where: { tops[$0] <= point.y }),
              point.y < tops[position] + (measured[rows[position].id]?.height ?? 0)
        else { return nil }
        return rows[position].id
    }

    /// While the lyrics scroll no row is marked: the rows run past under
    /// the pointer, and marking each in turn would rebuild a row and set
    /// SwiftUI working for every one. The row under the pointer is marked
    /// once the scroll comes to rest.
    private var isScrolling: Bool { isLiveScrolling || isWheeling }

    fileprivate func pointerMoved(to point: CGPoint?) {
        pointer = point
        report(hover: isScrolling ? nil : point.flatMap(row(at:)))
    }

    private func wheelTurned() {
        startReading()
        isWheeling = true
        report(hover: nil)
        wheelIdle?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.isWheeling = false
            self.refreshHover(force: true)
        }
        wheelIdle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// The rows moved under a pointer that stayed put: the row it is over
    /// is worked out again. Forced once a scroll comes to rest, when the
    /// pointer has not moved to say where it is.
    private func refreshHover(force: Bool = false) {
        guard !isScrolling else { return }
        guard let window, pointer != nil || force else { return }
        let point = document.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let inside = document.visibleRect.contains(point)
        pointer = inside ? point : nil
        report(hover: inside ? row(at: point) : nil)
    }

    private func report(hover row: Int?) {
        guard row != hoveredRow else { return }
        hoveredRow = row
        let report = spec?.onHover
        DispatchQueue.main.async { report?(row) }
    }

    /// A click plays its line from the start, and leaves the column where
    /// it is: the line clicked is already on screen, wherever it sits. The
    /// column moves again when the next line comes up -- or, if it is slow
    /// to, `returnDelay` later -- bringing the line being sung back to its
    /// usual place.
    fileprivate func clicked(at point: CGPoint) {
        guard let row = row(at: point), let position = positionOf[row] else { return }
        returnWork?.cancel()
        returnWork = nil
        isReading = false
        heldFocus = position
        holdEnd?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.releaseHold() }
        holdEnd = work
        DispatchQueue.main.asyncAfter(deadline: .now() + ColumnMotion.returnDelay, execute: work)
        spec?.onTap(row)
    }

    private func endHold() {
        heldFocus = nil
        holdEnd?.cancel()
        holdEnd = nil
    }

    /// No new line came up while the clicked one held the column: the
    /// column eases back to where the line being sung belongs.
    private func releaseHold() {
        guard heldFocus != nil else { return }
        endHold()
        guard !isReading, !isLiveScrolling else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scroll(to: followOffset(), spring: ColumnMotion.returnSpring, staggered: false)
        updateRows(animated: true)
        CATransaction.commit()
        refreshHover()
    }
}

/// Runs a closure when an animation ends.
private final class AnimationEnd: NSObject, CAAnimationDelegate {
    private let done: (Bool) -> Void
    init(_ done: @escaping (Bool) -> Void) { self.done = done }
    func animationDidStop(_ anim: CAAnimation, finished flag: Bool) { done(flag) }
}
