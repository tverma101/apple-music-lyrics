import AppKit
import QuartzCore

private enum MenuBarLyricsColorPreference: Int, CaseIterable {
    case active
    case inactive

    var title: String {
        switch self {
        case .active: return "Highlighted Lyrics Color…"
        case .inactive: return "Unhighlighted Lyrics Color…"
        }
    }

    var color: NSColor {
        switch self {
        case .active: return AppPreferences.menuBarLyricsActiveColor
        case .inactive: return AppPreferences.menuBarLyricsInactiveColor
        }
    }

    func save(_ color: NSColor) {
        switch self {
        case .active: AppPreferences.menuBarLyricsActiveColor = color
        case .inactive: AppPreferences.menuBarLyricsInactiveColor = color
        }
    }
}

final class MenuBarController: NSObject {
    private let menuStatusItem: NSStatusItem
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private let karaokeTitleView = KaraokeStatusTitleView()
    private let playerItem = NSMenuItem()
    private let playerView = MenuPlayerView()
    private let checkForUpdatesItem = NSMenuItem(
        title: "Check for Updates…",
        action: #selector(checkForUpdates),
        keyEquivalent: ""
    )

    private let immersiveItem = NSMenuItem(
        title: "Full Screen Lyrics",
        action: #selector(toggleImmersive),
        keyEquivalent: "f"
    )
    private let floatingItem = NSMenuItem(
        title: "Floating Lyrics",
        action: #selector(toggleFloating),
        keyEquivalent: "l"
    )
    private let lockFloatingItem = NSMenuItem(
        title: "Lock Floating Lyrics",
        action: #selector(toggleFloatingLock),
        keyEquivalent: "k"
    )
    private let clickThroughItem = NSMenuItem(
        title: "Click Through Floating Lyrics",
        action: #selector(toggleFloatingClickThrough),
        keyEquivalent: ""
    )

    private let exportItem = NSMenuItem(title: "Export Lyrics", action: nil, keyEquivalent: "")
    private let exportTranslationItem = NSMenuItem(
        title: "Include Translations",
        action: #selector(toggleExportTranslation),
        keyEquivalent: ""
    )
    private let exportTransliterationItem = NSMenuItem(
        title: "Include Transliterations",
        action: #selector(toggleExportTransliteration),
        keyEquivalent: ""
    )

    private var diagnosticLogWindow: NSWindow?
    private var isCheckingForUpdates = false
    private var exportableLyrics: LyricsDocument?
    private var exportableTrack: TrackInfo?
    private var floatingVisible = false
    private var selectedColorPreference: MenuBarLyricsColorPreference?
    private var isMenuOpen = false
    private var deferredTitleUpdate: (() -> Void)?

    var onRefreshLyrics: (() -> Void)?
    var onCheckForUpdates: (() -> Void)?
    var onToggleFloating: (() -> Void)?
    var onToggleImmersive: (() -> Void)?
    var onToggleFloatingLock: (() -> Void)?
    var onToggleFloatingClickThrough: (() -> Void)?
    var onSeek: ((TimeInterval) -> Void)?
    var onPreviousTrack: (() -> Void)?
    var onTogglePlayPause: (() -> Void)?
    var onNextTrack: (() -> Void)?
    var onOpenMusic: (() -> Void)?
    var onQuit: (() -> Void)?

    override init() {
        // Create the compact launcher first, to the right of the optional lyrics.
        menuStatusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        immersiveItem.target = self
        immersiveItem.keyEquivalentModifierMask = [.control, .option]
        floatingItem.target = self
        floatingItem.keyEquivalentModifierMask = [.control, .option]
        lockFloatingItem.target = self
        lockFloatingItem.keyEquivalentModifierMask = [.control, .option]
        clickThroughItem.target = self
        checkForUpdatesItem.target = self
        exportTranslationItem.target = self
        exportTransliterationItem.target = self
        playerItem.view = playerView
        playerView.onSeek = { [weak self] position in self?.onSeek?(position) }
        playerView.onPreviousTrack = { [weak self] in self?.onPreviousTrack?() }
        playerView.onTogglePlayPause = { [weak self] in self?.onTogglePlayPause?() }
        playerView.onNextTrack = { [weak self] in self?.onNextTrack?() }
        playerView.onOpenMusic = { [weak self] in self?.onOpenMusic?() }
        configureStatusItem()
        rebuildMenu()
    }

    /// Lightweight update for playback time without rebuilding the lyrics menu.
    func updatePlaybackProgress(track: TrackInfo) {
        playerView.update(track: track)
    }

    /// Repaints the status bar title without rebuilding the menu.
    func updateKaraokeProgress(track: TrackInfo, lyrics: LyricsDocument) {
        updatePlaybackProgress(track: track)
        guard let index = lyrics.lineIndex(at: track.position),
              index < lyrics.lines.count else { return }
        let line: LyricLine
        switch AppPreferences.menuBarLyricsMode {
        case .off:
            setTitle(track.state == .paused ? "⏸" : "♪")
            return
        case .original:
            line = lyrics.lines[index]
        case .english:
            line = Self.englishLine(in: lyrics, at: index)
        }
        if AppPreferences.menuBarLyricsSweep {
            let timed = Self.lineWithEstimatedTiming(line, in: lyrics, at: index, duration: track.duration)
            setKaraokeTitle(line: timed, track: track)
        } else {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            setTitle(fitted((track.state == .paused ? "⏸ " : "") + (text.isEmpty ? "♪" : text)))
        }
    }

    /// Shortens text to fit the menu bar width the sweeping title uses.
    private var fittedCache: (input: String, output: String)?

    private func fitted(_ text: String) -> String {
        if let fittedCache, fittedCache.input == text { return fittedCache.output }
        let output = fit(text)
        fittedCache = (text, output)
        return output
    }

    private func fit(_ text: String) -> String {
        let screen = statusItem.button?.window?.screen ?? NSScreen.main
        var maximumWidth: CGFloat = (screen?.frame.width ?? 1440) <= 1800 ? 180 : 200
        if let rightArea = screen?.auxiliaryTopRightArea, rightArea.width > 0 {
            maximumWidth = min(200, max(160, rightArea.width * 0.25))
        }
        let font = NSFont.menuBarFont(ofSize: 0)
        func width(_ value: String) -> CGFloat { (value as NSString).size(withAttributes: [.font: font]).width }
        guard width(text) > maximumWidth else { return text }
        var characters = Array(text)
        while characters.count > 1, width(String(characters) + "…") > maximumWidth {
            characters.removeLast()
        }
        return String(characters).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Ordinary LRC supplies a start time for each line, not for each word.
    /// Estimate one timed segment so the menu bar can fill through that line.
    static func lineWithEstimatedTiming(
        _ line: LyricLine, in lyrics: LyricsDocument, at index: Int, duration: TimeInterval
    ) -> LyricLine {
        guard line.words.isEmpty, !line.text.isEmpty else { return line }
        let next = lyrics.lines.dropFirst(index + 1).first { $0.time > line.time }?.time
        let end = next ?? (duration > line.time ? min(duration, line.time + 4) : line.time + 4)
        return LyricLine(
            time: line.time, text: line.text,
            words: [LyricWord(text: line.text, start: line.time, end: max(line.time + 0.01, end))],
            translation: line.translation, transliteration: line.transliteration
        )
    }

    /// The line at `index` with its English translation as the text, timed as
    /// one block from the line's start to the next line, so it still fills in
    /// as the line is sung. Lines without a translation are kept as they are.
    static func englishLine(in lyrics: LyricsDocument, at index: Int) -> LyricLine {
        let line = lyrics.lines[index]
        guard let translation = line.translation?.trimmingCharacters(in: .whitespacesAndNewlines),
              !translation.isEmpty else { return line }
        let start = line.words.first?.start ?? line.time
        var end = line.words.last?.end ?? 0
        if end <= start {
            end = index + 1 < lyrics.lines.count ? lyrics.lines[index + 1].time : start + 4
        }
        return LyricLine(
            time: line.time,
            text: translation,
            words: [LyricWord(text: translation, start: start, end: max(end, start + 0.1))]
        )
    }

    /// The menu bar text for a line in a lyrics document without timing.
    private func menuBarText(for currentLine: String, in lyrics: LyricsDocument) -> String {
        guard AppPreferences.menuBarLyricsMode == .english,
              let translation = lyrics.lines.first(where: { $0.text == currentLine })?.translation,
              !translation.isEmpty else { return currentLine }
        return translation
    }

    func setFloatingVisible(_ visible: Bool) {
        floatingVisible = visible
        floatingItem.state = visible ? .on : .off
    }

    func setFloatingInteraction(locked: Bool, clickThrough: Bool) {
        lockFloatingItem.state = locked ? .on : .off
        clickThroughItem.state = clickThrough ? .on : .off
    }

    func setCheckingForUpdates(_ checking: Bool) {
        checkForUpdatesItem.title = checking ? "Checking for Updates…" : "Check for Updates…"
        checkForUpdatesItem.isEnabled = !checking
        isCheckingForUpdates = checking
    }

    private func configureStatusItem() {
        if let button = menuStatusItem.button {
            if let note = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil) {
                button.image = note
            } else {
                button.title = "♪"
            }
            button.toolTip = "Apple Music Lyrics"
            button.setAccessibilityLabel("Apple Music Lyrics")
        }
        menu.delegate = self
        menuStatusItem.menu = menu
        if let button = statusItem.button {
            button.toolTip = "Apple Music Lyrics"
            button.font = NSFont.menuBarFont(ofSize: 13)
            button.imagePosition = .imageLeading
            button.wantsLayer = true
            karaokeTitleView.frame = button.bounds
            karaokeTitleView.autoresizingMask = [.width, .height]
            karaokeTitleView.isHidden = true
            button.addSubview(karaokeTitleView)
        }
        statusItem.isVisible = false
        statusItem.menu = menu
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        menu.addItem(playerItem)
        menu.addItem(.separator())

        // Full screen
        menu.addItem(Self.sectionHeader("Full Screen"))
        immersiveItem.title = "Show Full-Screen Lyrics"
        menu.addItem(immersiveItem)
        let builtInDisplay = NSMenuItem(
            title: "Open on Mac's Built-in Display",
            action: #selector(toggleImmersiveOnBuiltInDisplay(_:)),
            keyEquivalent: ""
        )
        builtInDisplay.target = self
        builtInDisplay.state = AppPreferences.immersiveOnBuiltInDisplay ? .on : .off
        menu.addItem(builtInDisplay)
        let background = NSMenuItem(title: "Background Brightness", action: nil, keyEquivalent: "")
        let backgroundMenu = NSMenu(title: "Background Brightness")
        for brightness in BackgroundBrightness.allCases {
            let item = NSMenuItem(title: brightness.title, action: #selector(selectBackgroundBrightness(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = brightness.rawValue
            item.state = AppPreferences.backgroundBrightness == brightness ? .on : .off
            backgroundMenu.addItem(item)
        }
        background.submenu = backgroundMenu
        menu.addItem(background)

        // Floating window
        menu.addItem(.separator())
        menu.addItem(Self.sectionHeader("Floating Window"))
        floatingItem.title = "Show Floating Lyrics"
        menu.addItem(floatingItem)
        lockFloatingItem.title = "Lock Position"
        menu.addItem(lockFloatingItem)
        clickThroughItem.title = "Click Through"
        menu.addItem(clickThroughItem)

        // Menu bar
        menu.addItem(.separator())
        menu.addItem(Self.sectionHeader("Menu Bar"))
        let visible = AppPreferences.menuBarLyricsVisible
        let showInMenuBar = NSMenuItem(
            title: "Show Lyrics in Menu Bar",
            action: #selector(toggleMenuBarLyrics(_:)),
            keyEquivalent: ""
        )
        showInMenuBar.target = self
        showInMenuBar.state = visible ? .on : .off
        showInMenuBar.toolTip = "When off, the menu bar shows only the ♪ icon."
        menu.addItem(showInMenuBar)

        let language = NSMenuItem(title: "Language", action: nil, keyEquivalent: "")
        let languageMenu = NSMenu(title: "Language")
        for mode in [MenuBarLyricsMode.english, .original] {
            let item = NSMenuItem(title: mode.title, action: #selector(selectMenuBarLyricsMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = AppPreferences.menuBarLyricsLanguage == mode ? .on : .off
            languageMenu.addItem(item)
        }
        language.submenu = languageMenu
        language.isHidden = !visible
        menu.addItem(language)

        let sweep = NSMenuItem(title: "Animate Words (Uses More CPU)", action: #selector(toggleMenuBarSweep(_:)), keyEquivalent: "")
        sweep.target = self
        sweep.state = AppPreferences.menuBarLyricsSweep ? .on : .off
        sweep.isHidden = !visible
        menu.addItem(sweep)

        let colors = NSMenuItem(title: "Colors", action: nil, keyEquivalent: "")
        let colorsMenu = NSMenu(title: "Colors")
        for preference in MenuBarLyricsColorPreference.allCases {
            let item = NSMenuItem(
                title: preference.title,
                action: #selector(showLyricsColorPanel(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = preference.rawValue
            colorsMenu.addItem(item)
        }
        colorsMenu.addItem(.separator())
        let resetColors = NSMenuItem(
            title: "Reset Colors",
            action: #selector(resetLyricsColors),
            keyEquivalent: ""
        )
        resetColors.target = self
        colorsMenu.addItem(resetColors)
        colors.submenu = colorsMenu
        colors.isHidden = !visible
        menu.addItem(colors)

        // Lyrics
        menu.addItem(.separator())
        let refresh = NSMenuItem(
            title: "Refresh Lyrics",
            action: #selector(refreshLyrics),
            keyEquivalent: "r"
        )
        refresh.target = self
        menu.addItem(refresh)

        exportItem.submenu = makeExportMenu()
        menu.addItem(exportItem)

        menu.addItem(.separator())

        let diagnostic = NSMenuItem(title: "Diagnostic Log", action: nil, keyEquivalent: "")
        let diagnosticMenu = NSMenu(title: "Diagnostic Log")

        let viewLog = NSMenuItem(
            title: "View Log…",
            action: #selector(showDiagnosticLog),
            keyEquivalent: ""
        )
        viewLog.target = self
        diagnosticMenu.addItem(viewLog)

        let copyLog = NSMenuItem(
            title: "Copy Log",
            action: #selector(copyDiagnosticLog),
            keyEquivalent: ""
        )
        copyLog.target = self
        diagnosticMenu.addItem(copyLog)

        let revealLog = NSMenuItem(
            title: "Show in Finder",
            action: #selector(revealDiagnosticLog),
            keyEquivalent: ""
        )
        revealLog.target = self
        diagnosticMenu.addItem(revealLog)

        diagnostic.submenu = diagnosticMenu
        menu.addItem(diagnostic)

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: "Quit Apple Music Lyrics",
            action: #selector(quit),
            keyEquivalent: "q"
        )
        quit.target = self
        menu.addItem(quit)
    }

    /// A small grey title above a group of menu items.
    private static func sectionHeader(_ title: String) -> NSMenuItem {
        if #available(macOS 14.0, *) {
            return .sectionHeader(title: title)
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func makeExportMenu() -> NSMenu {
        let exportMenu = NSMenu(title: "Export Lyrics")
        for format in LyricsExportFormat.allCases {
            let item = NSMenuItem(
                title: "Export as \(format.title)…",
                action: #selector(exportLyrics(_:)),
                keyEquivalent: format == .lrc ? "e" : ""
            )
            item.target = self
            item.tag = format.rawValue
            exportMenu.addItem(item)
        }
        exportMenu.addItem(.separator())

        let copy = NSMenuItem(
            title: "Copy Lyrics",
            action: #selector(copyLyrics),
            keyEquivalent: ""
        )
        copy.target = self
        exportMenu.addItem(copy)

        exportMenu.addItem(.separator())
        exportTranslationItem.state = AppPreferences.exportIncludeTranslation ? .on : .off
        exportTransliterationItem.state = AppPreferences.exportIncludeTransliteration ? .on : .off
        exportMenu.addItem(exportTranslationItem)
        exportMenu.addItem(exportTransliterationItem)
        return exportMenu
    }

    @objc private func toggleFloatingLock() {
        onToggleFloatingLock?()
    }

    @objc private func toggleFloatingClickThrough() {
        onToggleFloatingClickThrough?()
    }

    // MARK: - Public updates

    private var lastStatus: AppStatus?

    func apply(status: AppStatus) {
        lastStatus = status
        if case .showing(let track, let lyrics, _) = status {
            exportableTrack = track
            exportableLyrics = lyrics
        } else {
            exportableTrack = nil
            exportableLyrics = nil
        }

        switch status {
        case .idle:
            setTitle("♪")
            playerView.update(track: nil, message: "Not Playing")

        case .musicNotRunning:
            setTitle("♪ Music")
            playerView.update(track: nil, message: "Open Music and start playing")

        case .stopped:
            setTitle("♪ Stopped")
            playerView.update(track: nil, message: "Playback stopped")

        case .loadingLyrics(let track):
            setTitle(truncate("… \(track.title)"))
            playerView.update(track: track)

        case .showing(let track, let lyrics, let currentLine):
            playerView.update(track: track, artworkURL: lyrics.artworkURL)
            if AppPreferences.menuBarLyricsMode == .off {
                setTitle(track.state == .paused ? "⏸" : "♪")
            } else if lyrics.isSynced, lyrics.lineIndex(at: track.position) != nil {
                updateKaraokeProgress(track: track, lyrics: lyrics)
            } else {
                let prefix = track.state == .paused ? "⏸ " : ""
                let display = currentLine.isEmpty ? track.displayName : menuBarText(for: currentLine, in: lyrics)
                setTitle(truncate(prefix + display))
            }

        case .noLyrics(let track):
            let prefix = track.state == .paused ? "⏸ " : "♪ "
            setTitle(truncate(prefix + track.displayName))
            playerView.update(track: track)

        case .error(let message):
            setTitle("♪ Error")
            playerView.update(track: nil, message: message)
        }
    }

    // MARK: - Helpers

    private func setTitle(_ title: String) {
        if isMenuOpen {
            deferredTitleUpdate = { [weak self] in self?.setTitle(title) }
            return
        }
        let showsText = AppPreferences.menuBarLyricsVisible && title != "♪" && title != "⏸"
        if statusItem.isVisible != showsText { statusItem.isVisible = showsText }
        guard statusItem.button?.title != title || !karaokeTitleView.isHidden else { return }
        karaokeTitleView.deactivate()
        karaokeTitleView.isHidden = true
        statusItem.length = NSStatusItem.variableLength
        statusItem.button?.title = title
        statusItem.button?.setAccessibilityLabel(title)
    }

    private func setKaraokeTitle(line: LyricLine, track: TrackInfo) {
        if isMenuOpen {
            deferredTitleUpdate = { [weak self] in self?.setKaraokeTitle(line: line, track: track) }
            return
        }
        guard let button = statusItem.button else { return }
        let showsText = AppPreferences.menuBarLyricsVisible
        if statusItem.isVisible != showsText { statusItem.isVisible = showsText }
        guard showsText else {
            karaokeTitleView.deactivate()
            karaokeTitleView.isHidden = true
            return
        }

        let screen = button.window?.screen ?? NSScreen.main
        let screenWidth = screen?.frame.width ?? 1440
        let maximumWidth: CGFloat
        if let rightArea = screen?.auxiliaryTopRightArea, rightArea.width > 0 {
            // On notched MacBooks, status items share only the area to the
            // right of the camera housing. Keep lyrics to a small fraction of it.
            maximumWidth = min(200, max(160, rightArea.width * 0.25))
        } else if screenWidth <= 1800 {
            maximumWidth = 180
        } else {
            maximumWidth = 200
        }
        // Keep the width stable between lines without reserving excessive
        // menu bar space for short lyrics. Longer lines scroll within the view.
        if statusItem.length != maximumWidth { statusItem.length = maximumWidth }
        let displayText = karaokeTitleView.update(line: line, track: track, limit: 120)
        // The custom view draws the title. Keeping a second transparent copy
        // makes AppKit typeset it again for every status-item snapshot.
        if !button.attributedTitle.string.isEmpty { button.title = "" }
        if button.accessibilityLabel() != displayText { button.setAccessibilityLabel(displayText) }
        karaokeTitleView.isHidden = false
    }

    private func truncate(_ text: String, limit: Int = 48) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        let end = trimmed.index(trimmed.startIndex, offsetBy: limit - 1)
        return String(trimmed[..<end]) + "…"
    }

    // MARK: - Actions

    @objc private func refreshLyrics() {
        onRefreshLyrics?()
    }

    @objc private func showLyricsColorPanel(_ sender: NSMenuItem) {
        guard let preference = MenuBarLyricsColorPreference(rawValue: sender.tag) else { return }
        selectedColorPreference = preference
        let colorPanel = NSColorPanel.shared
        colorPanel.showsAlpha = true
        colorPanel.isContinuous = true
        colorPanel.color = preference.color
        colorPanel.setTarget(self)
        colorPanel.setAction(#selector(changeLyricsColor(_:)))
        NSApp.activate(ignoringOtherApps: true)
        colorPanel.makeKeyAndOrderFront(nil)
    }

    @objc private func changeLyricsColor(_ sender: NSColorPanel) {
        guard let selectedColorPreference else { return }
        selectedColorPreference.save(sender.color)
        karaokeTitleView.reloadColors()
    }

    @objc private func resetLyricsColors() {
        AppPreferences.resetMenuBarLyricsColors()
        karaokeTitleView.reloadColors()
        if let selectedColorPreference {
            NSColorPanel.shared.color = selectedColorPreference.color
        }
    }

    @objc private func checkForUpdates() {
        onCheckForUpdates?()
    }

    // MARK: - Lyrics export

    @objc private func exportLyrics(_ sender: NSMenuItem) {
        guard let format = LyricsExportFormat(rawValue: sender.tag),
              let lyrics = exportableLyrics,
              format.isAvailable(for: lyrics) else { return }
        let track = exportableTrack
        let text = LyricsExporter.export(
            lyrics,
            track: track,
            format: format,
            options: AppPreferences.lyricsExportOptions
        )

        let panel = NSSavePanel()
        panel.title = "Export Lyrics"
        panel.nameFieldStringValue = LyricsExporter.suggestedFilename(track: track, format: format)
        panel.allowedContentTypes = [format.contentType]
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                DiagnosticLogger.shared.info("Lyrics exported as \(format.fileExtension): \(url.path)")
            } catch {
                DiagnosticLogger.shared.warning("Lyrics export failed: \(error.localizedDescription)")
                let alert = NSAlert(error: error)
                alert.messageText = "Couldn’t Export Lyrics"
                alert.runModal()
            }
        }
    }

    @objc private func copyLyrics() {
        guard let lyrics = exportableLyrics,
              LyricsExportFormat.plainText.isAvailable(for: lyrics) else { return }
        let text = LyricsExporter.export(
            lyrics,
            track: exportableTrack,
            format: .plainText,
            options: AppPreferences.lyricsExportOptions
        )
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        DiagnosticLogger.shared.info("Lyrics copied to pasteboard")
    }

    @objc private func toggleImmersiveOnBuiltInDisplay(_ sender: NSMenuItem) {
        AppPreferences.immersiveOnBuiltInDisplay.toggle()
        sender.state = AppPreferences.immersiveOnBuiltInDisplay ? .on : .off
    }

    @objc private func toggleMenuBarSweep(_ sender: NSMenuItem) {
        AppPreferences.menuBarLyricsSweep.toggle()
        sender.state = AppPreferences.menuBarLyricsSweep ? .on : .off
        if let lastStatus { apply(status: lastStatus) }
    }

    @objc private func selectBackgroundBrightness(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let brightness = BackgroundBrightness(rawValue: raw) else { return }
        AppPreferences.backgroundBrightness = brightness
        sender.menu?.items.forEach { $0.state = ($0.representedObject as? String) == raw ? .on : .off }
    }

    @objc private func toggleMenuBarLyrics(_ sender: NSMenuItem) {
        AppPreferences.menuBarLyricsVisible.toggle()
        // Show or hide the options that only apply while lyrics are shown.
        rebuildMenu()
        if let lastStatus { apply(status: lastStatus) }
    }

    @objc private func selectMenuBarLyricsMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = MenuBarLyricsMode(rawValue: raw) else { return }
        AppPreferences.menuBarLyricsLanguage = mode
        sender.menu?.items.filter { $0.representedObject is String }
            .forEach { $0.state = ($0.representedObject as? String) == raw ? .on : .off }
        if let lastStatus { apply(status: lastStatus) }
    }

    @objc private func toggleExportTranslation() {
        AppPreferences.exportIncludeTranslation.toggle()
        exportTranslationItem.state = AppPreferences.exportIncludeTranslation ? .on : .off
    }

    @objc private func toggleExportTransliteration() {
        AppPreferences.exportIncludeTransliteration.toggle()
        exportTransliterationItem.state = AppPreferences.exportIncludeTransliteration ? .on : .off
    }

    @objc private func toggleFloating() {
        onToggleFloating?()
    }

    @objc private func toggleImmersive() {
        onToggleImmersive?()
    }

    @objc private func quit() {
        onQuit?()
    }

    @objc private func showDiagnosticLog() {
        let text = DiagnosticLogger.shared.contents()
        if diagnosticLogWindow == nil {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 680, height: 520))
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .noBorder

            let textView = NSTextView(frame: scroll.bounds)
            textView.isEditable = false
            textView.isSelectable = true
            textView.isRichText = false
            textView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
            textView.textContainerInset = NSSize(width: 10, height: 10)
            textView.string = text
            textView.autoresizingMask = [.width, .height]
            scroll.documentView = textView
            textView.scrollToEndOfDocument(nil)

            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 680, height: 520),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Apple Music Lyrics Diagnostic Log"
            window.contentView = scroll
            window.center()
            window.isReleasedWhenClosed = false
            diagnosticLogWindow = window
        } else if let scroll = diagnosticLogWindow?.contentView as? NSScrollView,
                  let textView = scroll.documentView as? NSTextView {
            textView.string = text
            textView.scrollToEndOfDocument(nil)
        }

        diagnosticLogWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func copyDiagnosticLog() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(DiagnosticLogger.shared.contents(), forType: .string)
        DiagnosticLogger.shared.info("Diagnostic log copied to pasteboard")
    }

    @objc private func revealDiagnosticLog() {
        DiagnosticLogger.shared.prepareFile()
        NSWorkspace.shared.activateFileViewerSelecting([DiagnosticLogger.shared.logFileURL])
    }

}

extension MenuBarController: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
        playerView.menuOpenedAt = ProcessInfo.processInfo.systemUptime
    }

    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
        playerView.menuOpenedAt = nil
        let update = deferredTitleUpdate
        deferredTitleUpdate = nil
        update?()
    }
}

extension MenuBarController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(exportLyrics(_:)):
            guard let lyrics = exportableLyrics,
                  let format = LyricsExportFormat(rawValue: menuItem.tag) else { return false }
            return format.isAvailable(for: lyrics)
        case #selector(copyLyrics):
            guard let lyrics = exportableLyrics else { return false }
            return LyricsExportFormat.plainText.isAvailable(for: lyrics)
        case #selector(checkForUpdates):
            return !isCheckingForUpdates
        default:
            return true
        }
    }
}

// MARK: - Menu player

private func isNewMenuClick(_ event: NSEvent, in control: NSView, openedAt: TimeInterval?) -> Bool {
    guard let openedAt, event.type == .leftMouseDown, event.timestamp > openedAt,
          let window = control.window else { return false }
    if let eventWindow = event.window, eventWindow !== window { return false }
    let point = event.window == nil
        ? window.convertPoint(fromScreen: event.locationInWindow)
        : event.locationInWindow
    return control.bounds.contains(control.convert(point, from: nil))
}

private final class MenuTransportButton: NSButton {
    var menuOpenedAt: TimeInterval?

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, isNewMenuClick(event, in: self, openedAt: menuOpenedAt) else { return }
        super.mouseDown(with: event)
    }
}

final class MenuSeekSlider: NSSlider {
    var menuOpenedAt: TimeInterval?
    private var trackKey: String? {
        didSet {
            if trackKey != oldValue { pressedTrackKey = nil }
        }
    }
    private(set) var isTrackingMouse = false
    private var pressedTrackKey: String?
    private var playbackPosition: TimeInterval = 0
    private var playbackDuration: TimeInterval = 0

    func updatePlayback(trackKey: String?, position: TimeInterval, duration: TimeInterval) {
        self.trackKey = trackKey
        playbackPosition = position
        playbackDuration = duration
        isEnabled = trackKey != nil && duration > 0
        if !isTrackingMouse { displayPlaybackPosition() }
    }

    private func displayPlaybackPosition() {
        maxValue = playbackDuration > 0 ? playbackDuration : 1
        doubleValue = playbackPosition
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let trackKey, isNewMenuClick(event, in: self, openedAt: menuOpenedAt) else { return }
        pressedTrackKey = trackKey
        isTrackingMouse = true
        defer {
            isTrackingMouse = false
            pressedTrackKey = nil
            displayPlaybackPosition()
        }
        super.mouseDown(with: event)
    }

    func canSendSeek(for event: NSEvent?) -> Bool {
        guard isEnabled, let trackKey, menuOpenedAt != nil else { return false }
        if isTrackingMouse { return pressedTrackKey == trackKey }
        // AppKit can deliver the status item's opening gesture to a custom
        // menu view. Accept mouse actions only from the slider's own press.
        switch event?.type {
        case .leftMouseDown, .leftMouseDragged, .leftMouseUp: return false
        default: return true
        }
    }
}

private final class CompactSliderCell: NSSliderCell {
    override var knobThickness: CGFloat { 10 }

    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let track = NSRect(x: rect.minX, y: rect.midY - 1.5, width: rect.width, height: 3)
        NSColor.separatorColor.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: track, xRadius: 1.5, yRadius: 1.5).fill()

        let range = maxValue - minValue
        let fraction = range > 0 ? CGFloat((doubleValue - minValue) / range) : 0
        guard fraction > 0 else { return }
        var filled = track
        filled.size.width = max(track.height, track.width * min(1, max(0, fraction)))
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: filled, xRadius: 1.5, yRadius: 1.5).fill()
    }

    override func drawKnob(_ knobRect: NSRect) {
        let diameter: CGFloat = 10
        let compactRect = NSRect(
            x: knobRect.midX - diameter / 2,
            y: knobRect.midY - diameter / 2,
            width: diameter,
            height: diameter
        )
        NSColor.controlAccentColor.setFill()
        NSBezierPath(ovalIn: compactRect).fill()
    }
}

private final class MenuPlayerView: NSView {
    private let artworkView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "Apple Music Lyrics")
    private let subtitleLabel = NSTextField(labelWithString: "Not Playing")
    private let previousButton = MenuTransportButton()
    private let playPauseButton = MenuTransportButton()
    private let nextButton = MenuTransportButton()
    private let slider = MenuSeekSlider()
    private let elapsedLabel = NSTextField(labelWithString: "0:00")
    private let remainingLabel = NSTextField(labelWithString: "-0:00")

    private var displayedTrackKey: String?
    private var displayedArtworkURL: URL?
    private var artworkTask: URLSessionDataTask?

    var menuOpenedAt: TimeInterval? {
        didSet {
            slider.menuOpenedAt = menuOpenedAt
            previousButton.menuOpenedAt = menuOpenedAt
            playPauseButton.menuOpenedAt = menuOpenedAt
            nextButton.menuOpenedAt = menuOpenedAt
        }
    }

    var onSeek: ((TimeInterval) -> Void)?
    var onPreviousTrack: (() -> Void)?
    var onTogglePlayPause: (() -> Void)?
    var onNextTrack: (() -> Void)?
    var onOpenMusic: (() -> Void)?

    override var intrinsicContentSize: NSSize {
        NSSize(width: 410, height: 126)
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 410, height: 126))
        configure()
        update(track: nil, message: "Not Playing")
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for view in [artworkView, titleLabel, subtitleLabel] {
            addCursorRect(convert(view.bounds, from: view), cursor: .pointingHand)
        }
    }

    deinit {
        artworkTask?.cancel()
    }

    private func configure() {
        artworkView.translatesAutoresizingMaskIntoConstraints = false
        artworkView.wantsLayer = true
        artworkView.layer?.cornerRadius = 8
        artworkView.layer?.masksToBounds = true
        artworkView.imageScaling = .scaleProportionallyUpOrDown
        setArtworkPlaceholder()

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.font = .systemFont(ofSize: 12, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        for view in [artworkView, titleLabel, subtitleLabel] {
            view.addGestureRecognizer(
                NSClickGestureRecognizer(target: self, action: #selector(openMusic))
            )
            view.toolTip = "Open Apple Music"
            view.setAccessibilityRole(.button)
            view.setAccessibilityLabel("Open Apple Music")
        }

        configureButton(
            previousButton,
            symbol: "backward.fill",
            toolTip: "Previous",
            action: #selector(previousTrack),
            pointSize: 16
        )
        configureButton(
            playPauseButton,
            symbol: "play.fill",
            toolTip: "Play",
            action: #selector(togglePlayPause),
            pointSize: 19
        )
        configureButton(
            nextButton,
            symbol: "forward.fill",
            toolTip: "Next",
            action: #selector(nextTrack),
            pointSize: 16
        )

        let controls = NSStackView(views: [previousButton, playPauseButton, nextButton])
        controls.orientation = .horizontal
        controls.alignment = .centerY
        controls.distribution = .equalSpacing
        controls.spacing = 16
        controls.translatesAutoresizingMaskIntoConstraints = false

        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.cell = CompactSliderCell()
        slider.minValue = 0
        slider.maxValue = 1
        slider.sliderType = .linear
        slider.controlSize = .small
        slider.isContinuous = false
        slider.target = self
        slider.action = #selector(seek(_:))
        slider.toolTip = "Playback Position"

        for label in [elapsedLabel, remainingLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
        }
        remainingLabel.alignment = .right

        addSubview(artworkView)
        addSubview(titleLabel)
        addSubview(subtitleLabel)
        addSubview(controls)
        addSubview(slider)
        addSubview(elapsedLabel)
        addSubview(remainingLabel)

        NSLayoutConstraint.activate([
            artworkView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            artworkView.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            artworkView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            artworkView.widthAnchor.constraint(equalTo: artworkView.heightAnchor),

            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            titleLabel.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),

            controls.centerXAnchor.constraint(equalTo: slider.centerXAnchor),
            controls.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 1),
            controls.heightAnchor.constraint(equalToConstant: 30),

            slider.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 14),
            slider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            slider.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20),

            elapsedLabel.leadingAnchor.constraint(equalTo: slider.leadingAnchor),
            elapsedLabel.topAnchor.constraint(equalTo: slider.bottomAnchor),
            remainingLabel.trailingAnchor.constraint(equalTo: slider.trailingAnchor),
            remainingLabel.topAnchor.constraint(equalTo: slider.bottomAnchor)
        ])
    }

    private func configureButton(
        _ button: NSButton,
        symbol: String,
        toolTip: String,
        action: Selector,
        pointSize: CGFloat = 18
    ) {
        button.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: toolTip
        )?.withSymbolConfiguration(.init(pointSize: pointSize, weight: .semibold))
        button.imagePosition = .imageOnly
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.contentTintColor = NSColor.labelColor.withAlphaComponent(0.84)
        button.toolTip = toolTip
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: button === playPauseButton ? 40 : 34),
            button.heightAnchor.constraint(equalToConstant: 30)
        ])
    }

    func update(track: TrackInfo?, artworkURL: URL? = nil, message: String? = nil) {
        guard let track else {
            displayedTrackKey = nil
            displayedArtworkURL = nil
            artworkTask?.cancel()
            artworkTask = nil
            titleLabel.stringValue = "Apple Music Lyrics"
            subtitleLabel.stringValue = message ?? "Not Playing"
            setArtworkPlaceholder()
            for button in [previousButton, playPauseButton, nextButton] {
                button.isEnabled = false
            }
            slider.updatePlayback(trackKey: nil, position: 0, duration: 0)
            elapsedLabel.stringValue = "0:00"
            remainingLabel.stringValue = "-0:00"
            return
        }

        let trackChanged = displayedTrackKey != track.identityKey
        displayedTrackKey = track.identityKey
        titleLabel.stringValue = track.title
        if track.artist.isEmpty {
            subtitleLabel.stringValue = track.album
        } else if track.album.isEmpty {
            subtitleLabel.stringValue = track.artist
        } else {
            subtitleLabel.stringValue = "\(track.artist) · \(track.album)"
        }

        for button in [previousButton, playPauseButton, nextButton] {
            button.isEnabled = true
        }
        let isPlaying = track.state == .playing
        let playPauseToolTip = isPlaying ? "Pause" : "Play"
        playPauseButton.image = NSImage(
            systemSymbolName: isPlaying ? "pause.fill" : "play.fill",
            accessibilityDescription: playPauseToolTip
        )?.withSymbolConfiguration(.init(pointSize: 19, weight: .semibold))
        playPauseButton.toolTip = playPauseToolTip

        let duration = max(0, track.duration)
        let position = min(duration, max(0, track.position))
        slider.updatePlayback(trackKey: track.identityKey, position: position, duration: duration)
        elapsedLabel.stringValue = formatTime(position)
        remainingLabel.stringValue = "-" + formatTime(max(0, duration - position))

        if trackChanged {
            displayedArtworkURL = nil
            artworkTask?.cancel()
            artworkTask = nil
            setArtworkPlaceholder()
        }
        if let artworkURL, displayedArtworkURL != artworkURL {
            loadArtwork(from: artworkURL)
        }
    }

    private func formatTime(_ time: TimeInterval) -> String {
        let seconds = max(0, Int(time.rounded(.down)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func setArtworkPlaceholder() {
        artworkView.image = NSImage(
            systemSymbolName: "music.note",
            accessibilityDescription: "Album Artwork"
        )?.withSymbolConfiguration(.init(pointSize: 26, weight: .medium))
        artworkView.contentTintColor = NSColor.secondaryLabelColor.withAlphaComponent(0.62)
        artworkView.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
    }

    private func loadArtwork(from url: URL) {
        displayedArtworkURL = url
        artworkTask?.cancel()
        var request = URLRequest(url: url)
        request.cachePolicy = .returnCacheDataElseLoad
        request.timeoutInterval = 10
        artworkTask = URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            guard let data, let image = NSImage(data: data) else { return }
            DispatchQueue.main.async {
                guard self?.displayedArtworkURL == url else { return }
                self?.artworkView.image = image
                self?.artworkView.contentTintColor = nil
                self?.artworkView.layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
        artworkTask?.resume()
    }

    @objc private func previousTrack(_ sender: Any?) {
        onPreviousTrack?()
    }

    @objc private func openMusic(_ sender: Any?) {
        onOpenMusic?()
    }

    @objc private func togglePlayPause(_ sender: Any?) {
        onTogglePlayPause?()
    }

    @objc private func nextTrack(_ sender: Any?) {
        onNextTrack?()
    }

    @objc private func seek(_ sender: MenuSeekSlider) {
        guard sender.canSendSeek(for: NSApp.currentEvent), sender.doubleValue.isFinite else { return }
        onSeek?(sender.doubleValue)
    }
}

// MARK: - Smooth menu bar karaoke

/// Uses Core Animation for the highlight and horizontal scroll between playback samples.
private final class KaraokeStatusTitleView: NSView {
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
    private var retired: [(layer: CALayer, removeAt: CFTimeInterval)] = []
    private var fadePurgeTimer: Timer?
    private var activeColor = AppPreferences.menuBarLyricsActiveColor
    private var inactiveColor = AppPreferences.menuBarLyricsInactiveColor
    private var attributedCache: [String: (upcoming: NSAttributedString, sung: NSAttributedString)] = [:]

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.contentsScale = Self.displayScale
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.contentsScale = Self.displayScale
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    deinit {
        fadePurgeTimer?.invalidate()
        removeAllLineLayers()
    }

    private static var displayScale: CGFloat {
        NSScreen.main?.backingScaleFactor ?? 2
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
            retireCurrentLine(
                fade: current != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            )
            current = makeLineLayers()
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
        attributedCache.removeAll()
        guard let current else { return }
        let upcoming = attributedUpcoming(for: displayText)
        let sung = attributedSung(for: displayText)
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
        let scale = Self.displayScale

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
        if fade {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            current.container.opacity = 0
            CATransaction.commit()
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = 1
            animation.toValue = 0
            animation.duration = Self.lineTransitionDuration
            current.container.add(animation, forKey: "fadeOut")
            retired.append((current.container, CACurrentMediaTime() + Self.lineTransitionDuration))
            scheduleFadePurge()
        } else {
            current.container.removeFromSuperlayer()
        }
    }

    private func scheduleFadePurge() {
        guard fadePurgeTimer == nil, let deadline = retired.first?.removeAt else { return }
        let timer = Timer(timeInterval: max(0.001, deadline - CACurrentMediaTime()), repeats: false) { [weak self] _ in
            guard let self else { return }
            self.fadePurgeTimer = nil
            let now = CACurrentMediaTime()
            self.retired.removeAll { entry in
                guard now >= entry.removeAt else { return false }
                entry.layer.removeFromSuperlayer()
                return true
            }
            self.scheduleFadePurge()
        }
        fadePurgeTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func removeAllLineLayers() {
        current?.container.removeFromSuperlayer()
        current = nil
        for entry in retired { entry.layer.removeFromSuperlayer() }
        retired.removeAll()
    }

    // MARK: Layout and animation

    private func layoutLine(at now: CFTimeInterval) {
        guard let current else { return }
        laidOutSize = bounds.size
        let position = interpolatedPosition(at: now)
        let height = textSize.height
        let width = textSize.width
        let padding: CGFloat = 7
        let y = floor((bounds.height - height) / 2)
        let scrollable = width > bounds.width - padding * 2

        // Sung fraction of the line at `position`; piecewise linear between
        // glyph boundaries, which is exactly what the keyframes sample.
        let lineEnd = segments.map(\.end).max() ?? position
        let sungNow = Self.sungWidth(
            segments: segments, prefixLength: prefixLength, prefixWidth: prefixWidth, position: position
        )

        current.container.removeAllAnimations()
        current.mask.removeAllAnimations()

        let duration = lineEnd - position
        if isPlaying, duration > 0.05 {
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
        var times: [TimeInterval] = [position, end]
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
        upcomingAttributed = makeAttributedString(for: displayText, color: inactiveColor)
        sungAttributed = makeAttributedString(for: displayText, color: activeColor)
        attributedCache[displayText] = (upcomingAttributed, sungAttributed)
        if attributedCache.count > 8 { attributedCache.removeAll(keepingCapacity: true) }
        if let current {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            current.upcoming.string = upcomingAttributed
            current.sung.string = sungAttributed
            current.upcoming.frame = CGRect(x: 0, y: 0, width: textSize.width, height: textSize.height)
            current.sung.frame = current.upcoming.frame
            current.mask.bounds = CGRect(x: 0, y: 0, width: 0, height: textSize.height)
            current.mask.position = CGPoint(x: 0, y: textSize.height / 2)
            current.container.bounds = CGRect(x: 0, y: 0, width: textSize.width, height: textSize.height)
            CATransaction.commit()
        }
    }

    private var upcomingAttributed = NSAttributedString()
    private var sungAttributed = NSAttributedString()

    private func attributedUpcoming(for text: String) -> NSAttributedString {
        if let cached = attributedCache[text] { return cached.upcoming }
        return makeAttributedString(for: text, color: inactiveColor)
    }

    private func attributedSung(for text: String) -> NSAttributedString {
        if let cached = attributedCache[text] { return cached.sung }
        return makeAttributedString(for: text, color: activeColor)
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
