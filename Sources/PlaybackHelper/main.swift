import AppKit
import Foundation
import QuartzCore

private struct Response: Codable {
    let kind: String
    let title: String?
    let artist: String?
    let album: String?
    let duration: TimeInterval?
    let position: TimeInterval?
    let state: String?
    let sampledAt: TimeInterval?
    let error: String?
    var localAudioPath: String? = nil
}

private let script = NSAppleScript(source: """
    tell application "Music"
        set playbackState to player state
        if playbackState is stopped then return "STOPPED"
        set t to current track
        return {name of t, artist of t, album of t, playbackState as text, duration of t, player position}
    end tell
    """)
// Returns the track identity alongside the path so a skip between this
// script and the main sample cannot file one track's path under another.
private let locationScript = NSAppleScript(source: """
    tell application "Music"
        set t to current track
        set p to ""
        if class of t is file track then
            set p to POSIX path of (location of t)
        end if
        return {name of t, artist of t, album of t, duration of t, p}
    end tell
    """)
private let encoder = JSONEncoder()

// The local file path only matters for the user-lyrics fallback next to a
// local audio file, and it cannot change while the same track plays. Asking
// for it on every sample costs Music two extra Apple Events per poll.
private var cachedTrackKey: String?
private var cachedLocalPath: String?

private func trackKey(title: String, artist: String, album: String, duration: Double) -> String {
    "\(title)\u{1F}\(artist)\u{1F}\(album)\u{1F}\(duration)"
}

private func localAudioPath(title: String, artist: String, album: String, duration: Double) -> String? {
    let key = trackKey(title: title, artist: artist, album: album, duration: duration)
    guard key != cachedTrackKey else { return cachedLocalPath }
    guard let locationScript else { return nil }
    var errorInfo: NSDictionary?
    let result = locationScript.executeAndReturnError(&errorInfo)
    // On failure, or if the track changed in between, answer nothing and
    // ask again on the next sample instead of caching a wrong answer.
    guard errorInfo == nil,
          let name = result.atIndex(1)?.stringValue,
          let trackArtist = result.atIndex(2)?.stringValue,
          let trackAlbum = result.atIndex(3)?.stringValue,
          let trackDuration = result.atIndex(4)?.doubleValue,
          trackKey(title: name, artist: trackArtist, album: trackAlbum, duration: trackDuration) == key
    else { return nil }
    cachedTrackKey = key
    cachedLocalPath = result.atIndex(5)?.stringValue.flatMap { $0.hasPrefix("/") ? $0 : nil }
    return cachedLocalPath
}

private func sample() -> Response {
    guard !NSRunningApplication.runningApplications(
        withBundleIdentifier: "com.apple.Music"
    ).isEmpty else {
        return Response(
            kind: "musicNotRunning", title: nil, artist: nil, album: nil,
            duration: nil, position: nil, state: nil, sampledAt: nil, error: nil
        )
    }
    guard let script else {
        return Response(
            kind: "error", title: nil, artist: nil, album: nil,
            duration: nil, position: nil, state: nil, sampledAt: nil,
            error: "Failed to create AppleScript."
        )
    }

    var errorInfo: NSDictionary?
    let result = script.executeAndReturnError(&errorInfo)
    let sampledAt = CACurrentMediaTime()
    if let errorInfo {
        let message = errorInfo[NSAppleScript.errorMessage] as? String
            ?? errorInfo.description
        return Response(
            kind: "error", title: nil, artist: nil, album: nil,
            duration: nil, position: nil, state: nil, sampledAt: nil, error: message
        )
    }

    if result.numberOfItems == 0, result.stringValue == "STOPPED" {
        return Response(
            kind: "stopped", title: nil, artist: nil, album: nil,
            duration: nil, position: nil, state: nil, sampledAt: nil, error: nil
        )
    }

    guard let title = result.atIndex(1)?.stringValue,
          let artist = result.atIndex(2)?.stringValue,
          let album = result.atIndex(3)?.stringValue,
          let state = result.atIndex(4)?.stringValue,
          let duration = result.atIndex(5)?.doubleValue, duration.isFinite, duration >= 0,
          let position = result.atIndex(6)?.doubleValue, position.isFinite else {
        return Response(
            kind: "error", title: nil, artist: nil, album: nil,
            duration: nil, position: nil, state: nil, sampledAt: nil,
            error: "Unexpected Music playback response."
        )
    }
    return Response(
        kind: "track", title: title, artist: artist, album: album,
        duration: duration, position: max(0, position), state: state, sampledAt: sampledAt, error: nil,
        localAudioPath: localAudioPath(title: title, artist: artist, album: album, duration: duration)
    )
}

private func write(_ response: Response) {
    guard var data = try? encoder.encode(response) else { return }
    data.append(0x0A)
    FileHandle.standardOutput.write(data)
}

while readLine() != nil {
    autoreleasepool {
        write(sample())
    }
}
