import AVFoundation
import Foundation
import MeetRecCore

@MainActor
public final class AudioPlaybackController: ObservableObject {
    @Published public private(set) var isPlaying = false
    @Published public private(set) var currentTime: TimeInterval = 0
    @Published public private(set) var duration: TimeInterval = 0
    @Published public var selectedTrack: AudioTrack = .system

    private var player: AVAudioPlayer?
    private var loadedURL: URL?
    private var timer: Timer?

    public init() {}

    public func load(url: URL?) {
        stop()
        loadedURL = url
        guard let url, FileManager.default.fileExists(atPath: url.path) else {
            player = nil
            duration = 0
            currentTime = 0
            return
        }
        do {
            let audioPlayer = try AVAudioPlayer(contentsOf: url)
            audioPlayer.prepareToPlay()
            player = audioPlayer
            duration = audioPlayer.duration
            currentTime = 0
        } catch {
            player = nil
            duration = 0
            currentTime = 0
        }
    }

    public func togglePlayPause(url: URL?) {
        if loadedURL != url {
            load(url: url)
        }
        guard let player else { return }
        if player.isPlaying {
            player.pause()
            isPlaying = false
            stopTimer()
        } else {
            player.play()
            isPlaying = true
            startTimer()
        }
    }

    public func seek(to seconds: TimeInterval, url: URL?, autoPlay: Bool = true) {
        if loadedURL != url {
            load(url: url)
        }
        guard let player else { return }
        let clamped = max(0, min(player.duration, seconds))
        player.currentTime = clamped
        currentTime = clamped
        if autoPlay && !player.isPlaying {
            player.play()
            isPlaying = true
            startTimer()
        }
    }

    public func stop() {
        stopTimer()
        player?.stop()
        isPlaying = false
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let player = self.player else { return }
                self.currentTime = player.currentTime
                if !player.isPlaying {
                    self.isPlaying = false
                    self.stopTimer()
                }
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
