import AppKit
import XCTest
@testable import AppleMusicLyrics

@MainActor
final class MenuBarHighlightTests: XCTestCase {
    func testLineTimedHighlightRendersInOriginalMode() throws {
        try verifyHighlight(mode: "original")
    }

    func testLineTimedHighlightRendersWhenTranslationIsMissing() throws {
        try verifyHighlight(mode: "english")
    }

    func testTruncatedLineTimedHighlightKeepsUnicodeTimingSegment() throws {
        let text = String(repeating: "hello ", count: 18) + "overthere👋 extra"
        try verifyHighlight(mode: "original", text: text)
    }

    private func verifyHighlight(mode: String, text: String = "Hello there my friend") throws {
        let defaults = UserDefaults.standard
        let modeKey = "menuBarLyrics.mode"
        let sweepKey = "menuBarLyrics.sweep"
        let visibilityKey = "menuBarLyrics.visible"
        let previousMode = defaults.object(forKey: modeKey)
        let previousSweep = defaults.object(forKey: sweepKey)
        let previousVisibility = defaults.object(forKey: visibilityKey)
        defer {
            defaults.set(previousMode, forKey: modeKey)
            defaults.set(previousSweep, forKey: sweepKey)
            defaults.set(previousVisibility, forKey: visibilityKey)
        }
        defaults.set(mode, forKey: modeKey)
        defaults.set(true, forKey: sweepKey)
        defaults.set(true, forKey: visibilityKey)

        let controller = MenuBarController(state: AppUIState())
        let properties = Mirror(reflecting: controller).children
        let view = try XCTUnwrap(properties.first { $0.label == "karaokeTitleView" }?.value as? NSView)
        let item = try XCTUnwrap(properties.first { $0.label == "statusItem" }?.value as? NSStatusItem)
        view.frame = NSRect(x: 0, y: 0, width: 200, height: 28)
        view.appearance = NSAppearance(named: .darkAqua)

        let line = LyricLine(time: 1, text: text)
        let document = LyricsDocument(
            lines: [line, LyricLine(time: 11, text: "Next")],
            plainText: nil,
            source: "test",
            isSynced: true,
            wordTiming: .none
        )
        let track = TrackInfo(title: "Track", artist: "Artist", album: "", duration: 20, position: 1.2, state: .paused)
        controller.updateKaraokeProgress(track: track, lyrics: document)

        XCTAssertFalse(view.isHidden)
        XCTAssertTrue(item.button?.accessibilityLabel()?.hasPrefix("⏸ " + text.prefix(10)) == true)
    }

    func testEstimatedTimingPreservesExistingWordsAndCapsLastLine() {
        let exact = LyricLine(time: 2, text: "Exact", words: [LyricWord(text: "Exact", start: 2, end: 3)])
        let last = LyricLine(time: 12, text: "Last", translation: "Final")
        let document = LyricsDocument(
            lines: [exact, last], plainText: nil, source: "test", isSynced: true, wordTiming: .exact
        )
        XCTAssertEqual(MenuBarController.lineWithEstimatedTiming(exact, in: document, at: 0, duration: 30), exact)
        let estimated = MenuBarController.lineWithEstimatedTiming(last, in: document, at: 1, duration: 14)
        XCTAssertEqual(estimated.words, [LyricWord(text: "Last", start: 12, end: 14)])
        XCTAssertEqual(estimated.translation, "Final")
    }
}
