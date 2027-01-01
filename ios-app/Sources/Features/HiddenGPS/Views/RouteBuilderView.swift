// RouteBuilderView.swift — UI để tạo/chỉnh sửa lộ trình A→X

import SwiftUI
import MapKit

public struct RouteBuilderView: View {
    @ObservedObject var vm: HiddenGPSViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var showingAddressSearch = false
    @State private var editSpeed = false
    @State private var editTimeWindow = false
    @State private var speed: Double = 35
    @State private var startTime: Date = Date()
    @State private var finishTime: Date = Date().addingTimeInterval(3600)

    public init(vm: HiddenGPSViewModel) {
        self.vm = vm
        _speed = State(initialValue: vm.routeDraft.speedKmh)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Preview map
                GPSMapView(vm: vm)
                    .frame(height: 300)

                // Waypoints list
                List {
                    ForEach(Array(vm.routeDraft.waypoints.enumerated()), id: \.offset) { idx, wp in
                        HStack {
                            Text(idx == 0 ? "A" : idx == vm.routeDraft.waypoints.count - 1 ? "X" : (UnicodeScalar(65 + idx).map { String(Character($0)) } ?? "B"))
                            Circle().fill().frame(width: 8, height: 8)
                            Text(wp.coordinate.latitude.formatted(.number.precision(.fractionLength(3))) + ", "
                                 + wp.coordinate.longitude.formatted(.number.precision(.fractionLength(3))))
                            Spacer()
                            if let dur = wp.pauseDuration, dur > 0 {
                                Text("\(Int(dur))s").font(.caption).foregroundColor(.secondary)
                            }
                        }
                        .onTapGesture {
                            // Could enter edit mode for waypoint
                        }
                    }
                    .onDelete(perform: vm.removeRouteWaypoint)
                    .onMove(perform: vm.moveRouteWaypoint)
                }

                // Speed & time controls
                VStack(spacing: 8) {
                    Button {
                        editSpeed = true
                        speed = vm.routeDraft.speedKmh
                    } label: {
                        HStack {
                            Text("Tốc độ: \(String(format: "%.0f", vm.routeDraft.speedKmh)) km/h")
                            Spacer()
                            Text("Đi bộ 5 | Xe máy 35 | Ô tô 60")
                        }
                    }
                    .buttonStyle(.bordered)

                    Button {
                        editTimeWindow = true
                        startTime = vm.routeDraft.startTime ?? Date()
                        finishTime = vm.routeDraft.finishTime ?? Date().addingTimeInterval(3600)
                    } label: {
                        Text(timeWindowLabel)
                    }
                    .buttonStyle(.bordered)
                    .disabled(vm.routeDraft.waypoints.count < 2)
                }
                .padding(.horizontal)
            }
            .navigationTitle("Xây dựng lộ trình")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Hủy") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Hoàn tất") {
                        dismiss()
                        vm.startRoutePlayback()
                    }
                    .disabled(!vm.routeDraft.hasMinimum)
                }
            }
            .sheet(isPresented: $editSpeed) {
                SpeedEditor(speed: $speed, onSave: {
                    vm.routeDraft.speedKmh = $0
                })
            }
            .sheet(isPresented: $editTimeWindow) {
                TimeWindowEditor(start: $startTime, finish: $finishTime, onSave: { start, finish in
                    vm.routeDraft.startTime = start
                    vm.routeDraft.finishTime = finish
                })
            }
        }
    }

    private var timeWindowLabel: String {
        if let start = vm.routeDraft.startTime, let finish = vm.routeDraft.finishTime {
            let df = DateFormatter.localizedString(from: start, dateStyle: .none, timeStyle: .short)
            let tf = DateFormatter.localizedString(from: finish, dateStyle: .none, timeStyle: .short)
            return "\(df) → \(tf)"
        }
        return "Thay đổi khung giờ"
    }
}

public struct SpeedEditor: View {
    @Binding var speed: Double
    var onSave: (Double) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var customSpeed = 35.0
    @State private var showingCustom = false

    public init(speed: Binding<Double>, onSave: @escaping (Double) -> Void) {
        _speed = speed
        self.onSave = onSave
        _customSpeed = State(initialValue: speed.wrappedValue)
    }

    public var body: some View {
        NavigationStack {
            VStack {
                ForEach(SpeedPreset.allCases, id: \.self) { preset in
                    if preset == .custom {
                        Button {
                            customSpeed = speed
                            showingCustom = true
                        } label: {
                            HStack {
                                Text("Tùy chỉnh")
                                Spacer()
                                Text("\(String(format: "%.0f", customSpeed)) km/h")
                            }
                        }
                        .sheet(isPresented: $showingCustom) {
                            CustomSpeedEditor(defaultSpeed: customSpeed) { newSpeed in
                                customSpeed = newSpeed
                                speed = newSpeed
                                onSave(newSpeed)
                                dismiss()
                            }
                        }
                    } else {
                        Button {
                            speed = preset.rawValue
                            onSave(speed)
                            dismiss()
                        } label: {
                            Text(preset.title)
                        }
                    }
                }
            }
            .navigationTitle("Chọn tốc độ")
        }
    }
}

public struct TimeWindowEditor: View {
    @Binding var start: Date
    @Binding var finish: Date
    var onSave: (Date, Date) -> Void

    @Environment(\.dismiss) private var dismiss

    public var body: some View {
        NavigationStack {
            Form {
                DatePicker("Bắt đầu", selection: $start, displayedComponents: .hourAndMinute)
                DatePicker("Kết thúc", selection: $finish, displayedComponents: .hourAndMinute)
                Text("Lộ trình sẽ chạy giờ chính xác giữa hai khung giờ này.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .navigationTitle("Chọn khung giờ")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Hủy") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Lưu") {
                        onSave(start, finish)
                        dismiss()
                    }
                }
            }
        }
    }
}

public struct CustomSpeedEditor: View {
    var defaultSpeed: Double
    var onSave: (Double) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var speed: Double = 35.0

    public init(defaultSpeed: Double, onSave: @escaping (Double) -> Void) {
        self.defaultSpeed = defaultSpeed
        self.onSave = onSave
        _speed = State(initialValue: defaultSpeed)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Text("Tốc độ di chuyển")
                ValueSelector("Tốc độ (km/h)", value: $speed, range: 5...100, step: 5)

                Text("Chọn tốc độ cận cảnh để điều chỉnh thời gian chạy trên đường thẳng hoặc bám đường.")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Spacer()
            }
            .padding()
            .navigationTitle("Tốc độ tùy chỉnh")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Xác nhận") {
                        onSave(speed)
                        dismiss()
                    }
                }
            }
        }
    }
}