import AppKit
import CoreText
import QuartzCore

/// Shapes the complete line once and lets Core Animation scroll and highlight it.
final class KaraokeStatusTitleView: NSView {
    struct Point {
        let time: TimeInterval
        let width: CGFloat
    }

    enum ClockCorrection: Equatable {
        case none
        case smooth
        case snap
    }

    private struct Layout {
        let text: String
        let size: CGSize
        let rightToLeft: Bool
        let points: [Point]
    }

    private static let padding: CGFloat = 7
    /// Fraction of a small clock error absorbed per update, matching the
    /// full-screen lyrics clock, instead of snapping to the polled position.
    static let smoothCorrectionFactor: Double = 0.08
    private static let smoothCorrectionLimit: TimeInterval = 0.25
    private static let reanchorThreshold: TimeInterval = 0.04
    private static let entranceDuration: TimeInterval = 0.18
    private let font = NSFont.menuBarFont(ofSize: 13)
    private let textLayer = CATextLayer()
    private let sungLayer = CATextLayer()
    private let mask = CALayer()
    private let strip = CALayer()
    private var line: LyricLine?
    private var trackKey: String?
    private var layoutInfo: Layout?
    private var laidOutSize = CGSize.zero
    private var sweep = false
    private var paused = false
    private var playing = false
    private var basePosition: TimeInterval = 0
    private var sampledAt: CFTimeInterval = 0
    private var pendingEntrance = false
    /// Song position and media time the running animations were built
    /// from; they advance on this timeline until the next layout.
    private var animationAnchor: (position: TimeInterval, time: CFTimeInterval)?
    private var activeColor = AppPreferences.menuBarLyricsActiveColor
    private var inactiveColor = AppPreferences.menuBarLyricsInactiveColor

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        configureLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureLayers()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(line: LyricLine, track: TrackInfo, sweep: Bool) -> String {
        let now = CACurrentMediaTime()
        let key = track.identityKey
        let lineChanged = self.line != line || trackKey != key
        let showsPaused = track.state == .paused
        let isPlaying = track.state == .playing
        let textChanged = lineChanged || paused != showsPaused
        let styleChanged = self.sweep != sweep
        let playbackChanged = playing != isPlaying
        // Small drift from the 2-second playback polls is nudged into the
        // local clock (like the full-screen clock) instead of snapping to
        // the polled position. Snapping restarted the highlight animation
        // and made it jump back and forth whenever Music reported a
        // slightly stale or quantized position.
        let error = track.position - position(at: now)
        var clockChanged = false
        switch Self.clockCorrection(
            error: error,
            isPlaying: isPlaying,
            mustSnap: lineChanged || playbackChanged
        ) {
        case .snap:
            basePosition = track.position
            sampledAt = now
            clockChanged = true
        case .smooth:
            basePosition = position(at: now) + error * Self.smoothCorrectionFactor
            sampledAt = now
            // The running animations keep their own timeline, so re-anchor
            // them once the corrected clock has drifted far enough to see.
            if isPlaying, let anchor = animationAnchor,
               abs(position(at: now) - (anchor.position + (now - anchor.time))) > Self.reanchorThreshold {
                clockChanged = true
            }
        case .none:
            break
        }
        playing = isPlaying
        if lineChanged { pendingEntrance = true }

        if textChanged {
            self.line = line
            trackKey = key
            paused = showsPaused
            layoutInfo = prepare(line, paused: showsPaused)
        }
        if textChanged || styleChanged {
            self.sweep = sweep
            updateTextLayers()
        }
        if clockChanged || textChanged || styleChanged || laidOutSize != bounds.size {
            layoutLine(at: now)
        }
        return layoutInfo?.text ?? ""
    }

    override func layout() {
        super.layout()
        if laidOutSize != bounds.size { layoutLine(at: CACurrentMediaTime()) }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        textLayer.contentsScale = scale
        sungLayer.contentsScale = scale
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTextLayers()
    }

    func deactivate() {
        guard layoutInfo != nil else { return }
        strip.removeAllAnimations()
        mask.removeAllAnimations()
        strip.removeFromSuperlayer()
        sungLayer.removeFromSuperlayer()
        textLayer.string = nil
        sungLayer.string = nil
        line = nil
        trackKey = nil
        layoutInfo = nil
        pendingEntrance = false
        animationAnchor = nil
    }

    func reloadColors() {
        activeColor = AppPreferences.menuBarLyricsActiveColor
        inactiveColor = AppPreferences.menuBarLyricsInactiveColor
        updateTextLayers()
    }

    private func configureLayers() {
        wantsLayer = true
        layer?.masksToBounds = true
        strip.anchorPoint = .zero
        for text in [textLayer, sungLayer] {
            text.anchorPoint = .zero
            text.contentsScale = window?.backingScaleFactor ?? 2
            text.truncationMode = .none
            text.alignmentMode = .natural
        }
        strip.addSublayer(textLayer)
        mask.backgroundColor = NSColor.black.cgColor
        sungLayer.mask = mask
    }

    private func updateTextLayers() {
        guard let layoutInfo else { return }
        let highlights = sweep && !layoutInfo.points.isEmpty
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            textLayer.string = NSAttributedString(
                string: layoutInfo.text,
                attributes: [.font: font, .foregroundColor: highlights ? inactiveColor : activeColor]
            )
            if highlights {
                sungLayer.string = NSAttributedString(
                    string: layoutInfo.text,
                    attributes: [.font: font, .foregroundColor: activeColor]
                )
            }
        }
        if highlights {
            if sungLayer.superlayer == nil { strip.addSublayer(sungLayer) }
        } else {
            sungLayer.removeFromSuperlayer()
            sungLayer.string = nil
        }
        if strip.superlayer == nil { layer?.addSublayer(strip) }
        CATransaction.commit()
    }

    private func prepare(_ line: LyricLine, paused: Bool) -> Layout {
        let prefix = paused ? "⏸ " : ""
        let text = prefix + line.text
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let shaped = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let advance = CTLineGetTypographicBounds(shaped, &ascent, &descent, nil)
        let size = CGSize(width: ceil(advance) + 1, height: ceil(ascent + descent))
        let source = text as NSString
        let startIndex = prefix.utf16.count
        let firstOffset = CTLineGetOffsetForStringIndex(shaped, startIndex, nil)
        let lastOffset = CTLineGetOffsetForStringIndex(shaped, source.length, nil)
        let rtl = firstOffset > lastOffset
        // Width already covered before the first word (the paused prefix).
        // Core Text offsets run from the right for RTL lines, so measure
        // against the offset of the first character instead of assuming
        // the line starts at zero.
        let startWidth = max(0, abs(firstOffset - CTLineGetOffsetForStringIndex(shaped, 0, nil)))

        // Core Text offsets come from the full shaped line, including kerning and
        // fallback fonts. Two points per word preserve gaps without per-glyph work.
        var points: [Point] = []
        var offset = startIndex
        var covered = startWidth
        var previousEnd = line.words.first?.start ?? 0
        for (index, word) in line.words.enumerated() where !word.text.isEmpty {
            let range = source.range(
                of: word.text,
                options: .literal,
                range: NSRange(location: offset, length: source.length - offset)
            )
            guard range.location != NSNotFound else { continue }
            offset = NSMaxRange(range)
            let edge = CTLineGetOffsetForStringIndex(shaped, offset, nil)
            let width = max(covered, min(size.width, rtl ? size.width - edge : edge))
            let start = max(previousEnd, word.start)
            let nextStart = line.words.dropFirst(index + 1).first?.start ?? word.end
            let end = max(start, min(word.end, max(word.start, nextStart)))
            points.append(Point(time: start, width: covered))
            points.append(Point(time: end, width: width))
            previousEnd = end
            covered = width
        }
        if let first = line.words.first, let last = line.words.last {
            let end = max(previousEnd, last.end, first.start + 0.01)
            if let lastPoint = points.last, lastPoint.time == end {
                points[points.count - 1] = Point(time: end, width: size.width)
            } else {
                if points.isEmpty { points.append(Point(time: first.start, width: startWidth)) }
                points.append(Point(time: end, width: size.width))
            }
        }

        return Layout(text: text, size: size, rightToLeft: rtl, points: points)
    }

    private func layoutLine(at now: CFTimeInterval) {
        guard let layoutInfo, bounds.width > 0, bounds.height > 0 else { return }
        laidOutSize = bounds.size
        let size = layoutInfo.size
        let position = position(at: now)
        animationAnchor = (position, now)
        let padding = Self.padding
        let rtl = layoutInfo.rightToLeft
        let availableWidth = max(0, bounds.width - padding * 2)
        let fitScale = min(1, availableWidth / max(1, size.width))
        let scale = fitScale >= 0.77 ? fitScale : 1
        let scaledWidth = size.width * scale
        let overflow = fitScale >= 0.77 ? 0 : max(0, scaledWidth - availableWidth)
        let clips = overflow > 0
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let scrolls = clips && !reduceMotion
        let highlights = sungLayer.superlayer != nil

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let frame = CGRect(origin: .zero, size: size)
        strip.bounds = frame
        strip.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        textLayer.frame = frame
        sungLayer.frame = frame
        strip.removeAnimation(forKey: "position.x")
        mask.removeAnimation(forKey: "bounds.size.width")

        func scrollOrigin(_ width: CGFloat) -> CGFloat {
            guard clips else { return floor((bounds.width - scaledWidth) / 2) }
            let fraction = width / max(1, size.width)
            return padding - overflow * (rtl ? 1 - fraction : fraction)
        }

        var currentWidth: CGFloat = 0
        var remaining = layoutInfo.points[...]
        if clips || highlights {
            (currentWidth, remaining) = Self.sungWidth(at: position, points: layoutInfo.points)
        }
        let last = remaining.last
        let animates = playing && (scrolls || highlights) && last.map {
            $0.time > position + 0.001 && $0.width > currentWidth
        } == true
        // The model layers rest at the *current* values, not the final
        // ones. The animations below carry the presentation to the end and
        // hold it there, so adding, replacing, or removing an animation
        // can never flash the fully sung or fully scrolled line for a
        // frame. The scroll origin always derives from the current sung
        // width, so pausing, resuming, or Reduce Motion cannot jump it.
        strip.position = CGPoint(x: scrollOrigin(currentWidth), y: floor((bounds.height - size.height * scale) / 2))

        if highlights {
            mask.anchorPoint = CGPoint(x: rtl ? 1 : 0, y: 0.5)
            mask.position = CGPoint(x: rtl ? size.width : 0, y: size.height / 2)
            mask.bounds = CGRect(x: 0, y: 0, width: currentWidth, height: size.height)
        }
        strip.removeAnimation(forKey: "opacity")
        strip.removeAnimation(forKey: "position.y")
        if pendingEntrance {
            pendingEntrance = false
            if !reduceMotion {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0.35
                fade.toValue = 1
                fade.duration = Self.entranceDuration
                fade.beginTime = now
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                fade.fillMode = .forwards
                fade.isRemovedOnCompletion = false
                strip.add(fade, forKey: "opacity")

                let rise = CABasicAnimation(keyPath: "position.y")
                rise.fromValue = strip.position.y - 2.5
                rise.toValue = strip.position.y
                rise.duration = Self.entranceDuration
                rise.beginTime = now
                rise.timingFunction = CAMediaTimingFunction(name: .easeOut)
                rise.fillMode = .forwards
                rise.isRemovedOnCompletion = false
                strip.add(rise, forKey: "position.y")
            }
        }
        guard animates, let last else { return }

        let duration = last.time - position
        let frames = Self.keyframes(remaining: remaining, position: position, currentWidth: currentWidth)
        if scrolls {
            animate(strip, keyPath: "position.x", times: frames.times, values: frames.widths.map(scrollOrigin), duration: duration, beginTime: now)
        }
        if highlights {
            animate(mask, keyPath: "bounds.size.width", times: frames.times, values: frames.widths, duration: duration, beginTime: now)
        }
    }

    /// Decides how a polled position corrects the local clock. Line and
    /// playback changes and every paused sample snap (the sample is
    /// authoritative while paused, e.g. after a seek); while playing,
    /// small drift is smoothed and only large errors snap.
    static func clockCorrection(error: TimeInterval, isPlaying: Bool, mustSnap: Bool) -> ClockCorrection {
        if mustSnap { return .snap }
        guard isPlaying else { return abs(error) < 0.001 ? .none : .snap }
        let magnitude = abs(error)
        if magnitude < 0.001 { return .none }
        return magnitude < smoothCorrectionLimit ? .smooth : .snap
    }

    /// Sung width at `position`, plus the points that are still ahead.
    static func sungWidth(at position: TimeInterval, points: [Point]) -> (width: CGFloat, remaining: ArraySlice<Point>) {
        var remaining = points[...]
        guard let first = remaining.first else { return (0, remaining) }
        var previous = first
        while let point = remaining.first, point.time <= position {
            previous = point
            remaining = remaining.dropFirst()
        }
        var width = previous.width
        if let next = remaining.first, position > previous.time, next.time > previous.time {
            let fraction = (position - previous.time) / (next.time - previous.time)
            width += (next.width - previous.width) * fraction
        }
        return (width, remaining)
    }

    /// Keyframe times and widths for the points still ahead. Fractions are
    /// clamped to [0, 1] and forced non-decreasing (times and widths), so
    /// duplicate or out-of-order word timings cannot produce invalid
    /// keyTimes or a highlight that runs backwards.
    static func keyframes<S: BidirectionalCollection>(remaining: S, position: TimeInterval, currentWidth: CGFloat) -> (times: [NSNumber], widths: [CGFloat]) where S.Element == Point {
        guard let last = remaining.last else { return ([0], [currentWidth]) }
        let duration = last.time - position
        var times: [NSNumber] = [0]
        var widths: [CGFloat] = [currentWidth]
        for point in remaining {
            let fraction = duration > 0 ? min(1, max(0, (point.time - position) / duration)) : 1
            let width = max(point.width, widths.last ?? point.width)
            if fraction <= (times.last?.doubleValue ?? 0) {
                widths[widths.count - 1] = width
            } else {
                times.append(NSNumber(value: fraction))
                widths.append(width)
            }
        }
        return (times, widths)
    }

    private func animate(
        _ layer: CALayer,
        keyPath: String,
        times: [NSNumber],
        values: [CGFloat],
        duration: TimeInterval,
        beginTime: CFTimeInterval
    ) {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.keyTimes = times
        animation.values = values.map { NSNumber(value: Double($0)) }
        animation.duration = duration
        animation.calculationMode = .linear
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        // Start on the media clock the sung width was computed from, so
        // the first presented frame is the current width, not a frame
        // late. Hold the final value on completion instead of falling
        // back to the model value; the next layout resets the model.
        animation.beginTime = beginTime
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        layer.add(animation, forKey: keyPath)
    }

    private func position(at now: CFTimeInterval) -> TimeInterval {
        basePosition + (playing ? max(0, now - sampledAt) : 0)
    }
}
