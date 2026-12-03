import AppKit
import QuartzCore

private enum MenuBarLyricsColorPreference: Int, CaseIterable {
    case active
    case inactive

    var title: String {
        switch self {
        case .active: return "高亮歌词颜色…"
        case .inactive: return "未高亮歌词颜色…"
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
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private let karaokeTitleView = KaraokeStatusTitleView()
    private let playerItem = NSMenuItem()
    private let playerView = MenuPlayerView()
    private let checkForUpdatesItem = NSMenuItem(
        title: "检查更新…",
        action: #selector(checkForUpdates),
        keyEquivalent: ""
    )

    private let floatingItem = NSMenuItem(
        title: "浮动歌词",
        action: #selector(toggleFloating),
        keyEquivalent: "l"
    )
    private let lockFloatingItem = NSMenuItem(
        title: "锁定浮动歌词",
        action: #selector(toggleFloatingLock),
        keyEquivalent: "k"
    )
    private let clickThroughItem = NSMenuItem(
        title: "鼠标穿透浮动歌词",
        action: #selector(toggleFloatingClickThrough),
        keyEquivalent: ""
    )

    private let exportItem = NSMenuItem(title: "导出歌词", action: nil, keyEquivalent: "")
    private let exportTranslationItem = NSMenuItem(
        title: "包含翻译",
        action: #selector(toggleExportTranslation),
        keyEquivalent: ""
    )
    private let exportTransliterationItem = NSMenuItem(
        title: "包含音译",
        action: #selector(toggleExportTransliteration),
        keyEquivalent: ""
    )

    private var diagnosticLogWindow: NSWindow?
    private var isCheckingForUpdates = false
    private var exportableLyrics: LyricsDocument?
    private var exportableTrack: TrackInfo?
    private var floatingVisible = false
    private var selectedColorPreference: MenuBarLyricsColorPreference?

    var onRefreshLyrics: (() -> Void)?
    var onCheckForUpdates: (() -> Void)?
    var onToggleFloating: (() -> Void)?
    var onToggleFloatingLock: (() -> Void)?
    var onToggleFloatingClickThrough: (() -> Void)?
    var onSeek: ((TimeInterval) -> Void)?
    var onPreviousTrack: (() -> Void)?
    var onTogglePlayPause: (() -> Void)?
    var onNextTrack: (() -> Void)?
    var onOpenMusic: (() -> Void)?
    var onQuit: (() -> Void)?

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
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
        setKaraokeTitle(line: lyrics.lines[index], track: track)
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
        checkForUpdatesItem.title = checking ? "正在检查更新…" : "检查更新…"
        checkForUpdatesItem.isEnabled = !checking
        isCheckingForUpdates = checking
    }

    private func configureStatusItem() {
        if let button = statusItem.button {
            button.title = "♪"
            button.toolTip = "Apple Music Lyrics"
            button.font = NSFont.menuBarFont(ofSize: 13)
            button.imagePosition = .imageLeading
            button.wantsLayer = true
            karaokeTitleView.frame = button.bounds
            karaokeTitleView.autoresizingMask = [.width, .height]
            karaokeTitleView.isHidden = true
            button.addSubview(karaokeTitleView)
        }
        statusItem.menu = menu
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        menu.addItem(playerItem)
        menu.addItem(.separator())

        menu.addItem(floatingItem)
        menu.addItem(lockFloatingItem)
        menu.addItem(clickThroughItem)

        let refresh = NSMenuItem(
            title: "刷新歌词",
            action: #selector(refreshLyrics),
            keyEquivalent: "r"
        )
        refresh.target = self
        menu.addItem(refresh)

        exportItem.submenu = makeExportMenu()
        menu.addItem(exportItem)

        menu.addItem(.separator())
        for preference in MenuBarLyricsColorPreference.allCases {
            let item = NSMenuItem(
                title: preference.title,
                action: #selector(showLyricsColorPanel(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = preference.rawValue
            menu.addItem(item)
        }
        let resetColors = NSMenuItem(
            title: "恢复默认歌词颜色",
            action: #selector(resetLyricsColors),
            keyEquivalent: ""
        )
        resetColors.target = self
        menu.addItem(resetColors)

        menu.addItem(.separator())

        let diagnostic = NSMenuItem(title: "诊断日志", action: nil, keyEquivalent: "")
        let diagnosticMenu = NSMenu(title: "诊断日志")

        let viewLog = NSMenuItem(
            title: "查看日志…",
            action: #selector(showDiagnosticLog),
            keyEquivalent: ""
        )
        viewLog.target = self
        diagnosticMenu.addItem(viewLog)

        let copyLog = NSMenuItem(
            title: "复制日志",
            action: #selector(copyDiagnosticLog),
            keyEquivalent: ""
        )
        copyLog.target = self
        diagnosticMenu.addItem(copyLog)

        let revealLog = NSMenuItem(
            title: "在访达中显示",
            action: #selector(revealDiagnosticLog),
            keyEquivalent: ""
        )
        revealLog.target = self
        diagnosticMenu.addItem(revealLog)

        diagnostic.submenu = diagnosticMenu
        menu.addItem(diagnostic)
        menu.addItem(checkForUpdatesItem)

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: "退出 Apple Music Lyrics",
            action: #selector(quit),
            keyEquivalent: "q"
        )
        quit.target = self
        menu.addItem(quit)
    }

    private func makeExportMenu() -> NSMenu {
        let exportMenu = NSMenu(title: "导出歌词")
        for format in LyricsExportFormat.allCases {
            let item = NSMenuItem(
                title: "导出为 \(format.title)…",
                action: #selector(exportLyrics(_:)),
                keyEquivalent: format == .lrc ? "e" : ""
            )
            item.target = self
            item.tag = format.rawValue
            exportMenu.addItem(item)
        }
        exportMenu.addItem(.separator())

        let copy = NSMenuItem(
            title: "拷贝歌词",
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

    func apply(status: AppStatus) {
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
            playerView.update(track: nil, message: "未播放歌曲")

        case .musicNotRunning:
            setTitle("♪ Music")
            playerView.update(track: nil, message: "打开“音乐”并开始播放")

        case .stopped:
            setTitle("♪ 已停止")
            playerView.update(track: nil, message: "播放已停止")

        case .loadingLyrics(let track):
            setTitle(truncate("… \(track.title)"))
            playerView.update(track: track)

        case .showing(let track, let lyrics, let currentLine):
            playerView.update(track: track, artworkURL: lyrics.artworkURL)
            if lyrics.isSynced, lyrics.lineIndex(at: track.position) != nil {
                updateKaraokeProgress(track: track, lyrics: lyrics)
            } else {
                let prefix = track.state == .paused ? "⏸ " : ""
                let display = currentLine.isEmpty ? track.displayName : currentLine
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
        karaokeTitleView.deactivate()
        karaokeTitleView.isHidden = true
        statusItem.length = NSStatusItem.variableLength
        statusItem.button?.title = title
    }

    private func setKaraokeTitle(line: LyricLine, track: TrackInfo) {
        guard let button = statusItem.button else { return }

        let displayText = karaokeTitleView.update(line: line, track: track, limit: 120)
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
        statusItem.length = maximumWidth
        if button.attributedTitle.string != displayText {
            button.attributedTitle = NSAttributedString(
                string: displayText,
                attributes: [
                    .font: NSFont.menuBarFont(ofSize: 13),
                    .foregroundColor: NSColor.clear
                ]
            )
        }
        karaokeTitleView.isHidden = false
        karaokeTitleView.needsDisplay = true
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
        panel.title = "导出歌词"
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
                alert.messageText = "导出歌词失败"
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
            window.title = "Apple Music Lyrics 诊断日志"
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
