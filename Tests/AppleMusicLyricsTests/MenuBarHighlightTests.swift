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

    func testLongLineTimedHighlightKeepsFullUnicodeText() throws {
        let text = String(repeating: "hello ", count: 18) + "overthere👋 extra"
        try verifyHighlight(mode: "original", text: text)
    }

    func testLongLyricsScrollToTheLastCharacterWithoutSweepInBothDirections() throws {
        for (text, rightToLeft) in [
            (String(repeating: "明天 👩🏽‍🎤 we sing ", count: 25) + "last", false),
            (String(repeating: "هذه كلمات طويلة ", count: 25) + "النهاية", true)
        ] {
            let view = KaraokeStatusTitleView(frame: NSRect(x: 0, y: 0, width: 140, height: 28))
            let line = LyricLine(time: 1, text: text, words: [
                LyricWord(text: text, start: 1, end: 12),
            ])
            let track = TrackInfo(title: "Song", artist: "", album: "", duration: 20, position: 1, state: .playing)
            XCTAssertEqual(view.update(line: line, track: track, sweep: false), text)

            let strip = try XCTUnwrap(view.layer?.sublayers?.first)
            let title = try XCTUnwrap(strip.sublayers?.first as? CATextLayer)
            let rendered = try XCTUnwrap(title.string as? NSAttributedString)
            XCTAssertEqual(rendered.string, text)
            XCTAssertEqual(strip.sublayers?.count, 1, "An unhighlighted line uses one text layer")
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                XCTAssertNil(strip.animation(forKey: "position.x"))
                continue
            }
            let movement = try XCTUnwrap(strip.animation(forKey: "position.x") as? CAKeyframeAnimation)
            let first = try XCTUnwrap((movement.values?.first as? NSNumber)?.doubleValue)
            let last = try XCTUnwrap((movement.values?.last as? NSNumber)?.doubleValue)
            let overflow = Double(strip.bounds.width - view.bounds.width)
            XCTAssertGreaterThan(overflow, 0)
            XCTAssertEqual(rightToLeft ? -first : -last, overflow + 7, accuracy: 1)
            XCTAssertEqual(rightToLeft ? last : first, 7, accuracy: 1)
        }
    }

    private func verifyHighlight(mode: String, text: String = "Hello there my friend") throws {
        let defaults = UserDefaults.standard
        let modeKey = "menuBarLyrics.mode"
        let sweepKey = "menuBarLyrics.sweep"
        let visibilityKey = "menuBarLyrics.visible"
        let previousMode = defaults.object(forKey: modeKey)
        let previousSweep = defaults.object(forKey: sweepKey)
        let previousVisibility = defaults.object(forKey: visibilityKey)
        let previousPaused = AppPreferences.menuBarShowWhilePaused
        defer {
            defaults.set(previousMode, forKey: modeKey)
            defaults.set(previousSweep, forKey: sweepKey)
            defaults.set(previousVisibility, forKey: visibilityKey)
            AppPreferences.menuBarShowWhilePaused = previousPaused
        }
        defaults.set(mode, forKey: modeKey)
        defaults.set(true, forKey: sweepKey)
        defaults.set(true, forKey: visibilityKey)
        AppPreferences.menuBarShowWhilePaused = true

        let state = AppUIState()
        let controller = MenuBarController(state: state)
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
        XCTAssertEqual(item.button?.accessibilityLabel(), "⏸ " + text)
        XCTAssertEqual(item.button?.toolTip, text)
        XCTAssertEqual(state.menuBarLyric, text)
        let sungText = try XCTUnwrap(view.layer?.sublayers?.first?.sublayers?.last)
        let mask = try XCTUnwrap(sungText.mask)
        let initialWidth = mask.bounds.width
        controller.updateKaraokeProgress(track: track.atPosition(8), lyrics: document)
        XCTAssertGreaterThan(mask.bounds.width, initialWidth, "Same-line paused seeks should update the mask")
    }

    func testAdvancesOnLyricBoundaryWithoutAnotherPlaybackSample() async throws {
        let previousVisibility = AppPreferences.menuBarLyricsVisible
        let previousSweep = AppPreferences.menuBarLyricsSweep
        let previousPaused = AppPreferences.menuBarShowWhilePaused
        defer {
            AppPreferences.menuBarLyricsVisible = previousVisibility
            AppPreferences.menuBarLyricsSweep = previousSweep
            AppPreferences.menuBarShowWhilePaused = previousPaused
        }
        AppPreferences.menuBarLyricsVisible = true
        AppPreferences.menuBarLyricsSweep = true
        AppPreferences.menuBarShowWhilePaused = false

        let controller = MenuBarController(state: AppUIState())
        let properties = Mirror(reflecting: controller).children
        let item = try XCTUnwrap(properties.first { $0.label == "statusItem" }?.value as? NSStatusItem)
        let renderer = try XCTUnwrap(properties.first { $0.label == "karaokeTitleView" }?.value as? NSView)
        let first = LyricLine(time: 0, text: "First lyric")
        let second = LyricLine(time: 0.25, text: "Second lyric")
        let lyrics = LyricsDocument(
            lines: [first, second], plainText: nil, source: "test", isSynced: true, wordTiming: .none
        )
        let playing = TrackInfo(title: "Song", artist: "", album: "", duration: 5, position: 0, state: .playing)
        controller.updateKaraokeProgress(track: playing, lyrics: lyrics)
        XCTAssertEqual(item.button?.accessibilityLabel(), first.text)
        let firstMask = try XCTUnwrap(renderer.layer?.sublayers?.first?.sublayers?.last?.mask)
        XCTAssertNotNil(firstMask.animation(forKey: "bounds.size.width"))
        for _ in 0..<20 where item.button?.accessibilityLabel() != second.text {
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertEqual(item.button?.accessibilityLabel(), second.text)
        controller.updateKaraokeProgress(
            track: TrackInfo(title: playing.title, artist: "", album: "", duration: 5, position: 0.5, state: .paused),
            lyrics: lyrics
        )
        XCTAssertTrue(renderer.isHidden)
        XCTAssertTrue(renderer.layer?.sublayers?.isEmpty ?? true)
        XCTAssertEqual(item.button?.title, "⏸")
    }

    func testEstimatedTimingWeightsTokensAcrossTheLineAndPreservesTranslation() throws {
        let line = LyricLine(time: 2, text: "A longer word", translation: "Un mot long")
        let document = LyricsDocument(
            lines: [line, LyricLine(time: 8, text: "Next")],
            plainText: nil,
            source: "test",
            isSynced: true,
            wordTiming: .none
        )
        let estimated = MenuBarController.lineWithEstimatedTiming(line, in: document, at: 0, duration: 20)
        XCTAssertEqual(estimated.words.map(\.text), ["A", "longer", "word"])
        XCTAssertEqual(estimated.words.count, 3)
        let first = try XCTUnwrap(estimated.words.first)
        let second = try XCTUnwrap(estimated.words.dropFirst().first)
        let last = try XCTUnwrap(estimated.words.last)
        XCTAssertEqual(first.start, 2, accuracy: 0.0001)
        XCTAssertEqual(last.end, 8, accuracy: 0.0001)
        XCTAssertGreaterThan(second.end - second.start, first.end - first.start)
        XCTAssertEqual(first.end, second.start, accuracy: 0.0001)
        XCTAssertEqual(second.end, last.start, accuracy: 0.0001)
        XCTAssertEqual(estimated.translation, "Un mot long")
    }

    func testEstimatedTimingPreservesMultipleExactWordsWithGaps() {
        let line = LyricLine(time: 2, text: "Alpha beta", words: [
            LyricWord(text: "Alpha", start: 2, end: 3),
            LyricWord(text: "beta", start: 5, end: 6)
        ])
        let document = LyricsDocument(
            lines: [line], plainText: nil, source: "test", isSynced: true, wordTiming: .exact
        )
        XCTAssertEqual(MenuBarController.lineWithEstimatedTiming(line, in: document, at: 0, duration: 20), line)
    }

    func testEstimatedTimingSubdividesLineWidePlaceholderToNextLine() throws {
        let line = LyricLine(time: 2, text: "Hello world", words: [
            LyricWord(text: "Hello world", start: 2, end: 2.2)
        ])
        let next = LyricLine(time: 8, text: "Next line", words: [
            LyricWord(text: "Next", start: 8, end: 8.5),
            LyricWord(text: "line", start: 8.5, end: 9)
        ])
        for quality: WordTimingQuality in [.none, .exact] {
            let document = LyricsDocument(
                lines: [line, next], plainText: nil, source: "test", isSynced: true, wordTiming: quality
            )
            let estimated = MenuBarController.lineWithEstimatedTiming(line, in: document, at: 0, duration: 20)
            XCTAssertEqual(estimated.words.map(\.text), ["Hello", "world"])
            let last = try XCTUnwrap(estimated.words.last)
            XCTAssertEqual(last.end, 8, accuracy: 0.0001)
        }
    }

    func testTranslatedLineUsesTheOriginalExactTimingWindow() throws {
        let line = LyricLine(time: 2, text: "Original words", words: [
            LyricWord(text: "Original", start: 2, end: 3),
            LyricWord(text: "words", start: 5, end: 6)
        ], translation: "Un mot long")
        let document = LyricsDocument(
            lines: [line], plainText: nil, source: "test", isSynced: true, wordTiming: .exact
        )
        let translated = MenuBarController.englishLine(in: document, at: 0)
        XCTAssertEqual(translated.text, "Un mot long")
        XCTAssertTrue(translated.words.isEmpty)
        let estimated = MenuBarController.lineWithEstimatedTiming(translated, in: document, at: 0, duration: 20)
        XCTAssertEqual(estimated.words.map(\.text), ["Un", "mot", "long"])
        let first = try XCTUnwrap(estimated.words.first)
        let last = try XCTUnwrap(estimated.words.last)
        XCTAssertEqual(first.start, 2, accuracy: 0.0001)
        XCTAssertEqual(last.end, 6, accuracy: 0.0001)
        XCTAssertEqual(estimated.translation, "Un mot long")
    }

    func testModeratelyLongLineShrinksToFitWithoutHorizontalScrolling() throws {
        let text = "We sing these words all together"
        let view = KaraokeStatusTitleView(frame: NSRect(x: 0, y: 0, width: 400, height: 28))
        let line = LyricLine(time: 1, text: text, words: [LyricWord(text: text, start: 1, end: 12)])
        let track = TrackInfo(title: "Song", artist: "", album: "", duration: 20, position: 1, state: .playing)
        XCTAssertEqual(view.update(line: line, track: track, sweep: true), text)

        let strip = try XCTUnwrap(view.layer?.sublayers?.first)
        let unscaledWidth = strip.bounds.width
        view.frame.size.width = ceil(unscaledWidth * 0.86) + 14
        XCTAssertEqual(view.update(line: line, track: track, sweep: true), text)

        XCTAssertLessThan(strip.affineTransform().a, 1)
        XCTAssertLessThanOrEqual(strip.frame.width, view.bounds.width - 13)
        XCTAssertNil(strip.animation(forKey: "position.x"))
        let textLayer = try XCTUnwrap(strip.sublayers?.first as? CATextLayer)
        let sungLayer = try XCTUnwrap(strip.sublayers?.last as? CATextLayer)
        let rendered = try XCTUnwrap(textLayer.string as? NSAttributedString)
        let highlighted = try XCTUnwrap(sungLayer.string as? NSAttributedString)
        XCTAssertEqual(rendered.string, text)
        XCTAssertEqual(highlighted.string, text)
        XCTAssertNotNil(sungLayer.mask?.animation(forKey: "bounds.size.width"))
    }

    func testKaraokeHighlightingDefaultsOnButPreservesExplicitFalse() {
        let defaults = UserDefaults.standard
        let key = "menuBarLyrics.sweep"
        let previous = defaults.object(forKey: key)
        defer {
            if let previous {
                defaults.set(previous, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        defaults.removeObject(forKey: key)
        XCTAssertTrue(AppPreferences.menuBarLyricsSweep)
        defaults.set(false, forKey: key)
        XCTAssertFalse(AppPreferences.menuBarLyricsSweep)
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
