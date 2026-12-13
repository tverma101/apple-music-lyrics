import AppKit
import QuartzCore

/// Produces low-frequency authoritative samples from Music.app. Visual
/// progress is interpolated by the renderers between these samples.
final class PlaybackMonitor {
    enum Update {
        case track(TrackInfo)
        case stopped
        case musicNotRunning
        case failure(Error)
    }

    /// Positions between samples are interpolated by the views, so Music is
    /// asked every two seconds while playing and less often while idle.
    /// Every sample also costs Music.app CPU to answer the AppleScript.
    /// Play, pause and track changes arrive at once through Music's
    /// `playerInfo` notification instead of waiting for the next sample.
    private static let playingInterval: TimeInterval = 2
    private static let idleInterval: TimeInterval = 10
    private var currentInterval: TimeInterval = 0
    private var playerInfoObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private static let musicBundleID = "com.apple.Music"
    private static let helperName = "AppleMusicLyricsPlaybackHelper"

    private struct HelperResponse: Decodable {
        let kind: String
        let title: String?
        let artist: String?
        let album: String?
        let duration: TimeInterval?
        let position: TimeInterval?
        let state: String?
        let sampledAt: TimeInterval?
        let error: String?
        let localAudioPath: String?
    }

    private var timer: Timer?
    private var helperProcess: Process?
    private var helperInput: Pipe?
    private var helperOutput: Pipe?
    private var responseBuffer = Data()
    private var requestStartedAt: CFTimeInterval?
    private var pendingSample = false
    private var isStopping = false
    private let decoder = JSONDecoder()

    var onUpdate: ((Update) -> Void)?

    func start() {
        guard playerInfoObserver == nil else { return }
        isStopping = false
        playerInfoObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.Music.playerInfo"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.sampleNow()
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification].map { name in
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] event in
                guard let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == Self.musicBundleID else { return }
                if name == NSWorkspace.didTerminateApplicationNotification && !Self.musicIsRunning {
                    self?.musicDidQuit()
                } else {
                    self?.sampleNow()
                }
            }
        }
        sampleNow()
    }

    private static var musicIsRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: musicBundleID).isEmpty
    }

    private func stopPolling() {
        timer?.invalidate()
        timer = nil
        currentInterval = 0
    }

    private func musicDidQuit() {
        guard !isStopping else { return }
        stopPolling()
        stopHelper()
        onUpdate?(.musicNotRunning)
    }

    func stop() {
        isStopping = true
        stopPolling()
        if let playerInfoObserver {
            DistributedNotificationCenter.default().removeObserver(playerInfoObserver)
        }
        playerInfoObserver = nil
        let workspace = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspace.removeObserver(observer)
        }
        workspaceObservers.removeAll()
        stopHelper()
    }

    private func schedule(interval: TimeInterval) {
        guard !isStopping, interval != currentInterval else { return }
        timer?.invalidate()
        currentInterval = interval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.sampleNow(queueIfBusy: false)
        }
        // Samples are advisory: views interpolate position from `sampledAt`,
        // and play/pause/track changes arrive at once via `playerInfo`. A
        // wide tolerance lets the system coalesce this wakeup with others.
        timer.tolerance = max(0.25, interval * 0.2)
        self.timer = timer
        // Menu tracking switches the main run loop out of its default mode.
        // Sampling through the helper is asynchronous, so keep it active while
        // the status menu is open to update its playback controls and lyrics.
        RunLoop.main.add(timer, forMode: .common)
    }

    func sampleNow() {
        sampleNow(queueIfBusy: true)
    }

    /// A periodic tick that finds a request still in flight simply waits for
    /// it, while an explicit request (a seek, a track change, a notification)
    /// is remembered so it runs as soon as the helper answers.
    private func sampleNow(queueIfBusy: Bool) {
        guard !isStopping else { return }
        if timer == nil {
            guard Self.musicIsRunning else {
                musicDidQuit()
                return
            }
            schedule(interval: Self.playingInterval)
        }
        if let requestStartedAt {
            guard CACurrentMediaTime() - requestStartedAt > 2 else {
                if queueIfBusy { pendingSample = true }
                return
            }
            onUpdate?(.failure(PlaybackMonitorError.helper("Music playback request timed out")))
            stopHelper()
        }
        startHelperIfNeeded()
        guard let input = helperInput?.fileHandleForWriting else { return }
        requestStartedAt = CACurrentMediaTime()
        do {
            try input.write(contentsOf: Data("sample\n".utf8))
        } catch {
            stopHelper()
            onUpdate?(.failure(error))
        }
    }

    private func startHelperIfNeeded() {
        guard helperProcess == nil else { return }
        guard let helperURL else {
            onUpdate?(.failure(PlaybackMonitorError.helper("Playback helper executable is missing")))
            return
        }

        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = helperURL
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // A dead helper would otherwise raise SIGPIPE and terminate the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        output.fileHandleForReading.readabilityHandler = { [weak self, weak process] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            DispatchQueue.main.async {
                guard let self, let process, self.helperProcess === process else { return }
                self.consume(data)
            }
        }
        process.terminationHandler = { [weak self, weak process] _ in
            DispatchQueue.main.async {
                guard let self, !self.isStopping,
                      let process, self.helperProcess === process else { return }
                self.stopHelper()
                // The next scheduled sample starts a fresh helper; only the
                // failure is reported here.
                self.onUpdate?(.failure(
                    PlaybackMonitorError.helper("Music playback helper exited unexpectedly")
                ))
            }
        }

        do {
            try process.run()
            helperProcess = process
            helperInput = input
            helperOutput = output
        } catch {
            onUpdate?(.failure(error))
        }
    }

    private func stopHelper() {
        helperOutput?.fileHandleForReading.readabilityHandler = nil
        try? helperInput?.fileHandleForWriting.close()
        try? helperOutput?.fileHandleForReading.close()
        if helperProcess?.isRunning == true {
            helperProcess?.terminate()
        }
        helperProcess = nil
        helperInput = nil
        helperOutput = nil
        responseBuffer.removeAll(keepingCapacity: true)
        requestStartedAt = nil
        pendingSample = false
    }

    private func consume(_ data: Data) {
        responseBuffer.append(data)
        while let newline = responseBuffer.firstIndex(of: 0x0A) {
            let line = responseBuffer[..<newline]
            responseBuffer.removeSubrange(...newline)
            guard !line.isEmpty,
                  let response = try? decoder.decode(HelperResponse.self, from: line) else {
                continue
            }
            requestStartedAt = nil
            deliver(response)
        }
        if pendingSample, requestStartedAt == nil {
            pendingSample = false
            sampleNow()
        }
    }

    private func deliver(_ response: HelperResponse) {
        let state = response.state.map(PlayerState.init(appleScriptValue:))
        schedule(interval: response.kind == "track" && state == .playing ? Self.playingInterval : Self.idleInterval)
        switch response.kind {
        case "track":
            guard let title = response.title,
                  let artist = response.artist,
                  let album = response.album,
                  let duration = response.duration,
                  let position = response.position,
                  let state else { return }
            let delay = response.sampledAt.map { max(0, CACurrentMediaTime() - $0) } ?? 0
            let elapsed = position + (state == .playing ? delay : 0)
            onUpdate?(
                .track(
                    TrackInfo(
                        title: title,
                        artist: artist,
                        album: album,
                        duration: duration,
                        position: duration > 0 ? min(elapsed, duration) : elapsed,
                        state: state,
                        localAudioURL: response.localAudioPath.flatMap {
                            $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil
                        }
                    )
                )
            )
        case "stopped":
            onUpdate?(.stopped)
        case "musicNotRunning":
            if !Self.musicIsRunning { musicDidQuit() }
        default:
            onUpdate?(.failure(PlaybackMonitorError.helper(response.error ?? "Unknown helper error")))
        }
    }

    private var helperURL: URL? {
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers", isDirectory: true)
            .appendingPathComponent(Self.helperName)
        if FileManager.default.isExecutableFile(atPath: bundled.path) {
            return bundled
        }
        guard let executable = Bundle.main.executableURL else { return nil }
        let sibling = executable.deletingLastPathComponent().appendingPathComponent(Self.helperName)
        return FileManager.default.isExecutableFile(atPath: sibling.path) ? sibling : nil
    }
}

private enum PlaybackMonitorError: LocalizedError {
    case helper(String)

    var errorDescription: String? {
        guard case .helper(let message) = self else { return nil }
        return message
    }
}
