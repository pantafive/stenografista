import AppKit
import AVFoundation

// MARK: - AudioPlayerView

public final class AudioPlayerView: NSView, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var updateTimer: Timer?
    private var filePath: String?

    private let playPauseButton = NSButton()
    private let currentTimeLabel = NSTextField(labelWithString: "0:00")
    private let seekSlider = NSSlider()
    private let durationLabel = NSTextField(labelWithString: "0:00")

    private var isSeeking = false

    override public init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupViews()
    }

    private func setupViews() {
        wantsLayer = true

        let playImage = NSImage(
            systemSymbolName: "play.fill",
            accessibilityDescription: "Play"
        )
        playPauseButton.image = playImage
        playPauseButton.bezelStyle = .inline
        playPauseButton.isBordered = false
        playPauseButton.imagePosition = .imageOnly
        playPauseButton.target = self
        playPauseButton.action = #selector(togglePlayPause)
        playPauseButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(playPauseButton)

        currentTimeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        currentTimeLabel.textColor = .secondaryLabelColor
        currentTimeLabel.alignment = .right
        currentTimeLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(currentTimeLabel)

        seekSlider.minValue = 0
        seekSlider.maxValue = 1
        seekSlider.doubleValue = 0
        seekSlider.isContinuous = true
        seekSlider.target = self
        seekSlider.action = #selector(sliderChanged(_:))
        seekSlider.translatesAutoresizingMaskIntoConstraints = false
        addSubview(seekSlider)

        durationLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        durationLabel.textColor = .secondaryLabelColor
        durationLabel.alignment = .left
        durationLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(durationLabel)

        NSLayoutConstraint.activate([
            playPauseButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            playPauseButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            playPauseButton.widthAnchor.constraint(equalToConstant: 24),
            playPauseButton.heightAnchor.constraint(equalToConstant: 24),

            currentTimeLabel.leadingAnchor.constraint(equalTo: playPauseButton.trailingAnchor, constant: 6),
            currentTimeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            currentTimeLabel.widthAnchor.constraint(equalToConstant: 48),

            seekSlider.leadingAnchor.constraint(equalTo: currentTimeLabel.trailingAnchor, constant: 4),
            seekSlider.centerYAnchor.constraint(equalTo: centerYAnchor),
            seekSlider.trailingAnchor.constraint(equalTo: durationLabel.leadingAnchor, constant: -4),

            durationLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            durationLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            durationLabel.widthAnchor.constraint(equalToConstant: 48)
        ])
    }

    private static let loadQueue = DispatchQueue(label: "com.stenografista.audioPlayerLoad", qos: .userInitiated)
    private var loadGeneration: UInt = 0

    func setFile(path: String, duration: TimeInterval?) {
        stop()
        filePath = path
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
        play(from: player?.currentTime ?? 0)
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
        guard let player else { return }
        let event = NSApp.currentEvent
        let isMouseUp = event?.type == .leftMouseUp

        if !isSeeking {
            isSeeking = true
            player.pause()
        }

        let targetTime = sender.doubleValue * player.duration
        currentTimeLabel.stringValue = Self.formatTime(targetTime)

        if isMouseUp {
            player.currentTime = targetTime
            player.play()
            startTimer()
            isSeeking = false
            updatePlayPauseIcon()
        }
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
