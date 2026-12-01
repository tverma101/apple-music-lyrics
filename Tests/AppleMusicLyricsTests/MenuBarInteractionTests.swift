import AppKit
import XCTest
@testable import AppleMusicLyrics

final class MenuBarInteractionTests: XCTestCase {
    func testCompactLauncherKeepsMenuWhenLyricsAreHiddenAndWhileMenuTracks() throws {
        let previousVisibility = AppPreferences.menuBarLyricsVisible
        defer { AppPreferences.menuBarLyricsVisible = previousVisibility }
        AppPreferences.menuBarLyricsVisible = true

        let controller = MenuBarController()
        let properties = Mirror(reflecting: controller).children
        let launcher = try XCTUnwrap(properties.first { $0.label == "menuStatusItem" }?.value as? NSStatusItem)
        let lyrics = try XCTUnwrap(properties.first { $0.label == "statusItem" }?.value as? NSStatusItem)
        let menu = try XCTUnwrap(launcher.menu)
        XCTAssertEqual(launcher.length, NSStatusItem.squareLength)
        XCTAssertTrue(launcher.isVisible)
        XCTAssertTrue(lyrics.menu === menu)
        XCTAssertFalse(lyrics.isVisible)

        let track = TrackInfo(title: "Song", artist: "Artist", album: "", duration: 180, position: 50, state: .playing)
        controller.menuWillOpen(menu)
        controller.apply(status: .loadingLyrics(track))
        XCTAssertFalse(lyrics.isVisible, "The menu anchor must stay in place during tracking")
        controller.menuDidClose(menu)
        XCTAssertTrue(lyrics.isVisible)
        XCTAssertTrue(lyrics.button?.title.contains("Song") == true)

        AppPreferences.menuBarLyricsVisible = false
        controller.apply(status: .loadingLyrics(track))
        XCTAssertFalse(lyrics.isVisible)
        XCTAssertTrue(launcher.isVisible)
        XCTAssertTrue(launcher.menu === menu)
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

    func testHiddenMenuBarLyricsStayHiddenForSweepingTitle() throws {
        let previousVisibility = AppPreferences.menuBarLyricsVisible
        let previousSweep = AppPreferences.menuBarLyricsSweep
        defer {
            AppPreferences.menuBarLyricsVisible = previousVisibility
            AppPreferences.menuBarLyricsSweep = previousSweep
        }
        AppPreferences.menuBarLyricsVisible = false
        AppPreferences.menuBarLyricsSweep = true

        let controller = MenuBarController()
        let item = try XCTUnwrap(
            Mirror(reflecting: controller).children.first { $0.label == "statusItem" }?.value as? NSStatusItem
        )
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

        XCTAssertFalse(item.isVisible)
    }
}
