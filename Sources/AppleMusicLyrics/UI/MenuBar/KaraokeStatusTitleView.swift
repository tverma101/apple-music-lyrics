import AppKit
import QuartzCore

/// Uses Core Animation for the highlight and horizontal scroll between playback samples.
final class KaraokeStatusTitleView: NSView {
    private struct TimedGlyph {
        let start: TimeInterval
        let end: TimeInterval
        let offset: CGFloat
        let width: CGFloat
    }

    private struct Segment {
        let range: NSRange
        let start: TimeInterval
        let end: TimeInterval
        let offset: CGFloat
        let width: CGFloat
        let glyphs: [TimedGlyph]
    }

    /// All layers belonging to one rendered lyric line.
    private struct LineLayers {
        let container: CALayer
        let upcoming: CATextLayer
        let sung: CATextLayer
        let mask: CALayer
    }

    private static let lineTransitionDuration: CFTimeInterval = 0.33

    private let font = NSFont.menuBarFont(ofSize: 13)
    private var displayText = ""
    private var segments: [Segment] = []
    private var prefixLength = 0
    private var prefixWidth: CGFloat = 0
    private var textSize = CGSize.zero
    private var basePosition: TimeInterval = 0
    private var sampledAt: CFTimeInterval = 0
    private var isPlaying = false
    private var displayedLine: LyricLine?
    private var displayedTrackKey: String?
    private var displayedPaused = false
    private var displayedLimit = 0
    private var laidOutSize = CGSize.zero
    private var current: LineLayers?
    private var retired: CALayer?
    private var fadePurgeTimer: Timer?
    private var activeColor = AppPreferences.menuBarLyricsActiveColor
    private var inactiveColor = AppPreferences.menuBarLyricsInactiveColor

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    deinit {
        fadePurgeTimer?.invalidate()
        removeAllLineLayers()
    }

    private var displayScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }

    // MARK: Public API

    func update(line: LyricLine, track: TrackInfo, limit: Int) -> String {
        let now = CACurrentMediaTime()
        let estimated = interpolatedPosition(at: now)
        let playing = track.state == .playing
        let paused = track.state == .paused
        let trackKey = track.identityKey
        let lineChanged = displayedTrackKey != trackKey || displayedLine != line
        let textChanged = lineChanged || displayedPaused != paused || displayedLimit != limit
        if lineChanged {
            let fade = current != nil && displayedTrackKey == trackKey
                && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            retireCurrentLine(fade: fade)
            let incoming = makeLineLayers()
            current = incoming
            if fade {
                let animation = CABasicAnimation(keyPath: "opacity")
                animation.fromValue = 0
                animation.toValue = 1
                animation.duration = Self.lineTransitionDuration
                incoming.container.add(animation, forKey: "fadeIn")
            }
        }
        let error = track.position - estimated
        let clockChanged = isPlaying != playing || abs(error) > (playing ? 0.12 : 0)
        if clockChanged || lineChanged {
            basePosition = track.position
            sampledAt = now
        }
        isPlaying = playing

        if textChanged {
            displayedLine = line
            displayedTrackKey = trackKey
            displayedPaused = paused
            displayedLimit = limit
            rebuildDisplay(line: line, paused: paused, limit: limit)
        }
        if clockChanged || textChanged || laidOutSize != bounds.size {
            layoutLine(at: now)
        }
        return displayText
    }

    override func layout() {
        super.layout()
        if laidOutSize != bounds.size { layoutLine(at: CACurrentMediaTime()) }
    }

    func deactivate() {
        fadePurgeTimer?.invalidate()
        fadePurgeTimer = nil
        removeAllLineLayers()
        displayedLine = nil
        displayedTrackKey = nil
        displayText = ""
        segments = []
        prefixLength = 0
        prefixWidth = 0
        textSize = .zero
    }

    func reloadColors() {
        activeColor = AppPreferences.menuBarLyricsActiveColor
        inactiveColor = AppPreferences.menuBarLyricsInactiveColor
        guard let current else { return }
        let upcoming = makeAttributedString(for: displayText, color: inactiveColor)
        let sung = makeAttributedString(for: displayText, color: activeColor)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        current.upcoming.string = upcoming
        current.sung.string = sung
        CATransaction.commit()
    }

    // MARK: Layer construction

    private func makeLineLayers() -> LineLayers {
        let noActions = [
            "bounds": NSNull(),
            "position": NSNull(),
            "frame": NSNull(),
            "opacity": NSNull(),
            "string": NSNull(),
        ]
        let scale = displayScale

        let container = CALayer()
        container.anchorPoint = CGPoint(x: 0, y: 0)
        container.isHidden = false
        container.opacity = 1
        container.contentsScale = scale
        container.actions = noActions

        let upcoming = CATextLayer()
        upcoming.anchorPoint = CGPoint(x: 0, y: 0)
        upcoming.isWrapped = false
        upcoming.truncationMode = .none
        upcoming.alignmentMode = .left
        upcoming.contentsScale = scale
        upcoming.backgroundColor = NSColor.clear.cgColor
        upcoming.actions = noActions

        let sung = CATextLayer()
        sung.anchorPoint = CGPoint(x: 0, y: 0)
        sung.isWrapped = false
        sung.truncationMode = .none
        sung.alignmentMode = .left
        sung.contentsScale = scale
        sung.backgroundColor = NSColor.clear.cgColor
        sung.actions = noActions

        let mask = CALayer()
        mask.anchorPoint = CGPoint(x: 0, y: 0.5)
        mask.backgroundColor = NSColor.black.cgColor
        mask.contentsScale = scale
        mask.actions = noActions
        sung.mask = mask

        container.addSublayer(upcoming)
        container.addSublayer(sung)
        layer?.addSublayer(container)
        return LineLayers(
            container: container,
            upcoming: upcoming,
            sung: sung,
            mask: mask
        )
    }

    private func retireCurrentLine(fade: Bool) {
        guard let current else { return }
        self.current = nil
        fadePurgeTimer?.invalidate()
        fadePurgeTimer = nil
        retired?.removeFromSuperlayer()
        retired = nil
        guard fade else {
            current.container.removeFromSuperlayer()
            return
        }

        let opacity = current.container.presentation()?.opacity ?? current.container.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        current.container.opacity = 0
        CATransaction.commit()
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = opacity
        animation.toValue = 0
        animation.duration = Self.lineTransitionDuration
        current.container.add(animation, forKey: "fadeOut")

        retired = current.container
        let timer = Timer(timeInterval: Self.lineTransitionDuration, repeats: false) { [weak self] _ in
            self?.retired?.removeFromSuperlayer()
            self?.retired = nil
            self?.fadePurgeTimer = nil
        }
        fadePurgeTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func removeAllLineLayers() {
        current?.container.removeFromSuperlayer()
        current = nil
        retired?.removeFromSuperlayer()
        retired = nil
    }

    // MARK: Layout and animation

    private func layoutLine(at now: CFTimeInterval) {
        guard let current else { return }
        laidOutSize = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let position = interpolatedPosition(at: now)
        let height = textSize.height
        let width = textSize.width
        let padding: CGFloat = 7
        let y = floor((bounds.height - height) / 2)
        let scrollable = width > bounds.width - padding * 2

        // Sung fraction of the line at `position`; piecewise linear between
        // glyph boundaries, which is exactly what the keyframes sample.
        let lineEnd = segments.reduce(position) { max($0, $1.end) }
        let sungNow = Self.sungWidth(
            segments: segments, prefixLength: prefixLength, prefixWidth: prefixWidth, position: position
        )

        current.container.removeAllAnimations()
        current.mask.removeAllAnimations()

        let duration = lineEnd - position
        if isPlaying, duration > 0.001 {
            let times = keyframeTimes(position: position, end: lineEnd)
            let yOrigin = y
            if scrollable {
                let xValues = times.map {
                    horizontalOrigin(textWidth: width, position: $0, segments: segments, prefixWidth: prefixWidth)
                }
                addKeyframes(
                    to: current.container,
                    keyPath: "position.x",
                    times: times,
                    values: xValues,
                    duration: duration
                )
                current.container.position = CGPoint(x: xValues.last ?? 0, y: yOrigin)
            } else {
                current.container.position = CGPoint(x: floor((bounds.width - width) / 2), y: yOrigin)
            }
            let widthValues = times.map {
                Self.sungWidth(
                    segments: segments,
                    prefixLength: prefixLength,
                    prefixWidth: prefixWidth,
                    position: $0
                )
            }
            addKeyframes(
                to: current.mask,
                keyPath: "bounds.size.width",
                times: times,
                values: widthValues,
                duration: duration
            )
            current.mask.bounds = CGRect(x: 0, y: 0, width: widthValues.last ?? sungNow, height: height)
            current.mask.position = CGPoint(x: 0, y: height / 2)
        } else {
            let originX: CGFloat
            if scrollable {
                originX = horizontalOrigin(
                    textWidth: width,
                    position: position,
                    segments: segments,
                    prefixWidth: prefixWidth
                )
            } else {
                originX = floor((bounds.width - width) / 2)
            }
            current.container.position = CGPoint(x: originX, y: y)
            current.mask.bounds = CGRect(x: 0, y: 0, width: sungNow, height: height)
            current.mask.position = CGPoint(x: 0, y: height / 2)
        }
    }

    /// Sample times that capture every change in the piecewise-linear curves
    /// the sung width and scroll position follow.
    private func keyframeTimes(position: TimeInterval, end: TimeInterval) -> [TimeInterval] {
        var times: [TimeInterval] = [position]
        for segment in segments {
            for candidate in [segment.start, segment.end] {
                if candidate > position, candidate < end { times.append(candidate) }
            }
            for glyph in segment.glyphs {
                if glyph.start > position, glyph.start < end { times.append(glyph.start) }
                if glyph.end > position, glyph.end < end { times.append(glyph.end) }
            }
        }
        times.sort()
        var deduped: [TimeInterval] = []
        for time in times where time > (deduped.last ?? -.infinity) + 0.001 {
            deduped.append(time)
        }
        deduped.append(end)
        return deduped
    }

    private func addKeyframes(
        to layer: CALayer,
        keyPath: String,
        times: [TimeInterval],
        values: [CGFloat],
        duration: CFTimeInterval
    ) {
        guard times.count == values.count, times.count >= 2, duration > 0 else { return }
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = values.map { NSNumber(value: Double($0)) }
        animation.keyTimes = times.map { NSNumber(value: ($0 - times[0]) / duration) }
        animation.calculationMode = .linear
        animation.duration = duration
        layer.add(animation, forKey: keyPath)
    }

    /// Width of the already-sung part of a line at `position`.
    private static func sungWidth(
        segments: [Segment],
        prefixLength: Int,
        prefixWidth: CGFloat,
        position: TimeInterval
    ) -> CGFloat {
        var width: CGFloat = prefixLength > 0 ? prefixWidth : 0
        for segment in segments {
            guard position > segment.start else { break }
            if segment.glyphs.isEmpty {
                let fraction = min(1, (position - segment.start) / max(0.01, segment.end - segment.start))
                width = max(width, segment.offset + segment.width * CGFloat(fraction))
                continue
            }
            for glyph in segment.glyphs {
                guard position > glyph.start else { break }
                let fraction = min(1, (position - glyph.start) / max(0.01, glyph.end - glyph.start))
                width = max(width, glyph.offset + glyph.width * CGFloat(fraction))
            }
        }
        return width
    }

    private func horizontalOrigin(
        textWidth: CGFloat,
        position: TimeInterval,
        segments: [Segment],
        prefixWidth: CGFloat
    ) -> CGFloat {
        let padding: CGFloat = 7
        guard textWidth > bounds.width - padding * 2 else {
            return floor((bounds.width - textWidth) / 2)
        }

        var cursor = prefixWidth
        for segment in segments {
            if position < segment.start {
                cursor = segment.offset
                break
            }
            if position < segment.end {
                let fraction = (position - segment.start) / max(0.01, segment.end - segment.start)
                cursor = segment.offset + segment.width * fraction
                break
            }
            cursor = segment.offset + segment.width
        }

        let desired = bounds.width * 0.56 - cursor
        let minimum = bounds.width - padding - textWidth
        return floor(min(padding, max(minimum, desired)))
    }

    private func interpolatedPosition(at now: CFTimeInterval) -> TimeInterval {
        basePosition + (isPlaying ? max(0, now - sampledAt) : 0)
    }

    // MARK: Display text and segments

    private func rebuildDisplay(line: LyricLine, paused: Bool, limit: Int) {
        let prefix = paused ? "⏸ " : ""
        let result = NSMutableString(string: prefix)
        var rebuilt: [Segment] = []
        var remaining = max(1, limit - prefix.count)
        var truncated = false

        for word in line.words {
            guard remaining > 0 else {
                truncated = true
                break
            }
            let characters = Array(word.text)
            let take = min(remaining, characters.count)
            let text = String(characters.prefix(take))
            let location = result.length
            result.append(text)
            let consumedFraction = characters.isEmpty ? 1 : Double(take) / Double(characters.count)
            rebuilt.append(
                Segment(
                    range: NSRange(location: location, length: (text as NSString).length),
                    start: word.start,
                    end: word.start + (word.end - word.start) * consumedFraction,
                    offset: 0,
                    width: 0,
                    glyphs: []
                )
            )
            remaining -= take
            if take < characters.count {
                truncated = true
                break
            }
        }

        if line.words.isEmpty {
            let characters = Array(line.text)
            let take = min(remaining, characters.count)
            result.append(String(characters.prefix(take)))
            truncated = take < characters.count
        }
        if truncated, result.length > 0 {
            let lastRange = result.rangeOfComposedCharacterSequence(at: result.length - 1)
            result.replaceCharacters(in: lastRange, with: "…")
            rebuilt = rebuilt.compactMap { segment in
                guard segment.range.location <= lastRange.location else { return nil }
                guard NSMaxRange(segment.range) > lastRange.location else { return segment }
                return Segment(
                    range: NSRange(location: segment.range.location, length: result.length - segment.range.location),
                    start: segment.start, end: segment.end, offset: 0, width: 0, glyphs: []
                )
            }
        }

        displayText = result as String
        let metrics = NSAttributedString(
            string: displayText,
            attributes: [.font: font]
        )
        segments = rebuilt.map { segment in
            let prefixRange = NSRange(location: 0, length: segment.range.location)
            let offset = metrics.attributedSubstring(from: prefixRange).size().width
            let width = metrics.attributedSubstring(from: segment.range).size().width
            return Segment(
                range: segment.range,
                start: segment.start,
                end: segment.end,
                offset: offset,
                width: width,
                glyphs: timedGlyphs(
                    in: segment.range,
                    metrics: metrics,
                    start: segment.start,
                    end: segment.end,
                    totalWidth: width
                )
            )
        }
        prefixLength = (prefix as NSString).length
        prefixWidth = prefixLength > 0
            ? metrics.attributedSubstring(
                from: NSRange(location: 0, length: prefixLength)
            ).size().width
            : 0

        textSize = metrics.size()
        if let current {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            current.upcoming.string = makeAttributedString(for: displayText, color: inactiveColor)
            current.sung.string = makeAttributedString(for: displayText, color: activeColor)
            current.upcoming.frame = CGRect(x: 0, y: 0, width: textSize.width, height: textSize.height)
            current.sung.frame = current.upcoming.frame
            current.mask.bounds = CGRect(x: 0, y: 0, width: 0, height: textSize.height)
            current.mask.position = CGPoint(x: 0, y: textSize.height / 2)
            current.container.bounds = CGRect(x: 0, y: 0, width: textSize.width, height: textSize.height)
            CATransaction.commit()
        }
    }

    private func makeAttributedString(for text: String, color: NSColor) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byClipping
        return NSAttributedString(
            string: text,
            attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        )
    }

    private func timedGlyphs(
        in range: NSRange,
        metrics: NSAttributedString,
        start: TimeInterval,
        end: TimeInterval,
        totalWidth: CGFloat
    ) -> [TimedGlyph] {
        guard totalWidth > 0,
              let stringRange = Range(range, in: displayText) else { return [] }

        var ranges: [NSRange] = []
        displayText.enumerateSubstrings(
            in: stringRange,
            options: .byComposedCharacterSequences
        ) { _, substringRange, _, _ in
            ranges.append(NSRange(substringRange, in: self.displayText))
        }

        let duration = max(0.01, end - start)
        var consumedWidth: CGFloat = 0
        return ranges.compactMap { glyphRange in
            let width = metrics.attributedSubstring(from: glyphRange).size().width
            guard width > 0 else { return nil }
            let prefixRange = NSRange(location: 0, length: glyphRange.location)
            let offset = metrics.attributedSubstring(from: prefixRange).size().width
            let glyphStart = start + duration * TimeInterval(consumedWidth / totalWidth)
            consumedWidth += width
            let glyphEnd = start + duration * TimeInterval(consumedWidth / totalWidth)
            return TimedGlyph(
                start: glyphStart,
                end: glyphEnd,
                offset: offset,
                width: width
            )
        }
    }
}
