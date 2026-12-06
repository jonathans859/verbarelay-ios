import AVFoundation
import Foundation
import Observation

/// Plays recordings from a position in the transcript. One player for the whole app:
/// starting somewhere else stops what was playing.
@MainActor
@Observable
final class AudioPlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = AudioPlayer()

    private(set) var isPlaying = false
    private(set) var rate: Double
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var url: URL?

    /// Speeds offered in the picker.
    static let rates: [Double] = [1, 1.25, 1.5, 2]

    override init() {
        rate = SettingsStore.load().playbackRate
        super.init()
    }

    /// A press on the transcript: pauses when playing, otherwise plays from `ms`.
    /// Returns a sentence when the recording can't be played.
    func toggle(url: URL, fromMs ms: UInt64) -> String? {
        if isPlaying {
            pause()
            return nil
        }
        return play(url: url, fromMs: ms)
    }

    /// Magic tap: pauses, or continues where it stopped (from the start the first time).
    func resumeOrPause(url: URL) -> String? {
        if isPlaying {
            pause()
            return nil
        }
        if let player, self.url == url {
            start(player)
            return nil
        }
        return play(url: url, fromMs: 0)
    }

    /// Magic tap where several recordings are on screen: pauses, or continues the one
    /// that played last; `fallback` starts when none has played yet.
    func resumeOrPause(fallback: URL?) -> String? {
        guard let url = self.url ?? fallback else { return nil }
        return resumeOrPause(url: url)
    }

    func play(url: URL, fromMs ms: UInt64) -> String? {
        do {
            if self.url != url || player == nil {
                let player = try AVAudioPlayer(contentsOf: url)
                player.enableRate = true
                player.delegate = self
                player.prepareToPlay()
                self.player = player
                self.url = url
            }
            guard let player else { return nil }
            // A moment early, so the first word isn't cut.
            player.currentTime = max(0, Double(ms) / 1000 - 0.3)
            start(player)
            return nil
        } catch {
            return "This iPhone can't play this recording's format."
        }
    }

    private func start(_ player: AVAudioPlayer) {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
        player.rate = Float(rate)
        isPlaying = player.play()
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func stop() {
        player?.stop()
        player = nil
        url = nil
        isPlaying = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func setRate(_ rate: Double) {
        self.rate = rate
        player?.rate = Float(rate)
        var settings = SettingsStore.load()
        settings.playbackRate = rate
        SettingsStore.save(settings)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.isPlaying = false }
    }

    static func label(_ rate: Double) -> String {
        switch rate {
        case 1: "Normal speed"
        case 2: "Double speed"
        default: String(format: "%g times speed", rate)
        }
    }
}
