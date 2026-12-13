import AppKit
import QuartzCore
import XCTest
@testable import AppleMusicLyrics

final class ImmersivePlaybackClockTests: XCTestCase {
    @MainActor
    func testSeekUsesFractionalDurationAndIgnoresAnOldSample() async {
        let model = ImmersiveLyricsModel()
        model.apply(status: .noLyrics(track(position: 10)))
        var requestedPosition: TimeInterval?
        model.onSeek = { requestedPosition = $0 }

        model.seek(to: 1000)
        XCTAssertEqual(requestedPosition, 123.625)
        XCTAssertEqual(model.position(), 123.625)

        model.apply(status: .noLyrics(track(position: 10)))
        XCTAssertEqual(model.position(), 123.625)
        model.apply(status: .noLyrics(track(title: "Next song", position: 1.25)))
        XCTAssertEqual(model.position(), 1.25)
    }

    @MainActor
    func testPlayingPositionStopsAtMusicDurationAndClearsOnStop() async {
        let model = ImmersiveLyricsModel()
        model.apply(status: .noLyrics(track(position: 123.25, state: .playing)))

        XCTAssertEqual(model.position(at: CACurrentMediaTime() + 5), 123.625)
        model.apply(status: .stopped)
        XCTAssertEqual(model.position(), 0)
        XCTAssertEqual(model.duration, 0)
    }

    @MainActor
    func testPauseFreezesAndSmallPausedSeeksStillResync() async {
        let model = ImmersiveLyricsModel()
        model.apply(status: .noLyrics(track(position: 11, state: .playing)))
        model.togglePlayPause()
        let pausedPosition = model.position()
        XCTAssertFalse(model.isPlaying)
        XCTAssertEqual(model.position(at: CACurrentMediaTime() + 5), pausedPosition)

        var clockUpdates = 0
        model.onClockJump = { clockUpdates += 1 }
        model.apply(status: .noLyrics(track(position: 11.15)))
        XCTAssertEqual(model.position(), 11.15)
        XCTAssertEqual(clockUpdates, 1)
    }

    @MainActor
    func testArtworkRefreshesWhenTheSameTrackGainsMetadataAndIgnoresStaleResults() throws {
        var urls: [URL?] = []
        var completions: [(NSImage?) -> Void] = []
        let model = ImmersiveLyricsModel(artworkLoader: { url, completion in
            urls.append(url)
            completions.append(completion)
        })
        defer { model.deactivate() }
        let track = track(position: 1)
        model.apply(status: .loadingLyrics(track))
        model.activate()
        XCTAssertEqual(urls, [nil])
        let url = try XCTUnwrap(URL(string: "https://example.invalid/cover.jpg"))
        let line = LyricLine(time: 0, text: "Line")
        let lyrics = LyricsDocument(lines: [line], plainText: nil, source: "test", isSynced: true, wordTiming: .none, artworkURL: url)
        model.apply(status: .showing(track: track, lyrics: lyrics, currentLine: line.text))
        guard completions.count == 2 else { return XCTFail("Expected a second artwork lookup when the URL arrives") }
        XCTAssertEqual(urls, [nil, url])

        let cover = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            NSColor.systemBlue.setFill()
            rect.fill()
            return true
        }
        completions[0](cover)
        XCTAssertNil(model.artwork, "The initial request must not win after the URL changes")
        completions[1](cover)
        XCTAssertTrue(model.artwork === cover)

        model.apply(status: .loadingLyrics(self.track(title: "Next song", position: 0)))
        XCTAssertNil(model.artwork, "The new track must not show the previous cover")
        completions[1](cover)
        XCTAssertNil(model.artwork, "A late previous-track result must not restore its cover")
    }

    private func track(
        title: String = "Song", position: TimeInterval, state: PlayerState = .paused
    ) -> TrackInfo {
        TrackInfo(title: title, artist: "Artist", album: "Album", duration: 123.625, position: position, state: state)
    }
}
