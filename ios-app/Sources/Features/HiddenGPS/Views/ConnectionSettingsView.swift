// ConnectionSettingsView.swift — Configure WireGuard loopback IP and port discovery.

import SwiftUI

public struct ConnectionSettingsView: View {
    @ObservedObject var vm: HiddenGPSViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var manualPort: String = "49152"
    @State private var useManualPort = false

    public init(vm: HiddenGPSViewModel) {
        self.vm = vm
        _manualPort = State(initialValue: "49152")
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section("Đường hầm WireGuard (loopback)") {
                    HStack {
                        Text("IP loopback")
                        Spacer()
                        TextField("10.7.0.1", text: $vm.loopbackIP)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.decimalPad)
                            .autocorrectionDisabled()
                    }
                    Toggle("Tìm cổng tự động (Bonjour)", isOn: $useManualPort.animation())
                    HStack {
                        Text("Cổng RPPairing")
                        Spacer()
                        TextField("49152", text: $manualPort)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numberPad)
                            .disabled(!useManualPort)
                    }
                }

                Section("Trạng thái") {
                    LabeledContent(label: "Kết nối", value: vm.connectionStatus)
                    if let name = vm.pairingFileName {
                        LabeledContent(label: "Tệp ghim đôi", value: name)
                    }
                    if let err = vm.connectionError {
                        Text(err).font(.caption).foregroundColor(.red)
                    }
                }

                Section {
                    Button("Kiểm tra kết nối") {
                        vm.rppairingPort = UInt16(manualPort) ?? 49152
                        Task { await vm.testConnection() }
                    }
                    Button(role: .destructive, "Khôi phục mặc định") {
                        vm.loopbackIP = "10.7.0.1"
                        vm.rppairingPort = 49152
                        manualPort = "49152"
                        useManualPort = false
                    }
                }
            }
            .navigationTitle("Cấu hình kết nối")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}
