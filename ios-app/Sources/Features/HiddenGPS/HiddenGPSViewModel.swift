// HiddenGPSViewModel.swift — State management for the hidden GPS screen.
// Bridges UI ↔ LocationSpoofProvider, manages route playback, map pins,
// saved places/routes via SwiftData.

import Foundation
import CoreLocation
import MapKit
import Combine
import SwiftData
import SwiftUI

/// Working route being edited on the map (not yet saved).
public struct RouteDraft: Identifiable {
    public let id = UUID()
    public var waypoints: [SpoofWaypoint] = []
    public var followRoads: Bool = false
    public var speedKmh: Double = 35
    public var startTime: Date? = nil
    public var finishTime: Date? = nil
    public var pauses: [TimeInterval] = []

    public var hasMinimum: Bool { waypoints.count >= 2 }
    public var totalDistance: Double {
        guard waypoints.count >= 2 else { return 0 }
        var total = 0.0
        for i in 0 ..< waypoints.count - 1 {
            total += RouteInterpolator.distance(from: waypoints[i].coordinate,
                                                to: waypoints[i + 1].coordinate)
        }
        return total
    }
}

/// Map interaction mode.
public enum MapMode: String, CaseIterable {
    case pickFixedPoint
    case pickRandomCenter
    case routeBuilder
    case none

    public var title: String {
        switch self {
        case .pickFixedPoint: return "Chọn điểm cố định"
        case .pickRandomCenter: return "Chọn tâm vùng Random"
        case .routeBuilder: return "Xây dựng lộ trình"
        case .none: return "Xem bản đồ"
        }
    }
}

/// GPS sub-feature currently active.
public enum GPSMode: String, CaseIterable {
    case fixedPoint = "Cố định"
    case randomArea = "Random khu vực"
    case routePlayback = "Lộ trình"
}

@MainActor
public final class HiddenGPSViewModel: ObservableObject {

    // MARK: - Dependencies

    private var provider: any LocationSpoofProvider
    private let keepAlive: SilentAudioKeepAlive
    private var cancellables = Set<AnyCancellable>()

    // MARK: - Published state

    @Published public var tunnel: TunnelState
    @Published public var isUIVisible: Bool = false
    @Published public var gpsMode: GPSMode = .fixedPoint
    @Published public var masterEnabled: Bool = false
    @Published public var mapMode: MapMode = .none

    // Fixed-point mode
    @Published public var fixedPoint: SpoofWaypoint? = nil

    // Random-area mode
    @Published public var randomCenter: SpoofWaypoint? = nil
    @Published public var randomRadius: Double = 500  // meters (50…5000)
    @Published public var microDriftEnabled: Bool = true

    // Route-builder mode
    @Published public var routeDraft = RouteDraft()
    @Published public var routePlaying: Bool = false
    @Published public var routePaused: Bool = false
    @Published public var routeProgress: Double = 0
    @Published public var routeCurrentPoint: RoutePoint? = nil

    // Pairing / connection
    @Published public var pairingFileName: String? = nil
    @Published public var connectionStatus: String = "Chưa kết nối"
    @Published public var connectionError: String? = nil
    @Published public var loopbackIP: String = "10.7.0.1"
    @Published public var rppairingPort: UInt16 = 49152

    // Map
    @Published public var mapType: MKMapType = .standard
    @Published public var region: MKCoordinateRegion = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 21.0285, longitude: 105.8542), // Hanoi default
        latitudinalMeters: 5000, longitudinalMeters: 5000)

    // Storage
    @Published public var savedPlaces: [SavedPlace] = []
    @Published public var savedRoutes: [SavedRoute] = []

    // MARK: - Private

    private var routeInterpolator: RouteInterpolator?
    private var driftTimer: Timer?
    private var searchCompleter: MKLocalSearchCompleter?

    // MARK: - Init

    public init(provider: any LocationSpoofProvider,
                keepAlive: SilentAudioKeepAlive) {
        self.provider = provider
        self.keepAlive = keepAlive
        self.tunnel = provider.state
    }

    // MARK: - Hidden UI visibility

    public func showHiddenUI() {
        isUIVisible = true
    }

    public func hideHiddenUI() {
        isUIVisible = false
    }

    // MARK: - Pairing file handling

    /// Import an RPPairing .plist selected from the Files app.
    /// Copies it into Application Support with restricted permissions.
    public func importPairingFile(from url: URL) async {
        do {
            let docs = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
            let dest = docs.appendingPathComponent("remote_pairing.plist")

            // Security-scoped access (file picked via UIDocumentPicker)
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }

            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: url, to: dest)
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.complete],
                ofItemAtPath: dest.path)

            pairingFileName = url.lastPathComponent
            let ok = await provider.loadPairingFile(at: dest)
            connectionStatus = ok ? "Đã nạp tệp ghim đôi" : "Tệp ghim đôi không hợp lệ"
        } catch {
            connectionStatus = "Lỗi nhập tệp: \(error.localizedDescription)"
        }
    }

    // MARK: - Tunnel connection

    /// Test tunnel connectivity (WireGuard loopback + RPPairing).
    public func testConnection() async {
        guard pairingFileName != nil else {
            connectionError = "Chưa nạp tệp Remote Pairing (.plist)"
            return
        }
        connectionStatus = "Đang kiểm tra..."
        connectionError = nil

        provider.loopbackIP = loopbackIP
        provider.rppairingPort = rppairingPort
        let ok = await provider.connect()
        if ok {
            connectionStatus = "Đã kết nối"
            tunnel = provider.state
        } else {
            let err = tunnel.errorMessage ?? "Không xác định"
            connectionError = diagnose(err)
            connectionStatus = "Lỗi kết nối"
        }
    }

    /// Map raw FFI error to a human hint (Vietnamese).
    private func diagnose(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("refused") || lower.contains("connect") {
            return "Không tới được \(loopbackIP):\(rppairingPort). Kiểm tra WireGuard đã bật và IP/cổng đúng."
        }
        if lower.contains("pair") || lower.contains("trust") {
            return "Ghim đôi bị từ chối. Tệp .plist có thể đã hết hạn — ghim đôi lại thiết bị."
        }
        if lower.contains("timeout") {
            return "Hết thời gian chờ. WireGuard có thể chưa kết nối."
        }
        return "Lỗi: \(raw). Gợi ý: kiểm tra IP loopback, cổng, và tệp ghim đôi."
    }

    // MARK: - Master toggle

    /// Master ON/OFF switch for system-wide GPS spoofing.
    public func toggleMaster(_ enabled: Bool) async {
        if enabled {
            provider.loopbackIP = loopbackIP
            provider.rppairingPort = rppairingPort
            guard await provider.connect() else {
                connectionError = diagnose(tunnel.errorMessage ?? "")
                masterEnabled = false
                return
            }
            masterEnabled = true

            switch gpsMode {
            case .fixedPoint:
                if let p = fixedPoint {
                    _ = await provider.setLocation(lat: p.coordinate.latitude,
                                                   lng: p.coordinate.longitude)
                }
            case .randomArea:
                randomizeWithinArea()
            case .routePlayback:
                startRoutePlayback()
            }

            // Keep-alive for background operation
            if !keepAlive.isKeepingAlive {
                _ = keepAlive.start()
            }
        } else {
            _ = await provider.clearLocation()
            provider.disconnect()
            masterEnabled = false
            stopRoutePlayback()
            stopMicroDrift()
            keepAlive.stop()
        }
        tunnel = provider.state
    }

    // MARK: - Fixed-point mode

    public func setFixedPoint(at coordinate: CLLocationCoordinate2D, address: String? = nil) {
        fixedPoint = SpoofWaypoint(coordinate: coordinate, address: address)
        mapMode = .none
        if masterEnabled {
            Task {
                _ = await provider.setLocation(lat: coordinate.latitude,
                                               lng: coordinate.longitude)
                tunnel = provider.state
            }
        }
    }

    // MARK: - Random-area mode

    /// Area-uniform random point: r = R·√u, θ uniform.
    /// (Validated by unit tests in RandomAreaTests.)
    public static func randomPoint(inCircle center: CLLocationCoordinate2D,
                                   radiusMeters: Double) -> CLLocationCoordinate2D {
        let u1 = Double.random(in: 0...1)
        let u2 = Double.random(in: 0...1)
        let r = radiusMeters * sqrt(u1)
        let theta = u2 * 2 * .pi
        let dLat = (r * cos(theta)) / 111_320.0
        let dLng = (r * sin(theta)) / (111_320.0 * cos(center.latitude * .pi / 180))
        return CLLocationCoordinate2D(latitude: center.latitude + dLat,
                                      longitude: center.longitude + dLng)
    }

    public func randomizeWithinArea() {
        guard let center = randomCenter else { return }
        let p = Self.randomPoint(inCircle: center.coordinate, radiusMeters: randomRadius)
        fixedPoint = SpoofWaypoint(coordinate: p)
        if masterEnabled {
            Task {
                _ = await provider.setLocation(lat: p.latitude, lng: p.longitude)
                tunnel = provider.state
            }
        }
        if microDriftEnabled {
            startMicroDrift()
        }
    }

    /// Micro-drift: move 1–3 m every 3–8 s to look like a real GPS sensor.
    private func startMicroDrift() {
        stopMicroDrift()
        driftTimer = Timer.scheduledTimer(withTimeInterval: Double.random(in: 3...8),
                                          repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let current = self.fixedPoint else { return }
                let jitter = Self.randomPoint(inCircle: current.coordinate, radiusMeters: 3)
                self.fixedPoint = SpoofWaypoint(coordinate: jitter)
                if self.masterEnabled {
                    Task {
                        _ = await self.provider.setLocation(lat: jitter.latitude,
                                                            lng: jitter.longitude)
                        self.tunnel = self.provider.state
                    }
                }
                // Re-schedule with a new random interval
                self.startMicroDrift()
            }
        }
    }

    public func stopMicroDrift() {
        driftTimer?.invalidate()
        driftTimer = nil
    }

    // MARK: - Route playback

    public func addRouteWaypoint(at coordinate: CLLocationCoordinate2D, address: String? = nil) {
        let wp = SpoofWaypoint(coordinate: coordinate, address: address)
        routeDraft.waypoints.append(wp)
    }

    public func moveRouteWaypoint(from offsets: IndexSet, to offset: Int) {
        routeDraft.waypoints.move(fromOffsets: offsets, toOffset: offset)
    }

    public func removeRouteWaypoint(at offsets: IndexSet) {
        routeDraft.waypoints.remove(atOffsets: offsets)
    }

    public func reverseRoute() {
        routeDraft.waypoints.reverse()
    }

    public func startRoutePlayback() {
        guard routeDraft.hasMinimum else {
            connectionError = "Lộ trình cần ít nhất 2 điểm"
            return
        }

        let interpolator = RouteInterpolator(
            waypoints: routeDraft.waypoints,
            mode: routeDraft.followRoads ? .curved : .straight,
            defaultSpeed: routeDraft.speedKmh,
            startTime: routeDraft.startTime,
            finishTime: routeDraft.finishTime
        )
        routeInterpolator = interpolator
        routePlaying = true
        routePaused = false

        interpolator.startPlayback { [weak self] point in
            Task { @MainActor in
                guard let self else { return }
                self.routeCurrentPoint = point
                self.routeProgress = interpolator.progress

                // Push each point to the tunnel
                _ = await self.provider.setLocation(lat: point.coordinate.latitude,
                                                    lng: point.coordinate.longitude)
                self.tunnel = self.provider.state

                if point.remainingDistance <= 0 {
                    self.stopRoutePlayback()
                }
            }
        }
    }

    public func pauseRoutePlayback() {
        routeInterpolator?.pausePlayback()
        routePaused = true
    }

    public func resumeRoutePlayback() {
        routeInterpolator?.resumePlayback()
        routePaused = false
    }

    public func stopRoutePlayback() {
        routeInterpolator?.stopPlayback()
        routeInterpolator = nil
        routePlaying = false
        routePaused = false
        routeCurrentPoint = nil
    }

    // MARK: - Storage (SwiftData)

    public func saveCurrentPlace(name: String, note: String = "") {
        guard let p = fixedPoint ?? randomCenter else { return }
        let place = SavedPlace(name: name,
                               latitude: p.coordinate.latitude,
                               longitude: p.coordinate.longitude,
                               defaultRandomRadius: gpsMode == .randomArea ? randomRadius : 0,
                               note: note)
        savedPlaces.append(place)
    }

    public func saveCurrentRoute(name: String) {
        guard routeDraft.hasMinimum else { return }
        let route = SavedRoute(name: name,
                               waypoints: routeDraft.waypoints,
                               followRoads: routeDraft.followRoads,
                               defaultSpeedKmh: routeDraft.speedKmh,
                               startTime: routeDraft.startTime,
                               finishTime: routeDraft.finishTime)
        savedRoutes.append(route)
    }

    /// One-tap run of a saved route.
    public func runSavedRoute(_ route: SavedRoute) {
        routeDraft.waypoints = route.waypoints
        routeDraft.followRoads = route.followRoads
        routeDraft.speedKmh = route.defaultSpeedKmh
        routeDraft.startTime = route.startTime
        routeDraft.finishTime = route.finishTime
        gpsMode = .routePlayback
        startRoutePlayback()
    }

    // MARK: - Map helpers

    /// MKLocalSearch for address search bar.
    public func searchAddress(_ query: String) async -> [MKMapItem] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = region
        let search = MKLocalSearch(request: request)
        guard let response = try? await search.start() else { return [] }
        return response.mapItems
    }
}