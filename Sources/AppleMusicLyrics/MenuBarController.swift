import AppKit
import QuartzCore
import SwiftUI

@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private let karaokeTitleView = KaraokeStatusTitleView()
    private let state: AppUIState
    private var lyricBoundaryTimer: Timer?
    private var lyricBoundary: CFTimeInterval?
    private var lyricSample: (track: TrackInfo, lyrics: LyricsDocument, time: CFTimeInterval)?
    private var preparedLine: (lyrics: LyricsDocument, index: Int, mode: MenuBarLyricsMode, durationKey: Double, line: LyricLine)?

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
        lyricSample = (track, lyrics, CACurrentMediaTime())
        renderLyrics()
    }

    private func renderLyrics() {
        guard let (track, lyrics, sampledAt) = lyricSample else { return }
        let mode = AppPreferences.menuBarLyricsMode
        guard mode != .off, track.state != .paused || AppPreferences.menuBarShowWhilePaused else {
            cancelLyricBoundary()
            preparedLine = nil
            setTitle(compactTitle(for: track))
            return
        }
        let now = CACurrentMediaTime()
        let advancing = track.state == .playing
        let elapsed = advancing ? max(0, now - sampledAt) : 0
        let estimated = track.position + elapsed
        let position = track.duration > 0 ? min(estimated, track.duration) : estimated
        let rawIndex = lyrics.lineIndex(at: position)
        let nextIndex = rawIndex.map { $0 + 1 } ?? 0
        if advancing, lyrics.lines.indices.contains(nextIndex),
           track.duration <= 0 || lyrics.lines[nextIndex].time <= track.duration {
            scheduleLyricBoundary(at: sampledAt + (lyrics.lines[nextIndex].time - track.position))
        } else {
            cancelLyricBoundary()
        }
        guard let index = Self.presentationLineIndex(in: lyrics, at: position) else {
            setTitle(compactTitle(for: track))
            return
        }
        let line = preparedLine(in: lyrics, at: index, mode: mode, duration: track.duration)
        guard !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            setTitle(compactTitle(for: track))
            return
        }
        setLyricTitle(line: line, track: track.atPosition(position), sweep: AppPreferences.menuBarLyricsSweep)
    }

    private func preparedLine(in lyrics: LyricsDocument, at index: Int, mode: MenuBarLyricsMode, duration: TimeInterval) -> LyricLine {
        // Rounded like TrackInfo.identityKey: sub-second duration jitter
        // between polls must not rebuild the line (new word timings) and
        // restart the highlight animation on every poll.
        let durationKey = duration.rounded()
        if let cached = preparedLine,
           cached.index == index,
           cached.mode == mode,
           cached.durationKey == durationKey,
           cached.lyrics == lyrics {
            return cached.line
        }
        let source = mode == .english ? Self.englishLine(in: lyrics, at: index) : lyrics.lines[index]
        let line = Self.lineWithEstimatedTiming(source, in: lyrics, at: index, duration: duration)
        preparedLine = (lyrics, index, mode, durationKey, line)
        return line
    }

    private func scheduleLyricBoundary(at time: CFTimeInterval) {
        if let lyricBoundary, abs(lyricBoundary - time) < 0.06 { return }
        cancelLyricBoundary()
        let timer = Timer(timeInterval: max(0.001, time - CACurrentMediaTime()), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.cancelLyricBoundary()
                self?.renderLyrics()
            }
        }
        lyricBoundary = time
        lyricBoundaryTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func cancelLyricBoundary() {
        lyricBoundaryTimer?.invalidate()
        lyricBoundaryTimer = nil
        lyricBoundary = nil
    }

    func reloadColors() {
        karaokeTitleView.reloadColors()
    }

    func refreshPresentation() {
        if lyricSample != nil {
            renderLyrics()
        } else {
            apply(status: state.status)
        }
    }

    private func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
    }

    private func loadPopoverContent() {
        guard popover.contentViewController == nil else { return }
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
            loadPopoverContent()
            state.setMenuBarPopoverVisible(true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            if let window = popover.contentViewController?.view.window {
                window.makeKey()
                window.makeFirstResponder(nil)
            }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        popover.contentViewController = nil
        state.setMenuBarPopoverVisible(false)
    }

    // MARK: - Public updates

    func apply(status: AppStatus) {
        if case .showing(let track, let lyrics, _) = status, lyrics.isSynced {
            updateKaraokeProgress(track: track, lyrics: lyrics)
            return
        }
        cancelLyricBoundary()
        lyricSample = nil
        preparedLine = nil
        switch status {
        case .idle, .musicNotRunning, .stopped, .loadingLyrics, .error:
            setTitle("♪")

        case .showing(let track, _, _):
            setTitle(compactTitle(for: track))

        case .noLyrics(let track):
            setTitle(compactTitle(for: track))
        }
    }

    // MARK: - Menu bar lyric presentation

    /// Presentation-only word timing for the menu bar. Exact per-unit timings
    /// stay untouched; line-timed lyrics and translations receive estimated
    /// ranges inside the original line's time bounds. The estimates are never
    /// written back to the document or exported as timing metadata.
    static func lineWithEstimatedTiming(
        _ line: LyricLine,
        in lyrics: LyricsDocument,
        at index: Int,
        duration: TimeInterval
    ) -> LyricLine {
        guard lyrics.lines.indices.contains(index), !line.text.isEmpty, line.time.isFinite else { return line }
        let validWords = line.words.filter { !$0.text.isEmpty && $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }
        if validWords.count > 1, validWords.count == line.words.count { return line }
        if validWords.count == 1, validWords.count == line.words.count, validWords[0].text != line.text { return line }

        var tokens: [String] = []
        line.text.enumerateSubstrings(in: line.text.startIndex..<line.text.endIndex, options: .byWords) { token, _, _, _ in
            if let token, !token.isEmpty { tokens.append(token) }
        }
        if tokens.isEmpty { tokens = [line.text] }
        if validWords.count == 1, validWords.count == line.words.count, tokens.count == 1,
           lyrics.wordTiming == .exact { return line }

        let next = lyrics.lines.dropFirst(index + 1).first { $0.time.isFinite && $0.time > line.time }?.time
        let source = lyrics.lines[index]
        let sourceStart = validWords.first?.start ?? source.words.first?.start ?? line.time
        let start = sourceStart.isFinite ? max(line.time, sourceStart) : line.time
        let candidate = validWords.last?.end ?? source.words.last?.end
        let sourceEnd = candidate.flatMap { end in
            // Line-only TTML can carry a synthetic 0.2-second whole-line span,
            // even when other lines in the same document have exact timings.
            end.isFinite && end > start && (source.words.count > 1 || end - start > 0.25) ? end : nil
        }
        let trackEnd = duration.isFinite && duration > line.time ? duration : nil
        let limit = min(next ?? .infinity, trackEnd ?? .infinity)
        let candidateEnd = min(limit, sourceEnd ?? next ?? (start + 4))
        // A limit at or before the first word (overlapping lines, or a
        // track shorter than the timings) must not discard the words:
        // with no words the title loses its sweep and shows the whole
        // line as already sung. Keep a minimal valid window instead;
        // line selection cuts the line off at the next line regardless.
        let end = candidateEnd > start ? candidateEnd : start + 0.01

        let weights = tokens.map { max(1, $0.count) }
        let total = weights.reduce(0, +)
        var used = 0
        let words = zip(tokens, weights).map { token, weight in
            let wordStart = start + (end - start) * Double(used) / Double(total)
            used += weight
            let wordEnd = used == total ? end : start + (end - start) * Double(used) / Double(total)
            return LyricWord(text: token, start: wordStart, end: wordEnd)
        }
        return LyricLine(time: line.time, text: line.text, words: words, translation: line.translation, transliteration: line.transliteration)
    }

    /// Longest empty-line break that still keeps the completed previous
    /// line on screen instead of blanking the title. Matches the
    /// full-screen interlude threshold for empty LRC rows.
    static let retainedEmptyGapLimit: TimeInterval = 3

    /// Line to show at `position`, or nil to show the compact launcher.
    /// Empty synced lines mark instrumental breaks: a short break keeps
    /// the completed previous line (blanking it for a breath between
    /// lines made the lyric vanish and the status item collapse and
    /// re-expand), while a long break shows the compact launcher. The
    /// whole-break decision is taken at the start of the empty run so
    /// the title cannot flip mid-break as a poll arrives.
    static func presentationLineIndex(in lyrics: LyricsDocument, at position: TimeInterval) -> Int? {
        guard let raw = lyrics.lineIndex(at: position) else { return nil }
        func isBlank(_ index: Int) -> Bool {
            lyrics.lines[index].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard isBlank(raw) else { return raw }
        var runStart = raw
        while runStart > 0, isBlank(runStart - 1) { runStart -= 1 }
        guard let previous = (0..<runStart).reversed().first(where: { !isBlank($0) }) else { return nil }
        let next = lyrics.lines.indices.first { $0 > raw && !isBlank($0) }
        if let next, lyrics.lines[next].time - lyrics.lines[runStart].time >= retainedEmptyGapLimit {
            return nil
        }
        return previous
    }

    static func englishLine(in lyrics: LyricsDocument, at index: Int) -> LyricLine {
        let line = lyrics.lines[index]
        guard let translation = line.translation, translation != line.text,
              !translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return line }
        return LyricLine(time: line.time, text: translation, translation: line.translation, transliteration: line.transliteration)
    }

    private func compactTitle(for track: TrackInfo) -> String {
        track.state == .paused ? "⏸" : "♪"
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
        statusItem.button?.toolTip = "Apple Music Lyrics"
        statusItem.button?.setAccessibilityLabel("Apple Music Lyrics")
        state.updateMenuBarLyric(nil)
    }

    private func setLyricTitle(line: LyricLine, track: TrackInfo, sweep: Bool) {
        guard let button = statusItem.button else { return }
        let maximumWidth = maximumTitleWidth
        if statusItem.length != maximumWidth { statusItem.length = maximumWidth }
        let displayText = karaokeTitleView.update(line: line, track: track, sweep: sweep)
        if !button.title.isEmpty { button.title = "" }
        if !button.attributedTitle.string.isEmpty { button.attributedTitle = NSAttributedString() }
        if button.accessibilityLabel() != displayText { button.setAccessibilityLabel(displayText) }
        if button.toolTip != line.text { button.toolTip = line.text }
        karaokeTitleView.isHidden = false
        state.updateMenuBarLyric(line.text)
    }
}
