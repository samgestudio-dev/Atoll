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

/// A playback progress bar drawn and moved by Core Animation: a track and a
/// fill, both capsules.
///
/// While playing, the fill is given one linear animation, from where
/// playback is now to the end of the track over the time left at the
/// current rate, and the render server carries it there on its own. It is
/// set again only when that stops being true -- a pause, a seek, a new
/// position report, a change of rate or length -- so the app draws nothing
/// while a song plays. It used to be a SwiftUI view redrawn fifteen times
/// a second, and every redraw redrew the notch around it.
struct ProgressFillBar: NSViewRepresentable {
    /// Playback position at `anchorDate`, in seconds.
    let elapsed: TimeInterval
    let anchorDate: Date
    let rate: Double
    let isPlaying: Bool
    let duration: TimeInterval
    /// While scrubbing, the position under the pointer; the bar holds there.
    let scrubPosition: TimeInterval?
    let tint: Color

    func makeNSView(context: Context) -> ProgressFillBarView {
        ProgressFillBarView()
    }

    func updateNSView(_ view: ProgressFillBarView, context: Context) {
        view.apply(self)
    }
}

final class ProgressFillBarView: NSView {
    private let track = CALayer()
    private let fill = CALayer()
    private var spec: ProgressFillBar?
    /// What the running animation was worked out from; it is set off again
    /// only when this changes.
    private var signature: [Double] = []

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        for item in [track, fill] {
            item.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(),
                            "cornerRadius": NSNull(), "opacity": NSNull()]
            layer?.addSublayer(item)
        }
        track.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor
        fill.anchorPoint = CGPoint(x: 0, y: 0.5)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Pointer events belong to the SwiftUI bar around it, which scrubs.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        if let spec { apply(spec, force: true) }
    }

    fileprivate func apply(_ spec: ProgressFillBar, force: Bool = false) {
        self.spec = spec
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let radius = size.height / 2
        track.frame = bounds
        track.cornerRadius = radius
        fill.cornerRadius = radius
        fill.backgroundColor = NSColor(spec.tint).cgColor
        fill.position = CGPoint(x: 0, y: size.height / 2)

        let moving = spec.scrubPosition == nil && spec.isPlaying && spec.rate > 0 && spec.duration > 0
        let position = spec.scrubPosition ?? currentPosition(spec)
        let signature = [spec.elapsed, spec.anchorDate.timeIntervalSinceReferenceDate, spec.rate,
                         spec.isPlaying ? 1 : 0, spec.duration, spec.scrubPosition ?? -1,
                         Double(size.width), Double(size.height)]
        guard force || signature != self.signature else {
            CATransaction.commit()
            return
        }
        self.signature = signature

        let start = width(for: position, in: size)
        fill.removeAnimation(forKey: "progress")
        fill.opacity = position > 0 ? 1 : 0
        if moving, position < spec.duration {
            let end = width(for: spec.duration, in: size)
            fill.bounds = CGRect(x: 0, y: 0, width: end, height: size.height)
            let animation = CABasicAnimation(keyPath: "bounds.size.width")
            animation.fromValue = start
            animation.toValue = end
            animation.duration = (spec.duration - position) / spec.rate
            animation.timingFunction = CAMediaTimingFunction(name: .linear)
            fill.add(animation, forKey: "progress")
        } else {
            fill.bounds = CGRect(x: 0, y: 0, width: start, height: size.height)
        }
        CATransaction.commit()
    }

    private func currentPosition(_ spec: ProgressFillBar) -> TimeInterval {
        guard spec.isPlaying else { return min(max(spec.elapsed, 0), spec.duration) }
        let moved = Date().timeIntervalSince(spec.anchorDate) * spec.rate
        return min(max(spec.elapsed + moved, 0), spec.duration)
    }

    /// The fill is never narrower than it is tall, so it starts as a dot.
    private func width(for position: TimeInterval, in size: CGSize) -> CGFloat {
        guard let spec, spec.duration > 0 else { return size.height }
        let progress = min(max(position / spec.duration, 0), 1)
        return max(size.height, size.width * CGFloat(progress))
    }
}
