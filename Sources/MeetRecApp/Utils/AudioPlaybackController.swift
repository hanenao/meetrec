import AVFoundation
import Foundation
import MeetRecCore

/// Plays both tracks of a meeting together. They share the recording's reference clock, so equal positions match.
@MainActor
final class AudioPlaybackController: ObservableObject {
    static let rates: [Float] = [0.75, 1, 1.25, 1.5, 2]

    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    /// The only track to be heard, or nil for both.
    @Published var soloTrack: AudioTrack? {
        didSet { applyVolumes() }
    }
    @Published var rate: Float = 1 {
        didSet { players.values.forEach { $0.rate = rate } }
    }

    private var players: [AudioTrack: AVAudioPlayer] = [:]
    private var timer: Timer?

    var tracks: Set<AudioTrack> { Set(players.keys) }

    func load(_ urls: [AudioTrack: URL]) {
        stop()
        players = urls.compactMapValues { url in
            guard let player = try? AVAudioPlayer(contentsOf: url) else { return nil }
            player.enableRate = true
            player.rate = rate
            player.prepareToPlay()
            return player
        }
        soloTrack = nil
        duration = players.values.map(\.duration).max() ?? 0
        currentTime = 0
    }

    func togglePlayPause() {
        isPlaying ? pause() : play(from: currentTime)
    }

    func play(from seconds: TimeInterval) {
        guard duration > 0 else { return }
        players.values.forEach { $0.stop() }
        let start = seconds >= duration ? 0 : max(0, seconds)
        // Scheduled slightly ahead so that both tracks begin at the same moment.
        let startTime = (players.values.first?.deviceCurrentTime ?? 0) + 0.05
        for player in players.values where start < player.duration {
            player.currentTime = start
            player.rate = rate
            player.play(atTime: startTime)
        }
        currentTime = start
        isPlaying = true
        startTimer()
    }

    func skip(by seconds: TimeInterval) {
        seek(to: min(max(0, currentTime + seconds), duration))
    }

    func seek(to seconds: TimeInterval) {
        if isPlaying {
            play(from: seconds)
        } else {
            currentTime = max(0, min(duration, seconds))
        }
    }

    func stop() {
        pause()
        currentTime = 0
    }

    private func pause() {
        updateCurrentTime()
        stopTimer()
        players.values.forEach { $0.stop() }
        isPlaying = false
    }

    private func applyVolumes() {
        for (track, player) in players {
            player.volume = soloTrack == nil || soloTrack == track ? 1 : 0
        }
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                if self.players.values.contains(where: \.isPlaying) {
                    self.updateCurrentTime()
                } else {
                    // Reached the end.
                    self.stop()
                }
            }
        }
    }

    /// The tracks can differ in length, so follow whichever is still playing.
    private func updateCurrentTime() {
        if let time = players.values.filter(\.isPlaying).map(\.currentTime).max() {
            currentTime = time
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
