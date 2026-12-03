import AppKit
import AVFoundation

// MARK: - AudioPlayerView

public final class AudioPlayerView: NSView, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var updateTimer: Timer?
    private var filePath: String?

    private let playPauseButton = CircleButton(side: 34, style: .accent, symbolPointSize: 13)
    private let currentTimeLabel = NSTextField(labelWithString: "0:00")
    private let seekSlider = NSSlider()
    private let durationLabel = NSTextField(labelWithString: "0:00")

    private var isSeeking = false
    private var resumeAfterSeek = false
    private var pendingTime: TimeInterval = 0
    private var knownDuration: TimeInterval?

    var onVisibilityChange: ((Bool) -> Void)?
    var onTimeChange: ((TimeInterval) -> Void)?

    var isPlaying: Bool { player?.isPlaying ?? false }
    var currentTime: TimeInterval { player?.currentTime ?? pendingTime }

    override public var isHidden: Bool {
        didSet { if isHidden != oldValue { onVisibilityChange?(!isHidden) } }
    }

    override public var wantsUpdateLayer: Bool { true }

    override public func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }

    override public init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupViews()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupViews()
    }

    private func setupViews() {
        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        installBackground(around: content)

        playPauseButton.target = self
        playPauseButton.action = #selector(togglePlayPause)
        content.addSubview(playPauseButton)

        for label in [currentTimeLabel, durationLabel] {
            label.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            label.textColor = .secondaryLabelColor
            label.setContentHuggingPriority(.required, for: .horizontal)
            label.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(label)
        }

        seekSlider.controlSize = .small
        seekSlider.trackFillColor = Palette.accent
        seekSlider.minValue = 0
        seekSlider.maxValue = 1
        seekSlider.doubleValue = 0
        seekSlider.isContinuous = true
        seekSlider.target = self
        seekSlider.action = #selector(sliderChanged(_:))
        seekSlider.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(seekSlider)

        NSLayoutConstraint.activate([
            playPauseButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            playPauseButton.centerYAnchor.constraint(equalTo: content.centerYAnchor),

            currentTimeLabel.leadingAnchor.constraint(equalTo: playPauseButton.trailingAnchor, constant: 12),
            currentTimeLabel.centerYAnchor.constraint(equalTo: content.centerYAnchor),

            seekSlider.leadingAnchor.constraint(equalTo: currentTimeLabel.trailingAnchor, constant: 12),
            seekSlider.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            seekSlider.trailingAnchor.constraint(equalTo: durationLabel.leadingAnchor, constant: -12),

            durationLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            durationLabel.centerYAnchor.constraint(equalTo: content.centerYAnchor)
        ])
    }

    private func installBackground(around content: NSView) {
        let background = content
        let hairline = NSBox()
        hairline.boxType = .custom
        hairline.borderWidth = 0
        hairline.fillColor = Palette.separator
        hairline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hairline)
        NSLayoutConstraint.activate([
            hairline.topAnchor.constraint(equalTo: topAnchor),
            hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1)
        ])
        background.translatesAutoresizingMaskIntoConstraints = false
        addSubview(background)
        NSLayoutConstraint.activate([
            background.topAnchor.constraint(equalTo: topAnchor),
            background.leadingAnchor.constraint(equalTo: leadingAnchor),
            background.trailingAnchor.constraint(equalTo: trailingAnchor),
            background.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private static let loadQueue = DispatchQueue(label: "com.stenografista.audioPlayerLoad", qos: .userInitiated)
    private var loadGeneration: UInt = 0

    func setFile(path: String, duration: TimeInterval?) {
        stop()
        filePath = path
        knownDuration = duration
        currentTimeLabel.stringValue = "0:00"
        seekSlider.doubleValue = 0
        durationLabel.stringValue = duration.map { Self.formatTime($0) } ?? "—"
        updatePlayPauseIcon()
    }

    func loadFile(path: String) {
        setFile(path: path, duration: nil)
        let url = URL(fileURLWithPath: path)
        let asset = AVURLAsset(url: url)
        Task {
            let d = try? await asset.load(.duration)
            let duration = d.flatMap { $0.seconds.isFinite ? $0.seconds : nil }
            await MainActor.run {
                guard self.filePath == path else { return }
                self.knownDuration = duration
                self.durationLabel.stringValue = duration.map { Self.formatTime($0) } ?? "—"
            }
        }
    }

    func pause() {
        loadGeneration &+= 1
        guard let player, player.isPlaying else { return }
        player.pause()
        stopTimer()
        updatePlayPauseIcon()
    }

    func stop() {
        loadGeneration &+= 1
        updateTimer?.invalidate()
        updateTimer = nil
        player?.stop()
        player = nil
        filePath = nil
        pendingTime = 0
        isSeeking = false
        seekSlider.doubleValue = 0
        currentTimeLabel.stringValue = "0:00"
        updatePlayPauseIcon()
    }

    @objc private func togglePlayPause() {
        if player?.isPlaying == true {
            pause()
            return
        }
        play(from: currentTime)
    }

    func seek(to time: TimeInterval) {
        let duration = player?.duration ?? knownDuration
        let target = max(0, duration.map { min(time, $0) } ?? time)
        if let player {
            player.currentTime = target
        } else {
            pendingTime = target
        }
        if let duration, duration > 0 { seekSlider.doubleValue = target / duration }
        currentTimeLabel.stringValue = Self.formatTime(target)
    }

    func play(from time: TimeInterval) {
        if let player {
            seekAndPlay(player, at: time)
            return
        }

        guard let path = filePath else { return }
        loadGeneration &+= 1
        let generation = loadGeneration

        Self.loadQueue.async { [weak self] in
            let url = URL(fileURLWithPath: path)
            do {
                let newPlayer = try AVAudioPlayer(contentsOf: url)
                newPlayer.prepareToPlay()
                let duration = newPlayer.duration
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.loadGeneration == generation else { return }
                    newPlayer.delegate = self
                    self.player = newPlayer
                    self.durationLabel.stringValue = Self.formatTime(duration)
                    self.seekAndPlay(newPlayer, at: time)
                }
            } catch {
                Log.info("AudioPlayer: failed to load \(path): \(error)", tag: "UI")
            }
        }
    }

    private func seekAndPlay(_ player: AVAudioPlayer, at time: TimeInterval) {
        isSeeking = false
        player.currentTime = min(max(0, time), player.duration)
        if player.isPlaying || player.play() {
            startTimer()
        }
        updateProgress()
        updatePlayPauseIcon()
    }

    @objc private func sliderChanged(_ sender: NSSlider) {
        guard let duration = player?.duration ?? knownDuration, duration > 0 else { return }
        let isMouseUp = NSApp.currentEvent?.type == .leftMouseUp

        if !isSeeking {
            isSeeking = true
            resumeAfterSeek = player?.isPlaying ?? false
            player?.pause()
        }

        let targetTime = sender.doubleValue * duration
        currentTimeLabel.stringValue = Self.formatTime(targetTime)
        onTimeChange?(targetTime)

        guard isMouseUp else { return }
        isSeeking = false
        if let player {
            player.currentTime = targetTime
            if resumeAfterSeek, player.play() { startTimer() } else { stopTimer() }
        } else {
            pendingTime = targetTime
        }
        updatePlayPauseIcon()
    }

    private func startTimer() {
        updateTimer?.invalidate()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.updateProgress()
        }
    }

    private func stopTimer() {
        updateTimer?.invalidate()
        updateTimer = nil
    }

    private func updateProgress() {
        guard let player else { return }
        guard !isSeeking else { return }
        let fraction = player.duration > 0 ? player.currentTime / player.duration : 0
        seekSlider.doubleValue = fraction
        currentTimeLabel.stringValue = Self.formatTime(player.currentTime)
        onTimeChange?(player.currentTime)
    }

    private func updatePlayPauseIcon() {
        let isPlaying = player?.isPlaying ?? false
        let symbolName = isPlaying ? "pause.fill" : "play.fill"
        let description = isPlaying ? "Pause" : "Play"
        playPauseButton.image = NSImage(
            systemSymbolName: symbolName,
            accessibilityDescription: description
        )
    }

    // MARK: - AVAudioPlayerDelegate

    public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully _: Bool) {
        stopTimer()
        seekSlider.doubleValue = 0
        currentTimeLabel.stringValue = Self.formatTime(0)
        player.currentTime = 0
        updatePlayPauseIcon()
    }

    // MARK: - Time Formatting

    private static func formatTime(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    deinit {
        updateTimer?.invalidate()
        player?.stop()
    }
}
