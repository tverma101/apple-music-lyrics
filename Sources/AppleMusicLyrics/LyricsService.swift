import Foundation

/// Apple-only lyrics service backed by Music.app's local URL cache.
actor LyricsService {
    private let provider: AppleMusicCacheLyricsProvider

    init(provider: AppleMusicCacheLyricsProvider = AppleMusicCacheLyricsProvider()) {
        self.provider = provider
    }

    func lyrics(for track: TrackInfo) -> LyricsDocument {
        // Actor isolation keeps large cache scans off the main actor while
        // preserving task cancellation for rapid track changes.
        provider.lyrics(for: track) { Task.isCancelled }
    }
}
