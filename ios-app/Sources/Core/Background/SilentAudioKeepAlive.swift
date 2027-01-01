// SilentAudioKeepAlive.swift — Playback a silent PCM buffer to keep the app alive in background.
// Used when GPS spoofing runs in background but music player is not active.
// Uses AVFoundation with .playback category + UIBackgroundModes: audio.

import AVFoundation
import Foundation
import Combine

/// Silent 44.1 kHz, 16-bit, mono audio buffer (2 seconds ≈ 176KB, low memory).
/// The buffer is generated once and reused; no network I/O needed.
private let silentBuffer: [Int16] = {
    let frameCount = 44_100 * 2  // 2 seconds at 44.1 kHz
    return [Int16](repeating: 0, count: frameCount)
}()

/// Singleton to manage background audio keep-alive.
/// Start when GPS simulation begins; stop when music playback is detected.
public final class SilentAudioKeepAlive: ObservableObject {

    @Published public private(set) var isKeepingAlive = false
    @Published public var isMusicPlaying = false

    public typealias AudioSessionActivation = (Bool) -> Void
    private var onSessionActivated: AudioSessionActivation?

    private(set) var audioPlayer: AVAudioPlayer?
    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()

    public init() {}

    /// Activate the audio session with .playback category.
    /// Must be called on main thread before playing.
    public func activateAudioSession() -> Bool {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true, options: [])
            return true
        } catch {
            os_log("SilentAudio: failed to activate audio session: \(error)", type: .error)
            return false
        }
    }

    /// Begin silent playback to keep the app alive in background.
    /// Returns true if successful.
    public func start() -> Bool {
        guard !isKeepingAlive, isAudioSessionAvailable() else { return false }

        let success = activateAudioSession()
        guard success else { return false }

        // Create audio buffer from Int16 array
        let data = Data(buffer: silentBuffer)
        let audioFormat = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!

        do {
            let audioPlayer = try AVAudioPlayer(data: data, format: audioFormat)
            audioPlayer.volume = 0.0  // fully silent
            audioPlayer.numberOfLoops = -1  // infinite
            audioPlayer.prepareToPlay()
            self.audioPlayer = audioPlayer

            audioPlayer.play()
            isKeepingAlive = true
            isMusicPlaying = false

            // Start watchdog timer to restart playback if interrupted
            timer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
                self?.watchdog()
            }
            return true
        } catch {
            os_log("SilentAudio: player init failed: \(error)", type: .error)
            return false
        }
    }

    /// Stop silent playback; restore audio session if music is actually playing.
    public func stop() {
        timer?.invalidate()
        timer = nil

        audioPlayer?.stop()
        audioPlayer = nil
        isKeepingAlive = false
    }

    /// Stop if keeping alive, but only if user is actively listening to music.
    /// Call this when a foreground music player is detected active.
    public func suspendIfMusicPlaying() {
        guard isKeepingAlive else { return }

        // If music is playing externally (e.g., Apple Music), we can safely stop
        AVAudioSession.sharedInstance().getActive { active, error in
            DispatchQueue.main.async {
                if !active {
                    self.stop()
                }
            }
        }
    }

    /// Watchdog: detect if silent player died and restart.
    private func watchdog() {
        guard isKeepingAlive else { return }

        let playing = audioPlayer?.isPlaying ?? false
        if !playing {
            // Player died — restart
            if let player = audioPlayer {
                // Restart loop
                player.currentTime = 0
                player.play()
            } else {
                // Full restart
                _ = start()
            }
        }
    }

    /// Check if AVAudioSession is available and not interrupted.
    private func isAudioSessionAvailable() -> Bool {
        let shared = AVAudioSession.sharedInstance()
        return shared.isOtherAudioPlaying || shared.category != .silent
            || Thread.isMainThread
    }

    /// Call before app enters background to ensure audio keeps playing.
    public func willEnterBackground() {
        guard isKeepingAlive else { return }
        // Re-activate session
        try? AVAudioSession.sharedInstance().setActive(true, options: [.interruptSpokenAudioAndMixWithOthers])
    }

    deinit {
        stop()
        timer?.invalidate()
    }
}