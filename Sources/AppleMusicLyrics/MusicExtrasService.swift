import AppKit
import Foundation
import ImageIO
import QuartzCore

enum MusicRepeatMode: String, Equatable, Sendable {
    case off
    case one
    case all

    init(appleScriptValue: String) {
        switch appleScriptValue.lowercased() {
        case "one": self = .one
        case "all": self = .all
        default: self = .off
        }
    }

    var next: MusicRepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

struct MusicExtras: Equatable, Sendable {
    var shuffle = false
    var repeatMode: MusicRepeatMode = .off
    var volume: Double = 50
    var isMuted = false
    var favorited = false
}

/// One of Music's AirPlay outputs, the Mac's own speakers included.
struct MusicAirPlayDevice: Equatable, Identifiable, Sendable {
    let id: Int32
    let name: String
    let kind: String
    let selected: Bool
    let available: Bool
    let volume: Int?

    var isComputer: Bool { kind == "computer" }
}

/// Reads and changes the Music.app state the immersive player shows besides
/// the track and position: artwork, shuffle, repeat, volume and favourite.
/// Every call runs AppleScript on a private serial queue and reports back on
/// the main queue.
final class MusicExtrasService: @unchecked Sendable {
    private let queue = DispatchQueue(
        label: "local.applemusiclyrics.music-extras", qos: .userInitiated, autoreleaseFrequency: .workItem
    )
    private let delimiter = "\u{1F}"

    private lazy var extrasScript = NSAppleScript(source: """
        tell application "Music"
            set delim to "\(delimiter)"
            set shuffleText to "false"
            set repeatText to "off"
            set volumeText to "50"
            set muteText to "false"
            set favouriteText to "false"
            try
                set shuffleText to (shuffle enabled as text)
            end try
            try
                set repeatText to (song repeat as text)
            end try
            try
                set volumeText to (sound volume as text)
                set muteText to (mute as text)
            end try
            try
                set favouriteText to (favorited of current track as text)
            on error
                try
                    set favouriteText to (loved of current track as text)
                end try
            end try
            return shuffleText & delim & repeatText & delim & volumeText & delim & favouriteText & delim & muteText
        end tell
        """)

    private lazy var artworkScript = NSAppleScript(source: """
        tell application "Music"
            try
                return raw data of artwork 1 of current track
            on error
                try
                    return data of artwork 1 of current track
                end try
            end try
            return ""
        end tell
        """)

    private var cachedRoutes: (sampledAt: TimeInterval, devices: [MusicAirPlayDevice])?
    private lazy var airPlayScript = NSAppleScript(source: Self.airPlaySource)

    static let airPlaySource = """
        tell application id "com.apple.Music"
            with timeout of 5 seconds
                set rows to {}
                try
                    repeat with routeRecord in (get properties of every AirPlay device)
                        set routeInfo to contents of routeRecord
                        set routeVolume to missing value
                        try
                            set routeVolume to sound volume of routeInfo
                        end try
                        set end of rows to {id of routeInfo, name of routeInfo, kind of routeInfo as text, selected of routeInfo, available of routeInfo, supports audio of routeInfo, routeVolume}
                    end repeat
                on error
                    -- Some Music versions do not supply the full property record.
                    set rows to {}
                    repeat with output in AirPlay devices
                        set routeVolume to missing value
                        try
                            set routeVolume to sound volume of output
                        end try
                        set end of rows to {id of output, name of output, kind of output as text, selected of output, available of output, supports audio of output, routeVolume}
                    end repeat
                end try
                return rows
            end timeout
        end tell
        """

    func fetchAirPlayDevices(maxAge: TimeInterval = 0) async throws -> [MusicAirPlayDevice] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                continuation.resume(with: Result { try readAirPlayDevices(maxAge: maxAge) })
            }
        }
    }

    private func readAirPlayDevices(maxAge: TimeInterval = 0) throws -> [MusicAirPlayDevice] {
        guard Self.isMusicRunning else {
            cachedRoutes = nil
            throw AirPlayError.musicNotRunning
        }
        if maxAge > 0, let cachedRoutes, CACurrentMediaTime() - cachedRoutes.sampledAt < maxAge {
            return cachedRoutes.devices
        }
        guard let airPlayScript else { throw AppleScriptError.failedToCreate }
        var error: NSDictionary?
        let descriptor = airPlayScript.executeAndReturnError(&error)
        if let error {
            throw AppleScriptError.executionFailed(error[NSAppleScript.errorMessage] as? String ?? error.description)
        }
        let devices = Self.parseAirPlayDevices(descriptor)
        cachedRoutes = (CACurrentMediaTime(), devices)
        return devices
    }

    static func parseAirPlayDevices(_ descriptor: NSAppleEventDescriptor) -> [MusicAirPlayDevice] {
        let integerType: UInt32 = 0x6C6F6E67 // 'long' (signed 32-bit Apple event integer).
        return (0..<descriptor.numberOfItems).compactMap { index in
            guard let row = descriptor.atIndex(index + 1),
                  let id = row.atIndex(1)?.coerce(toDescriptorType: integerType),
                  let name = row.atIndex(2)?.stringValue, !name.isEmpty,
                  let kind = row.atIndex(3)?.stringValue,
                  let selected = row.atIndex(4)?.booleanValue,
                  let available = row.atIndex(5)?.booleanValue,
                  row.atIndex(6)?.booleanValue == true else { return nil }
            let volume = row.atIndex(7)?.coerce(toDescriptorType: integerType).map { Int($0.int32Value) }
            return MusicAirPlayDevice(
                id: id.int32Value, name: name, kind: kind.lowercased(), selected: selected,
                available: available, volume: volume.flatMap { (0...100).contains($0) ? $0 : nil }
            )
        }
    }

    static func airPlaySelectionSource(id: Int32, selected: Bool) -> String {
        """
        tell application id "com.apple.Music"
            with timeout of 5 seconds
                set output to AirPlay device id \(id)
                if not (available of output and supports audio of output) then error "This output is unavailable."
                if not \(selected) and (selected of output) and (count of current AirPlay devices) is less than 2 then
                    error "Keep at least one output selected."
                end if
                set selected of output to \(selected)
            end timeout
        end tell
        """
    }

    static func airPlayVolumeSource(id: Int32, volume: Int) -> String {
        """
        tell application id "com.apple.Music"
            with timeout of 5 seconds
                set output to AirPlay device id \(id)
                if not (selected of output and available of output) then error "This output is unavailable."
                set sound volume of output to \(min(100, max(0, volume)))
            end timeout
        end tell
        """
    }

    func setAirPlayDeviceSelected(id: Int32, selected: Bool) async throws -> [MusicAirPlayDevice] {
        try await changeAirPlayDevices(Self.airPlaySelectionSource(id: id, selected: selected))
    }

    func setAirPlayDeviceVolume(id: Int32, volume: Int) async throws -> [MusicAirPlayDevice] {
        try await changeAirPlayDevices(Self.airPlayVolumeSource(id: id, volume: volume))
    }

    private func changeAirPlayDevices(_ source: String) async throws -> [MusicAirPlayDevice] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                continuation.resume(with: Result {
                    cachedRoutes = nil
                    guard Self.isMusicRunning else { throw AirPlayError.musicNotRunning }
                    _ = try AppleScriptRunner.run(source).get()
                    return try readAirPlayDevices()
                })
            }
        }
    }

    enum AirPlayError: LocalizedError {
        case musicNotRunning

        var errorDescription: String? { "Music isn’t running." }
    }

    // Callers poll on a timer; coalesce callers that arrive while a fetch
    // is in flight into that one AppleScript run instead of queueing a
    // second identical request behind it on the serial queue.
    private let extrasLock = NSLock()
    private var extrasInFlight = false
    private var extrasWaiters: [(MusicExtras?) -> Void] = []

    func fetchExtras(completion: @escaping (MusicExtras?) -> Void) {
        extrasLock.lock()
        if extrasInFlight {
            extrasWaiters.append(completion)
            extrasLock.unlock()
            return
        }
        extrasInFlight = true
        extrasWaiters = [completion]
        extrasLock.unlock()

        queue.async { [self] in
            let result = readExtras()
            extrasLock.lock()
            let waiters = extrasWaiters
            extrasWaiters = []
            extrasInFlight = false
            extrasLock.unlock()
            DispatchQueue.main.async { waiters.forEach { $0(result) } }
        }
    }

    private func readExtras() -> MusicExtras? {
        guard Self.isMusicRunning, let extrasScript else { return nil }
        var error: NSDictionary?
        let descriptor = extrasScript.executeAndReturnError(&error)
        guard error == nil, let raw = descriptor.stringValue else { return nil }
        let fields = raw.components(separatedBy: delimiter)
        var extras = MusicExtras()
        if fields.count >= 5 {
            extras.shuffle = fields[0].lowercased() == "true"
            extras.repeatMode = MusicRepeatMode(appleScriptValue: fields[1])
            extras.volume = Double(fields[2].replacingOccurrences(of: ",", with: ".")) ?? 50
            extras.favorited = fields[3].lowercased() == "true"
            extras.isMuted = fields[4].lowercased() == "true"
        }
        return extras
    }

    func fetchArtwork(fallbackURL: URL?, completion: @escaping (NSImage?) -> Void) {
        queue.async { [self] in
            var image: NSImage?
            if Self.isMusicRunning, let artworkScript {
                var error: NSDictionary?
                let descriptor = artworkScript.executeAndReturnError(&error)
                if error == nil {
                    let data = descriptor.data
                    if data.count > 64 {
                        image = Self.decodeArtwork(data)
                    }
                }
            }
            if image == nil, let fallbackURL,
               let data = try? Data(contentsOf: fallbackURL) {
                image = Self.decodeArtwork(data)
            }
            DispatchQueue.main.async { completion(image) }
        }
    }

    /// Largest artwork side kept in memory, in pixels. The cover is drawn at
    /// most about 480 points wide, so this is enough for a 2x display.
    static let maxArtworkPixels = 1000

    /// Decodes artwork straight to a bounded bitmap. Music hands over the
    /// original file, often 3000 px or more, which as a full bitmap is ~36 MB.
    static func decodeArtwork(_ data: Data, maximumPixels: Int = maxArtworkPixels) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixels
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    func setShuffle(_ enabled: Bool) {
        run("tell application \"Music\" to set shuffle enabled to \(enabled ? "true" : "false")")
    }

    func setRepeat(_ mode: MusicRepeatMode) {
        run("tell application \"Music\" to set song repeat to \(mode.rawValue)")
    }

    func setMuted(_ muted: Bool) {
        run("tell application \"Music\" to set mute to \(muted ? "true" : "false")")
    }

    private let volumeStateLock = NSLock()
    private var pendingVolume: Int?
    private var volumeWriteRunning = false

    /// Volume drags produce many values. The drag updates the newest pending
    /// value synchronously, so a blocking AppleScript write cannot build a
    /// backlog of stale positions behind the user's finger.
    func setVolume(_ volume: Double) {
        let clamped = Int(max(0, min(100, volume)).rounded())
        volumeStateLock.lock()
        pendingVolume = clamped
        let shouldStart = !volumeWriteRunning
        if shouldStart { volumeWriteRunning = true }
        volumeStateLock.unlock()

        guard shouldStart else { return }
        queue.async { [self] in
            writePendingVolumes()
        }
    }

    private func writePendingVolumes() {
        while true {
            volumeStateLock.lock()
            guard let volume = pendingVolume else {
                volumeWriteRunning = false
                volumeStateLock.unlock()
                return
            }
            pendingVolume = nil
            volumeStateLock.unlock()

            guard Self.isMusicRunning else { continue }
            _ = AppleScriptRunner.run("tell application \"Music\" to set sound volume to \(volume)")
        }
    }

    func setFavorited(_ favorited: Bool) {
        let value = favorited ? "true" : "false"
        run("""
            tell application "Music"
                try
                    set favorited of current track to \(value)
                on error
                    try
                        set loved of current track to \(value)
                    end try
                end try
            end tell
            """)
    }

    func activateMusic() {
        run("tell application \"Music\" to activate", opensMusic: true)
    }

    private func run(_ source: String, opensMusic: Bool = false) {
        queue.async {
            guard opensMusic || Self.isMusicRunning else { return }
            _ = AppleScriptRunner.run(source)
        }
    }

    private static var isMusicRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty
    }
}
