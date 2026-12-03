import AppKit
import QuartzCore

// MARK: - Lyrics canvas

final class LyricsCanvasView: NSView {
    private struct PendingLyricClick {
        let lineIndex: Int
        let screenLocation: NSPoint
    }

    private enum AnimationSpec {
        static let lineStateDuration: CFTimeInterval = 0.33
        static let lineSpringMass: CGFloat = 1
        static let lineSpringStiffness: CGFloat = 140
        static let lineSpringDamping: CGFloat = 24
        static let lineScrollHeadstart: TimeInterval = 0.5
        static let manualScrollFollowDelay: TimeInterval = 3
        static let lineTapProgressFreezeDuration: TimeInterval = 0.55
        static let featherWidth: CGFloat = 10
        static let animationHeadstart: TimeInterval = 0
        static let clickDragThreshold: CGFloat = 5
    }

    private var layoutSize: NSSize {
        guard isLiveResizing else { return bounds.size }
        return NSSize(
            width: max(1, (bounds.width / 12).rounded() * 12),
            height: max(1, (bounds.height / 10).rounded() * 10)
        )
    }

    private var typographyScale: CGFloat {
        let widthScale = layoutSize.width / 460
        let heightScale = layoutSize.height / 315
        var scale = min(widthScale, heightScale)
        if displayMode == .immersive {
            let aspectRatio = layoutSize.height / max(1, layoutSize.width)
            let tallWindowBoost = min(1.14, max(1, 1 + (aspectRatio - 1.6) * 0.10))
            scale = min(widthScale * 1.12, scale * tallWindowBoost)
        }
        return min(2.2, max(0.85, scale))
    }

    private var horizontalInset: CGFloat {
        min(64, max(20, layoutSize.width * 0.055))
    }

    private var contentOriginX: CGFloat {
        (bounds.width - layoutSize.width) / 2 + horizontalInset
    }

    private var contentWidth: CGFloat {
        max(80, layoutSize.width - horizontalInset * 2)
    }

    private var activeFont: NSFont {
        .systemFont(ofSize: 19 * typographyScale, weight: .semibold)
    }

    // The lyric container flips its sublayer geometry, so the content-space
    // ratio is the inverse of the desired visual position.
    private var scrollFocusRatio: CGFloat {
        displayMode == .desktop ? 0.55 : 0.56
    }

    private var visibleLineRadius: Int {
        guard displayMode == .immersive else { return 1 }
        let averageHeight: CGFloat
        if lineHeights.isEmpty {
            averageHeight = 39 * typographyScale
        } else {
            averageHeight = lineHeights.reduce(0, +) / CGFloat(lineHeights.count)
                + 5 * typographyScale
        }
        let rowsNeeded = Int(ceil(bounds.height * 0.62 / max(1, averageHeight))) + 1
        return min(18, max(5, rowsNeeded))
    }

    private var lines: [LyricLine] = []
    private var activeIndex: Int?
    private var message: String?
    private var plainText: String?

    private var lineCenters: [CGFloat] = []
    private var lineHeights: [CGFloat] = []
    private var geometryWidth: CGFloat = 0
    private var geometryScale: CGFloat = 0
    private var geometryLinesVersion = -1
    private var linesVersion = 0

    private lazy var displayLink = DisplayLinkDriver { [weak self] in
        self?.updateLayerPresentation()
    }
    private var isLiveResizing = false
    private var liveResizeBaseSize: NSSize = .zero
    private var liveResizeBaseTypographyScale: CGFloat = 1
    private var isWindowMoving = false
    private var isWindowVisible = false
    private(set) var displayMode: FloatingLyricsMode = .immersive
    private var showsTranslation = true
    private var showsTransliteration = true
    private var hoveredLineIndex: Int?
    private var pointerInside = false
    private var browsingIndex: Int?
    private var isManualScrolling = false
    private var autoFollowResumeDeadline: CFTimeInterval = 0
    private var manualScrollEndWorkItem: DispatchWorkItem?
    private var frozenPosition: TimeInterval?
    private var frozenPositionDeadline: CFTimeInterval = 0
    private var pendingLyricClick: PendingLyricClick?

    var onSeek: ((TimeInterval) -> Void)?

    private var basePosition: TimeInterval = 0
    private var sampledAt = CACurrentMediaTime()
    private var isPlaying = false

    private let edgeMask = CAGradientLayer()
    private let lyricsLayer = NoImplicitAnimationLayer()
    private var karaokeLayers: [KaraokeLineLayer] = []
    private var visualActiveIndex: Int?
    private var visualScrollIndex: Int?
    private var isScrollStateInitialized = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    deinit {
        manualScrollEndWorkItem?.cancel()
        displayLink.stop()
    }

    override var isFlipped: Bool { true }

    private func setup() {
        wantsLayer = true
        lyricsLayer.isGeometryFlipped = true
        layer?.addSublayer(lyricsLayer)
        edgeMask.colors = [
            NSColor.clear.cgColor,
            NSColor.black.cgColor,
            NSColor.black.cgColor,
            NSColor.clear.cgColor
        ]
        edgeMask.locations = [0, 0.12, 0.88, 1]
        edgeMask.startPoint = CGPoint(x: 0.5, y: 0)
        edgeMask.endPoint = CGPoint(x: 0.5, y: 1)
        layer?.mask = edgeMask
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    func setDisplayMode(_ mode: FloatingLyricsMode) {
        guard displayMode != mode else { return }
        displayMode = mode
        updateLayerPresentation(animateLineChange: false)
    }

    func setSupplementaryLyrics(showTranslation: Bool, showTransliteration: Bool) {
        guard showsTranslation != showTranslation
                || showsTransliteration != showTransliteration else { return }
        showsTranslation = showTranslation
        showsTransliteration = showTransliteration
        invalidateGeometry()
    }

    func setPointerInside(_ inside: Bool) {
        pointerInside = inside
        if !inside { updateHoveredLine(nil) }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edgeMask.frame = bounds
        if isLiveResizing {
            applyLiveResizeTransform()
        } else {
            resetLyricsLayerGeometry()
        }
        CATransaction.commit()
        if !isLiveResizing
            && (
                abs(geometryWidth - layoutSize.width) > 0.5
                    || abs(geometryScale - typographyScale) > 0.01
            ) {
            // AppKit forbids recursively rebuilding TextKit content from layout().
            // The next playback update or resize delegate callback performs it.
            geometryWidth = 0
            geometryScale = 0
        }
    }

    func setLyrics(_ document: LyricsDocument, track: TrackInfo) {
        let changed = document.lines != lines
        lines = document.lines
        message = nil
        plainText = nil
        updateClock(track)
        activeIndex = document.lineIndex(at: track.position)
        if changed {
            linesVersion += 1
            invalidateGeometry()
        }
        rebuildLayersIfNeeded()
        updateLayerPresentation(animateLineChange: false)
        updateTimerState()
        needsDisplay = true
    }

    func update(track: TrackInfo, lyrics: LyricsDocument) {
        if lyrics.lines != lines {
            setLyrics(lyrics, track: track)
            return
        }
        updateClock(track)
        rebuildLayersIfNeeded()
        updateLayerPresentation()
        updateTimerState()
    }

    func clear() {
        lines = []
        message = nil
        plainText = nil
        stopTimer()
        clearKaraokeLayers()
        needsDisplay = true
    }

    func showMessage(_ text: String) {
        lines = []
        plainText = nil
        message = text
        stopTimer()
        clearKaraokeLayers()
        needsDisplay = true
    }

    func showPlainText(_ text: String) {
        lines = []
        message = nil
        plainText = text
        stopTimer()
        clearKaraokeLayers()
        needsDisplay = true
    }

    func invalidateGeometry() {
        geometryWidth = 0
        geometryScale = 0
        if !isLiveResizing {
            rebuildLayersIfNeeded()
            updateLayerPresentation(animateLineChange: false)
        }
        needsDisplay = true
    }

    func beginLiveResize() {
        guard !isLiveResizing else { return }
        pendingLyricClick = nil
        liveResizeBaseSize = bounds.size
        liveResizeBaseTypographyScale = typographyScale
        isLiveResizing = true
        updateLiveResize()
        updateTimerState()
    }

    func updateLiveResize() {
        guard isLiveResizing else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edgeMask.frame = bounds
        applyLiveResizeTransform()
        CATransaction.commit()
    }

    func endLiveResize() {
        guard isLiveResizing else { return }
        isLiveResizing = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        resetLyricsLayerGeometry()
        CATransaction.commit()
        liveResizeBaseSize = .zero
        invalidateGeometry()
        updateTimerState()
    }

    private func applyLiveResizeTransform() {
        guard liveResizeBaseSize.width > 0,
              liveResizeBaseSize.height > 0 else { return }
        let widthScale = bounds.width / 460
        let heightScale = bounds.height / 315
        let targetTypographyScale = min(2.2, max(0.85, min(widthScale, heightScale)))
        let scale = targetTypographyScale / max(0.01, liveResizeBaseTypographyScale)
        lyricsLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        lyricsLayer.transform = CATransform3DMakeScale(scale, scale, 1)
    }

    private func resetLyricsLayerGeometry() {
        lyricsLayer.transform = CATransform3DIdentity
        var layerBounds = lyricsLayer.bounds
        layerBounds.size = bounds.size
        lyricsLayer.bounds = layerBounds
        lyricsLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    func beginWindowMove() {
        guard !isWindowMoving else { return }
        pendingLyricClick = nil
        isWindowMoving = true
        stopTimer()
    }

    func endWindowMove() {
        guard isWindowMoving else { return }
        isWindowMoving = false
        updateTimerState()
    }

    func setWindowVisible(_ visible: Bool) {
        isWindowVisible = visible
        updateTimerState()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        // This view is transparent and layer-backed. Clear retained pixels so
        // a previously sung line cannot keep the next line fully highlighted.
        NSColor.clear.setFill()
        dirtyRect.fill(using: .copy)

        if let message {
            drawMessage(message)
            return
        }
        if let plainText {
            drawPlainText(plainText)
            return
        }
        // Synced lyrics are persistent sublayers and never redraw through AppKit.
    }

    private func rebuildLayersIfNeeded() {
        let scale = typographyScale
        guard abs(geometryWidth - layoutSize.width) > 0.5
                || abs(geometryScale - scale) > 0.01
                || geometryLinesVersion != linesVersion else { return }

        geometryWidth = layoutSize.width
        geometryScale = scale
        geometryLinesVersion = linesVersion
        let width = contentWidth
        var cursor: CGFloat = 0
        lineCenters = []
        lineHeights = []
        clearKaraokeLayers()

        for (index, line) in lines.enumerated() {
            let fallbackEnd = index + 1 < lines.count
                ? max(line.time + 0.01, lines[index + 1].time)
                : max(line.time + 2, line.endTime)
            let lineLayer = KaraokeLineLayer(
                line: line,
                fallbackEnd: fallbackEnd,
                font: activeFont,
                supplementaryText: supplementaryText(for: line),
                width: width,
                contentsScale: window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2,
                featherWidth: AnimationSpec.featherWidth * scale
            )
            let height = max(34 * scale, lineLayer.textHeight + 12 * scale)
            lineHeights.append(height)
            lineCenters.append(cursor + height / 2)
            lineLayer.bounds = CGRect(x: 0, y: 0, width: width, height: lineLayer.textHeight)
            lineLayer.position = CGPoint(
                x: contentOriginX + width / 2,
                y: cursor + height / 2
            )
            lineLayer.isHidden = true
            lyricsLayer.addSublayer(lineLayer)
            karaokeLayers.append(lineLayer)
            cursor += height + 5 * scale
        }
        let contentHeight = max(0, cursor - 5 * scale)
        for index in karaokeLayers.indices {
            let mirroredCenter = contentHeight - lineCenters[index]
            lineCenters[index] = mirroredCenter
            karaokeLayers[index].position.y = mirroredCenter
        }
        lyricsLayer.isHidden = lines.isEmpty
    }

    private func drawMessage(_ text: String) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attributed = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(
                    ofSize: min(22, 14 * typographyScale),
                    weight: .medium
                ),
                .foregroundColor: NSColor.secondaryLabelColor.withAlphaComponent(0.72),
                .paragraphStyle: paragraph
            ]
        )
        let width = contentWidth
        let height = attributed.boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height
        attributed.draw(
            with: NSRect(
                x: contentOriginX,
                y: (bounds.height - height) / 2,
                width: width,
                height: height
            ),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
    }

    private func drawPlainText(_ text: String) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .left
        paragraph.lineSpacing = 5
        let attributed = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(
                    ofSize: min(24, 14 * typographyScale),
                    weight: .regular
                ),
                .foregroundColor: NSColor.labelColor.withAlphaComponent(0.72),
                .paragraphStyle: paragraph
            ]
        )
        attributed.draw(
            with: NSRect(
                x: contentOriginX,
                y: 20 * min(1.6, typographyScale),
                width: contentWidth,
                height: max(0, bounds.height - 40 * min(1.6, typographyScale))
            ),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
    }

    private func updateClock(_ track: TrackInfo) {
        let now = CACurrentMediaTime()
        if let frozenPosition,
           abs(track.position - frozenPosition) < 0.8 {
            self.frozenPosition = nil
            frozenPositionDeadline = 0
        }
        let estimated = interpolatedPosition(at: now)
        let error = track.position - estimated
        if isPlaying, abs(error) < 0.75 {
            basePosition = estimated + error * 0.06
        } else {
            basePosition = track.position
        }
        sampledAt = now
        isPlaying = track.state == .playing
    }

    private func interpolatedPosition(at now: CFTimeInterval) -> TimeInterval {
        if let frozenPosition, now < frozenPositionDeadline {
            return frozenPosition
        }
        return basePosition + (isPlaying ? max(0, now - sampledAt) : 0)
    }

    private func lineIndex(at position: TimeInterval) -> Int? {
        guard !lines.isEmpty else { return nil }
        var lowerBound = 0
        var upperBound = lines.count - 1
        var result: Int?

        while lowerBound <= upperBound {
            let index = (lowerBound + upperBound) / 2
            if lines[index].time <= position {
                result = index
                lowerBound = index + 1
            } else {
                upperBound = index - 1
            }
        }
        return result
    }

    private func updateLayerPresentation(animateLineChange: Bool = true) {
        guard !lines.isEmpty else { return }
        if !isLiveResizing {
            rebuildLayersIfNeeded()
        }

        let frameTime = CACurrentMediaTime()
        let position = interpolatedPosition(at: frameTime)
        let resolvedIndex: Int
        if let index = lineIndex(at: position) {
            resolvedIndex = index
        } else {
            resolvedIndex = 0
        }
        let lineChanged = activeIndex != resolvedIndex
        let previousIndex = activeIndex
        activeIndex = resolvedIndex
        guard resolvedIndex < karaokeLayers.count else { return }
        var needsLineStateUpdate = lineChanged || visualActiveIndex != resolvedIndex
        let anticipatedIndex = lineIndex(
            at: position + AnimationSpec.lineScrollHeadstart
        ) ?? resolvedIndex
        let scrollIndex = min(resolvedIndex + 1, anticipatedIndex)
        let shouldResumeAutoFollow = !isManualScrolling
            && autoFollowResumeDeadline > 0
            && frameTime >= autoFollowResumeDeadline
        if shouldResumeAutoFollow {
            autoFollowResumeDeadline = 0
            browsingIndex = nil
            visualScrollIndex = nil
            needsLineStateUpdate = true
        }
        let autoFollowSuppressed = isManualScrolling || autoFollowResumeDeadline > frameTime
        let needsScrollUpdate = visualScrollIndex != scrollIndex

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if needsLineStateUpdate || !animateLineChange {
            updateLineStates(activeIndex: resolvedIndex, animated: animateLineChange)
            if !animateLineChange
                || previousIndex == nil
                || abs((previousIndex ?? resolvedIndex) - resolvedIndex) > 1 {
                for (index, lineLayer) in karaokeLayers.enumerated() where index != resolvedIndex {
                    lineLayer.updateProgress(
                        position: position + AnimationSpec.animationHeadstart,
                        animated: animateLineChange
                    )
                }
            } else if let previousIndex, previousIndex < karaokeLayers.count {
                karaokeLayers[previousIndex].updateProgress(
                    position: position + AnimationSpec.animationHeadstart,
                    animated: animateLineChange
                )
            }
        }
        if !autoFollowSuppressed && (needsScrollUpdate || !animateLineChange) {
            visualScrollIndex = scrollIndex
            let isContinuousAdvance = previousIndex == nil
                || abs((previousIndex ?? resolvedIndex) - resolvedIndex) <= 1
            scroll(
                to: scrollIndex,
                animated: animateLineChange && isContinuousAdvance
            )
        }
        karaokeLayers[resolvedIndex].updateProgress(
            position: position + AnimationSpec.animationHeadstart,
            animated: animateLineChange
        )
        CATransaction.commit()
    }

    private func updateLineStates(activeIndex: Int, animated: Bool) {
        let previous = visualActiveIndex
        visualActiveIndex = activeIndex
        let visibilityCenter = browsingIndex ?? activeIndex
        let visibleRadius = visibleLineRadius

        for index in karaokeLayers.indices {
            let lineLayer = karaokeLayers[index]
            let viewportDistance = abs(index - visibilityCenter)
            let wasRecentlyActive = previous.map { abs(index - $0) <= 1 } ?? false
            if viewportDistance <= visibleRadius + 2 || wasRecentlyActive {
                lineLayer.prepareForDisplay()
            }
            let opacity: Float
            if index == activeIndex {
                opacity = 1
            } else {
                opacity = max(0.10, 0.68 - Float(viewportDistance) * 0.10)
            }
            lineLayer.setVisualState(
                opacity: opacity,
                scale: 1,
                hidden: displayMode == .desktop
                    ? !(index == visibilityCenter || index == visibilityCenter + 1)
                    : viewportDistance > visibleRadius,
                animated: animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                duration: AnimationSpec.lineStateDuration
            )
        }
    }

    private func scroll(to index: Int, animated: Bool) {
        let target = lineCenters[index] - bounds.height * scrollFocusRatio
        if !isScrollStateInitialized {
            isScrollStateInitialized = true
            setScrollPosition(target)
            return
        }

        guard animated,
              isPlaying,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            lyricsLayer.removeAnimation(forKey: "lineScroll")
            setScrollPosition(target)
            return
        }

        let current = lyricsLayer.presentation()?.bounds.origin.y
            ?? lyricsLayer.bounds.origin.y
        lyricsLayer.removeAnimation(forKey: "lineScroll")
        setScrollPosition(target)
        let spring = CASpringAnimation(keyPath: "bounds.origin.y")
        spring.fromValue = current
        spring.toValue = target
        spring.mass = AnimationSpec.lineSpringMass
        spring.stiffness = AnimationSpec.lineSpringStiffness
        spring.damping = AnimationSpec.lineSpringDamping
        spring.duration = spring.settlingDuration
        lyricsLayer.add(spring, forKey: "lineScroll")
    }

    private func setScrollPosition(_ position: CGFloat) {
        var newBounds = lyricsLayer.bounds
        newBounds.origin.y = position
        lyricsLayer.bounds = newBounds
    }

    private func clearKaraokeLayers() {
        karaokeLayers.forEach { $0.removeFromSuperlayer() }
        karaokeLayers = []
        visualActiveIndex = nil
        visualScrollIndex = nil
        lyricsLayer.removeAnimation(forKey: "lineScroll")
        browsingIndex = nil
        isManualScrolling = false
        pendingLyricClick = nil
        autoFollowResumeDeadline = 0
        manualScrollEndWorkItem?.cancel()
        manualScrollEndWorkItem = nil
        isScrollStateInitialized = false
        lyricsLayer.isHidden = true
    }

    private func supplementaryText(for line: LyricLine) -> String? {
        var values: [String] = []
        if showsTransliteration,
           let transliteration = line.transliteration,
           !transliteration.isEmpty {
            values.append(transliteration)
        }
        if showsTranslation,
           let translation = line.translation,
           !translation.isEmpty {
            values.append(translation)
        }
        return values.isEmpty ? nil : values.joined(separator: "\n")
    }

    override func scrollWheel(with event: NSEvent) {
        pendingLyricClick = nil
        guard !lines.isEmpty,
              !isLiveResizing else {
            super.scrollWheel(with: event)
            return
        }

        let current = lyricsLayer.presentation()?.bounds.origin.y
            ?? lyricsLayer.bounds.origin.y
        lyricsLayer.removeAnimation(forKey: "lineScroll")
        let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        let proposed = current + event.scrollingDeltaY * multiplier
        let targets = lineCenters.map { $0 - bounds.height * scrollFocusRatio }
        guard let minimum = targets.min(), let maximum = targets.max() else { return }
        let position = min(maximum, max(minimum, proposed))

        isScrollStateInitialized = true
        isManualScrolling = true
        autoFollowResumeDeadline = CACurrentMediaTime()
            + AnimationSpec.manualScrollFollowDelay
        setScrollPosition(position)
        browsingIndex = nearestLineIndex(toScrollPosition: position)
        visualScrollIndex = nil
        updateHoveredLine(nil)
        if let activeIndex {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            updateLineStates(activeIndex: activeIndex, animated: false)
            CATransaction.commit()
        }

        manualScrollEndWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.finishManualScroll()
        }
        manualScrollEndWorkItem = workItem
        let delay: TimeInterval = event.momentumPhase == .ended ? 0.04 : 0.16
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func finishManualScroll() {
        manualScrollEndWorkItem = nil
        guard isManualScrolling else { return }
        isManualScrolling = false
        let visiblePosition = lyricsLayer.presentation()?.bounds.origin.y
            ?? lyricsLayer.bounds.origin.y
        guard let index = nearestLineIndex(toScrollPosition: visiblePosition) else { return }
        browsingIndex = index
        autoFollowResumeDeadline = CACurrentMediaTime()
            + AnimationSpec.manualScrollFollowDelay
        scroll(to: index, animated: true)
        if let activeIndex {
            updateLineStates(activeIndex: activeIndex, animated: true)
        }
    }

    private func nearestLineIndex(toScrollPosition position: CGFloat) -> Int? {
        guard !lineCenters.isEmpty else { return nil }
        let contentFocus = position + bounds.height * scrollFocusRatio
        return lineCenters.indices.min {
            abs(lineCenters[$0] - contentFocus) < abs(lineCenters[$1] - contentFocus)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        guard pointerInside, !isLiveResizing else {
            updateHoveredLine(nil)
            return
        }
        updateHoveredLine(lyricLineIndex(at: event, hitSlop: 0.7))
    }

    override func mouseExited(with event: NSEvent) {
        updateHoveredLine(nil)
    }

    override func mouseDown(with event: NSEvent) {
        // Mouse movement has already resolved the row against the exact
        // presentation shown to the user. Prefer that stable result because a
        // spring scroll can advance between mouseMoved and mouseDown.
        let clickedIndex = hoveredLineIndex ?? lyricLineIndex(at: event, hitSlop: 1)
        guard let selectedIndex = clickedIndex,
              selectedIndex < lines.count else {
            pendingLyricClick = nil
            super.mouseDown(with: event)
            return
        }
        updateHoveredLine(selectedIndex)
        pendingLyricClick = PendingLyricClick(
            lineIndex: selectedIndex,
            screenLocation: NSEvent.mouseLocation
        )
    }

    override func mouseDragged(with event: NSEvent) {
        if let pendingLyricClick,
           distance(from: pendingLyricClick.screenLocation, to: NSEvent.mouseLocation)
                > AnimationSpec.clickDragThreshold {
            self.pendingLyricClick = nil
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard let pendingLyricClick else {
            super.mouseUp(with: event)
            return
        }
        self.pendingLyricClick = nil
        guard !isWindowMoving,
              !isLiveResizing,
              distance(from: pendingLyricClick.screenLocation, to: NSEvent.mouseLocation)
                <= AnimationSpec.clickDragThreshold else {
            super.mouseUp(with: event)
            return
        }
        seek(toLineAt: pendingLyricClick.lineIndex)
    }

    private func distance(from start: NSPoint, to end: NSPoint) -> CGFloat {
        hypot(end.x - start.x, end.y - start.y)
    }

    private func seek(toLineAt selectedIndex: Int) {
        let target = lines[selectedIndex].time
        DiagnosticLogger.shared.info(
            "Lyric click; index=\(selectedIndex); time=\(target); text=\(lines[selectedIndex].text)"
        )
        let now = CACurrentMediaTime()
        frozenPosition = target
        frozenPositionDeadline = now + AnimationSpec.lineTapProgressFreezeDuration
        basePosition = target
        sampledAt = now
        browsingIndex = nil
        isManualScrolling = false
        autoFollowResumeDeadline = frozenPositionDeadline
        visualScrollIndex = nil
        scroll(to: selectedIndex, animated: true)
        updateLayerPresentation()
        onSeek?(target)
    }

    private func lyricLineIndex(at event: NSEvent, hitSlop: CGFloat) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        let visibleBounds = lyricsLayer.presentation()?.bounds ?? lyricsLayer.bounds
        // The lyric container flips its sublayer geometry. Mirror through the
        // currently presented bounds so hover tracks the rendered row while a
        // spring scroll is in flight.
        let contentY = visibleBounds.maxY - point.y
        let candidates = karaokeLayers.indices.filter { !karaokeLayers[$0].isHidden }
        guard let nearest = candidates.min(by: {
            abs(lineCenters[$0] - contentY) < abs(lineCenters[$1] - contentY)
        }),
        abs(lineCenters[nearest] - contentY)
            <= lineHeights[nearest] * 0.5 + 6 * hitSlop else {
            return nil
        }
        return nearest
    }

    private func updateHoveredLine(_ index: Int?) {
        guard hoveredLineIndex != index else { return }
        if let hoveredLineIndex, hoveredLineIndex < karaokeLayers.count {
            karaokeLayers[hoveredLineIndex].setHovered(false)
        }
        hoveredLineIndex = index
        if let index, index < karaokeLayers.count {
            karaokeLayers[index].setHovered(true)
            NSCursor.pointingHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    private func activateTimer() {
        guard isPlaying,
              isWindowVisible,
              !isWindowMoving else { return }
        displayLink.start()
    }

    private func updateTimerState() {
        if isPlaying, isWindowVisible, !isWindowMoving, !lines.isEmpty {
            activateTimer()
        } else {
            stopTimer()
        }
    }

    private func stopTimer() {
        displayLink.stop()
    }
}
