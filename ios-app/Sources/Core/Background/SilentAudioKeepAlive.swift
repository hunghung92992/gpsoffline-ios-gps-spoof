// SilentAudioKeepAlive.swift — Playback a silent WAV buffer to keep the app alive in background.
// Used when GPS spoofing runs in background but music player is not active.
// Uses AVFoundation with .playback category + UIBackgroundModes: audio.

import AVFoundation
import Combine
import Foundation
import os

private let logger = Logger(subsystem: "com.gpsoffline", category: "SilentAudio")

/// Generate a 2-second silent 44.1 kHz, 16-bit, mono WAV payload in memory (~176 KB).
private func makeSilentWAVData() -> Data {
    let sampleRate: UInt32 = 44_100
    let channels: UInt16 = 1
    let bitsPerSample: UInt16 = 16
    let numSamples: UInt32 = sampleRate * 2
    let dataSize: UInt32 = numSamples * UInt32(channels) * UInt32(bitsPerSample / 8)
    let riffSize: UInt32 = 36 + dataSize
    let byteRate: UInt32 = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
    let blockAlign: UInt16 = channels * (bitsPerSample / 8)

    var wav = Data(capacity: Int(44 + dataSize))
    func appendLE<T: FixedWidthInteger>(_ value: T) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
    }

    wav.append(contentsOf: "RIFF".utf8)
    appendLE(riffSize)
    wav.append(contentsOf: "WAVE".utf8)
    wav.append(contentsOf: "fmt ".utf8)
    appendLE(UInt32(16))      // PCM chunk size
    appendLE(UInt16(1))       // PCM format
    appendLE(channels)
    appendLE(sampleRate)
    appendLE(byteRate)
    appendLE(blockAlign)
    appendLE(bitsPerSample)
    wav.append(contentsOf: "data".utf8)
    appendLE(dataSize)
    wav.append(Data(count: Int(dataSize)))
    return wav
}

private let silentWAVData: Data = makeSilentWAVData()

/// Manage background audio keep-alive.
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
            try AVAudioSession.sharedInstance().setCategory(
                .playback,
                mode: .default,
                options: [.mixWithOthers]
            )
            try AVAudioSession.sharedInstance().setActive(true, options: [])
            return true
        } catch {
            logger.error("SilentAudio: failed to activate audio session: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Begin silent playback to keep the app alive in background.
    /// Returns true if successful.
    public func start() -> Bool {
        guard !isKeepingAlive else { return true }

        guard activateAudioSession() else { return false }

        do {
            let player = try AVAudioPlayer(data: silentWAVData)
            player.volume = 0.0
            player.numberOfLoops = -1
            player.prepareToPlay()
            self.audioPlayer = player

            player.play()
            isKeepingAlive = true
            isMusicPlaying = false

            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
                self?.watchdog()
            }
            return true
        } catch {
            logger.error("SilentAudio: player init failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Stop silent playback.
    public func stop() {
        timer?.invalidate()
        timer = nil

        audioPlayer?.stop()
        audioPlayer = nil
        isKeepingAlive = false
    }

    /// Stop if keeping alive when external music is playing.
    public func suspendIfMusicPlaying() {
        guard isKeepingAlive else { return }
        if AVAudioSession.sharedInstance().isOtherAudioPlaying {
            stop()
        }
    }

    /// Watchdog: detect if silent player died and restart.
    private func watchdog() {
        guard isKeepingAlive else { return }

        let playing = audioPlayer?.isPlaying ?? false
        if !playing {
            if let player = audioPlayer {
                player.currentTime = 0
                player.play()
            } else {
                _ = start()
            }
        }
    }

    /// Call before app enters background to ensure audio keeps playing.
    public func willEnterBackground() {
        guard isKeepingAlive else { return }
        try? AVAudioSession.sharedInstance().setActive(true, options: [])
    }

    deinit {
        stop()
    }
}
