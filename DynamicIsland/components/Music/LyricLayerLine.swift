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

/// The line being sung, drawn the way Music draws it: in Core Animation
/// layers, not SwiftUI views.
///
/// Read from Music.app's `LyricsX.framework`: a `SyncedLyricsLineLayer` per
/// line, a layer per piece with its colour behind the glyphs, a
/// `LineProgressGradientLayer` (a fill and a feathered gradient, with
/// implicit animations off) for the sweep, and a display link that moves
/// nothing but that sweep. Every rise, swell and glow is a
/// `CASpringAnimation`, which the render server runs on its own -- so a
/// frame costs the app one mask moved, where SwiftUI would revisit every
/// view in the window.
///
/// Where each piece goes still comes from SwiftUI: the line is laid out,
/// unseen, by `AppleMusicLyricLine`, and each piece's frame (and each
/// letter's, for a held piece) is read from its anchors, so the line wraps
/// and sits exactly where its SwiftUI form does.
struct LyricLayerLine: NSViewRepresentable {
    let syllables: [LyricSyllable]
    let emphasized: Set<Int>
    let frames: [LyricPieceKey: CGRect]
    let fontSize: CGFloat
    let weight: Font.Weight
    let sung: Color
    let unsung: Color
    let idle: Color
    /// Where playback is, while this is the line being sung.
    let playback: LyricPlayback?
    let isHovered: Bool
    let blurRadius: CGFloat

    func makeNSView(context: Context) -> LyricLayerLineView {
        let view = LyricLayerLineView()
        view.apply(self)
        return view
    }

    func updateNSView(_ view: LyricLayerLineView, context: Context) {
        view.apply(self)
    }

    /// What, if it changes, means the layers are built again: the pieces,
    /// their places and the face they are set in.
    fileprivate var shape: LyricLayerShape {
        LyricLayerShape(
            texts: syllables.map(\.text),
            emphasized: emphasized,
            frames: frames,
            fontSize: fontSize,
            weight: weight
        )
    }
}

fileprivate struct LyricLayerShape: Equatable {
    let texts: [String]
    let emphasized: Set<Int>
    let frames: [LyricPieceKey: CGRect]
    let fontSize: CGFloat
    let weight: Font.Weight
}

// MARK: - Timing

/// The moments a piece changes, worked out from Music's numbers, shared by
/// the layers and the tests.
enum LyricLayerTiming {
    /// Whether a letter of a held piece is up at `elapsed` seconds into the
    /// piece: from its stagger, for twice its share of the piece.
    static func isLetterSwollen(_ index: Int, of letters: Int, duration: TimeInterval, elapsed: TimeInterval) -> Bool {
        guard letters > 0, duration > 0 else { return false }
        let start = Double(index) * AppleMusicWordMotion.letterStagger(duration: duration, letters: letters)
        let hold = 2 * duration / Double(letters)
        return elapsed >= start && elapsed < start + hold
    }

    /// The solid part of the sweep and its soft edge, across a piece
    /// `width` wide, `progress` of the way through it: the edge, `feather`
    /// wide, travels from just before the piece to just past it.
    static func sweep(width: CGFloat, feather: CGFloat, progress: Double) -> (fill: CGFloat, edge: CGFloat) {
        let center = -feather / 2 + CGFloat(progress) * (width + feather)
        return (max(0, center - feather / 2), center - feather / 2)
    }

    /// A spring from Music's period form -- mass 1, stiffness (2π/period)²,
    /// damping `ratio` × critical -- as `CASpringAnimation` takes it.
    static func spring(period: TimeInterval, ratio: Double = 1) -> (mass: Double, stiffness: Double, damping: Double) {
        let stiffness = pow(2 * .pi / period, 2)
        return (1, stiffness, ratio * 2 * stiffness.squareRoot())
    }
}

// MARK: - Layers

/// One piece of the line: its glyphs in the unsung colour, and the same
/// glyphs in the sung colour under the sweep.
private final class PieceLayer {
    let syllable: LyricSyllable
    let index: Int
    let isEmphasized: Bool
    /// The piece as a whole; it rises as the piece is sung.
    let container = CALayer()
    /// Glyphs in the unsung (or idle) colour.
    let base = CALayer()
    /// Holds the sung glyphs; fades them out when the line is left.
    let fade = CALayer()
    /// Glyphs in the sung colour, masked by the sweep.
    let sung = CALayer()
    /// The sweep: a solid fill and a feathered edge.
    let sweep = CALayer()
    let sweepFill = CALayer()
    let sweepEdge = CAGradientLayer()
    /// Each letter of a held piece: the unsung glyph, and the sung one in a
    /// layer of its own that swells with it and carries its glow.
    var letterPairs: [(base: CALayer, sung: CALayer)] = []
    var colorLayers: [(base: CALayer, sung: CALayer)] = []

    var width: CGFloat = 0
    var progress: Double = -1
    var isLifted = false
    var swollen: [Bool] = []

    init(syllable: LyricSyllable, index: Int, isEmphasized: Bool) {
        self.syllable = syllable
        self.index = index
        self.isEmphasized = isEmphasized
    }
}

/// Turns off every implicit animation: the layers here move only when they
/// are told to, as Music's `NoAnimationGradientLayer` does.
private final class NoActions: NSObject, CAAction {
    static let shared = NoActions()
    func run(forKey event: String, object anObject: Any, arguments dict: [AnyHashable: Any]?) {}
}

private final class StillLayerDelegate: NSObject, CALayerDelegate {
    static let shared = StillLayerDelegate()
    func action(for layer: CALayer, forKey event: String) -> CAAction? { NoActions.shared }
}

final class LyricLayerLineView: NSView {
    private let root = CALayer()
    /// Where the pieces go, in SwiftUI's top-left coordinates. AppKit
    /// resets the flip of a view's own layer, so the flip is set on this
    /// one, inside it.
    private let content = CALayer()
    private var pieces: [PieceLayer] = []
    private var shape: LyricLayerShape?
    private var line: LyricLayerLine?
    private var displayLink: CADisplayLink?
    private var lastTime: TimeInterval?
    private var wasCurrent = false
    private var wasHovered = false

    init() {
        super.init(frame: .zero)
        root.masksToBounds = false
        root.delegate = StillLayerDelegate.shared
        content.isGeometryFlipped = true
        content.masksToBounds = false
        content.delegate = StillLayerDelegate.shared
        root.addSublayer(content)
        layer = root
        wantsLayer = true
        layerUsesCoreImageFilters = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Clicks and hover belong to the row around the line.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.frame = bounds
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            displayLink?.invalidate()
            displayLink = nil
        } else {
            if rebuildIfNeeded(force: true) { settle() }
            updateClock()
        }
    }

    // MARK: Configuration

    fileprivate func apply(_ line: LyricLayerLine) {
        self.line = line
        applyBlur(line.blurRadius)
        let isCurrent = line.playback != nil
        if rebuildIfNeeded(force: false) {
            settle()
        } else {
            if isCurrent, !wasCurrent {
                // Back to being the line sung (after a seek): shown as it
                // stands, without animating there.
                setSungOpacity(1, animated: false)
                lastTime = nil
            }
            if let playback = line.playback {
                advance(to: playback.time(Date()), animated: true)
            } else if wasCurrent {
                leave()
            }
            if line.isHovered != wasHovered || isCurrent != wasCurrent {
                setBaseColor(animated: isCurrent == wasCurrent)
            }
        }
        wasCurrent = isCurrent
        wasHovered = line.isHovered
        updateClock()
    }

    /// Freshly built layers, put in the state the line is in now.
    private func settle() {
        guard let line else { return }
        setSungOpacity(line.playback != nil ? 1 : 0, animated: false)
        setBaseColor(animated: false)
        if let playback = line.playback {
            advance(to: playback.time(Date()), animated: false)
        }
        wasCurrent = line.playback != nil
        wasHovered = line.isHovered
    }

    private var scale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    /// Builds the layers again if the pieces or their places changed.
    @discardableResult
    private func rebuildIfNeeded(force: Bool) -> Bool {
        guard let line else { return false }
        let shape = line.shape
        guard force || shape != self.shape else { return false }
        self.shape = shape

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.frame = bounds
        content.sublayers?.forEach { $0.removeFromSuperlayer() }
        pieces = []
        for (index, syllable) in line.syllables.enumerated() {
            let piece = PieceLayer(syllable: syllable, index: index, isEmphasized: line.emphasized.contains(index))
            build(piece, line: line)
            if piece.width > 0 {
                content.addSublayer(piece.container)
                pieces.append(piece)
            }
        }
        lastTime = nil
        CATransaction.commit()
        return true
    }

    private func build(_ piece: PieceLayer, line: LyricLayerLine) {
        let letters = Array(piece.syllable.text)
        let keys: [(LyricPieceKey, String)] = piece.isEmphasized
            ? letters.enumerated().map { (LyricPieceKey(syllable: piece.index, letter: $0.offset), String($0.element)) }
            : [(LyricPieceKey(syllable: piece.index, letter: nil), piece.syllable.text)]
        let rects = keys.compactMap { key, text in line.frames[key].map { (rect: $0, text: text) } }
        guard rects.count == keys.count, let first = rects.first else { return }
        let bounds = rects.dropFirst().reduce(first.rect) { $0.union($1.rect) }

        for layer in [piece.container, piece.base, piece.fade, piece.sung, piece.sweep, piece.sweepFill, piece.sweepEdge] as [CALayer] {
            layer.delegate = StillLayerDelegate.shared
            layer.masksToBounds = false
            layer.contentsScale = scale
        }
        piece.container.frame = bounds
        piece.width = bounds.width
        for layer in [piece.base, piece.fade, piece.sung] {
            layer.frame = CGRect(origin: .zero, size: bounds.size)
        }
        piece.container.addSublayer(piece.base)
        piece.container.addSublayer(piece.fade)
        piece.fade.addSublayer(piece.sung)

        // The sweep: `LineProgressGradientLayer`'s fill and feathered edge.
        piece.sweep.frame = CGRect(x: 0, y: -bounds.height, width: bounds.width, height: bounds.height * 3)
        piece.sweepFill.backgroundColor = CGColor(gray: 0, alpha: 1)
        piece.sweepEdge.colors = [CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0)]
        piece.sweepEdge.startPoint = CGPoint(x: 0, y: 0.5)
        piece.sweepEdge.endPoint = CGPoint(x: 1, y: 0.5)
        piece.sweep.addSublayer(piece.sweepFill)
        piece.sweep.addSublayer(piece.sweepEdge)
        piece.sung.mask = piece.sweep

        let unsung = NSColor(line.unsung).cgColor
        let sung = NSColor(line.sung).cgColor
        for (rect, text) in rects {
            let frame = rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            guard let glyphs = LyricGlyphImages.image(for: text, fontSize: line.fontSize, weight: line.weight, scale: scale) else { continue }
            let base = colored(glyphs, color: unsung, frame: frame)
            let sungGlyphs = colored(glyphs, color: sung, frame: frame)
            piece.base.addSublayer(base)
            piece.colorLayers.append((base: base, sung: sungGlyphs))
            guard piece.isEmphasized else {
                piece.sung.addSublayer(sungGlyphs)
                continue
            }
            // A letter of a held piece swells from its foot, and glows as it
            // does: the sung glyph sits in a layer of its own that carries
            // the shadow (a shadow on the glyph layer itself would be cut
            // away by its own glyph mask).
            let glow = CALayer()
            glow.delegate = StillLayerDelegate.shared
            glow.frame = frame
            glow.masksToBounds = false
            glow.shadowColor = sung
            glow.shadowRadius = line.fontSize * AppleMusicLyricMetrics.glowRadiusEm
            glow.shadowOffset = .zero
            glow.shadowOpacity = 0
            sungGlyphs.frame = CGRect(origin: .zero, size: frame.size)
            glow.addSublayer(sungGlyphs)
            piece.sung.addSublayer(glow)
            for layer in [base, glow] {
                layer.anchorPoint = CGPoint(x: 0.5, y: 1)
                layer.position = CGPoint(x: frame.midX, y: frame.maxY)
            }
            piece.letterPairs.append((base: base, sung: glow))
        }
        piece.swollen = Array(repeating: false, count: piece.letterPairs.count)
        setSweep(piece, progress: 0)
    }

    /// Glyphs in a colour: the colour, shown through the glyphs' shape.
    private func colored(_ glyphs: CGImage, color: CGColor, frame: CGRect) -> CALayer {
        let layer = CALayer()
        let shape = CALayer()
        for item in [layer, shape] {
            item.delegate = StillLayerDelegate.shared
            item.contentsScale = scale
        }
        layer.frame = frame
        layer.backgroundColor = color
        shape.frame = CGRect(origin: .zero, size: frame.size)
        shape.contents = glyphs
        shape.contentsGravity = .resize
        layer.mask = shape
        return layer
    }

    private func applyBlur(_ radius: CGFloat) {
        if radius > 0.01, let blur = CIFilter(name: "CIGaussianBlur") {
            blur.setValue(radius, forKey: kCIInputRadiusKey)
            root.filters = [blur]
        } else if root.filters != nil {
            root.filters = nil
        }
    }

    // MARK: Clock

    /// Music's display link: running only while the line is sung and
    /// playback moves, and stopped otherwise.
    ///
    /// At 60 frames a second, not 30. At 30, Instruments counted nearly
    /// every frame of the sweep as presented a frame late (725 hitches in
    /// 25 s on a 60 Hz display, against 19 at 60) -- and a frame costs the
    /// app one mask moved, so the higher rate is about 1.5 ms a second.
    private func updateClock() {
        let runs = window != nil && (line?.playback?.isMoving ?? false)
        if runs, displayLink == nil {
            let link = displayLink(target: self, selector: #selector(displayLinkFired))
            // Never below 60: given room, the system settles on 30 when
            // little else is moving, and the late frames came back with it.
            // Up to 120 where the display goes that high.
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        displayLink?.isPaused = !runs
    }

    @objc private func displayLinkFired() {
        guard let playback = line?.playback else { return }
        advance(to: playback.time(Date()), animated: true)
    }

    /// Brings every piece up to `time`. The sweep is set directly; a word
    /// starting, a letter swelling or settling, a glow coming or going sets
    /// off a spring, once. A jump in time (a seek, or the first frame)
    /// places everything without animating.
    private func advance(to time: TimeInterval, animated: Bool) {
        let jumped = lastTime.map { time < $0 - 0.3 || time > $0 + 1.5 } ?? true
        let animates = animated && !jumped
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for piece in pieces {
            let syllable = piece.syllable
            let progress = syllable.duration > 0
                ? min(max((time - syllable.start) / syllable.duration, 0), 1)
                : (time >= syllable.start ? 1 : 0)
            if abs(progress - piece.progress) > 0.0005 {
                setSweep(piece, progress: progress)
            }
            let elapsed = time - syllable.start
            let lifted = elapsed >= 0
            if lifted != piece.isLifted {
                piece.isLifted = lifted
                setLift(piece, up: lifted, animated: animates)
            }
            guard piece.isEmphasized else { continue }
            for letter in piece.swollen.indices {
                let swollen = LyricLayerTiming.isLetterSwollen(letter, of: piece.swollen.count, duration: syllable.duration, elapsed: elapsed)
                if swollen != piece.swollen[letter] {
                    piece.swollen[letter] = swollen
                    setSwell(piece, letter: letter, up: swollen, animated: animates)
                }
            }
        }
        CATransaction.commit()
        lastTime = time
    }

    /// No longer the line being sung: the sung colour fades, and every word
    /// settles back on the springs it rose on.
    private func leave() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setSungOpacity(0, animated: true)
        for piece in pieces {
            if piece.isLifted {
                piece.isLifted = false
                setLift(piece, up: false, animated: true)
            }
            for letter in piece.swollen.indices where piece.swollen[letter] {
                piece.swollen[letter] = false
                setSwell(piece, letter: letter, up: false, animated: true)
            }
        }
        CATransaction.commit()
        lastTime = nil
    }

    // MARK: Motion

    private func setSweep(_ piece: PieceLayer, progress: Double) {
        piece.progress = progress
        let height = piece.sweep.bounds.height
        let feather = (line?.fontSize ?? 14) * AppleMusicLyricMetrics.featherEm
        let sweep = LyricLayerTiming.sweep(width: piece.width, feather: feather, progress: progress)
        // Reaching past the piece once begun, so a letter swelling over its
        // edges is not cut off by the mask.
        let fill: CGRect = progress <= 0
            ? .zero
            : CGRect(x: -piece.width, y: 0, width: piece.width + sweep.fill + (progress >= 1 ? piece.width : 0), height: height)
        piece.sweepFill.frame = fill
        piece.sweepEdge.frame = CGRect(x: sweep.edge, y: 0, width: feather, height: height)
    }

    private func setLift(_ piece: PieceLayer, up: Bool, animated: Bool) {
        let lift = up ? -(line?.fontSize ?? 14) * AppleMusicLyricMetrics.liftEm : 0
        spring(piece.container, "transform.translation.y", to: lift, animated: animated, mass: 1, stiffness: 14, damping: 7)
    }

    /// A letter of a held piece swelling (and glowing) or settling, on the
    /// piece's own spring, to its full swell and glow.
    private func setSwell(_ piece: PieceLayer, letter: Int, up: Bool, animated: Bool) {
        let fontSize = line?.fontSize ?? 14
        let intensity = AppleMusicLyricMetrics.emphasisIntensity(duration: piece.syllable.duration)
        var transform = CATransform3DIdentity
        if up {
            let scale = 1 + AppleMusicLyricMetrics.emphasisScale * intensity
            transform = CATransform3DTranslate(transform, 0, -fontSize * AppleMusicLyricMetrics.emphasisLiftEm * intensity, 0)
            transform = CATransform3DScale(transform, scale, scale, 1)
        }
        let spring = LyricLayerTiming.spring(period: AppleMusicWordMotion.emphasisPeriod(duration: piece.syllable.duration))
        let pair = piece.letterPairs[letter]
        for layer in [pair.base, pair.sung] {
            self.spring(layer, "transform", to: NSValue(caTransform3D: transform), animated: animated, mass: spring.mass, stiffness: spring.stiffness, damping: spring.damping)
        }
        let glow = up ? Float(AppleMusicLyricMetrics.glowOpacity * Double(intensity)) : 0
        self.spring(pair.sung, "shadowOpacity", to: glow, animated: animated, mass: spring.mass, stiffness: spring.stiffness, damping: spring.damping)
    }

    private func setSungOpacity(_ opacity: Float, animated: Bool) {
        for piece in pieces {
            if animated {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = piece.fade.presentation()?.opacity ?? piece.fade.opacity
                fade.toValue = opacity
                fade.duration = 0.5
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                piece.fade.add(fade, forKey: "opacity")
            }
            piece.fade.opacity = opacity
        }
    }

    /// The base glyphs: unsung while sung, idle otherwise, and the sung
    /// colour under the pointer -- on Music's highlight springs.
    private func setBaseColor(animated: Bool) {
        guard let line else { return }
        let color: Color = line.isHovered ? line.sung : (line.playback != nil ? line.unsung : line.idle)
        let target = NSColor(color).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for piece in pieces {
            for pair in piece.colorLayers {
                if animated {
                    let (mass, stiffness, damping) = line.isHovered ? (1.0, 322.0, 24.0) : (2.0, 300.0, 50.0)
                    spring(pair.base, "backgroundColor", to: target, animated: true, mass: mass, stiffness: stiffness, damping: damping)
                } else {
                    pair.base.backgroundColor = target
                }
            }
        }
        CATransaction.commit()
    }

    /// Sets a layer's value and, if animating, springs it there from where
    /// it is now on screen -- Music's `CASpringAnimation`s, which the render
    /// server runs without the app.
    private func spring(_ layer: CALayer, _ keyPath: String, to value: Any, animated: Bool, mass: Double, stiffness: Double, damping: Double) {
        let from = layer.presentation()?.value(forKeyPath: keyPath) ?? layer.value(forKeyPath: keyPath)
        layer.setValue(value, forKeyPath: keyPath)
        guard animated else {
            layer.removeAnimation(forKey: keyPath)
            return
        }
        let animation = CASpringAnimation(keyPath: keyPath)
        animation.mass = mass
        animation.stiffness = stiffness
        animation.damping = damping
        animation.fromValue = from
        animation.toValue = value
        animation.duration = animation.settlingDuration
        layer.add(animation, forKey: keyPath)
    }
}

// MARK: - Glyph images

/// The shape of a piece's glyphs, drawn once by SwiftUI so they match its
/// text exactly, and kept for as long as the piece is about.
@MainActor
enum LyricGlyphImages {
    private static let cache = NSCache<NSString, CGImage>()

    static func image(for text: String, fontSize: CGFloat, weight: Font.Weight, scale: CGFloat) -> CGImage? {
        let key = "\(text)|\(fontSize)|\(String(describing: weight))|\(scale)" as NSString
        if let image = cache.object(forKey: key) { return image }
        let renderer = ImageRenderer(content:
            Text(text)
                .font(.system(size: fontSize, weight: weight))
                .foregroundStyle(.white)
        )
        renderer.scale = scale
        guard let image = renderer.cgImage else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }

}
