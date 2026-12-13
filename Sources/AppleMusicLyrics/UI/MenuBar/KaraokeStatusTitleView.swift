import AppKit
import CoreText
import QuartzCore

/// Shapes the complete line once and lets Core Animation scroll and highlight it.
final class KaraokeStatusTitleView: NSView {
    private struct Point {
        let time: TimeInterval
        let width: CGFloat
    }

    private struct Layout {
        let text: String
        let size: CGSize
        let rightToLeft: Bool
        let points: [Point]
    }

    private static let padding: CGFloat = 7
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
        let clockChanged = playing != isPlaying || abs(track.position - position(at: now)) > (isPlaying ? 0.12 : 0)

        if clockChanged || lineChanged {
            basePosition = track.position
            sampledAt = now
        }
        playing = isPlaying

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
        let startWidth = rtl ? 0 : max(0, firstOffset)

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
        let padding = Self.padding
        let rtl = layoutInfo.rightToLeft
        let availableWidth = max(0, bounds.width - padding * 2)
        let fitScale = min(1, availableWidth / max(1, size.width))
        let scale = fitScale >= 0.77 ? fitScale : 1
        let scaledWidth = size.width * scale
        let overflow = fitScale >= 0.77 ? 0 : max(0, scaledWidth - availableWidth)
        let clips = overflow > 0
        let scrolls = clips && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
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
        if clips || highlights, let first = remaining.first {
            var previous = first
            while let point = remaining.first, point.time <= position {
                previous = point
                remaining = remaining.dropFirst()
            }
            currentWidth = previous.width
            if let next = remaining.first, position > previous.time, next.time > previous.time {
                let fraction = (position - previous.time) / (next.time - previous.time)
                currentWidth += (next.width - previous.width) * fraction
            }
        }
        let last = remaining.last
        let animates = playing && (scrolls || highlights) && last.map {
            $0.time > position + 0.001 && $0.width > currentWidth
        } == true
        let width = animates ? last?.width ?? currentWidth : currentWidth
        let scrollWidth = scrolls ? width : (playing ? 0 : currentWidth)
        strip.position = CGPoint(x: scrollOrigin(scrollWidth), y: floor((bounds.height - size.height * scale) / 2))

        if highlights {
            mask.anchorPoint = CGPoint(x: rtl ? 1 : 0, y: 0.5)
            mask.position = CGPoint(x: rtl ? size.width : 0, y: size.height / 2)
            mask.bounds = CGRect(x: 0, y: 0, width: width, height: size.height)
        }
        guard animates, let last else { return }

        let duration = last.time - position
        var times: [NSNumber] = [0]
        var widths: [CGFloat] = [currentWidth]
        for point in remaining {
            let fraction = (point.time - position) / duration
            if fraction == times.last?.doubleValue {
                widths[widths.count - 1] = point.width
            } else {
                times.append(NSNumber(value: fraction))
                widths.append(point.width)
            }
        }
        if scrolls {
            animate(strip, keyPath: "position.x", times: times, values: widths.map(scrollOrigin), duration: duration)
        }
        if highlights {
            animate(mask, keyPath: "bounds.size.width", times: times, values: widths, duration: duration)
        }
    }

    private func animate(
        _ layer: CALayer,
        keyPath: String,
        times: [NSNumber],
        values: [CGFloat],
        duration: TimeInterval
    ) {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.keyTimes = times
        animation.values = values.map { NSNumber(value: Double($0)) }
        animation.duration = duration
        layer.add(animation, forKey: keyPath)
    }

    private func position(at now: CFTimeInterval) -> TimeInterval {
        basePosition + (playing ? max(0, now - sampledAt) : 0)
    }
}
