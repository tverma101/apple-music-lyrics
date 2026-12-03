import AppKit

// MARK: - Menu player

private final class CompactSliderCell: NSSliderCell {
    override var knobThickness: CGFloat { 10 }

    override func drawBar(inside rect: NSRect, flipped: Bool) {
        let track = NSRect(x: rect.minX, y: rect.midY - 1.5, width: rect.width, height: 3)
        NSColor.separatorColor.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: track, xRadius: 1.5, yRadius: 1.5).fill()

        let range = maxValue - minValue
        let fraction = range > 0 ? CGFloat((doubleValue - minValue) / range) : 0
        guard fraction > 0 else { return }
        var filled = track
        filled.size.width = max(track.height, track.width * min(1, max(0, fraction)))
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: filled, xRadius: 1.5, yRadius: 1.5).fill()
    }

    override func drawKnob(_ knobRect: NSRect) {
        let diameter: CGFloat = 10
        let compactRect = NSRect(
            x: knobRect.midX - diameter / 2,
            y: knobRect.midY - diameter / 2,
            width: diameter,
            height: diameter
        )
        NSColor.controlAccentColor.setFill()
        NSBezierPath(ovalIn: compactRect).fill()
    }
}

final class MenuPlayerView: NSView {
    private let artworkView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "Apple Music Lyrics")
    private let subtitleLabel = NSTextField(labelWithString: "未播放歌曲")
    private let previousButton = NSButton()
    private let playPauseButton = NSButton()
    private let nextButton = NSButton()
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let elapsedLabel = NSTextField(labelWithString: "0:00")
    private let remainingLabel = NSTextField(labelWithString: "-0:00")

    private var displayedTrackKey: String?
    private var displayedArtworkURL: URL?
    private var artworkTask: URLSessionDataTask?
    private var showsPauseIcon: Bool?
    private lazy var placeholderImage = NSImage(
        systemSymbolName: "music.note",
        accessibilityDescription: "专辑封面"
    )?.withSymbolConfiguration(.init(pointSize: 26, weight: .medium))

    var onSeek: ((TimeInterval) -> Void)?
    var onPreviousTrack: (() -> Void)?
    var onTogglePlayPause: (() -> Void)?
    var onNextTrack: (() -> Void)?
    var onOpenMusic: (() -> Void)?

    override var intrinsicContentSize: NSSize {
        NSSize(width: 410, height: 126)
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 410, height: 126))
        configure()
        update(track: nil, message: "未播放歌曲")
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for view in [artworkView, titleLabel, subtitleLabel] {
            addCursorRect(convert(view.bounds, from: view), cursor: .pointingHand)
        }
    }

    deinit {
        artworkTask?.cancel()
    }

    private func configure() {
        artworkView.translatesAutoresizingMaskIntoConstraints = false
        artworkView.wantsLayer = true
        artworkView.layer?.cornerRadius = 8
        artworkView.layer?.masksToBounds = true
        artworkView.imageScaling = .scaleProportionallyUpOrDown
        setArtworkPlaceholder()

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.font = .systemFont(ofSize: 12, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        for view in [artworkView, titleLabel, subtitleLabel] {
            view.addGestureRecognizer(
                NSClickGestureRecognizer(target: self, action: #selector(openMusic))
            )
            view.toolTip = "打开 Apple Music"
            view.setAccessibilityRole(.button)
            view.setAccessibilityLabel("打开 Apple Music")
        }

        configureButton(
            previousButton,
            symbol: "backward.fill",
            toolTip: "上一首",
            action: #selector(previousTrack),
            pointSize: 16
        )
        configureButton(
            playPauseButton,
            symbol: "play.fill",
            toolTip: "播放",
            action: #selector(togglePlayPause),
            pointSize: 19
        )
        configureButton(
            nextButton,
            symbol: "forward.fill",
            toolTip: "下一首",
            action: #selector(nextTrack),
            pointSize: 16
        )

        let controls = NSStackView(views: [previousButton, playPauseButton, nextButton])
        controls.orientation = .horizontal
        controls.alignment = .centerY
        controls.distribution = .equalSpacing
        controls.spacing = 16
        controls.translatesAutoresizingMaskIntoConstraints = false

        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.cell = CompactSliderCell()
        slider.minValue = 0
        slider.maxValue = 1
        slider.sliderType = .linear
        slider.controlSize = .small
        slider.isContinuous = false
        slider.target = self
        slider.action = #selector(seek(_:))
        slider.toolTip = "播放进度"

        for label in [elapsedLabel, remainingLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
        }
        remainingLabel.alignment = .right

        addSubview(artworkView)
        addSubview(titleLabel)
        addSubview(subtitleLabel)
        addSubview(controls)
        addSubview(slider)
        addSubview(elapsedLabel)
        addSubview(remainingLabel)

        NSLayoutConstraint.activate([
            artworkView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            artworkView.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            artworkView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            artworkView.widthAnchor.constraint(equalTo: artworkView.heightAnchor),

            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            titleLabel.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 14),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),

            controls.centerXAnchor.constraint(equalTo: slider.centerXAnchor),
            controls.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 1),
            controls.heightAnchor.constraint(equalToConstant: 30),

            slider.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 14),
            slider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            slider.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20),

            elapsedLabel.leadingAnchor.constraint(equalTo: slider.leadingAnchor),
            elapsedLabel.topAnchor.constraint(equalTo: slider.bottomAnchor),
            remainingLabel.trailingAnchor.constraint(equalTo: slider.trailingAnchor),
            remainingLabel.topAnchor.constraint(equalTo: slider.bottomAnchor)
        ])
    }

    private func configureButton(
        _ button: NSButton,
        symbol: String,
        toolTip: String,
        action: Selector,
        pointSize: CGFloat = 18
    ) {
        button.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: toolTip
        )?.withSymbolConfiguration(.init(pointSize: pointSize, weight: .semibold))
        button.imagePosition = .imageOnly
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.contentTintColor = NSColor.labelColor.withAlphaComponent(0.84)
        button.toolTip = toolTip
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: button === playPauseButton ? 40 : 34),
            button.heightAnchor.constraint(equalToConstant: 30)
        ])
    }

    func update(track: TrackInfo?, artworkURL: URL? = nil, message: String? = nil) {
        guard let track else {
            displayedTrackKey = nil
            displayedArtworkURL = nil
            artworkTask?.cancel()
            artworkTask = nil
            titleLabel.stringValue = "Apple Music Lyrics"
            subtitleLabel.stringValue = message ?? "未播放歌曲"
            setArtworkPlaceholder()
            for button in [previousButton, playPauseButton, nextButton] {
                button.isEnabled = false
            }
            slider.isEnabled = false
            slider.doubleValue = 0
            elapsedLabel.stringValue = "0:00"
            remainingLabel.stringValue = "-0:00"
            return
        }

        let trackChanged = displayedTrackKey != track.identityKey
        displayedTrackKey = track.identityKey
        titleLabel.stringValue = track.title
        if track.artist.isEmpty {
            subtitleLabel.stringValue = track.album
        } else if track.album.isEmpty {
            subtitleLabel.stringValue = track.artist
        } else {
            subtitleLabel.stringValue = "\(track.artist) · \(track.album)"
        }

        for button in [previousButton, playPauseButton, nextButton] {
            button.isEnabled = true
        }
        let isPlaying = track.state == .playing
        if showsPauseIcon != isPlaying {
            showsPauseIcon = isPlaying
            let playPauseToolTip = isPlaying ? "暂停" : "播放"
            playPauseButton.image = NSImage(
                systemSymbolName: isPlaying ? "pause.fill" : "play.fill",
                accessibilityDescription: playPauseToolTip
            )?.withSymbolConfiguration(.init(pointSize: 19, weight: .semibold))
            playPauseButton.toolTip = playPauseToolTip
        }

        let duration = max(0, track.duration)
        let position = min(duration, max(0, track.position))
        slider.isEnabled = duration > 0
        slider.maxValue = max(1, duration)
        slider.doubleValue = position
        elapsedLabel.stringValue = formatTime(position)
        remainingLabel.stringValue = "-" + formatTime(max(0, duration - position))

        if trackChanged {
            displayedArtworkURL = nil
            artworkTask?.cancel()
            artworkTask = nil
            setArtworkPlaceholder()
        }
        if let artworkURL, displayedArtworkURL != artworkURL {
            loadArtwork(from: artworkURL)
        }
    }

    private func formatTime(_ time: TimeInterval) -> String {
        let seconds = max(0, Int(time.rounded(.down)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func setArtworkPlaceholder() {
        artworkView.image = placeholderImage
        artworkView.contentTintColor = NSColor.secondaryLabelColor.withAlphaComponent(0.62)
        artworkView.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
    }

    private func loadArtwork(from url: URL) {
        displayedArtworkURL = url
        artworkTask?.cancel()
        var request = URLRequest(url: url)
        request.cachePolicy = .returnCacheDataElseLoad
        request.timeoutInterval = 10
        artworkTask = URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            guard let data, let image = NSImage(data: data) else { return }
            DispatchQueue.main.async {
                guard self?.displayedArtworkURL == url else { return }
                self?.artworkView.image = image
                self?.artworkView.contentTintColor = nil
                self?.artworkView.layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
        artworkTask?.resume()
    }

    @objc private func previousTrack(_ sender: Any?) {
        onPreviousTrack?()
    }

    @objc private func openMusic(_ sender: Any?) {
        onOpenMusic?()
    }

    @objc private func togglePlayPause(_ sender: Any?) {
        onTogglePlayPause?()
    }

    @objc private func nextTrack(_ sender: Any?) {
        onNextTrack?()
    }

    @objc private func seek(_ sender: NSSlider) {
        onSeek?(sender.doubleValue)
    }
}
