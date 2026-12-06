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
        set localPath to ""
        if class of t is file track then
            try
                set localPath to POSIX path of (location of t)
            end try
        end if
        return {name of t, artist of t, album of t, playbackState as text, duration of t, player position, localPath}
    end tell
    """)
private let encoder = JSONEncoder()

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
    let localPath = result.atIndex(7)?.stringValue
    return Response(
        kind: "track", title: title, artist: artist, album: album,
        duration: duration, position: max(0, position), state: state, sampledAt: sampledAt, error: nil,
        localAudioPath: localPath.flatMap { $0.hasPrefix("/") ? $0 : nil }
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
