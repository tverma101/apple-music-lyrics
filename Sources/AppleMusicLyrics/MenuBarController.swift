import AppKit
import QuartzCore
import SwiftUI

@MainActor
final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private let karaokeTitleView = KaraokeStatusTitleView()
    private let state: AppUIState
    private var fittedCache: (input: String, output: String)?

    init(state: AppUIState) {
        self.state = state
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        configurePopover()
        configureStatusItem()
    }

    /// Lightweight update for playback time without rebuilding the popover.
    func updatePlaybackProgress(track: TrackInfo) {
        state.updateTrackProgress(track)
    }

    /// Repaints the status bar title without rebuilding the popover.
    func updateKaraokeProgress(track: TrackInfo, lyrics: LyricsDocument) {
        updatePlaybackProgress(track: track)
        guard let index = lyrics.lineIndex(at: track.position),
              index < lyrics.lines.count else { return }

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
            let nextIndex = index + 1
            let nextLine = lyrics.lines.indices.contains(nextIndex)
                ? Self.lineWithEstimatedTiming(lyrics.lines[nextIndex], in: lyrics, at: nextIndex, duration: track.duration)
                : nil
            setKaraokeTitle(
                line: timed,
                nextLine: nextLine,
                track: track,
                hasWordTiming: lyrics.hasKaraoke || !timed.words.isEmpty
            )
        } else {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            setTitle(fitted((track.state == .paused ? "⏸ " : "") + (text.isEmpty ? "♪" : text)))
        }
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
        switch status {
        case .idle, .musicNotRunning, .stopped, .loadingLyrics, .error:
            setTitle("♪")

        case .showing(let track, let lyrics, let currentLine):
            if AppPreferences.menuBarLyricsMode == .off {
                setTitle(compactTitle(for: track))
            } else if lyrics.isSynced, lyrics.lineIndex(at: track.position) != nil {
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
        if let fittedCache, fittedCache.input == text { return fittedCache.output }
        let output = fit(text)
        fittedCache = (text, output)
        return output
    }

    private func fit(_ text: String) -> String {
        let screen = statusItem.button?.window?.screen ?? NSScreen.main
        var maximumWidth: CGFloat = (screen?.frame.width ?? 1440) <= 1800 ? 140 : 160
        if let rightArea = screen?.auxiliaryTopRightArea, rightArea.width > 0 {
            maximumWidth = min(150, max(110, rightArea.width * 0.22))
        }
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

    private func setKaraokeTitle(line: LyricLine, nextLine: LyricLine?, track: TrackInfo, hasWordTiming: Bool) {
        guard let button = statusItem.button else { return }
        guard AppPreferences.menuBarLyricsVisible else {
            setTitle(compactTitle(for: track))
            return
        }

        let displayText = karaokeTitleView.update(
            line: line,
            nextLine: nextLine,
            track: track,
            limit: 120,
            hasWordTiming: hasWordTiming
        )
        let screen = button.window?.screen ?? NSScreen.main
        let screenWidth = screen?.frame.width ?? 1440
        let maximumWidth: CGFloat
        if let rightArea = screen?.auxiliaryTopRightArea, rightArea.width > 0 {
            maximumWidth = min(150, max(110, rightArea.width * 0.22))
        } else if screenWidth <= 1800 {
            maximumWidth = 140
        } else {
            maximumWidth = 160
        }
        if statusItem.length != maximumWidth { statusItem.length = maximumWidth }
        if !button.title.isEmpty { button.title = "" }
        if !button.attributedTitle.string.isEmpty { button.attributedTitle = NSAttributedString() }
        if button.accessibilityLabel() != displayText { button.setAccessibilityLabel(displayText) }
        karaokeTitleView.isHidden = false
        karaokeTitleView.needsDisplay = true
    }
}
