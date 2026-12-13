import AppKit
import XCTest
@testable import AppleMusicLyrics

@MainActor
final class FloatingLyricsHighlightTests: XCTestCase {
    func testHighlightAdvancesWithoutSamplesAndResyncsOnPausedSeek() throws {
        let previousSimulation = AppPreferences.floatingLyricsSimulateWordTiming
        AppPreferences.floatingLyricsSimulateWordTiming = true
        defer { AppPreferences.floatingLyricsSimulateWordTiming = previousSimulation }
        let canvas = LyricsCanvasView(frame: NSRect(x: 0, y: 0, width: 460, height: 380))
        defer { canvas.setWindowVisible(false) }
        let lyrics = LyricsDocument(
            lines: [
                LyricLine(time: 1, text: "First lyric"),
                LyricLine(time: 1.5, text: "Second lyric")
            ],
            plainText: nil, source: "test", isSynced: true, wordTiming: .none
        )
        func track(_ position: TimeInterval, _ state: PlayerState) -> TrackInfo {
            TrackInfo(title: "Song", artist: "Artist", album: "", duration: 5, position: position, state: state)
        }
        func masks(for line: CALayer) -> [CALayer] {
            (line.sublayers ?? []).flatMap { unit in (unit.sublayers ?? []).compactMap(\.mask) }
        }
        func hasSweep(_ masks: [CALayer]) -> Bool {
            masks.contains { $0.sublayers?.first?.animation(forKey: "glyphSweep") != nil }
        }

        canvas.setLyrics(lyrics, track: track(1.1, .playing))
        let container = try XCTUnwrap(canvas.layer?.sublayers?.first)
        XCTAssertTrue(container.sublayers?.isEmpty ?? true, "The hidden panel should defer layout")
        canvas.setWindowVisible(true)
        let lines = try XCTUnwrap(container.sublayers)
        XCTAssertEqual(lines.count, 2)
        let first = masks(for: try XCTUnwrap(lines.first))
        let second = masks(for: try XCTUnwrap(lines.last))
        XCTAssertTrue(hasSweep(first))
        XCTAssertFalse(hasSweep(second))
        XCTAssertTrue(second.allSatisfy(\.isHidden))

        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline, second.allSatisfy(\.isHidden) {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(second.allSatisfy { !$0.isHidden }, "The next line should activate without another sample")
        XCTAssertFalse(hasSweep(first))
        XCTAssertTrue(first.allSatisfy { !$0.isHidden })

        canvas.update(track: track(1.25, .paused), lyrics: lyrics)
        XCTAssertFalse(hasSweep(first))
        XCTAssertFalse(hasSweep(second))
        XCTAssertTrue(first.contains { !$0.isHidden })
        XCTAssertTrue(first.contains(where: \.isHidden))
        XCTAssertTrue(second.allSatisfy(\.isHidden))
        canvas.setWindowVisible(false)
        XCTAssertTrue(container.sublayers?.isEmpty ?? true, "Closing the panel should release the lyric layers")
    }
}
