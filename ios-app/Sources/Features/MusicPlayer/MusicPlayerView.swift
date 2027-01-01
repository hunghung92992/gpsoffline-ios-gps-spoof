// MusicPlayerView.swift — Full offline music player with sleep timer trigger 11:11.

import SwiftUI
import AVFoundation

public struct MusicPlayerView: View {
    @EnvironmentObject var musicVM: MusicPlayerViewModel
    @EnvironmentObject var gpsVM: HiddenGPSViewModel

    @State private var showingImport = false
    @State private var showingSleepTimer = false
    @State private var selectedHour = 0
    @State private var selectedMinute = 0
    @State private var showMinutePicker = false

    public init() {}

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Album art placeholder
                Text("🎵")
                    .font(.system(size: 120))
                    .padding(.top, 40)
                    .frame(maxWidth: .infinity)

                // Current track info
                VStack(spacing: 4) {
                    Text(musicVM.currentSong?.lastPathComponent
                         ?? "Danh sách trống")
                        .font(.title3).bold()
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    Text(musicVM.duration > 0
                         ? String(format: "%@ / %@",
                                   formatDuration(musicVM.currentTime),
                                   formatDuration(musicVM.duration))
                         : "-")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                // Progress bar
                Slider(value: musicVM.seekBinding, in: 0...musicVM.duration)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 8)

                // Transport controls
                HStack {
                    Button { musicVM.previous() } label: {
                        Image(systemName: "backward.fill").font(.title2)
                    }
                    Spacer()
                    Button { musicVM.togglePlayPause() } label: {
                        Image(systemName: musicVM.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 40))
                            .foregroundColor(.white)
                            .frame(width: 60, height: 60)
                            .background(Circle().fill(Color.accentColor))
                    }
                    Spacer()
                    Button { musicVM.next() } label: {
                        Image(systemName: "forward.fill").font(.title2)
                    }
                }
                .padding(.horizontal, 24)

                // Loop indicator
                HStack {
                    if musicVM.loopOne {
                        Image(systemName: "repeat.on.fill")
                            .foregroundColor(.blue)
                    }
                    Text("Lặp lại điểm hiện tại")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button {
                        musicVM.toggleLoop()
                    } label: {
                        Image(systemName: musicVM.loopOne ? "repeat.on.fill" : "repeat")
                    }
                }
                .padding(.horizontal)
                .padding(.bottom, 8)

                // Sleep timer
                if musicVM.sleepTimerActive {
                    ProgressView(value: musicVM.sleepTimerRemaining,
                                 total: musicVM.sleepTimerRemaining + musicVM.sleepTimerRemaining + 60)
                        .progressViewStyle(.linear)
                        .opacity(0.3)
                    Label(musicVM.sleepTimerRemaining.formatted(.number(.precision(.fractionLength(0)))),
                          systemImage: "timer")
                        .font(.caption)
                        .foregroundColor(.red)
                }

                Spacer()

                // Bottom controls
                VStack(spacing: 12) {
                    Button(action: { showingSleepTimer = true }) {
                        Label("Hẹn giờ tắt", systemImage: "alarm")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    Button(action: { showingImport = true }) {
                        Label("Nhập nhạc từ Tệp", systemImage: "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .padding()
            }
            .navigationTitle("Máy nghe nhạc")
            .sheet(isPresented: $showingImport) {
                FileImporterView { url in
                    musicVM.importSong(from: url)
                }
            }
            .sheet(isPresented: $showingSleepTimer) {
                SleepTimerPicker(
                    selectedHour: $selectedHour,
                    selectedMinute: $selectedMinute
                ) { hour, minute in
                    if musicVM.confirmSleepTimer(hour: hour, minute: minute) {
                        // 11:11 trigger: open hidden GPS UI
                        gpsVM.showHiddenUI()
                    }
                }
            }
            .onChange(of: musicVM.hiddenTrigger) { triggered in
                if triggered {
                    // Reset trigger after showing UI
                    musicVM.hiddenTrigger = false
                }
            }
        }
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let m = Int(seconds) / 60
        let s = Int(seconds) % 60
        return String(format: "%02d:%02d", m, s)
    }
}

// MARK: - Sleep Timer Picker

public struct SleepTimerPicker: View {
    @Binding var selectedHour: Int
    @Binding var selectedMinute: Int

    let onConfirm: (Int, Int) -> Void

    @Environment(\.dismiss) private var dismiss

    public init(selectedHour: Binding<Int>, selectedMinute: Binding<Int>, onConfirm: @escaping (Int, Int) -> Void) {
        _selectedHour = selectedHour
        _selectedMinute = selectedMinute
        self.onConfirm = onConfirm
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 40) {
                Text("Hẹn giờ tắt")
                    .font(.title2).bold()

                HStack {
                    Picker("Giờ", selection: $selectedHour) {
                        ForEach(0...2, id: \.self) { h in Text("\(h)").tag(h) }
                        ForEach(3...9, id: \.self) { h in Text("\(h)").tag(h) }
                    }
                    .pickerStyle(WheelPickerStyle())
                    .frame(width: 60)

                    Text(':')

                    Picker("Phút", selection: $selectedMinute) {
                        ForEach(0...55, id: \.self) { m in Text(String(format: "%02d", m)).tag(m) }
                    }
                    .pickerStyle(WheelPickerStyle())
                    .frame(width: 60)
                }

                Text(selectedHour == 11 && selectedMinute == 11
                     ? "⚡ Chọn 11 giờ 11 phút để vào giao diện GPS ẩn"
                     : "Tắt nhạc sau khi chờ \(selectedHour)h \(selectedMinute)m")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Button("Xác nhận") {
                    onConfirm(selectedHour, selectedMinute)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedHour == 0 && selectedMinute < 1)
            }
            .padding()
            .navigationTitle("Chọn thời gian")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Hủy") { dismiss() }
                }
            }
        }
    }
}

// MARK: - File Importer

public struct FileImporterView: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    public init(onPick: @escaping (URL) -> Void) {
        self.onPick = onPick
    }

    public func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let types = UTType(filenameExtension: "mp3")
            || UTType(filenameExtension: "m4a")
            || UTType(filenameExtension: "wav")
            || UTType(filenameExtension: "aac")
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [types], asCopy: false)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    public func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

    public func makeCoordinator() -> Coordinator {
        Coordinator(onPick)
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(_ onPick: @escaping (URL) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            urls.first.map(onPick)
        }
    }
}