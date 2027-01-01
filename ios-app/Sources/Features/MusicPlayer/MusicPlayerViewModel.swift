// MusicPlayerViewModel.swift — Offline music playback engine.
// AVAudioPlayer, background audio, sleep timer with 11:11 hidden trigger.

import Foundation
import AVFoundation
import SwiftUI
import Combine

@MainActor
public final class MusicPlayerViewModel: ObservableObject {

    // MARK: - Published state

    @Published public private(set) var songs: [URL] = []
    @Published public private(set) var currentSong: URL?
    @Published public private(set) var isPlaying = false
    @Published public private(set) var currentTime: TimeInterval = 0
    @Published public private(set) var duration: TimeInterval = 0
    @Published public private(set) var loopOne = false

    // Sleep timer
    @Published public private(set) var sleepTimerActive: Bool = false
    @Published public private(set) var sleepTimerRemaining: TimeInterval = 0
    /// Fired when the user picks exactly 11:11 in the sleep timer picker.
    @Published public var hiddenTrigger: Bool = false

    // MARK: - Private

    private var player: AVAudioPlayer?
    private var timeObserver: Timer?
    private var sleepTimer: Timer?
    private var sleepDeadline: Date?
    private let keepAlive: SilentAudioKeepAlive

    // MARK: - Init

    public init(keepAlive: SilentAudioKeepAlive) {
        self.keepAlive = keepAlive
        configureAudioSession()
        reloadSongs()
    }

    private func configureAudioSession() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            // Playback may still work in foreground; logged at runtime.
        }
    }

    // MARK: - Song library

    public func reloadSongs() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let exts = ["mp3", "m4a", "wav", "aac"]
        songs = (try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil))?
            .filter { exts.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
    }

    /// Import a song from the Files app (security-scoped copy into Documents).
    public func importSong(from url: URL) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dest = docs.appendingPathComponent(url.lastPathComponent)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if FileManager.default.fileExists(atPath: dest.path) {
            try? FileManager.default.removeItem(at: dest)
        }
        try? FileManager.default.copyItem(at: url, to: dest)
        reloadSongs()
    }

    // MARK: - Playback

    public func play(_ song: URL? = nil) {
        let target = song ?? currentSong ?? songs.first
        guard let target else { return }

        if target != currentSong {
            player?.stop()
            player = nil
            do {
                player = try AVAudioPlayer(contentsOf: target)
                player?.delegate = PlayerDelegate.shared
                currentSong = target
                duration = player?.duration ?? 0
            } catch {
                return
            }
        }

        player?.play()
        isPlaying = true
        startObservers()
    }

    public func pause() {
        player?.pause()
        isPlaying = false
    }

    public func togglePlayPause() {
        if isPlaying { pause() } else { play() }
    }

    public func next() {
        guard !songs.isEmpty else { return }
        let idx = currentSong.flatMap { songs.firstIndex(of: $0) } ?? -1
        play(songs[(idx + 1) % songs.count])
    }

    public func previous() {
        guard !songs.isEmpty else { return }
        let idx = currentSong.flatMap { songs.firstIndex(of: $0) } ?? 1
        play(songs[(idx - 1 + songs.count) % songs.count])
    }

    public func seek(to seconds: TimeInterval) {
        player?.currentTime = seconds
        currentTime = seconds
    }

    public func toggleLoop() {
        loopOne.toggle()
        player?.numberOfLoops = loopOne ? -1 : 0
    }

    /// Seek slider binding.
    public var seekBinding: Binding<Double> {
        Binding(
            get: { self.currentTime },
            set: { self.seek(to: $0) }
        )
    }

    // MARK: - Observers

    private func startObservers() {
        guard timeObserver == nil else { return }
        timeObserver = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let p = self.player else { return }
                self.currentTime = p.currentTime
                self.duration = p.duration
                if !p.isPlaying && self.isPlaying {
                    // Track finished naturally — advance unless looping
                    if !self.loopOne {
                        self.next()
                    }
                }
            }
        }
    }

    // MARK: - Sleep timer + 11:11 trigger

    /// Called when the user confirms the HH:mm sleep-timer picker.
    /// Returns true if the hidden GPS UI should open (picked exactly 11:11).
    @discardableResult
    public func confirmSleepTimer(hour: Int, minute: Int) -> Bool {
        // TRIGGER: exactly 11:11 opens the hidden GPS interface
        if hour == 11 && minute == 11 {
            hiddenTrigger = true
            return true
        }

        // Normal sleep timer: stop playback after the chosen duration (HH:mm).
        let seconds = TimeInterval(hour * 3600 + minute * 60)
        guard seconds > 0 else {
            cancelSleepTimer()
            return false
        }
        sleepDeadline = Date().addingTimeInterval(seconds)
        sleepTimerActive = true
        sleepTimerRemaining = seconds

        sleepTimer?.invalidate()
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let deadline = self.sleepDeadline else { return }
                self.sleepTimerRemaining = deadline.timeIntervalSinceNow
                if self.sleepTimerRemaining <= 0 {
                    self.pause()
                    self.cancelSleepTimer()
                }
            }
        }
        return false
    }

    public func cancelSleepTimer() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepDeadline = nil
        sleepTimerActive = false
        sleepTimerRemaining = 0
    }

    deinit {
        timeObserver?.invalidate()
        sleepTimer?.invalidate()
    }
}

/// AVAudioPlayerDelegate holder — auto-advance handled by time observer.
final class PlayerDelegate: NSObject, AVAudioPlayerDelegate {
    static let shared = PlayerDelegate()

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        // Handled by the time observer on main actor.
    }
}
