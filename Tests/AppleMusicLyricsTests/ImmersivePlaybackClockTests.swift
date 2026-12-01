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

    private func track(
        title: String = "Song", position: TimeInterval, state: PlayerState = .paused
    ) -> TrackInfo {
        TrackInfo(title: title, artist: "Artist", album: "Album", duration: 123.625, position: position, state: state)
    }
}
