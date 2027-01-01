// SavedItemsView.swift — Liệt kê địa điểm & tuyến đường đã lưu trong SwiftData

import SwiftUI
import MapKit

public struct SavedItemsView: View {
    @ObservedObject var vm: HiddenGPSViewModel
    @Environment(\.dismiss) private var dismiss

    public init(vm: HiddenGPSViewModel) {
        self.vm = vm
    }

    public var body: some View {
        NavigationStack {
            VStack {
                Picker("Loại", selection: $viewMode) {
                    Text("Địa điểm").tag(ViewMode.places)
                    Text("Tuyến").tag(ViewMode.routes)
                }
                .pickerStyle(.segmented)
                .padding()

                if viewMode == .places {
                    placesList
                } else {
                    routesList
                }
            }
            .navigationTitle("Đã lưu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }

    @State private var viewMode: ViewMode = .places

    private var placesList: some View {
        List {
            ForEach(vm.savedPlaces, id: \.id) { place in
                HStack {
                    Image(systemName: "mappin.circle")
                    VStack(alignment: .leading) {
                        Text(place.name)
                            .font(.headline)
                        Text(place.note)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(String(format: "%.5f, %.5f", place.latitude, place.longitude))
                            .font(.caption2)
                            .foregroundColor(Color(uiColor: .placeholderText))
                    }
                    Spacer()
                    Button {
                        vm.fixedPoint = SpoofWaypoint(coordinate: place.coordinate, address: place.note.isEmpty ? nil : place.note)
                        vm.gpsMode = .fixedPoint
                        vm.masterEnabled = true
                        vm.randomRadius = place.defaultRandomRadius
                    } label: {
                        Image(systemName: "play.fill")
                    }
                    .buttonStyle(.plain)
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        // Delete would need context delete
                    } label: {
                        Label("Xóa", systemImage: "trash")
                    }
                }
            }
            .onDelete(perform: deletePlace)
        }
    }

    private var routesList: some View {
        List {
            ForEach(vm.savedRoutes, id: \.id) { route in
                VStack(alignment: .leading) {
                    HStack {
                        Text(route.name)
                            .font(.headline)
                        Spacer()
                        Button {
                            vm.runSavedRoute(route)
                        } label: {
                            Image(systemName: "play.fill")
                        }
                        .buttonStyle(.plain)
                    }
                    Text("\(route.waypoints.count) điểm • \(String(format: "%.0f", route.defaultSpeedKmh)) km/h")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(String(format: "%.1f km", route.totalDistance / 1000))
                        .font(.caption2)
                        .foregroundColor(Color(uiColor: .placeholderText))
                }
            }
        }
    }

    private enum ViewMode: String, CaseIterable {
        case places, routes
    }

    private func deletePlace(at offsets: IndexSet) {
        // In a real app, this deletes via SwiftData context
        // For now just remove from the published array
        for idx in offsets {
            vm.savedPlaces.remove(at: idx)
        }
    }
}