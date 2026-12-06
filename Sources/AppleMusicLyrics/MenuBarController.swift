import AppKit
import QuartzCore
import SwiftUI

@MainActor
final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private let karaokeTitleView = KaraokeStatusTitleView()
    private let state: AppUIState
    private var fittedCache: (input: String, width: CGFloat, output: String)?
    private var lyricBoundaryTimer: Timer?

    init(state: AppUIState) {
        self.state = state
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        configurePopover()
        configureStatusItem()
    }

    deinit {
        lyricBoundaryTimer?.invalidate()
    }

    /// Lightweight update for playback time without rebuilding the popover.
    func updatePlaybackProgress(track: TrackInfo) {
        state.updateTrackProgress(track)
    }

    /// Updates the title from a playback sample and schedules the next line.
    func updateKaraokeProgress(track: TrackInfo, lyrics: LyricsDocument) {
        updatePlaybackProgress(track: track)
        renderLyrics(track: track, lyrics: lyrics, sampledAt: CACurrentMediaTime())
    }

    private func renderLyrics(track: TrackInfo, lyrics: LyricsDocument, sampledAt: CFTimeInterval) {
        cancelLyricBoundary()
        guard AppPreferences.menuBarLyricsVisible,
              track.state != .paused || AppPreferences.menuBarShowWhilePaused else {
            setTitle(compactTitle(for: track))
            return
        }
        let now = CACurrentMediaTime()
        let advancing = track.state == .playing
        let elapsed = advancing ? max(0, now - sampledAt) : 0
        let estimated = track.position + elapsed
        let position = track.duration > 0 ? min(estimated, track.duration) : estimated
        let index = lyrics.lineIndex(at: position)
        if advancing {
            let nextIndex = index.map { $0 + 1 } ?? 0
            if lyrics.lines.indices.contains(nextIndex) {
                let boundary = lyrics.lines[nextIndex].time
                if track.duration <= 0 || boundary <= track.duration {
                    let timer = Timer(timeInterval: max(0.001, boundary - position), repeats: false) { [weak self] _ in
                        MainActor.assumeIsolated {
                            self?.renderLyrics(track: track, lyrics: lyrics, sampledAt: sampledAt)
                        }
                    }
                    lyricBoundaryTimer = timer
                    RunLoop.main.add(timer, forMode: .common)
                }
            }
        }
        guard let index else {
            setTitle(compactTitle(for: track))
            return
        }
        let line: LyricLine
        switch AppPreferences.menuBarLyricsMode {
        case .off:
            setTitle(compactTitle(for: track))
            return
        case .original:
            line = lyrics.lines[index]
        case .english:
            line = Self.englishLine(in: lyrics, at: index)
        }

        if AppPreferences.menuBarLyricsSweep {
            let timed = Self.lineWithEstimatedTiming(line, in: lyrics, at: index, duration: track.duration)
            if timed.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                setTitle(compactTitle(for: track))
            } else {
                setKaraokeTitle(line: timed, track: track.atPosition(position))
            }
        } else {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            setTitle(fitted((track.state == .paused ? "⏸ " : "") + (text.isEmpty ? "♪" : text)))
        }
    }

    private func cancelLyricBoundary() {
        lyricBoundaryTimer?.invalidate()
        lyricBoundaryTimer = nil
    }

    func reloadColors() {
        karaokeTitleView.reloadColors()
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        let rootView = MenuBarPopoverView(state: state) { [weak self] in
            self?.popover.performClose(nil)
        }
        popover.contentViewController = NSHostingController(rootView: rootView)
    }

    private func configureStatusItem() {
        if let button = statusItem.button {
            button.title = "♪"
            button.toolTip = "Apple Music Lyrics"
            button.font = NSFont.menuBarFont(ofSize: 13)
            button.imagePosition = .imageLeading
            button.wantsLayer = true
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("Apple Music Lyrics")
            karaokeTitleView.frame = button.bounds
            karaokeTitleView.autoresizingMask = [.width, .height]
            karaokeTitleView.isHidden = true
            button.addSubview(karaokeTitleView)
        }
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            if let window = popover.contentViewController?.view.window {
                window.makeKey()
                window.makeFirstResponder(nil)
            }
        }
    }

    // MARK: - Public updates

    func apply(status: AppStatus) {
        cancelLyricBoundary()
        switch status {
        case .idle, .musicNotRunning, .stopped, .loadingLyrics, .error:
            setTitle("♪")

        case .showing(let track, let lyrics, let currentLine):
            if AppPreferences.menuBarLyricsMode == .off
                || track.state == .paused && !AppPreferences.menuBarShowWhilePaused {
                setTitle(compactTitle(for: track))
            } else if lyrics.isSynced {
                updateKaraokeProgress(track: track, lyrics: lyrics)
            } else {
                let prefix = track.state == .paused ? "⏸ " : ""
                let display = currentLine.isEmpty ? "♪" : menuBarText(for: currentLine, in: lyrics)
                setTitle(fitted(prefix + display))
            }

        case .noLyrics(let track):
            setTitle(compactTitle(for: track))
        }
    }

    // MARK: - Menu bar lyric presentation

    /// Ordinary LRC supplies a start time for each line, not for each word.
    /// Estimate one timed segment so the optional menu-bar sweep can fill
    /// through that line instead of redrawing it as a static line.
    static func lineWithEstimatedTiming(
        _ line: LyricLine,
        in lyrics: LyricsDocument,
        at index: Int,
        duration: TimeInterval
    ) -> LyricLine {
        guard line.words.isEmpty, !line.text.isEmpty else { return line }
        let next = lyrics.lines.dropFirst(index + 1).first { $0.time > line.time }?.time
        let end = next ?? (duration > line.time ? min(duration, line.time + 4) : line.time + 4)
        return LyricLine(
            time: line.time,
            text: line.text,
            words: [LyricWord(text: line.text, start: line.time, end: max(line.time + 0.01, end))],
            translation: line.translation,
            transliteration: line.transliteration
        )
    }

    static func englishLine(in lyrics: LyricsDocument, at index: Int) -> LyricLine {
        let line = lyrics.lines[index]
        guard let translation = line.translation,
              !translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return line }
        let start = line.time
        var end = line.words.last?.end ?? 0
        if end <= start {
            end = index + 1 < lyrics.lines.count ? lyrics.lines[index + 1].time : start + 4
        }
        return LyricLine(
            time: line.time,
            text: translation,
            words: [LyricWord(text: translation, start: start, end: max(end, start + 0.1))],
            translation: line.translation,
            transliteration: line.transliteration
        )
    }

    /// The menu-bar text for a line in a lyrics document without timing.
    private func menuBarText(for currentLine: String, in lyrics: LyricsDocument) -> String {
        guard AppPreferences.menuBarLyricsMode == .english,
              let translation = lyrics.lines.first(where: { $0.text == currentLine })?.translation,
              !translation.isEmpty else { return currentLine }
        return translation
    }

    private func compactTitle(for track: TrackInfo) -> String {
        track.state == .paused ? "⏸" : "♪"
    }

    private func fitted(_ text: String) -> String {
        let width = maximumTitleWidth
        if let fittedCache, fittedCache.input == text, fittedCache.width == width { return fittedCache.output }
        let output = fit(text, maximumWidth: width)
        fittedCache = (text, width, output)
        return output
    }

    private var maximumTitleWidth: CGFloat {
        let screen = statusItem.button?.window?.screen ?? NSScreen.main
        let preferred = AppPreferences.menuBarWidth.points
        if let rightArea = screen?.auxiliaryTopRightArea, rightArea.width > 0 {
            if let preferred { return min(preferred, max(110, rightArea.width * 0.5)) }
            return min(150, max(110, rightArea.width * 0.22))
        }
        return preferred ?? ((screen?.frame.width ?? 1440) <= 1800 ? 140 : 160)
    }

    private func fit(_ text: String, maximumWidth: CGFloat) -> String {
        let font = NSFont.menuBarFont(ofSize: 0)
        func width(_ value: String) -> CGFloat {
            (value as NSString).size(withAttributes: [.font: font]).width
        }
        guard width(text) > maximumWidth else { return text }
        var characters = Array(text)
        while characters.count > 1, width(String(characters) + "…") > maximumWidth {
            characters.removeLast()
        }
        return String(characters).trimmingCharacters(in: .whitespaces) + "…"
    }

    // MARK: - Helpers

    private func setTitle(_ title: String) {
        if karaokeTitleView.isHidden,
           statusItem.length == NSStatusItem.variableLength,
           statusItem.button?.title == title {
            return
        }
        karaokeTitleView.deactivate()
        karaokeTitleView.isHidden = true
        statusItem.length = NSStatusItem.variableLength
        statusItem.button?.attributedTitle = NSAttributedString()
        statusItem.button?.title = title
        statusItem.button?.setAccessibilityLabel(title)
    }

    private func setKaraokeTitle(line: LyricLine, track: TrackInfo) {
        guard let button = statusItem.button else { return }
        guard AppPreferences.menuBarLyricsVisible else {
            setTitle(compactTitle(for: track))
            return
        }

        let maximumWidth = maximumTitleWidth
        if statusItem.length != maximumWidth { statusItem.length = maximumWidth }
        let displayText = karaokeTitleView.update(line: line, track: track, limit: 120)
        if !button.title.isEmpty { button.title = "" }
        if !button.attributedTitle.string.isEmpty { button.attributedTitle = NSAttributedString() }
        if button.accessibilityLabel() != displayText { button.setAccessibilityLabel(displayText) }
        karaokeTitleView.isHidden = false
    }
}
