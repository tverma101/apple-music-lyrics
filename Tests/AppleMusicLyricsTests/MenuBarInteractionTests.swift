import AppKit
import XCTest
@testable import AppleMusicLyrics

@MainActor
final class MenuBarInteractionTests: XCTestCase {
    func testSingleLauncherStaysCompactUntilLyricsAreShown() throws {
        let previousVisibility = AppPreferences.menuBarLyricsVisible
        let previousSweep = AppPreferences.menuBarLyricsSweep
        defer {
            AppPreferences.menuBarLyricsVisible = previousVisibility
            AppPreferences.menuBarLyricsSweep = previousSweep
        }
        AppPreferences.menuBarLyricsVisible = true
        AppPreferences.menuBarLyricsSweep = false

        let controller = MenuBarController(state: AppUIState())
        let properties = Mirror(reflecting: controller).children
        XCTAssertNil(properties.first { $0.label == "menuStatusItem" })
        let item = try XCTUnwrap(properties.first { $0.label == "statusItem" }?.value as? NSStatusItem)
        XCTAssertTrue(item.isVisible)
        XCTAssertEqual(item.button?.title, "♪")

        controller.apply(status: .musicNotRunning)
        XCTAssertTrue(item.isVisible)
        XCTAssertEqual(item.button?.title, "♪")

        let track = TrackInfo(title: "Song", artist: "Artist", album: "", duration: 180, position: 2, state: .playing)
        controller.apply(status: .loadingLyrics(track))
        XCTAssertEqual(item.button?.title, "♪", "Loading metadata must not duplicate the in-popover player state")

        let lyrics = LyricsDocument(
            lines: [
                LyricLine(time: 1, text: "First line"),
                LyricLine(time: 4, text: "Second line")
            ],
            plainText: nil,
            source: "test",
            isSynced: true,
            wordTiming: .none
        )
        controller.apply(status: .showing(track: track, lyrics: lyrics, currentLine: "First line"))
        XCTAssertTrue(item.button?.title.contains("First line") == true)

        AppPreferences.menuBarLyricsVisible = false
        controller.apply(status: .showing(track: track, lyrics: lyrics, currentLine: "First line"))
        XCTAssertTrue(item.isVisible)
        XCTAssertEqual(item.button?.title, "♪", "Hiding lyrics must collapse the one launcher rather than remove it")
    }

    func testHiddenMenuBarLyricsCollapseSweepingTitleToOneIcon() throws {
        let previousVisibility = AppPreferences.menuBarLyricsVisible
        let previousSweep = AppPreferences.menuBarLyricsSweep
        defer {
            AppPreferences.menuBarLyricsVisible = previousVisibility
            AppPreferences.menuBarLyricsSweep = previousSweep
        }
        AppPreferences.menuBarLyricsVisible = false
        AppPreferences.menuBarLyricsSweep = true

        let controller = MenuBarController(state: AppUIState())
        let properties = Mirror(reflecting: controller).children
        let item = try XCTUnwrap(properties.first { $0.label == "statusItem" }?.value as? NSStatusItem)
        let karaokeView = try XCTUnwrap(properties.first { $0.label == "karaokeTitleView" }?.value as? NSView)
        let line = LyricLine(time: 1, text: "Hidden lyric")
        let lyrics = LyricsDocument(
            lines: [line, LyricLine(time: 4, text: "Next")],
            plainText: nil,
            source: "test",
            isSynced: true,
            wordTiming: .none
        )
        let track = TrackInfo(title: "Song", artist: "Artist", album: "", duration: 10, position: 2, state: .playing)
        controller.updateKaraokeProgress(track: track, lyrics: lyrics)

        XCTAssertTrue(item.isVisible)
        XCTAssertEqual(item.button?.title, "♪")
        XCTAssertTrue(karaokeView.isHidden)
    }
}
