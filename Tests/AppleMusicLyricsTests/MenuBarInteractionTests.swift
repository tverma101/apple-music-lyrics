import AppKit
import XCTest
@testable import AppleMusicLyrics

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

        let controller = MenuBarController()
        let properties = Mirror(reflecting: controller).children
        XCTAssertNil(properties.first { $0.label == "menuStatusItem" })
        let item = try XCTUnwrap(properties.first { $0.label == "statusItem" }?.value as? NSStatusItem)
        let menu = try XCTUnwrap(item.menu)
        XCTAssertTrue(item.isVisible)
        XCTAssertEqual(item.button?.title, "♪")

        controller.apply(status: .musicNotRunning)
        XCTAssertTrue(item.isVisible)
        XCTAssertEqual(item.button?.title, "♪")

        let track = TrackInfo(title: "Song", artist: "Artist", album: "", duration: 180, position: 2, state: .playing)
        controller.apply(status: .loadingLyrics(track))
        XCTAssertEqual(item.button?.title, "♪", "Loading metadata must not duplicate the in-menu player state")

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

        controller.menuWillOpen(menu)
        let laterTrack = TrackInfo(title: "Song", artist: "Artist", album: "", duration: 180, position: 5, state: .playing)
        controller.apply(status: .showing(track: laterTrack, lyrics: lyrics, currentLine: "Second line"))
        XCTAssertTrue(item.button?.title.contains("First line") == true, "Geometry updates are deferred while the menu tracks")
        controller.menuDidClose(menu)
        XCTAssertTrue(item.button?.title.contains("Second line") == true)

        AppPreferences.menuBarLyricsVisible = false
        controller.apply(status: .showing(track: laterTrack, lyrics: lyrics, currentLine: "Second line"))
        XCTAssertTrue(item.isVisible)
        XCTAssertEqual(item.button?.title, "♪", "Hiding lyrics must collapse the one launcher rather than remove it")
    }

    func testOpeningMouseReleaseCannotSeek() throws {
        let slider = MenuSeekSlider()
        slider.menuOpenedAt = 2
        slider.updatePlayback(trackKey: "current", position: 10, duration: 100)
        let release = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 2.1,
            windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 0
        ))
        XCTAssertFalse(slider.canSendSeek(for: release))
        XCTAssertTrue(slider.canSendSeek(for: nil), "An explicit non-pointer action can seek")
        slider.updatePlayback(trackKey: nil, position: 0, duration: 0)
        XCTAssertFalse(slider.canSendSeek(for: nil))
        slider.updatePlayback(trackKey: "current", position: 10, duration: 100)
        slider.menuOpenedAt = nil
        XCTAssertFalse(slider.canSendSeek(for: nil))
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

        let controller = MenuBarController()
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
