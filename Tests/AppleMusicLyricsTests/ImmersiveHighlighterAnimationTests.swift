import AppKit
import XCTest
@testable import AppleMusicLyrics

/// Regression tests for the full-screen highlighter fixes: rows must not
/// vanish before they are sung, interrupted animations must continue
/// from where they actually are, and the song clock must follow seeks
/// at once while absorbing small drift without stepping.
@MainActor
final class ImmersiveHighlighterAnimationTests: XCTestCase {
    private func state(
        isUserScrolling: Bool = false, manualScrollOffset: CGFloat = 0, fontSize: CGFloat = 36
    ) -> LyricsColumnState {
        LyricsColumnState(
            items: [], activeIndex: 0, isSynced: true, isUserScrolling: isUserScrolling,
            manualScrollOffset: manualScrollOffset, showTranslation: true,
            hasExactWordTiming: false, isPlaying: true,
            metrics: LyricsMetrics(fontSize: fontSize, width: 500), anchorFraction: 0.35
        )
    }

    func testRowOpacityTapersInsteadOfCuttingOff() {
        XCTAssertEqual(LyricsColumnView.rowOpacity(distance: 0, isSynced: true, browsing: false), 1)
        XCTAssertEqual(LyricsColumnView.rowOpacity(distance: 4, isSynced: true, browsing: false), 1)
        XCTAssertEqual(LyricsColumnView.rowOpacity(distance: 5, isSynced: true, browsing: false), 0.75)
        XCTAssertEqual(LyricsColumnView.rowOpacity(distance: 6, isSynced: true, browsing: false), 0.5)
        XCTAssertEqual(LyricsColumnView.rowOpacity(distance: 7, isSynced: true, browsing: false), 0.25)
        XCTAssertEqual(LyricsColumnView.rowOpacity(distance: 8, isSynced: true, browsing: false), 0)
        XCTAssertEqual(LyricsColumnView.rowOpacity(distance: -6, isSynced: true, browsing: false), 0.5)
        XCTAssertEqual(LyricsColumnView.rowOpacity(distance: 20, isSynced: true, browsing: false), 0)
        XCTAssertEqual(LyricsColumnView.rowOpacity(distance: 1, isSynced: true, browsing: true), 0.42)
        XCTAssertEqual(LyricsColumnView.rowOpacity(distance: 1, isSynced: false, browsing: false), 0.92)
    }

    func testBrowsingCoversTheScrollReturnFlight() {
        XCTAssertFalse(LyricsColumnView.isBrowsing(state()))
        XCTAssertTrue(LyricsColumnView.isBrowsing(state(isUserScrolling: true)))
        // The flag clears when the return animation starts; the offset
        // is what keeps the column in browsing mode until it lands.
        XCTAssertTrue(LyricsColumnView.isBrowsing(state(manualScrollOffset: -2400)))
        XCTAssertFalse(LyricsColumnView.isBrowsing(state(manualScrollOffset: -20)))
    }

    func testMoveSpringsOnlyForShortTravel() {
        XCTAssertTrue(LyricsColumnView.shouldSpringMove(offset: 10, viewportHeight: 800))
        XCTAssertTrue(LyricsColumnView.shouldSpringMove(offset: -800, viewportHeight: 800))
        XCTAssertFalse(LyricsColumnView.shouldSpringMove(offset: 0.4, viewportHeight: 800))
        XCTAssertFalse(LyricsColumnView.shouldSpringMove(offset: 801, viewportHeight: 800))
        XCTAssertFalse(LyricsColumnView.shouldSpringMove(offset: -5000, viewportHeight: 800))
    }

    func testClockSpeedAbsorbsDriftGraduallyAndCaps() {
        XCTAssertEqual(SongClockLayer.speed(forDrift: 0, playing: true), 1, accuracy: 0.001)
        XCTAssertEqual(SongClockLayer.speed(forDrift: 0.06, playing: true), 1.04, accuracy: 0.001)
        XCTAssertEqual(SongClockLayer.speed(forDrift: -0.06, playing: true), 0.96, accuracy: 0.001)
        XCTAssertEqual(SongClockLayer.speed(forDrift: 3, playing: true), 1.06, accuracy: 0.001)
        XCTAssertEqual(SongClockLayer.speed(forDrift: -3, playing: true), 0.94, accuracy: 0.001)
        XCTAssertEqual(SongClockLayer.speed(forDrift: 0.06, playing: false), 0)
        XCTAssertFalse(SongClockLayer.shouldSnap(drift: 0.29))
        XCTAssertTrue(SongClockLayer.shouldSnap(drift: 0.31))
        XCTAssertTrue(SongClockLayer.shouldSnap(drift: -0.5))
    }

    func testClockSlewContinuesFromTheShownTime() {
        let clock = SongClockLayer()
        clock.sync(position: 42, playing: true)
        let shown = clock.songTime
        clock.slew(to: shown + 0.12)
        XCTAssertEqual(clock.songTime, shown, accuracy: 0.01, "slewing must not step the shown time")
        XCTAssertEqual(
            clock.speed, SongClockLayer.speed(forDrift: 0.12, playing: true), accuracy: 0.001
        )
        clock.sync(position: 7, playing: false)
        XCTAssertEqual(clock.speed, 0)
        XCTAssertEqual(clock.songTime, 7, accuracy: 0.01)
    }

    func testClockJumpReachesLegacyHandlerAndObservers() {
        let model = ImmersiveLyricsModel()
        model.apply(status: .noLyrics(track(position: 10, state: .playing)))
        var legacyCount = 0
        var observerCount = 0
        model.onClockJump = { legacyCount += 1 }
        let token = model.addClockJumpObserver { observerCount += 1 }

        model.seek(to: 20)
        XCTAssertEqual(legacyCount, 1)
        XCTAssertEqual(observerCount, 1)

        model.removeClockJumpObserver(token)
        model.seek(to: 30)
        XCTAssertEqual(legacyCount, 2)
        XCTAssertEqual(observerCount, 1)
        model.deactivate()
    }

    /// A seek inside the current line used to leave the karaoke clock at
    /// the old position for up to half a second (its poll interval), so
    /// words already sung looked blank and words not yet sung looked lit.
    func testSongClockResyncsAtOnceWhenTheModelSeeksWithinALine() {
        let model = ImmersiveLyricsModel()
        let words = (0..<4).map { index in
            LyricWord(
                text: index < 3 ? "Word\(index) " : "Word\(index)",
                start: 9 + Double(index), end: 10 + Double(index)
            )
        }
        let line = LyricLine(time: 9, text: "Word0 Word1 Word2 Word3", words: words)
        let document = LyricsDocument(
            lines: [line], plainText: nil, source: "test", isSynced: true,
            wordTiming: .exact, artworkURL: nil
        )
        let track = TrackInfo(
            title: "Song", artist: "Artist", album: "Album", duration: 180,
            position: 10, state: .playing
        )
        model.apply(status: .showing(track: track, lyrics: document, currentLine: ""))

        let window = NSWindow(
            contentRect: NSRect(x: -5000, y: -5000, width: 500, height: 80),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 80))
        window.contentView = container
        let view = KaraokeLineNSView()
        view.frame = NSRect(x: 0, y: 0, width: 500, height: 80)
        container.addSubview(view)
        view.model = model
        let item = LyricDisplayItem(id: 0, kind: .line(line), start: 9, end: 13)
        view.configure(
            groups: WordGrouping.groups(for: line, item: item, wordTimed: true),
            metrics: LyricsMetrics(fontSize: 36, width: 500)
        )
        view.setPlaying(true)
        XCTAssertEqual(view.clock.songTime, 10, accuracy: 0.15)

        model.seek(to: 12)
        XCTAssertEqual(view.clock.songTime, 12, accuracy: 0.15)

        window.contentView = nil
        model.deactivate()
    }

    private func track(position: TimeInterval, state: PlayerState) -> TrackInfo {
        TrackInfo(
            title: "Song", artist: "Artist", album: "Album", duration: 123.625,
            position: position, state: state
        )
    }
}
