import Foundation

/// Apple-only lyrics service backed by Music.app's local URL cache.
final class LyricsService: @unchecked Sendable {
    private let provider: AppleMusicCacheLyricsProvider

    init(provider: AppleMusicCacheLyricsProvider = AppleMusicCacheLyricsProvider()) {
        self.provider = provider
    }

    func lyrics(for track: TrackInfo) async -> LyricsDocument {
        // Cache scans can decode several large catalog responses. Keep that
        // work off the caller's executor, which is normally the main actor.
        await Task.detached(priority: .userInitiated) { [provider] in
            provider.lyrics(for: track)
        }.value
    }
}
