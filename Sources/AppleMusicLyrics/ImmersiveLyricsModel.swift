import AppKit
import Combine
import QuartzCore
import SwiftUI

/// One row in the immersive lyrics column: a sung line or the three-dot
/// interlude Apple Music shows during long instrumental gaps.
struct LyricDisplayItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case line(LyricLine)
        case interlude
    }

    let id: Int
    let kind: Kind
    let start: TimeInterval
    let end: TimeInterval

    var line: LyricLine? {
        if case .line(let line) = kind { return line }
        return nil
    }

    static let minimumInterludeGap: TimeInterval = 4.5
    static let minimumIntro: TimeInterval = 4.0

    static func makeItems(from document: LyricsDocument) -> [LyricDisplayItem] {
        guard document.isSynced else {
            let text = document.plainText
                ?? document.lines.map(\.text).joined(separator: "\n")
            return text
                .components(separatedBy: .newlines)
                .enumerated()
                .map { index, text in
                    LyricDisplayItem(
                        id: index,
                        kind: .line(LyricLine(time: 0, text: text)),
                        start: 0,
                        end: 0
                    )
                }
        }

        let lines = document.lines.sorted { $0.time < $1.time }
        var items: [LyricDisplayItem] = []
        func append(_ kind: Kind, _ start: TimeInterval, _ end: TimeInterval) {
            items.append(LyricDisplayItem(id: items.count, kind: kind, start: start, end: end))
        }

        if let first = lines.first(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }),
           first.time >= minimumIntro {
            append(.interlude, 0, first.time)
        }

        for (index, line) in lines.enumerated() {
            let next = index + 1 < lines.count ? lines[index + 1] : nil
            let isEmpty = line.text.trimmingCharacters(in: .whitespaces).isEmpty
            if isEmpty {
                // Empty LRC rows mark instrumental breaks.
                if let next, next.time - line.time >= 3, !items.isEmpty {
                    append(.interlude, line.time, next.time)
                }
                continue
            }
            let lineEnd: TimeInterval
            if let lastWord = line.words.last {
                lineEnd = max(line.time, lastWord.end)
            } else {
                lineEnd = next?.time ?? line.time + 5
            }
            append(.line(line), line.time, lineEnd)

            if let next, !line.words.isEmpty,
               !next.text.trimmingCharacters(in: .whitespaces).isEmpty,
               next.time - lineEnd >= minimumInterludeGap {
                append(.interlude, lineEnd, next.time)
            }
        }
        return items
    }
}

/// One editable row in the translation editor.
struct TranslationEditorRow: Identifiable, Equatable {
    let id: Int
    let original: String
    let translation: String
}

struct TranslationEditorRequest: Identifiable {
    let id = UUID()
    let rows: [TranslationEditorRow]
    let focusIndex: Int?
}

@MainActor
final class ImmersiveLyricsModel: ObservableObject {
    // Track and lyrics
    @Published private(set) var track: TrackInfo?
    @Published private(set) var items: [LyricDisplayItem] = []
    @Published private(set) var isSynced = false
    @Published private(set) var hasExactWordTiming = false
    @Published private(set) var lyricsSource = "none"
    @Published private(set) var statusMessage: String?
    @Published private(set) var activeIndex: Int?

    // Artwork
    @Published private(set) var artwork: NSImage?
    @Published private(set) var palette: ArtworkPalette = .fallback

    // Player state
    @Published private(set) var isPlaying = false
    @Published private(set) var extras = MusicExtras()

    // Presentation
    @Published var showTranslation: Bool {
        didSet { UserDefaults.standard.set(showTranslation, forKey: Self.showTranslationKey) }
    }
    @Published var showLyrics = true
    @Published private(set) var chromeVisible = true
    @Published private(set) var manualScrollOffset: CGFloat = 0
    @Published private(set) var isUserScrolling = false
    var isScrubbing = false
    @Published var isAirPlayPickerOpen = false {
        didSet {
            if isAirPlayPickerOpen {
                chromeHideWork?.cancel()
                chromeHideWork = nil
            } else if isActive {
                pokeChrome()
            }
        }
    }
    @Published var translationEditor: TranslationEditorRequest?
    /// Source language (BCP-47) that macOS can translate once downloaded.
    @Published private(set) var downloadableLanguage: String?
    /// Incremented to ask the view to show the system download prompt.
    @Published private(set) var translationDownloadRequest = 0
    /// Allowed manual scroll range, published by the lyrics column.
    var scrollLimit: ClosedRange<CGFloat> = -2000 ... 2000

    // Actions wired by the app delegate.
    var onSeek: ((TimeInterval) -> Void)?
    var onPreviousTrack: (() -> Void)?
    var onTogglePlayPause: (() -> Void)?
    var onNextTrack: (() -> Void)?
    var onRefreshLyrics: (() -> Void)?
    var onEditTranslations: ((TrackInfo, LyricsDocument) -> Void)?
    var onSaveTranslations: ((TrackInfo, [(original: String, translation: String)]) -> Void)?
    var onReloadLyrics: (() -> Void)?
    var onRevealLyricsFolder: (() -> Void)?
    var onShowCompactLyrics: (() -> Void)?
    var onClose: (() -> Void)?
    var onChromeHidden: (() -> Void)?
    /// Called when the playback position jumps (seek, track change, resync),
    /// so views animating the clock on their own can resync. The song-clock
    /// views register through `addClockJumpObserver` instead, so several
    /// of them (and the progress bar, which uses this) all hear every jump;
    /// a single slot would be overwritten by whoever registers last.
    var onClockJump: (() -> Void)?
    private var clockJumpObservers: [UUID: () -> Void] = [:]

    func addClockJumpObserver(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        clockJumpObservers[id] = handler
        return id
    }

    func removeClockJumpObserver(_ id: UUID) {
        clockJumpObservers[id] = nil
    }

    private func notifyClockJump() {
        onClockJump?()
        clockJumpObservers.values.forEach { $0() }
    }

    private static let showTranslationKey = "immersiveLyrics.showTranslation"
    /// Lines move slightly before they are sung, as in Music.app.
    static let scrollLead: TimeInterval = 0.12

    private struct ArtworkRequest: Equatable {
        let trackKey: String
        let url: URL?
    }

    typealias ArtworkLoader = (URL?, @escaping (NSImage?) -> Void) -> Void
    private let extrasService: MusicExtrasService
    private let artworkLoader: ArtworkLoader
    private var document: LyricsDocument = .empty
    private var artworkRequest: ArtworkRequest?
    private var artworkGeneration = UUID()
    private var basePosition: TimeInterval = 0
    private var sampledAt: CFTimeInterval = CACurrentMediaTime()
    private var pendingSeekUntil: CFTimeInterval?
    private var tickTimer: Timer?
    private var extrasTimer: Timer?
    private var chromeHideWork: DispatchWorkItem?
    private var chromeHideDeadline: CFTimeInterval = 0
    private var scrollResetWork: DispatchWorkItem?
    private var scrollReturnWork: DispatchWorkItem?
    private var pendingExtrasUntil: CFTimeInterval = 0
    private(set) var isActive = false

    init(artworkLoader: ArtworkLoader? = nil) {
        let extrasService = MusicExtrasService()
        self.extrasService = extrasService
        self.artworkLoader = artworkLoader ?? extrasService.fetchArtwork
        showTranslation = UserDefaults.standard.object(forKey: Self.showTranslationKey) as? Bool ?? true
    }

    // MARK: - Lifecycle

    func activate() {
        guard !isActive else { return }
        isActive = true
        tick()
        // Volume, shuffle, repeat and favourite come from an AppleScript
        // call that costs CPU here and in Music: every 3 s while the
        // controls are on screen, otherwise every 15 s.
        let extras = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.chromeVisible || CACurrentMediaTime() - self.lastExtrasFetch >= 15 {
                    self.refreshExtras()
                }
            }
        }
        RunLoop.main.add(extras, forMode: .common)
        extrasTimer = extras
        refreshExtras()
        loadArtworkIfNeeded()
        pokeChrome()
        offerDownloadOnce()
    }

    func deactivate() {
        isActive = false
        artworkRequest = nil
        artworkGeneration = UUID()
        if isAirPlayPickerOpen { isAirPlayPickerOpen = false }
        chromeHideWork?.cancel()
        chromeHideWork = nil
        scrollReturnWork?.cancel()
        scrollReturnWork = nil
        tickTimer?.invalidate()
        tickTimer = nil
        extrasTimer?.invalidate()
        extrasTimer = nil
    }

    /// Frees the cover image once the window is gone; `activate()` loads it
    /// again. The palette is kept so the next open starts in the right colors.
    func releaseArtwork() {
        guard !isActive else { return }
        artwork = nil
    }

    // MARK: - Input from the app delegate

    func apply(status: AppStatus) {
        switch status {
        case .idle:
            update(track: nil, document: .empty, message: "Waiting for Music…")
        case .musicNotRunning:
            update(track: nil, document: .empty, message: "Music isn’t open")
        case .stopped:
            update(track: nil, document: .empty, message: "Nothing playing")
        case .loadingLyrics(let track):
            update(track: track, document: .empty, message: "Loading lyrics…")
        case .noLyrics(let track):
            update(track: track, document: .empty, message: "Lyrics aren’t available for this song")
        case .showing(let track, let lyrics, _):
            update(track: track, document: lyrics, message: nil)
        case .error(let message):
            update(track: track, document: document, message: message)
        }
    }

    private func update(track newTrack: TrackInfo?, document newDocument: LyricsDocument, message: String?) {
        let trackChanged = newTrack?.identityKey != track?.identityKey
        let resync: Bool
        if let newTrack {
            resync = ingestClock(newTrack, trackChanged: trackChanged)
        } else {
            resync = trackChanged
            pendingSeekUntil = nil
            basePosition = 0
            if isPlaying { isPlaying = false }
        }
        // Position is tracked by the clock above; republishing `track` for
        // every playback sample would re-render every row several times a second.
        if trackChanged || track?.duration != newTrack?.duration || track?.album != newTrack?.album {
            track = newTrack
        }
        if statusMessage != message { statusMessage = message }

        let lyricsChanged = newDocument != document || trackChanged
        if lyricsChanged {
            document = newDocument
            isSynced = newDocument.isSynced
            hasExactWordTiming = newDocument.wordTiming == .exact
            lyricsSource = newDocument.source
            let sameTrackReload = !trackChanged && !items.isEmpty && !newDocument.lines.isEmpty
            items = LyricDisplayItem.makeItems(from: newDocument)
            if !sameTrackReload {
                activeIndex = nil
                scrollReturnWork?.cancel()
                scrollReturnWork = nil
                manualScrollOffset = 0
                isUserScrolling = false
            }
            refreshDownloadableLanguage()
        }
        if lyricsChanged || resync { tick() }
        if resync { notifyClockJump() }
        if trackChanged {
            artwork = nil
            palette = .fallback
            refreshExtras()
        }
        if trackChanged || lyricsChanged { loadArtworkIfNeeded() }
    }

    // MARK: - Clock

    private func ingestClock(_ sample: TrackInfo, trackChanged: Bool) -> Bool {
        let now = CACurrentMediaTime()
        let playing = sample.state == .playing
        let estimated = position(at: now)
        let error = sample.position - estimated
        if let pendingSeekUntil, !trackChanged, now < pendingSeekUntil, abs(error) >= 0.8 {
            return false
        }
        pendingSeekUntil = nil

        let playbackChanged = isPlaying != playing
        let smooth = !trackChanged && !playbackChanged && playing && abs(error) < 0.25
        basePosition = smooth ? estimated + error * 0.08 : sample.position
        sampledAt = now
        if playbackChanged { isPlaying = playing }
        return trackChanged || playbackChanged || (!smooth && abs(error) > 0.001)
    }

    func position(at now: CFTimeInterval = CACurrentMediaTime()) -> TimeInterval {
        let position = max(0, basePosition + (isPlaying ? max(0, now - sampledAt) : 0))
        return duration > 0 ? min(position, duration) : position
    }

    var duration: TimeInterval { track?.duration ?? 0 }

    /// Updates the current row, then sleeps until the next row is due
    /// instead of polling every frame.
    private func tick() {
        tickTimer?.invalidate()
        tickTimer = nil
        guard isSynced, !items.isEmpty else {
            if activeIndex != nil { activeIndex = nil }
            return
        }
        let position = position() + Self.scrollLead
        var low = 0
        var high = items.count - 1
        var answer: Int?
        while low <= high {
            let mid = (low + high) / 2
            if items[mid].start <= position {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        if answer != activeIndex {
            activeIndex = answer
        }
        scheduleNextTick(after: answer)
    }

    private func scheduleNextTick(after index: Int?) {
        guard isActive, isPlaying else { return }
        let next = (index ?? -1) + 1
        guard items.indices.contains(next) else { return }
        let nextPosition = items[next].start - Self.scrollLead
        guard duration == 0 || nextPosition <= duration else { return }
        let delay = max(nextPosition - position(), 0.01)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.004
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    // MARK: - Artwork and extras

    private func loadArtworkIfNeeded() {
        guard isActive else { return }
        let request = track.map { ArtworkRequest(trackKey: $0.identityKey, url: document.artworkURL) }
        guard request != artworkRequest else { return }
        artworkRequest = request
        let generation = UUID()
        artworkGeneration = generation
        if let request { loadArtwork(request, generation: generation, retry: true) }
    }

    private func loadArtwork(_ request: ArtworkRequest, generation: UUID, retry: Bool) {
        guard isActive, artworkGeneration == generation else { return }
        artworkLoader(request.url) { [weak self] image in
            guard let self, self.isActive, self.artworkGeneration == generation else { return }
            if let image {
                self.artwork = image
                let palette = ArtworkPalette.make(from: image)
                withAnimation(.easeInOut(duration: 1.2)) { self.palette = palette }
            } else if retry && self.artwork == nil {
                // Music may expose the cover shortly after a track change.
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    self?.loadArtwork(request, generation: generation, retry: false)
                }
            }
        }
    }

    private var lastExtrasFetch: CFTimeInterval = 0

    private func refreshExtras() {
        guard isActive, CACurrentMediaTime() >= pendingExtrasUntil else { return }
        lastExtrasFetch = CACurrentMediaTime()
        extrasService.fetchExtras { [weak self] extras in
            guard let self, let extras, CACurrentMediaTime() >= self.pendingExtrasUntil else { return }
            if self.extras != extras { self.extras = extras }
        }
    }

    /// Optimistic local change; ignore polled values briefly so the control
    /// doesn't flicker back while Music applies it.
    private func holdExtras() {
        pendingExtrasUntil = CACurrentMediaTime() + 1.6
    }

    // MARK: - Playback actions

    func seek(to position: TimeInterval) {
        guard position.isFinite, duration > 0 else { return }
        let now = CACurrentMediaTime()
        let clamped = max(0, min(position, duration))
        pendingSeekUntil = now + 1.5
        basePosition = clamped
        sampledAt = now
        endManualScroll(animated: true)
        tick()
        notifyClockJump()
        onSeek?(clamped)
    }

    func togglePlayPause() {
        if track != nil {
            let now = CACurrentMediaTime()
            basePosition = position(at: now)
            sampledAt = now
            isPlaying.toggle()
            tick()
            notifyClockJump()
        }
        onTogglePlayPause?()
    }

    func previousTrack() { onPreviousTrack?() }
    func nextTrack() { onNextTrack?() }

    func toggleShuffle() {
        holdExtras()
        extras.shuffle.toggle()
        extrasService.setShuffle(extras.shuffle)
    }

    func cycleRepeat() {
        holdExtras()
        extras.repeatMode = extras.repeatMode.next
        extrasService.setRepeat(extras.repeatMode)
    }

    func setVolume(_ volume: Double) {
        holdExtras()
        extras.volume = volume
        extrasService.setVolume(volume)
    }

    func toggleMute() {
        holdExtras()
        extras.isMuted.toggle()
        extrasService.setMuted(extras.isMuted)
    }

    func toggleFavorite() {
        holdExtras()
        extras.favorited.toggle()
        extrasService.setFavorited(extras.favorited)
    }

    func openMusic() { extrasService.activateMusic() }

    nonisolated func fetchAirPlayDevices(maxAge: TimeInterval) async throws -> [MusicAirPlayDevice] {
        try await extrasService.fetchAirPlayDevices(maxAge: maxAge)
    }

    nonisolated func setAirPlayDeviceSelected(id: Int32, selected: Bool) async throws -> [MusicAirPlayDevice] {
        try await extrasService.setAirPlayDeviceSelected(id: id, selected: selected)
    }

    nonisolated func setAirPlayDeviceVolume(id: Int32, volume: Int) async throws -> [MusicAirPlayDevice] {
        try await extrasService.setAirPlayDeviceVolume(id: id, volume: volume)
    }

    /// Used by snapshot tests and previews, where Music.app is not queried.
    func setArtworkForPreview(_ image: NSImage) {
        artwork = image
        palette = ArtworkPalette.make(from: image)
    }

    /// Opens the full translations file in TextEdit.
    func editTranslationsFile() {
        guard let track else { return }
        onEditTranslations?(track, document)
    }

    // MARK: - Translation corrections

    /// Unique lyric lines with the translation currently shown for each.
    func translationRows() -> [TranslationEditorRow] {
        var seen = Set<String>()
        var rows: [TranslationEditorRow] = []
        for line in document.lines {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, seen.insert(UserLyricsStore.normalizeKey(text)).inserted else { continue }
            rows.append(TranslationEditorRow(id: rows.count, original: text, translation: line.translation ?? ""))
        }
        return rows
    }

    /// Shows the translation editor, scrolled to `line` (the current line by default).
    func openTranslationEditor(focusing line: String? = nil) {
        guard track != nil, !document.lines.isEmpty else { return }
        let rows = translationRows()
        let target = line ?? activeIndex.flatMap { items.indices.contains($0) ? items[$0].line?.text : nil }
        let key = target.map(UserLyricsStore.normalizeKey)
        let focus = key.flatMap { key in rows.firstIndex { UserLyricsStore.normalizeKey($0.original) == key } }
        endManualScroll(animated: false)
        translationEditor = TranslationEditorRequest(rows: rows, focusIndex: focus ?? (rows.isEmpty ? nil : 0))
    }

    /// Saves corrected translations. They show at once, are written to the
    /// user's translations file, and override every automatic source.
    func saveTranslations(_ changes: [(original: String, translation: String)]) {
        guard let track, !changes.isEmpty else { return }
        var map: [String: String] = [:]
        for change in changes {
            let value = change.translation.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { map[UserLyricsStore.normalizeKey(change.original)] = value }
        }
        if !map.isEmpty {
            let lines = document.lines.map { line -> LyricLine in
                guard let value = map[UserLyricsStore.normalizeKey(line.text)] else { return line }
                return LyricLine(
                    time: line.time,
                    text: line.text,
                    words: line.words,
                    translation: value,
                    transliteration: line.transliteration
                )
            }
            document = LyricsDocument(
                lines: lines,
                plainText: document.plainText,
                source: document.source,
                isSynced: document.isSynced,
                wordTiming: document.wordTiming,
                artworkURL: document.artworkURL
            )
            withAnimation(.spring(response: 0.5, dampingFraction: 0.86)) {
                items = LyricDisplayItem.makeItems(from: document)
            }
            if !showTranslation { showTranslation = true }
        }
        onSaveTranslations?(track, changes)
    }

    // MARK: - On-device translation languages

    private func refreshDownloadableLanguage() {
        let snapshot = document
        // Offer the download whenever some lines still lack a translation:
        // a song can have a few lines translated (by Apple or by hand) and
        // the rest waiting on the language model.
        guard snapshot.isSynced, !snapshot.lines.isEmpty,
              snapshot.lines.contains(where: { $0.translation == nil }) else {
            if downloadableLanguage != nil { downloadableLanguage = nil }
            return
        }
        Task { [weak self] in
            let language = await OnDeviceLyricsTranslator.downloadableSourceLanguage(for: snapshot)
            guard let self, self.document == snapshot else { return }
            if self.downloadableLanguage != language { self.downloadableLanguage = language }
            self.offerDownloadOnce()
        }
    }

    /// The first time a song in a language that isn't downloaded yet plays
    /// in the full-screen player, shows macOS's download prompt for it
    /// once; after that the download stays a button.
    private func offerDownloadOnce() {
        guard isActive, let language = downloadableLanguage,
              !AppPreferences.translationDownloadsOffered.contains(language) else { return }
        AppPreferences.translationDownloadsOffered.insert(language)
        DiagnosticLogger.shared.info("Offering on-device translation download; language=\(language)")
        requestTranslationDownload()
    }

    var downloadableLanguageName: String? {
        downloadableLanguage.flatMap { Locale.current.localizedString(forIdentifier: $0) }
    }

    /// Asks macOS to download the on-device model for this song's language.
    func requestTranslationDownload() {
        guard downloadableLanguage != nil else { return }
        translationDownloadRequest += 1
    }

    func translationLanguageReady() {
        downloadableLanguage = nil
        onReloadLyrics?()
    }

    // MARK: - Chrome and manual scrolling

    func pokeChrome() {
        guard isActive, !isAirPlayPickerOpen else { return }
        if !chromeVisible {
            withAnimation(.easeOut(duration: 0.25)) { chromeVisible = true }
            // The controls were hidden, so their values may be stale.
            if CACurrentMediaTime() - lastExtrasFetch > 2 { refreshExtras() }
        }
        chromeHideDeadline = CACurrentMediaTime() + 3
        if chromeHideWork == nil { scheduleChromeHide(after: 3) }
    }

    private func scheduleChromeHide(after delay: TimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.chromeHideWork = nil
                guard self.isActive, !self.isScrubbing, !self.isAirPlayPickerOpen else { return }
                let remaining = self.chromeHideDeadline - CACurrentMediaTime()
                if remaining > 0 {
                    self.scheduleChromeHide(after: remaining)
                    return
                }
                withAnimation(.easeInOut(duration: 0.6)) { self.chromeVisible = false }
                self.onChromeHidden?()
            }
        }
        chromeHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func scroll(by delta: CGFloat, limit: ClosedRange<CGFloat>) {
        guard isSynced || !items.isEmpty else { return }
        scrollReturnWork?.cancel()
        scrollReturnWork = nil
        isUserScrolling = true
        manualScrollOffset = min(max(manualScrollOffset + delta, limit.lowerBound), limit.upperBound)
        scrollResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.endManualScroll(animated: true) }
        }
        scrollResetWork = work
        if isSynced {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: work)
        }
    }

    /// How long the scroll-return spring takes to settle. The scrolling
    /// flag clears only after this, so the column stays in browsing mode
    /// (rows hosted and shown unfocused) until the offset lands.
    static var scrollReturnSettleDelay: TimeInterval {
        LyricsColumnView.spring(keyPath: "position.y", slow: true).settlingDuration
    }

    func endManualScroll(animated: Bool) {
        scrollResetWork?.cancel()
        scrollResetWork = nil
        guard isUserScrolling || manualScrollOffset != 0 else {
            scrollReturnWork?.cancel()
            scrollReturnWork = nil
            return
        }
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            // Clear only the offset here. Both values in one animation
            // block reach the column as their final state (offset 0, not
            // scrolling), so far rows would be hidden and released while
            // near rows are still springing back. Keeping the flag set
            // until the spring settles holds browsing mode for the flight.
            withAnimation(.spring(response: 0.7, dampingFraction: 0.86)) {
                manualScrollOffset = 0
            }
            scrollReturnWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.scrollReturnWork = nil
                    if self.isUserScrolling { self.isUserScrolling = false }
                }
            }
            scrollReturnWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.scrollReturnSettleDelay, execute: work)
        } else {
            scrollReturnWork?.cancel()
            scrollReturnWork = nil
            manualScrollOffset = 0
            isUserScrolling = false
        }
    }
}
