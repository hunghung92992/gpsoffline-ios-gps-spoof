// HiddenGPSScreen.swift — Main hidden GPS management screen.
// 100% Vietnamese UI, one-hand friendly.

import SwiftUI
import MapKit
import UniformTypeIdentifiers

public struct HiddenGPSScreen: View {
    @ObservedObject var vm: HiddenGPSViewModel
    @Environment(\.dismiss) private var dismiss

    // Pairing file picker
    @State private var showFilePicker = false

    // Sheets
    @State private var showRouteBuilder = false
    @State private var showSavedItems = false
    @State private var showSettings = false
    @State private var showSavePlaceDialog = false
    @State private var showSaveRouteDialog = false

    public init(vm: HiddenGPSViewModel) {
        self.vm = vm
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Connection / status bar
                connectionSection

                // Master toggle
                masterToggle

                // Realtime info bar
                realtimeBar

                // Mode picker
                Picker("Chế độ", selection: $vm.gpsMode) {
                    ForEach(GPSMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                // Mode-specific content
                ScrollView {
                    switch vm.gpsMode {
                    case .fixedPoint:
                        fixedPointSection
                    case .randomArea:
                        randomAreaSection
                    case .routePlayback:
                        routeSection
                    }
                }
            }
            .navigationTitle("Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Đóng") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Lưu trữ địa điểm & tuyến") { showSavedItems = true }
                        Button("Cấu hình kết nối") { showSettings = true }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .sheet(isPresented: $showFilePicker) {
                PairingFilePicker { url in
                    Task { await vm.importPairingFile(from: url) }
                }
            }
            .sheet(isPresented: $showRouteBuilder) {
                RouteBuilderView(vm: vm)
            }
            .sheet(isPresented: $showSavedItems) {
                SavedItemsView(vm: vm)
            }
            .sheet(isPresented: $showSettings) {
                ConnectionSettingsView(vm: vm)
            }
            .alert("Lưu địa điểm", isPresented: $showSavePlaceDialog) {
                TextField("Tên gợi nhớ", text: $placeName)
                Button("Lưu") { vm.saveCurrentPlace(name: placeName); placeName = "" }
                Button("Hủy", role: .cancel) {}
            }
            .alert("Lưu tuyến đường", isPresented: $showSaveRouteDialog) {
                TextField("Tên tuyến", text: $routeName)
                Button("Lưu") { vm.saveCurrentRoute(name: routeName); routeName = "" }
                Button("Hủy", role: .cancel) {}
            }
        }
    }

    @State private var placeName = ""
    @State private var routeName = ""

    // MARK: - Connection section

    private var connectionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)
                Text(vm.connectionStatus)
                    .font(.subheadline)
                Spacer()
                Button("Kiểm tra kết nối") {
                    Task { await vm.testConnection() }
                }
                .font(.caption)
                .buttonStyle(.bordered)
            }

            if let err = vm.connectionError {
                Text(err)
                    .font(.caption)
                    .foregroundColor(.red)
            }

            if let name = vm.pairingFileName {
                Label(name, systemImage: "key.fill")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Button {
                showFilePicker = true
            } label: {
                Label("Nhập tệp Remote Pairing (.plist)", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .padding()
        .background(Color(.secondarySystemBackground))
    }

    private var statusColor: Color {
        if vm.connectionError != nil { return .red }
        return vm.tunnel.isConnected ? .green : .gray
    }

    // MARK: - Master toggle

    private var masterToggle: some View {
        Toggle(isOn: Binding(
            get: { vm.masterEnabled },
            set: { enabled in
                Task { await vm.toggleMaster(enabled) }
            }
        )) {
            VStack(alignment: .leading) {
                Text("Bật thay đổi vị trí")
                    .font(.headline)
                Text(masterSubtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding()
    }

    private var masterSubtitle: String {
        guard vm.masterEnabled else { return "Tắt" }
        switch vm.gpsMode {
        case .fixedPoint: return "Đang ghim điểm cố định"
        case .randomArea: return "Đang random trong vùng"
        case .routePlayback: return "Đang chạy lộ trình"
        }
    }

    // MARK: - Realtime bar

    private var realtimeBar: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading) {
                Text("Tọa độ")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Text(String(format: "%.5f, %.5f", vm.tunnel.currentLat, vm.tunnel.currentLng))
                    .font(.caption.monospaced())
            }
            VStack {
                Text("Vận tốc")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Text(String(format: "%.0f km/h", vm.tunnel.speedKmh))
                    .font(.caption.monospaced())
            }
            VStack {
                Text("Hướng")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Text(String(format: "%.0f°", vm.tunnel.courseDeg))
                    .font(.caption.monospaced())
            }
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(Color(.tertiarySystemBackground))
    }

    // MARK: - Fixed point

    private var fixedPointSection: some View {
        VStack(spacing: 12) {
            GPSMapView(vm: vm)
                .frame(height: 320)
                .cornerRadius(12)
                .padding(.horizontal)

            if let fp = vm.fixedPoint {
                Label {
                    VStack(alignment: .leading) {
                        Text(fp.address ?? "Điểm đã chọn")
                        Text(String(format: "%.5f, %.5f",
                                    fp.coordinate.latitude, fp.coordinate.longitude))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                } icon: {
                    Image(systemName: "mappin.circle.fill")
                }
                .padding(.horizontal)
            }

            Button {
                vm.mapMode = .pickFixedPoint
            } label: {
                Label("Chạm giữ trên bản đồ để chọn điểm", systemImage: "hand.tap")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button {
                showSavePlaceDialog = true
            } label: {
                Label("Lưu địa điểm này", systemImage: "star")
            }
        }
        .padding(.vertical)
    }

    // MARK: - Random area

    private var randomAreaSection: some View {
        VStack(spacing: 12) {
            GPSMapView(vm: vm)
                .frame(height: 320)
                .cornerRadius(12)
                .padding(.horizontal)

            if let rc = vm.randomCenter {
                Text("Tâm: \(String(format: "%.5f, %.5f",
                                  rc.coordinate.latitude, rc.coordinate.longitude))")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            VStack(alignment: .leading) {
                Text("Bán kính: \(Int(vm.randomRadius)) m")
                Slider(value: $vm.randomRadius, in: 50...5000, step: 50)
            }
            .padding(.horizontal)

            Toggle("Dao động tự nhiên (micro-drift)", isOn: $vm.microDriftEnabled)
                .padding(.horizontal)

            Button {
                vm.mapMode = .pickRandomCenter
            } label: {
                Label("Chạm giữ để chọn tâm vùng", systemImage: "hand.tap")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button {
                vm.randomizeWithinArea()
            } label: {
                Label("Random vị trí", systemImage: "dice")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.vertical)
    }

    // MARK: - Route

    private var routeSection: some View {
        VStack(spacing: 12) {
            GPSMapView(vm: vm)
                .frame(height: 280)
                .cornerRadius(12)
                .padding(.horizontal)

            // Progress
            if vm.routePlaying, let pt = vm.routeCurrentPoint {
                VStack(alignment: .leading) {
                    ProgressView(value: vm.routeProgress)
                    HStack {
                        Text("Còn \(Int(pt.remainingDistance)) m")
                        Spacer()
                        Text("Còn \(Int(pt.estimatedArrival?.timeIntervalSinceNow ?? 0)) s")
                        Spacer()
                        Text("\(Int(vm.routeProgress * 100))%")
                    }
                    .font(.caption)
                    .foregroundColor(.secondary)
                }
                .padding(.horizontal)
            }

            // Draft info
            HStack {
                Text("\(vm.routeDraft.waypoints.count) điểm")
                Spacer()
                Text("\(Int(vm.routeDraft.totalDistance)) m")
                Spacer()
                Text(String(format: "%.0f km/h", vm.routeDraft.speedKmh))
            }
            .font(.caption)
            .padding(.horizontal)

            // Controls
            if vm.routePlaying {
                HStack(spacing: 16) {
                    Button {
                        vm.routePaused ? vm.resumeRoutePlayback() : vm.pauseRoutePlayback()
                    } label: {
                        Image(systemName: vm.routePaused ? "play.circle.fill" : "pause.circle.fill")
                            .font(.largeTitle)
                    }
                    Button {
                        vm.stopRoutePlayback()
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.largeTitle)
                    }
                }
            } else {
                Button {
                    showRouteBuilder = true
                } label: {
                    Label(vm.routeDraft.hasMinimum ? "Chỉnh sửa lộ trình" : "Tạo lộ trình A → X",
                          systemImage: "plus.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                if vm.routeDraft.hasMinimum {
                    Button {
                        vm.startRoutePlayback()
                    } label: {
                        Label("Bắt đầu chạy lộ trình", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)

                    Button {
                        showSaveRouteDialog = true
                    } label: {
                        Label("Lưu tuyến đường", systemImage: "bookmark")
                    }
                }
            }
        }
        .padding(.vertical)
    }
}

// MARK: - File picker for RPPairing .plist

public struct PairingFilePicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    public init(onPick: @escaping (URL) -> Void) {
        self.onPick = onPick
    }

    public func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [UTType.propertyList],
            asCopy: false)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    public func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

    public func makeCoordinator() -> Coordinator { Coordinator(onPick) }

    public final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(_ onPick: @escaping (URL) -> Void) { self.onPick = onPick }

        public func documentPicker(_ controller: UIDocumentPickerViewController,
                                   didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { onPick(url) }
        }
    }
}
