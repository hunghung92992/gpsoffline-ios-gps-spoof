// AppEntry.swift — App entry point.
// Outer shell: offline music player. Inner: hidden GPS via sleep-timer 11:11 trigger.
// Auto-hide: when app goes background/inactive, the hidden GPS UI closes itself;
// the GPS spoofing process keeps running in the background.

import SwiftUI
import SwiftData
import AVFoundation

@main
public struct GPSOfflineApp: App {
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var locationProvider: RemotePairingTunnelProvider
    @StateObject private var silentAudio: SilentAudioKeepAlive
    @StateObject private var gpsVM: HiddenGPSViewModel
    @StateObject private var musicVM: MusicPlayerViewModel

    private let modelContainer: ModelContainer

    public init() {
        // SwiftData container
        do {
            let schema = Schema([SavedPlace.self, SavedRoute.self])
            let config = ModelConfiguration("GPSOffline", schema: schema)
            modelContainer = try ModelContainer(for: schema, configurations: [config])
        } catch {
            fatalError("Failed to initialize ModelContainer: \(error)")
        }

        // Providers & engines
        let provider = RemotePairingTunnelProvider()
        let silent = SilentAudioKeepAlive()
        let vm = HiddenGPSViewModel(provider: provider, keepAlive: silent)

        _locationProvider = StateObject(wrappedValue: provider)
        _silentAudio = StateObject(wrappedValue: silent)
        _gpsVM = StateObject(wrappedValue: vm)
        _musicVM = StateObject(wrappedValue: MusicPlayerViewModel(keepAlive: silent))
    }

    public var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(gpsVM)
                .environmentObject(musicVM)
                .environmentObject(silentAudio)
                .modelContainer(modelContainer)
                // AUTO-HIDE: any time the app leaves the foreground, close the
                // hidden GPS UI. The GPS engine itself keeps running.
                .onChange(of: scenePhase) { phase in
                    if phase == .background || phase == .inactive {
                        gpsVM.hideHiddenUI()
                    }
                    if phase == .background && gpsVM.masterEnabled {
                        // Keep GPS alive: ensure silent audio (or music) holds the session
                        if !musicVM.isPlaying {
                            _ = silentAudio.start()
                        }
                    }
                }
        }
    }
}

// MARK: - ContentView — music shell + hidden GPS sheet

public struct ContentView: View {
    @EnvironmentObject var gpsVM: HiddenGPSViewModel
    @EnvironmentObject var musicVM: MusicPlayerViewModel
    @Environment(\.scenePhase) private var scenePhase

    public init() {}

    public var body: some View {
        ZStack {
            NavigationStack {
                MusicPlayerView()
            }
        }
        // Hidden GPS appears as a full-screen sheet, opened by the 11:11 trigger
        .fullScreenCover(isPresented: hiddenBinding) {
            // Auto-hide also fires the moment the sheet's scene leaves foreground
            HiddenGPSScreen(vm: gpsVM)
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active && gpsVM.isUIVisible {
                gpsVM.hideHiddenUI()
            }
        }
    }

    private var hiddenBinding: Binding<Bool> {
        Binding(get: { gpsVM.isUIVisible }, set: { if !$0 { gpsVM.hideHiddenUI() } })
    }
}
