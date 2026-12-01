import AppKit
import QuartzCore
import SwiftUI

/// Playback progress bar for the full-screen player.
///
/// The fill moves with a linear Core Animation running to the end of the
/// song, so the GPU animates it and the app does no per-frame work. The time
/// labels change once a second. Earlier this was a SwiftUI view in a 4 Hz
/// TimelineView, and every tick re-checked the whole lyrics view.
struct ProgressScrubberBar: NSViewRepresentable {
    let model: ImmersiveLyricsModel
    /// Inputs that should resync the bar at once.
    let isPlaying: Bool
    let trackKey: String?
    let duration: TimeInterval

    func makeNSView(context: Context) -> ProgressBarView {
        let view = ProgressBarView(model: model)
        model.onClockJump = { [weak view] in view?.refresh() }
        return view
    }

    func updateNSView(_ view: ProgressBarView, context: Context) {
        view.updatePlayback(isPlaying: isPlaying, trackKey: trackKey, duration: duration)
    }
}

@MainActor
final class ProgressBarView: NSView {
    private unowned let model: ImmersiveLyricsModel
    private let trackLayer = CALayer()
    private let fillLayer = CALayer()
    private let elapsedLabel = ProgressBarView.makeLabel(alignment: .left)
    private let remainingLabel = ProgressBarView.makeLabel(alignment: .right)
    private var labelTimer: Timer?
    private var hovering = false
    private var dragFraction: CGFloat?
    private var trackingArea: NSTrackingArea?
    private var playbackState: PlaybackState?
    private var barWidth: CGFloat = 0

    private struct PlaybackState: Equatable {
        let isPlaying: Bool
        let trackKey: String?
        let duration: TimeInterval
    }

    private static let barAreaHeight: CGFloat = 12
    private static let labelGap: CGFloat = 6

    init(model: ImmersiveLyricsModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        trackLayer.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor
        fillLayer.backgroundColor = NSColor.white.withAlphaComponent(0.72).cgColor
        fillLayer.anchorPoint = CGPoint(x: 0, y: 0.5)
        layer?.addSublayer(trackLayer)
        layer?.addSublayer(fillLayer)
        addSubview(elapsedLabel)
        addSubview(remainingLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: Self.barAreaHeight + Self.labelGap + 14)
    }

    private static func makeLabel(alignment: NSTextAlignment) -> NSTextField {
        let label = NSTextField(labelWithString: "0:00")
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.textColor = NSColor.white.withAlphaComponent(0.5)
        label.alignment = alignment
        return label
    }

    // MARK: Lifecycle

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        labelTimer?.invalidate()
        labelTimer = nil
        if window != nil {
            refresh()
        } else {
            cancelDrag()
            fillLayer.removeAnimation(forKey: "progress")
        }
    }

    func updatePlayback(isPlaying: Bool, trackKey: String?, duration: TimeInterval) {
        let state = PlaybackState(isPlaying: isPlaying, trackKey: trackKey, duration: duration)
        guard state != playbackState else { return }
        if trackKey != playbackState?.trackKey { cancelDrag() }
        playbackState = state
        refresh()
    }

    override func layout() {
        super.layout()
        let labelHeight: CGFloat = 14
        let labelY = Self.barAreaHeight + Self.labelGap
        elapsedLabel.frame = NSRect(x: 0, y: labelY, width: bounds.width / 2, height: labelHeight)
        remainingLabel.frame = NSRect(x: bounds.width / 2, y: labelY, width: bounds.width / 2, height: labelHeight)
        if barWidth != bounds.width {
            barWidth = bounds.width
            refresh()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: NSRect(x: 0, y: 0, width: bounds.width, height: Self.barAreaHeight),
            options: [.mouseEnteredAndExited, .activeAlways],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: Drawing

    /// Puts the fill at the current position and, while playing, lets Core
    /// Animation carry it to the end of the song.
    func refresh() {
        let duration = model.duration
        let position = model.position()
        let fraction = duration > 0 ? (dragFraction ?? CGFloat(position / duration)) : 0
        let emphasized = hovering || dragFraction != nil
        let barHeight: CGFloat = emphasized ? 8 : 5
        let width = bounds.width
        let barY = (Self.barAreaHeight - barHeight) / 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.frame = CGRect(x: 0, y: barY, width: width, height: barHeight)
        trackLayer.cornerRadius = barHeight / 2
        fillLayer.cornerRadius = barHeight / 2
        fillLayer.backgroundColor = NSColor.white.withAlphaComponent(emphasized ? 0.9 : 0.72).cgColor
        fillLayer.position = CGPoint(x: 0, y: barY + barHeight / 2)
        let currentWidth = width * fraction
        let remaining = duration - position
        let animating = window != nil && model.isPlaying && dragFraction == nil && remaining > 0 && width > 0
        fillLayer.removeAnimation(forKey: "progress")
        fillLayer.bounds = CGRect(x: 0, y: 0, width: animating ? width : currentWidth, height: barHeight)
        if animating {
            let grow = CABasicAnimation(keyPath: "bounds.size.width")
            grow.fromValue = currentWidth
            grow.toValue = width
            grow.duration = remaining
            grow.timingFunction = CAMediaTimingFunction(name: .linear)
            fillLayer.add(grow, forKey: "progress")
        }
        CATransaction.commit()
        refreshLabels()
    }

    /// Wakes for the next visible second rather than restarting the fill.
    private func refreshLabels() {
        labelTimer?.invalidate()
        labelTimer = nil
        let duration = model.duration
        let elapsed = dragFraction.map { TimeInterval($0) * duration } ?? model.position()
        let remaining = max(0, duration - elapsed)
        let elapsedText = Self.format(elapsed)
        let remainingText = duration > 0 ? "-" + Self.format(remaining.rounded(.up)) : "—"
        if elapsedLabel.stringValue != elapsedText { elapsedLabel.stringValue = elapsedText }
        if remainingLabel.stringValue != remainingText { remainingLabel.stringValue = remainingText }

        guard window != nil, model.isPlaying, dragFraction == nil,
              duration == 0 || remaining > 0 else { return }
        let elapsedBoundary = elapsed.rounded(.down) + 1 - elapsed
        let remainingBoundary = remaining - (remaining.rounded(.up) - 1)
        let nextUpdate = duration > 0 ? min(elapsedBoundary, remainingBoundary) : elapsedBoundary
        let timer = Timer(timeInterval: max(0.01, nextUpdate), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshLabels() }
        }
        timer.tolerance = 0.015
        RunLoop.main.add(timer, forMode: .common)
        labelTimer = timer
    }

    static func format(_ time: TimeInterval) -> String {
        let total = Int(max(time, 0).rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    // MARK: Mouse

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        refresh()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        refresh()
    }

    override func mouseDown(with event: NSEvent) {
        guard model.duration > 0 else { return }
        model.isScrubbing = true
        model.pokeChrome()
        updateDrag(event)
    }

    override func mouseDragged(with event: NSEvent) {
        if dragFraction != nil { updateDrag(event) }
    }

    override func mouseUp(with event: NSEvent) {
        guard dragFraction != nil else { return }
        updateDrag(event)
        let position = TimeInterval(dragFraction ?? 0) * model.duration
        cancelDrag()
        model.seek(to: position)
        model.pokeChrome()
    }

    private func cancelDrag() {
        guard dragFraction != nil else { return }
        dragFraction = nil
        model.isScrubbing = false
    }

    private func updateDrag(_ event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        dragFraction = bounds.width > 0 ? min(max(x / bounds.width, 0), 1) : 0
        refresh()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return local.y <= Self.barAreaHeight + 2 && bounds.contains(local) ? self : nil
    }
}
